import AppKit
import CoreAudio
import Darwin
import Foundation

/// Resolves low-level CoreAudio process objects (including browser and Electron helpers)
/// into clean user-facing application groups.
public enum ProcessAppResolver {
    private static let ignoredBundlePrefixes: [String] = [
        "com.apple.audio.",
        "com.apple.coreaudio",
        "com.apple.WindowServer",
        "com.apple.loginwindow",
        "com.apple.SystemUIServer",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.accessibility.",
        "com.apple.siri",
        "com.apple.VoiceOver"
    ]

    private static let ignoredProcessNames: Set<String> = [
        "coreaudiod",
        "audiomxd",
        "bluetoothaudiod",
        "AirPlayXPCHelper",
        "SystemSoundServer",
        "WindowServer"
    ]

    private struct ResolvedIdentity {
        let groupID: String
        let name: String
        let bundleIdentifier: String?
        let appBundleURL: URL?
        let rootPID: pid_t
    }

    private struct RunningAppSnapshot {
        let pid: pid_t
        let bundleIdentifier: String?
        let localizedName: String?
        let bundleURL: URL?
        let isRegular: Bool
    }

    /// Groups CoreAudio processes into clean user applications, excluding our own process
    /// and low-level system audio daemons.
    public static func resolveAppGroups(from processes: [AudioProcessInfo]) -> [AudioAppGroup] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier

        let runningApps = NSWorkspace.shared.runningApplications.map { app in
            RunningAppSnapshot(
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                bundleURL: app.bundleURL,
                isRegular: app.activationPolicy == .regular
            )
        }

        let appsByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0) })
        let regularAppsByBundleID: [String: RunningAppSnapshot] = Dictionary(
            runningApps.compactMap { app in
                guard app.isRegular, let bundleID = app.bundleIdentifier else { return nil }
                return (bundleID, app)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let allAppsByBundleID: [String: RunningAppSnapshot] = Dictionary(
            runningApps.compactMap { app in
                guard let bundleID = app.bundleIdentifier else { return nil }
                return (bundleID, app)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var grouped: [String: (identity: ResolvedIdentity, objects: [AudioObjectID], pids: Set<pid_t>, isPlaying: Bool)] = [:]

        for process in processes {
            if process.pid == ownPID {
                continue
            }
            if let ownBundleID, process.bundleIdentifier == ownBundleID {
                continue
            }

            guard let identity = resolveIdentity(
                for: process,
                appsByPID: appsByPID,
                regularAppsByBundleID: regularAppsByBundleID,
                allAppsByBundleID: allAppsByBundleID
            ) else {
                continue
            }

            if var existing = grouped[identity.groupID] {
                if !existing.objects.contains(process.objectID) {
                    existing.objects.append(process.objectID)
                }
                existing.pids.insert(process.pid)
                existing.isPlaying = existing.isPlaying || process.isRunningOutput
                grouped[identity.groupID] = existing
            } else {
                grouped[identity.groupID] = (
                    identity: identity,
                    objects: [process.objectID],
                    pids: [process.pid],
                    isPlaying: process.isRunningOutput
                )
            }
        }

        return grouped.values
            .map { entry in
                AudioAppGroup(
                    id: entry.identity.groupID,
                    name: entry.identity.name,
                    bundleIdentifier: entry.identity.bundleIdentifier,
                    appBundleURL: entry.identity.appBundleURL,
                    rootPID: entry.identity.rootPID,
                    processObjectIDs: entry.objects.sorted(),
                    pids: entry.pids.sorted(),
                    isPlayingAudio: entry.isPlaying
                )
            }
            .sorted { lhs, rhs in
                if lhs.isPlayingAudio != rhs.isPlayingAudio {
                    return lhs.isPlayingAudio
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    // MARK: - Pure Testable Resolution Helpers

    /// Extracts the outermost `.app` bundle path from an executable path.
    /// Example: `/Applications/Google Chrome.app/Contents/Frameworks/.../Google Chrome Helper.app/...`
    /// returns `/Applications/Google Chrome.app`.
    public static func extractOutermostAppBundlePath(from executablePath: String) -> String? {
        let components = (executablePath as NSString).pathComponents
        var builtPath = ""
        for component in components {
            if component == "/" {
                builtPath = "/"
            } else if builtPath == "/" {
                builtPath = "/" + component
            } else if builtPath.isEmpty {
                builtPath = component
            } else {
                builtPath += "/" + component
            }
            if component.hasSuffix(".app") {
                return builtPath
            }
        }
        return nil
    }

    /// Maps helper bundle IDs (e.g. `com.google.Chrome.helper.audio`, `com.spotify.client.helper`,
    /// `com.apple.WebKit.GPU`) back to a running parent application's bundle ID when possible.
    public static func matchParentBundleID(
        for helperBundleID: String,
        runningRegularBundleIDs: Set<String>
    ) -> String? {
        if runningRegularBundleIDs.contains(helperBundleID) {
            return helperBundleID
        }

        // Longest prefix match: e.g. com.google.Chrome.helper.audio -> com.google.Chrome
        let prefixMatches = runningRegularBundleIDs.filter { parentID in
            helperBundleID.hasPrefix(parentID + ".")
        }
        if let best = prefixMatches.max(by: { $0.count < $1.count }) {
            return best
        }

        // Strip common helper suffixes (case-insensitive)
        let lowered = helperBundleID.lowercased()
        let helperSuffixes = [
            ".helper.audio",
            ".helper.renderer",
            ".helper.gpu",
            ".helper.plugin",
            ".helper",
            ".plugincontainer",
            ".webcontent",
            ".xpc"
        ]
        for suffix in helperSuffixes where lowered.hasSuffix(suffix) {
            let trimmed = String(helperBundleID.dropLast(suffix.count))
            if let exact = runningRegularBundleIDs.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return exact
            }
        }

        // WebKit GPU / WebContent helpers -> Safari when Safari is running
        if helperBundleID.hasPrefix("com.apple.WebKit."),
           runningRegularBundleIDs.contains("com.apple.Safari") {
            return "com.apple.Safari"
        }

        // Firefox plugin container
        if helperBundleID == "org.mozilla.plugincontainer",
           runningRegularBundleIDs.contains("org.mozilla.firefox") {
            return "org.mozilla.firefox"
        }

        return nil
    }

    // MARK: - Private Inspection

    private static func resolveIdentity(
        for process: AudioProcessInfo,
        appsByPID: [pid_t: RunningAppSnapshot],
        regularAppsByBundleID: [String: RunningAppSnapshot],
        allAppsByBundleID: [String: RunningAppSnapshot]
    ) -> ResolvedIdentity? {
        let executablePath = executablePath(for: process.pid)
        let executableName = executablePath.map { URL(fileURLWithPath: $0).lastPathComponent }

        if let executableName, ignoredProcessNames.contains(executableName) {
            return nil
        }

        // 1. Walk parent PID chain looking for a regular GUI app.
        var cursorPID = process.pid
        for _ in 0..<8 {
            if let app = appsByPID[cursorPID], app.isRegular {
                return identity(from: app)
            }
            guard let parent = parentPID(of: cursorPID), parent > 1, parent != cursorPID else {
                break
            }
            cursorPID = parent
        }

        // 2. Inspect outermost .app bundle from the process executable path (handles Chrome/Spotify/Discord helpers).
        if let executablePath,
           let outermostAppPath = extractOutermostAppBundlePath(from: executablePath),
           let bundle = Bundle(path: outermostAppPath) {
            let bundleID = bundle.bundleIdentifier
            if let bundleID, shouldIgnore(bundleID: bundleID) {
                return nil
            }
            if let bundleID, let running = regularAppsByBundleID[bundleID] ?? allAppsByBundleID[bundleID] {
                return identity(from: running)
            }
            let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? URL(fileURLWithPath: outermostAppPath).deletingPathExtension().lastPathComponent
            let groupID = bundleID ?? outermostAppPath
            return ResolvedIdentity(
                groupID: groupID,
                name: displayName,
                bundleIdentifier: bundleID,
                appBundleURL: URL(fileURLWithPath: outermostAppPath),
                rootPID: process.pid
            )
        }

        // 3. Match helper bundle ID against currently running regular apps (handles XPC services like WebKit.GPU).
        if let bundleID = process.bundleIdentifier {
            if let matchedParentID = matchParentBundleID(
                for: bundleID,
                runningRegularBundleIDs: Set(regularAppsByBundleID.keys)
            ), let parentApp = regularAppsByBundleID[matchedParentID] {
                return identity(from: parentApp)
            }

            if shouldIgnore(bundleID: bundleID) {
                return nil
            }

            if let running = allAppsByBundleID[bundleID] {
                return identity(from: running)
            }
        }

        // 4. Direct NSRunningApplication match for background/menu-bar apps that play audio.
        if let app = appsByPID[process.pid] {
            if let bundleID = app.bundleIdentifier, shouldIgnore(bundleID: bundleID) {
                return nil
            }
            return identity(from: app)
        }

        // 5. Fallback for CLI/non-bundled players (e.g. mpv, ffplay) ONLY if actively outputting audio.
        guard process.isRunningOutput else {
            return nil
        }

        let fallbackName = executableName ?? process.bundleIdentifier ?? "Process \(process.pid)"
        let fallbackID = process.bundleIdentifier ?? "exec:\(fallbackName)"
        return ResolvedIdentity(
            groupID: fallbackID,
            name: fallbackName,
            bundleIdentifier: process.bundleIdentifier,
            appBundleURL: nil,
            rootPID: process.pid
        )
    }

    private static func identity(from app: RunningAppSnapshot) -> ResolvedIdentity {
        let name = app.localizedName
            ?? app.bundleURL?.deletingPathExtension().lastPathComponent
            ?? app.bundleIdentifier
            ?? "App \(app.pid)"
        let groupID = app.bundleIdentifier ?? app.bundleURL?.path ?? "pid:\(app.pid)"
        return ResolvedIdentity(
            groupID: groupID,
            name: name,
            bundleIdentifier: app.bundleIdentifier,
            appBundleURL: app.bundleURL,
            rootPID: app.pid
        )
    }

    private static func shouldIgnore(bundleID: String) -> Bool {
        ignoredBundlePrefixes.contains { bundleID.hasPrefix($0) }
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard result == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static func executablePath(for pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return nil }
            return String(cString: base)
        }
    }
}
