import Foundation

/// Represents an individual audio-capable browser tab reported by the Flexible Volume browser extension.
public struct BrowserTab: Identifiable, Hashable, Codable, Sendable {
    /// Globally unique key combining browser instance ID and browser tab ID.
    public var id: String { "\(browserId):\(tabId)" }

    public let browserId: String
    public let browserName: String
    public let browserBundleId: String
    public let tabId: Int
    public let windowId: Int
    public let title: String
    public let url: String
    public let domain: String
    public let favIconUrl: String?
    public let isAudible: Bool
    public let isMediaSite: Bool

    public init(
        browserId: String,
        browserName: String,
        browserBundleId: String,
        tabId: Int,
        windowId: Int,
        title: String,
        url: String,
        domain: String,
        favIconUrl: String? = nil,
        isAudible: Bool,
        isMediaSite: Bool = false
    ) {
        self.browserId = browserId
        self.browserName = browserName
        self.browserBundleId = browserBundleId
        self.tabId = tabId
        self.windowId = windowId
        self.title = title
        self.url = url
        self.domain = domain
        self.favIconUrl = favIconUrl
        self.isAudible = isAudible
        self.isMediaSite = isMediaSite
    }
}

/// Per-tab volume and mute preference (0.0...2.0 where 1.0 = 100%).
public struct BrowserTabVolumeSetting: Codable, Hashable, Sendable {
    public var volume: Float
    public var isMuted: Bool

    public static let unity = BrowserTabVolumeSetting(volume: 1.0, isMuted: false)

    public init(volume: Float = 1.0, isMuted: Bool = false) {
        self.volume = AppVolumeSetting.clampVolume(volume)
        self.isMuted = isMuted
    }

    public var isModified: Bool {
        isMuted || abs(volume - 1.0) > 0.004
    }
}

/// Wire payload received from the browser extension over localhost WebSocket.
public struct BrowserBridgeInboundMessage: Codable, Sendable {
    public let type: String
    public let browserId: String
    public let browserName: String
    public let browserBundleId: String
    public let tabs: [TabPayload]?

    public struct TabPayload: Codable, Hashable, Sendable {
        public let tabId: Int
        public let windowId: Int
        public let title: String
        public let url: String
        public let domain: String
        public let favIconUrl: String?
        public let audible: Bool
        public let isMediaSite: Bool?
        public let volume: Float?
        public let isMuted: Bool?
    }
}

/// Wire payload sent from Flexible Volume Mac app to a connected browser extension.
public struct BrowserBridgeOutboundMessage: Codable, Sendable {
    public let type: String
    public let tabId: Int?
    public let windowId: Int?
    public let volume: Float?
    public let isMuted: Bool?

    public static func setTabVolume(tabId: Int, volume: Float, isMuted: Bool) -> Self {
        Self(type: "set_tab_volume", tabId: tabId, windowId: nil, volume: volume, isMuted: isMuted)
    }

    public static func focusTab(tabId: Int, windowId: Int) -> Self {
        Self(type: "focus_tab", tabId: tabId, windowId: windowId, volume: nil, isMuted: nil)
    }

    public static var requestSync: Self {
        Self(type: "request_sync", tabId: nil, windowId: nil, volume: nil, isMuted: nil)
    }
}

/// Identifies browsers that support our companion extension for per-tab volume control.
public enum SupportedBrowserRegistry {
    public static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "org.chromium.Chromium"
    ]

    public static let firefoxBundleIDs: Set<String> = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen"
    ]

    public static func supportsTabExtension(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return chromiumBundleIDs.contains(bundleID) || firefoxBundleIDs.contains(bundleID)
    }

    public static func isFirefox(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return firefoxBundleIDs.contains(bundleID)
    }

    /// Maps a browser extension's reported `browserBundleId` to the best matching running app group ID.
    /// Handles Chromium browsers (like Arc) that masquerade as Chrome in `navigator.userAgent`.
    public static func matchAppGroupID(
        forReportedBundleID reportedBundleID: String,
        availableApps: [AudioAppGroup]
    ) -> String? {
        if let exact = availableApps.first(where: { $0.bundleIdentifier == reportedBundleID || $0.id == reportedBundleID }) {
            return exact.id
        }
        // Fallback: if a Chromium browser masquerades as Chrome, attach to the only running Chromium app if unambiguous.
        if chromiumBundleIDs.contains(reportedBundleID) {
            let runningChromium = availableApps.filter { app in
                guard let bid = app.bundleIdentifier else { return false }
                return chromiumBundleIDs.contains(bid)
            }
            if runningChromium.count == 1 {
                return runningChromium[0].id
            }
        }
        return nil
    }
}
