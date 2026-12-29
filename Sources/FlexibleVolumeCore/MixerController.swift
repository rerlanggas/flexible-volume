import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import Observation
import os

/// Central MainActor state controller coordinating CoreAudio discovery, master hardware volume,
/// per-app Process Taps, per-tab Browser Extension bridge, cross-app/tab Focus Mode, and persisted volume settings.
@MainActor
@Observable
public final class MixerController {
    private static let logger = Logger(subsystem: "com.flexiblevolume.app", category: "MixerController")

    // MARK: - Published UI State

    public private(set) var outputDevices: [OutputDevice] = []
    public private(set) var defaultOutputDeviceID: AudioDeviceID?
    public private(set) var masterVolume: Float = 1.0
    public private(set) var isMasterMuted: Bool = false
    public private(set) var canControlMasterVolume: Bool = true

    public private(set) var apps: [AudioAppGroup] = []
    public private(set) var settingsByAppID: [String: AppVolumeSetting] = [:]
    public private(set) var meterLevels: [String: Float] = [:]
    public private(set) var activeTapAppIDs: Set<String> = []
    public private(set) var focusedAppID: String?
    public private(set) var permissionWarning: String?

    // Browser Tab Mixer state
    public private(set) var browserTabs: [BrowserTab] = []
    public private(set) var tabSettingsByID: [String: BrowserTabVolumeSetting] = [:]
    public private(set) var focusedTabID: String?
    public private(set) var connectedBrowserBundleIDs: Set<String> = []

    /// Cached app icons keyed by app group ID.
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]

    // MARK: - Internal Engine State

    @ObservationIgnored private let settingsStore: AppSettingsStore
    @ObservationIgnored private let browserBridge: BrowserBridgeServer
    @ObservationIgnored private var tabsByBrowserID: [String: (bundleId: String, tabs: [BrowserTab])] = [:]
    @ObservationIgnored private var tapsByAppID: [String: AppAudioTap] = [:]
    @ObservationIgnored private var pendingReleaseTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var preFocusAppSettings: [String: AppVolumeSetting] = [:]
    @ObservationIgnored private var preFocusTabSettings: [String: BrowserTabVolumeSetting] = [:]

    @ObservationIgnored private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    @ObservationIgnored private var defaultDeviceListeners: (deviceID: AudioDeviceID, entries: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)])?
    @ObservationIgnored private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false

    public init(
        settingsStore: AppSettingsStore = AppSettingsStore(),
        bridgePort: UInt16 = BrowserBridgeServer.defaultPort
    ) {
        self.settingsStore = settingsStore
        self.browserBridge = BrowserBridgeServer(port: bridgePort)
        self.settingsByAppID = settingsStore.load()
        configureBrowserBridge()
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        refreshDevicesAndMaster()
        refreshAppsAndSyncTaps()
        installSystemListeners()
        browserBridge.start()

        // Gentle fallback refresh for newly spawned child helpers or app launches
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { break }
                self.refreshAppsAndSyncTaps()
            }
        }

        // Smooth VU meter polling when any tap is active
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !Task.isCancelled else { break }
                self.pollMeters()
            }
        }
    }

    public func shutdown() {
        isStarted = false
        refreshTask?.cancel()
        refreshTask = nil
        meterTask?.cancel()
        meterTask = nil

        for task in pendingReleaseTasks.values {
            task.cancel()
        }
        pendingReleaseTasks.removeAll()

        browserBridge.stop()
        removeAllListeners()

        for tap in tapsByAppID.values {
            tap.stop()
        }
        tapsByAppID.removeAll()
        activeTapAppIDs.removeAll()
        meterLevels.removeAll()
    }

    // MARK: - Derived Views

    public var activeApps: [AudioAppGroup] {
        apps.filter { app in
            app.isPlayingAudio || tabs(for: app).contains(where: { $0.isAudible })
        }
    }

    public var idleApps: [AudioAppGroup] {
        let activeIDs = Set(activeApps.map(\.id))
        return apps.filter { !activeIDs.contains($0.id) }
    }

    public var hasAnyFocusActive: Bool {
        focusedAppID != nil || focusedTabID != nil
    }

    public var hasModifiedControls: Bool {
        !settingsByAppID.isEmpty || !tabSettingsByID.isEmpty || hasAnyFocusActive
    }

    public var defaultOutputDevice: OutputDevice? {
        outputDevices.first { $0.id == defaultOutputDeviceID } ?? outputDevices.first
    }

    public func setting(for appID: String) -> AppVolumeSetting {
        settingsByAppID[appID] ?? .unity
    }

    public func tabSetting(for tabID: String) -> BrowserTabVolumeSetting {
        tabSettingsByID[tabID] ?? .unity
    }

    /// Returns connected browser tabs belonging to a given running browser app.
    public func tabs(for app: AudioAppGroup) -> [BrowserTab] {
        browserTabs.filter { tab in
            SupportedBrowserRegistry.matchAppGroupID(
                forReportedBundleID: tab.browserBundleId,
                availableApps: apps
            ) == app.id
        }
    }

    /// Returns connected browser tabs whose browser doesn't currently have a CoreAudio app row.
    public var unmatchedBrowserTabs: [BrowserTab] {
        browserTabs.filter { tab in
            SupportedBrowserRegistry.matchAppGroupID(
                forReportedBundleID: tab.browserBundleId,
                availableApps: apps
            ) == nil
        }
    }

    public func isExtensionConnected(for app: AudioAppGroup) -> Bool {
        if let bundleID = app.bundleIdentifier, connectedBrowserBundleIDs.contains(bundleID) {
            return true
        }
        // Handle browsers like Arc masquerading as Chrome when unambiguous
        return connectedBrowserBundleIDs.contains { reported in
            SupportedBrowserRegistry.matchAppGroupID(
                forReportedBundleID: reported,
                availableApps: apps
            ) == app.id
        }
    }

    public func icon(for app: AudioAppGroup) -> NSImage {
        if let cached = iconCache[app.id] {
            return cached
        }
        let image: NSImage
        if let bundleURL = app.appBundleURL {
            image = NSWorkspace.shared.icon(forFile: bundleURL.path)
        } else if let runningApp = NSRunningApplication(processIdentifier: app.rootPID),
                  let runningIcon = runningApp.icon {
            image = runningIcon
        } else {
            image = NSImage(systemSymbolName: "app.fill", accessibilityDescription: app.name)
                ?? NSImage()
        }
        image.size = NSSize(width: 32, height: 32)
        iconCache[app.id] = image
        return image
    }

    // MARK: - Master Device Controls

    public func selectDefaultOutputDevice(_ deviceID: AudioDeviceID) {
        do {
            try CoreAudioHAL.setDefaultOutputDevice(deviceID)
            refreshDevicesAndMaster()
            rerouteTapsToCurrentTargets()
        } catch {
            Self.logger.error("Failed to switch default output device: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func setMasterVolume(_ volume: Float) {
        let clamped = min(max(volume, 0.0), 1.0)
        masterVolume = clamped
        guard let deviceID = defaultOutputDeviceID else { return }
        CoreAudioHAL.setOutputVolume(clamped, for: deviceID)
        if clamped > 0.001 && isMasterMuted {
            isMasterMuted = false
            CoreAudioHAL.setOutputMuted(false, for: deviceID)
        }
    }

    public func toggleMasterMute() {
        guard let deviceID = defaultOutputDeviceID else { return }
        let newMuted = !isMasterMuted
        isMasterMuted = newMuted
        CoreAudioHAL.setOutputMuted(newMuted, for: deviceID)
    }

    // MARK: - Per-App Volume, Mute & Routing

    public func setAppVolume(_ volume: Float, for app: AudioAppGroup) {
        var current = setting(for: app.id)
        current.volume = AppVolumeSetting.clampVolume(volume)
        if current.volume > 0.004 && current.isMuted {
            current.isMuted = false
        }
        applySetting(current, for: app)
    }

    public func toggleAppMute(for app: AudioAppGroup) {
        var current = setting(for: app.id)
        current.isMuted.toggle()
        applySetting(current, for: app)
    }

    public func setPreferredOutputDevice(uid: String?, for app: AudioAppGroup) {
        var current = setting(for: app.id)
        current.preferredDeviceUID = uid
        applySetting(current, for: app)
    }

    public func resetApp(_ app: AudioAppGroup) {
        if focusedAppID == app.id {
            exitFocusMode()
        }
        applySetting(.unity, for: app)
    }

    // MARK: - Per-Tab Browser Controls

    public func setTabVolume(_ volume: Float, for tab: BrowserTab) {
        var current = tabSetting(for: tab.id)
        current.volume = AppVolumeSetting.clampVolume(volume)
        if current.volume > 0.004 && current.isMuted {
            current.isMuted = false
        }
        applyTabSetting(current, for: tab)
    }

    public func toggleTabMute(for tab: BrowserTab) {
        var current = tabSetting(for: tab.id)
        current.isMuted.toggle()
        applyTabSetting(current, for: tab)
    }

    public func resetTab(_ tab: BrowserTab) {
        if focusedTabID == tab.id {
            exitFocusMode()
        }
        applyTabSetting(.unity, for: tab)
    }

    public func jumpToTab(_ tab: BrowserTab) {
        browserBridge.send(.focusTab(tabId: tab.tabId, windowId: tab.windowId), toBrowserId: tab.browserId)
        if let appGroupID = SupportedBrowserRegistry.matchAppGroupID(
            forReportedBundleID: tab.browserBundleId,
            availableApps: apps
        ), let app = apps.first(where: { $0.id == appGroupID }),
           let running = NSRunningApplication(processIdentifier: app.rootPID) {
            running.activate(options: [.activateAllWindows])
        }
    }

    // MARK: - Reset & Cross-App / Cross-Tab Focus Mode

    public func resetAllApps() {
        focusedAppID = nil
        focusedTabID = nil
        preFocusAppSettings.removeAll()
        preFocusTabSettings.removeAll()

        for app in apps {
            applySetting(.unity, for: app)
        }
        settingsByAppID.removeAll()
        settingsStore.save(settingsByAppID)

        for tab in browserTabs {
            applyTabSetting(.unity, for: tab)
        }
        tabSettingsByID.removeAll()
    }

    public func exitFocusMode() {
        guard hasAnyFocusActive else { return }
        let savedApps = preFocusAppSettings
        let savedTabs = preFocusTabSettings
        focusedAppID = nil
        focusedTabID = nil
        preFocusAppSettings.removeAll()
        preFocusTabSettings.removeAll()

        for app in apps {
            if let previous = savedApps[app.id] {
                applySetting(previous, for: app)
            }
        }
        for tab in browserTabs {
            if let previous = savedTabs[tab.id] {
                applyTabSetting(previous, for: tab)
            }
        }
    }

    /// 1-click Focus / Duck mode for a native application (ducks other apps + other browser tabs).
    public func toggleFocus(for targetApp: AudioAppGroup, duckLevel: Float = 0.15) {
        if focusedAppID == targetApp.id {
            exitFocusMode()
            return
        }

        if hasAnyFocusActive {
            exitFocusMode()
        }

        focusedAppID = targetApp.id
        let ownTabIDs = Set(tabs(for: targetApp).map(\.id))

        for app in apps {
            let existing = setting(for: app.id)
            preFocusAppSettings[app.id] = existing

            if app.id == targetApp.id {
                var focused = existing
                focused.isMuted = false
                if focused.volume < 0.25 {
                    focused.volume = 1.0
                }
                applySetting(focused, for: app)
            } else {
                var ducked = existing
                ducked.volume = min(existing.volume, duckLevel)
                applySetting(ducked, for: app)
            }
        }

        for tab in browserTabs where !ownTabIDs.contains(tab.id) {
            let existing = tabSetting(for: tab.id)
            preFocusTabSettings[tab.id] = existing
            var ducked = existing
            ducked.volume = min(existing.volume, duckLevel)
            applyTabSetting(ducked, for: tab)
        }
    }

    /// 1-click Focus / Duck mode for an individual browser tab (for example, focus Google Meet tab
    /// while simultaneously ducking YouTube tab AND Spotify to 15%).
    public func toggleFocus(for targetTab: BrowserTab, duckLevel: Float = 0.15) {
        if focusedTabID == targetTab.id {
            exitFocusMode()
            return
        }

        if hasAnyFocusActive {
            exitFocusMode()
        }

        focusedTabID = targetTab.id
        let parentAppID = SupportedBrowserRegistry.matchAppGroupID(
            forReportedBundleID: targetTab.browserBundleId,
            availableApps: apps
        )

        // Ensure parent browser stays audible while ducking all other native apps (e.g. Spotify)
        for app in apps {
            let existing = setting(for: app.id)
            preFocusAppSettings[app.id] = existing

            if app.id == parentAppID {
                var parentSetting = existing
                parentSetting.isMuted = false
                if parentSetting.volume < 0.25 {
                    parentSetting.volume = 1.0
                }
                applySetting(parentSetting, for: app)
            } else {
                var ducked = existing
                ducked.volume = min(existing.volume, duckLevel)
                applySetting(ducked, for: app)
            }
        }

        // Keep focused tab loud, duck all other browser tabs (e.g. YouTube)
        for tab in browserTabs {
            let existing = tabSetting(for: tab.id)
            preFocusTabSettings[tab.id] = existing

            if tab.id == targetTab.id {
                var focused = existing
                focused.isMuted = false
                if focused.volume < 0.25 {
                    focused.volume = 1.0
                }
                applyTabSetting(focused, for: tab)
            } else {
                var ducked = existing
                ducked.volume = min(existing.volume, duckLevel)
                applyTabSetting(ducked, for: tab)
            }
        }
    }

    // MARK: - Helpers & Settings Navigation

    /// Opens macOS System Settings directly to the Audio Capture / Screen Recording privacy pane.
    public func openAudioPrivacySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// Reveals the companion browser extension folder in Finder and copies the extensions URL
    /// (`chrome://extensions` or `about:debugging`) to the clipboard for 1-step installation.
    public func revealBrowserExtension(forFirefox isFirefox: Bool = false) {
        let folderName = isFirefox ? "BrowserExtensionFirefox" : "BrowserExtension"
        let pasteboardURL = isFirefox ? "about:debugging#/runtime/this-firefox" : "chrome://extensions"

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pasteboardURL, forType: .string)

        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(folderName),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(folderName)
        ]

        for candidate in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: candidate.path) {
                NSWorkspace.shared.activateFileViewerSelecting([candidate])
                return
            }
        }
    }

    public func refreshNow() {
        refreshDevicesAndMaster()
        refreshAppsAndSyncTaps()
        browserBridge.requestSyncAll()
    }

    // MARK: - Browser Bridge Callbacks

    private func configureBrowserBridge() {
        browserBridge.onTabsUpdated = { [weak self] browserId, _, bundleId, tabs, reportedSettings in
            guard let self else { return }
            self.tabsByBrowserID[browserId] = (bundleId: bundleId, tabs: tabs)

            for (tabID, setting) in reportedSettings where self.tabSettingsByID[tabID] == nil {
                self.tabSettingsByID[tabID] = setting
            }

            self.rebuildBrowserTabs()
        }

        browserBridge.onBrowserDisconnected = { [weak self] browserId in
            guard let self else { return }
            self.tabsByBrowserID.removeValue(forKey: browserId)
            self.rebuildBrowserTabs()
        }
    }

    private func rebuildBrowserTabs() {
        let allTabs = tabsByBrowserID.values
            .flatMap(\.tabs)
            .sorted { lhs, rhs in
                if lhs.isAudible != rhs.isAudible {
                    return lhs.isAudible
                }
                if lhs.isMediaSite != rhs.isMediaSite {
                    return lhs.isMediaSite
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }

        browserTabs = allTabs
        connectedBrowserBundleIDs = Set(tabsByBrowserID.values.map(\.bundleId))

        let liveTabIDs = Set(allTabs.map(\.id))
        tabSettingsByID = tabSettingsByID.filter { liveTabIDs.contains($0.key) }

        if let focused = focusedTabID, !liveTabIDs.contains(focused) {
            exitFocusMode()
        }
    }

    private func applyTabSetting(_ newSetting: BrowserTabVolumeSetting, for tab: BrowserTab) {
        if newSetting.isModified {
            tabSettingsByID[tab.id] = newSetting
        } else {
            tabSettingsByID.removeValue(forKey: tab.id)
        }
        browserBridge.send(
            .setTabVolume(tabId: tab.tabId, volume: newSetting.volume, isMuted: newSetting.isMuted),
            toBrowserId: tab.browserId
        )
    }

    // MARK: - Internal Audio Tap Synchronization

    private func applySetting(_ newSetting: AppVolumeSetting, for app: AudioAppGroup) {
        if newSetting.requiresAudioTap {
            settingsByAppID[app.id] = newSetting
        } else {
            settingsByAppID.removeValue(forKey: app.id)
        }
        settingsStore.save(settingsByAppID)
        syncTap(for: app, setting: newSetting)
    }

    private func resolvedTargetDeviceUID(for setting: AppVolumeSetting) -> String? {
        if let preferredUID = setting.preferredDeviceUID,
           outputDevices.contains(where: { $0.uid == preferredUID }) {
            return preferredUID
        }
        if let defaultID = defaultOutputDeviceID,
           let defaultUID = CoreAudioHAL.deviceUID(for: defaultID) {
            return defaultUID
        }
        return outputDevices.first?.uid
    }

    private func syncTap(for app: AudioAppGroup, setting: AppVolumeSetting) {
        if !setting.requiresAudioTap {
            if let existingTap = tapsByAppID[app.id] {
                existingTap.updateGain(volume: 1.0, isMuted: false)
                pendingReleaseTasks[app.id]?.cancel()
                let appID = app.id
                pendingReleaseTasks[appID] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard let self, !Task.isCancelled else { return }
                    guard !self.setting(for: appID).requiresAudioTap else { return }
                    if let tap = self.tapsByAppID.removeValue(forKey: appID) {
                        tap.stop()
                    }
                    self.activeTapAppIDs.remove(appID)
                    self.meterLevels.removeValue(forKey: appID)
                    self.pendingReleaseTasks.removeValue(forKey: appID)
                }
            }
            return
        }

        pendingReleaseTasks[app.id]?.cancel()
        pendingReleaseTasks.removeValue(forKey: app.id)

        guard let outputUID = resolvedTargetDeviceUID(for: setting) else {
            return
        }
        guard !app.processObjectIDs.isEmpty else {
            return
        }

        if let existingTap = tapsByAppID[app.id] {
            existingTap.updateGain(volume: setting.volume, isMuted: setting.isMuted)
            do {
                try existingTap.updateProcesses(app.processObjectIDs)
                try existingTap.updateOutputDevice(uid: outputUID)
                if !existingTap.isActive {
                    try existingTap.start()
                }
                activeTapAppIDs.insert(app.id)
                permissionWarning = nil
            } catch {
                handleTapError(error, appName: app.name)
            }
            return
        }

        let newTap = AppAudioTap(
            appID: app.id,
            appName: app.name,
            processObjectIDs: app.processObjectIDs,
            outputDeviceUID: outputUID,
            initialSetting: setting
        )
        do {
            try newTap.start()
            tapsByAppID[app.id] = newTap
            activeTapAppIDs.insert(app.id)
            permissionWarning = nil
        } catch {
            newTap.stop()
            handleTapError(error, appName: app.name)
        }
    }

    private func handleTapError(_ error: Error, appName: String) {
        Self.logger.error("Tap error for \(appName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        permissionWarning = "Allow \"System Audio Recording Only\" in System Settings → Privacy & Security to control per-app volume."
    }

    private func refreshDevicesAndMaster() {
        let devices = CoreAudioHAL.listOutputDevices()
        let defaultID = CoreAudioHAL.defaultOutputDeviceID()

        outputDevices = devices
        defaultOutputDeviceID = defaultID

        if let defaultID {
            canControlMasterVolume = CoreAudioHAL.canSetOutputVolume(for: defaultID)
            masterVolume = CoreAudioHAL.outputVolume(for: defaultID)
            isMasterMuted = CoreAudioHAL.isOutputMuted(for: defaultID)
            installDefaultDeviceListeners(for: defaultID)
        } else {
            canControlMasterVolume = false
            masterVolume = 0
            isMasterMuted = false
            removeDefaultDeviceListeners()
        }
    }

    private func rerouteTapsToCurrentTargets() {
        for app in apps {
            let currentSetting = setting(for: app.id)
            if currentSetting.requiresAudioTap || tapsByAppID[app.id] != nil {
                syncTap(for: app, setting: currentSetting)
            }
        }
    }

    private func refreshAppsAndSyncTaps() {
        let rawProcesses = CoreAudioHAL.listAudioProcesses()
        syncProcessListeners(for: rawProcesses)

        let resolved = ProcessAppResolver.resolveAppGroups(from: rawProcesses)
        apps = resolved

        let currentAppIDs = Set(resolved.map(\.id))

        for (appID, tap) in tapsByAppID where !currentAppIDs.contains(appID) {
            pendingReleaseTasks[appID]?.cancel()
            pendingReleaseTasks.removeValue(forKey: appID)
            tap.stop()
            tapsByAppID.removeValue(forKey: appID)
            activeTapAppIDs.remove(appID)
            meterLevels.removeValue(forKey: appID)
        }

        if let focused = focusedAppID, !currentAppIDs.contains(focused) {
            exitFocusMode()
        }

        for app in resolved {
            let currentSetting = setting(for: app.id)
            if currentSetting.requiresAudioTap || tapsByAppID[app.id] != nil {
                syncTap(for: app, setting: currentSetting)
            }
        }
    }

    private func pollMeters() {
        guard !tapsByAppID.isEmpty else {
            if !meterLevels.isEmpty {
                meterLevels.removeAll()
            }
            return
        }
        var updated: [String: Float] = [:]
        updated.reserveCapacity(tapsByAppID.count)
        for (appID, tap) in tapsByAppID {
            updated[appID] = tap.currentMeterLevel
        }
        meterLevels = updated
    }

    // MARK: - CoreAudio Property Listeners

    private func installSystemListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyProcessObjectList,
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice
        ]

        for selector in selectors {
            var address = CoreAudioHAL.makeAddress(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    switch selector {
                    case kAudioHardwarePropertyProcessObjectList:
                        self.refreshAppsAndSyncTaps()
                    case kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice:
                        self.refreshDevicesAndMaster()
                        self.rerouteTapsToCurrentTargets()
                    default:
                        break
                    }
                }
            }
            if AudioObjectAddPropertyListenerBlock(systemObject, &address, DispatchQueue.main, block) == noErr {
                systemListeners.append((address, block))
            }
        }
    }

    private func installDefaultDeviceListeners(for deviceID: AudioDeviceID) {
        if defaultDeviceListeners?.deviceID == deviceID {
            return
        }
        removeDefaultDeviceListeners()

        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyVolumeScalar,
            kAudioDevicePropertyMute
        ]
        var installed: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

        for selector in selectors {
            var address = CoreAudioHAL.makeAddress(selector, scope: kAudioDevicePropertyScopeOutput)
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, self.defaultOutputDeviceID == deviceID else { return }
                    self.masterVolume = CoreAudioHAL.outputVolume(for: deviceID)
                    self.isMasterMuted = CoreAudioHAL.isOutputMuted(for: deviceID)
                }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block) == noErr {
                installed.append((address, block))
            }
        }
        defaultDeviceListeners = (deviceID: deviceID, entries: installed)
    }

    private func removeDefaultDeviceListeners() {
        guard let existing = defaultDeviceListeners else { return }
        for (addr, block) in existing.entries {
            var mutableAddr = addr
            _ = AudioObjectRemovePropertyListenerBlock(existing.deviceID, &mutableAddr, DispatchQueue.main, block)
        }
        defaultDeviceListeners = nil
    }

    private func syncProcessListeners(for processes: [AudioProcessInfo]) {
        let validIDs = Set(processes.map(\.objectID))

        for (objectID, block) in processListeners where !validIDs.contains(objectID) {
            var address = CoreAudioHAL.makeAddress(kAudioProcessPropertyIsRunningOutput)
            _ = AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
            processListeners.removeValue(forKey: objectID)
        }

        for process in processes where processListeners[process.objectID] == nil {
            var address = CoreAudioHAL.makeAddress(kAudioProcessPropertyIsRunningOutput)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.refreshAppsAndSyncTaps()
                }
            }
            if AudioObjectAddPropertyListenerBlock(process.objectID, &address, DispatchQueue.main, block) == noErr {
                processListeners[process.objectID] = block
            }
        }
    }

    private func removeAllListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        for (addr, block) in systemListeners {
            var mutableAddr = addr
            _ = AudioObjectRemovePropertyListenerBlock(systemObject, &mutableAddr, DispatchQueue.main, block)
        }
        systemListeners.removeAll()

        removeDefaultDeviceListeners()

        for (objectID, block) in processListeners {
            var address = CoreAudioHAL.makeAddress(kAudioProcessPropertyIsRunningOutput)
            _ = AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
        }
        processListeners.removeAll()
    }
}
