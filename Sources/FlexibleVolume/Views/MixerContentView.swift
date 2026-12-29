import AppKit
import FlexibleVolumeCore
import SwiftUI

struct MixerContentView: View {
    let controller: MixerController
    let isInPopover: Bool

    @Environment(\.openWindow) private var openWindow
    @State private var showIdleApps = true
    @State private var searchText = ""

    private var filteredActiveApps: [AudioAppGroup] {
        filter(controller.activeApps)
    }

    private var filteredIdleApps: [AudioAppGroup] {
        filter(controller.idleApps)
    }

    private var filteredUnmatchedTabs: [BrowserTab] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return controller.unmatchedBrowserTabs }
        return controller.unmatchedBrowserTabs.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
            $0.domain.localizedCaseInsensitiveContains(query) ||
            $0.browserName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(spacing: 12) {
                    if let warning = controller.permissionWarning {
                        permissionBanner(warning)
                    }

                    masterSection

                    if controller.apps.count + controller.browserTabs.count > 5 {
                        searchField
                    }

                    activeAppsSection

                    if !filteredUnmatchedTabs.isEmpty {
                        standaloneBrowserTabsSection
                    }

                    if !filteredIdleApps.isEmpty {
                        idleAppsSection
                    }
                }
                .padding(14)
            }
            .frame(maxHeight: isInPopover ? 500 : .infinity)

            Divider()
            footerBar
        }
        .background(.regularMaterial)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("Flexible Volume")
                .font(.system(size: 13.5, weight: .semibold))

            if !controller.activeApps.isEmpty {
                Text("\(controller.activeApps.count) playing")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.14), in: Capsule())
            }

            if !controller.browserTabs.isEmpty {
                Text(controller.browserTabs.count == 1 ? "1 tab" : "\(controller.browserTabs.count) tabs")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }

            Spacer()

            Button {
                controller.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Refresh apps, browser tabs, and audio devices")

            if isInPopover {
                Button {
                    openWindow(id: "mixer-window")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open in separate window")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Permission Banner

    private func permissionBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 14))
                Text(message)
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Open System Settings") {
                    controller.openAudioPrivacySettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Retry") {
                    controller.refreshNow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.3), lineWidth: 0.75)
        )
    }

    // MARK: - Master Section

    private var masterSection: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Label("Output", systemImage: controller.defaultOutputDevice?.symbolName ?? "hifispeaker")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if !controller.outputDevices.isEmpty {
                    Picker("", selection: Binding(
                        get: { controller.defaultOutputDeviceID ?? 0 },
                        set: { newID in
                            controller.selectDefaultOutputDevice(newID)
                        }
                    )) {
                        ForEach(controller.outputDevices) { device in
                            Label(device.name, systemImage: device.symbolName)
                                .tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 220)
                }
            }

            HStack(spacing: 8) {
                Button {
                    controller.toggleMasterMute()
                } label: {
                    Image(systemName: masterMuteSymbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(controller.isMasterMuted ? Color.red : Color.primary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(!controller.canControlMasterVolume)
                .help("Mute / Unmute Master Volume")

                VolumeSlider(
                    value: Binding(
                        get: { controller.masterVolume },
                        set: { controller.setMasterVolume($0) }
                    ),
                    range: 0.0...1.0,
                    unityValue: nil,
                    isMuted: controller.isMasterMuted,
                    isDisabled: !controller.canControlMasterVolume
                )

                Text(controller.canControlMasterVolume
                     ? (controller.isMasterMuted ? "MUTE" : "\(Int(round(controller.masterVolume * 100)))%")
                     : "FIXED")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(controller.isMasterMuted ? Color.red : Color.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    private var masterMuteSymbol: String {
        if controller.isMasterMuted || controller.masterVolume <= 0.001 {
            return "speaker.slash.fill"
        }
        if controller.masterVolume < 0.34 {
            return "speaker.wave.1.fill"
        }
        if controller.masterVolume < 0.67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Search apps or browser tabs…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Active Apps

    private var activeAppsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("ACTIVE AUDIO APPS")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.5)

                Spacer()

                if controller.hasAnyFocusActive {
                    Button {
                        controller.exitFocusMode()
                    } label: {
                        Label("Exit Focus", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
            }

            if filteredActiveApps.isEmpty && filteredUnmatchedTabs.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.slash")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text("No active audio apps")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Play Spotify, YouTube, or join a Google Meet call — volume controls appear here automatically.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if !filteredActiveApps.isEmpty {
                LazyVStack(spacing: 7) {
                    ForEach(filteredActiveApps) { app in
                        AppVolumeRow(app: app, controller: controller)
                    }
                }
            }
        }
    }

    // MARK: - Standalone Browser Tabs (when browser has no CoreAudio process yet)

    private var standaloneBrowserTabsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("BROWSER TABS (\(filteredUnmatchedTabs.count))")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.5)

            LazyVStack(spacing: 6) {
                ForEach(filteredUnmatchedTabs) { tab in
                    BrowserTabVolumeRow(tab: tab, controller: controller)
                }
            }
        }
    }

    // MARK: - Idle / Connected Apps

    private var idleAppsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showIdleApps.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showIdleApps ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("PAUSED / STANDBY (\(filteredIdleApps.count))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.5)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showIdleApps {
                LazyVStack(spacing: 7) {
                    ForEach(filteredIdleApps) { app in
                        AppVolumeRow(app: app, controller: controller)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Button {
                controller.resetAllApps()
            } label: {
                Label("Reset All", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(controller.hasModifiedControls ? Color.primary : Color.secondary)
            .disabled(!controller.hasModifiedControls)

            Spacer()

            Text("0–200% • Double-click slider = 100%")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Spacer()

            Button("Quit") {
                controller.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func filter(_ input: [AudioAppGroup]) -> [AudioAppGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return input }
        return input.filter { app in
            if app.name.localizedCaseInsensitiveContains(query) {
                return true
            }
            return controller.tabs(for: app).contains { tab in
                tab.title.localizedCaseInsensitiveContains(query) ||
                tab.domain.localizedCaseInsensitiveContains(query)
            }
        }
    }
}
