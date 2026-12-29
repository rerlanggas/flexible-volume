import Foundation
import Network
import os

/// Loopback-only (`127.0.0.1`) WebSocket server that communicates with the Flexible Volume
/// companion browser extension(s) to discover and control individual browser tabs in real time.
@MainActor
public final class BrowserBridgeServer {
    public static let defaultPort: UInt16 = 48_921
    private static let logger = Logger(subsystem: "com.flexiblevolume.app", category: "BrowserBridgeServer")

    public var onTabsUpdated: ((_ browserId: String, _ browserName: String, _ browserBundleId: String, _ tabs: [BrowserTab], _ reportedSettings: [String: BrowserTabVolumeSetting]) -> Void)?
    public var onBrowserDisconnected: ((_ browserId: String) -> Void)?

    public private(set) var isListening = false
    public private(set) var connectedBrowserIDs: Set<String> = []

    private let port: UInt16
    private let queue = DispatchQueue(label: "com.flexiblevolume.browser-bridge", qos: .userInitiated)
    private var listener: NWListener?

    private final class ClientSession {
        let id = UUID()
        let connection: NWConnection
        var browserId: String?

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    private var sessions: [UUID: ClientSession] = [:]

    public init(port: UInt16 = defaultPort) {
        self.port = port
    }

    public func start() {
        guard listener == nil else { return }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            Self.logger.error("Invalid bridge port \(self.port)")
            return
        }

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        do {
            let newListener = try NWListener(using: parameters)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        Self.logger.info("Browser bridge listening on ws://127.0.0.1:\(self.port)")
                    case let .failed(error):
                        self.isListening = false
                        Self.logger.error("Browser bridge listener failed: \(error.localizedDescription, privacy: .public)")
                    case .cancelled:
                        self.isListening = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.acceptConnection(connection)
                }
            }

            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            Self.logger.error("Failed to create browser bridge listener: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isListening = false

        for session in sessions.values {
            session.connection.cancel()
        }
        sessions.removeAll()
        connectedBrowserIDs.removeAll()
    }

    public func send(_ message: BrowserBridgeOutboundMessage, toBrowserId browserId: String) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        for session in sessions.values where session.browserId == browserId {
            sendData(data, on: session.connection)
        }
    }

    public func requestSyncAll() {
        guard let data = try? JSONEncoder().encode(BrowserBridgeOutboundMessage.requestSync) else { return }
        for session in sessions.values {
            sendData(data, on: session.connection)
        }
    }

    // MARK: - Connection Management

    private func acceptConnection(_ connection: NWConnection) {
        let session = ClientSession(connection: connection)
        let sessionID = session.id
        sessions[sessionID] = session

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.receiveNextMessage(for: sessionID)
                    if let data = try? JSONEncoder().encode(BrowserBridgeOutboundMessage.requestSync) {
                        self.sendData(data, on: connection)
                    }
                case .failed, .cancelled:
                    self.removeSession(sessionID)
                default:
                    break
                }
            }
        }

        connection.start(queue: queue)
    }

    private func removeSession(_ sessionID: UUID) {
        guard let removed = sessions.removeValue(forKey: sessionID) else { return }
        removed.connection.cancel()

        if let browserId = removed.browserId {
            let stillHasSession = sessions.values.contains { $0.browserId == browserId }
            if !stillHasSession {
                connectedBrowserIDs.remove(browserId)
                onBrowserDisconnected?(browserId)
            }
        }
    }

    private func receiveNextMessage(for sessionID: UUID) {
        guard let session = sessions[sessionID] else { return }

        session.connection.receiveMessage { [weak self] content, context, _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    Self.logger.debug("Browser bridge receive ended: \(error.localizedDescription, privacy: .public)")
                    self.removeSession(sessionID)
                    return
                }

                if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                   metadata.opcode == .close {
                    self.removeSession(sessionID)
                    return
                }

                if let data = content, !data.isEmpty {
                    self.handleInboundData(data, for: sessionID)
                }

                self.receiveNextMessage(for: sessionID)
            }
        }
    }

    private func handleInboundData(_ data: Data, for sessionID: UUID) {
        guard let session = sessions[sessionID] else { return }
        guard let message = try? JSONDecoder().decode(BrowserBridgeInboundMessage.self, from: data) else {
            return
        }

        session.browserId = message.browserId
        connectedBrowserIDs.insert(message.browserId)

        switch message.type {
        case "hello":
            if let syncData = try? JSONEncoder().encode(BrowserBridgeOutboundMessage.requestSync) {
                sendData(syncData, on: session.connection)
            }
        case "tabs_update":
            let payloads = message.tabs ?? []
            var mappedTabs: [BrowserTab] = []
            var reportedSettings: [String: BrowserTabVolumeSetting] = [:]
            mappedTabs.reserveCapacity(payloads.count)

            for payload in payloads {
                let tab = BrowserTab(
                    browserId: message.browserId,
                    browserName: message.browserName,
                    browserBundleId: message.browserBundleId,
                    tabId: payload.tabId,
                    windowId: payload.windowId,
                    title: payload.title.isEmpty ? payload.domain : payload.title,
                    url: payload.url,
                    domain: payload.domain,
                    favIconUrl: payload.favIconUrl,
                    isAudible: payload.audible,
                    isMediaSite: payload.isMediaSite ?? false
                )
                mappedTabs.append(tab)

                if let vol = payload.volume, let muted = payload.isMuted {
                    let setting = BrowserTabVolumeSetting(volume: vol, isMuted: muted)
                    if setting.isModified {
                        reportedSettings[tab.id] = setting
                    }
                }
            }

            onTabsUpdated?(
                message.browserId,
                message.browserName,
                message.browserBundleId,
                mappedTabs,
                reportedSettings
            )
        default:
            break
        }
    }

    private func sendData(_ data: Data, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(
            identifier: "FlexibleVolumeBridgeMessage",
            metadata: [metadata]
        )
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }
}
