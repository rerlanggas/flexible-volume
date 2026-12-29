import FlexibleVolumeCore
import SwiftUI

struct AppVolumeRow: View {
    let app: AudioAppGroup
    let controller: MixerController

    @State private var isHovering = false
    @State private var showTabs = true
    @State private var copiedExtensionHint = false

    private var setting: AppVolumeSetting {
        controller.setting(for: app.id)
    }

    private var isFocused: Bool {
        controller.focusedAppID == app.id
    }

    private var isBoosted: Bool {
        !setting.isMuted && setting.volume > 1.01
    }

    private var meterLevel: Float {
        controller.meterLevels[app.id] ?? 0.0
    }

    private var browserTabs: [BrowserTab] {
        controller.tabs(for: app)
    }

    private var supportsTabExtension: Bool {
        SupportedBrowserRegistry.supportsTabExtension(bundleID: app.bundleIdentifier)
    }

    private var isExtensionConnected: Bool {
        controller.isExtensionConnected(for: app)
    }

    private var volumeBinding: Binding<Float> {
        Binding(
            get: { setting.volume },
            set: { newValue in
                controller.setAppVolume(newValue, for: app)
            }
        )
    }

    private var customOutputName: String? {
        guard let preferredUID = setting.preferredDeviceUID else { return nil }
        return controller.outputDevices.first { $0.uid == preferredUID }?.name
    }

    var body: some View {
        VStack(spacing: 7) {
            // Top line: Icon + App name + badges + quick actions
            HStack(spacing: 9) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: controller.icon(for: app))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if app.isPlayingAudio || browserTabs.contains(where: \.isAudible) {
                        Circle()
                            .fill(setting.isMuted ? Color.secondary : Color.green)
                            .frame(width: 8, height: 8)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                            )
                            .offset(x: 2, y: 2)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)

                        if !browserTabs.isEmpty {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    showTabs.toggle()
                                }
                            } label: {
                                HStack(spacing: 2.5) {
                                    Text(browserTabs.count == 1 ? "1 tab" : "\(browserTabs.count) tabs")
                                    Image(systemName: showTabs ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 7.5, weight: .bold))
                                }
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        if isFocused {
                            Text("FOCUS")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        } else if isBoosted {
                            Text("BOOST")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.orange)
                        }
                    }

                    if let customOutputName {
                        Label(customOutputName, systemImage: "arrow.triangle.branch")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                // Focus / Duck others button
                Button {
                    controller.toggleFocus(for: app)
                } label: {
                    Image(systemName: isFocused ? "person.wave.2.fill" : "person.wave.2")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isFocused ? Color.white : Color.secondary)
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isFocused ? Color.accentColor : Color.primary.opacity(isHovering ? 0.08 : 0.04))
                        )
                }
                .buttonStyle(.plain)
                .help(isFocused ? "Exit Focus Mode and restore other apps" : "Focus Mode: duck all other apps to 15%")

                // Per-app output device routing menu
                if controller.outputDevices.count > 1 {
                    Menu {
                        Button {
                            controller.setPreferredOutputDevice(uid: nil, for: app)
                        } label: {
                            HStack {
                                Text("System Default")
                                if setting.preferredDeviceUID == nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        Divider()

                        ForEach(controller.outputDevices) { device in
                            Button {
                                controller.setPreferredOutputDevice(uid: device.uid, for: app)
                            } label: {
                                HStack {
                                    Image(systemName: device.symbolName)
                                    Text(device.name)
                                    if setting.preferredDeviceUID == device.uid {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: setting.preferredDeviceUID == nil ? "airplayaudio" : "airplayaudio.badge.exclamationmark")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(setting.preferredDeviceUID == nil ? Color.secondary : Color.accentColor)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0.04))
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 24, height: 22)
                    .help("Select a dedicated audio output device for \(app.name)")
                }
            }

            // Bottom line: Mute button + Volume slider (0-200%) + Percentage reset pill
            HStack(spacing: 8) {
                Button {
                    controller.toggleAppMute(for: app)
                } label: {
                    Image(systemName: muteSymbol)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(setting.isMuted ? Color.red : Color.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(setting.isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")

                VolumeSlider(
                    value: volumeBinding,
                    range: 0.0...2.0,
                    unityValue: 1.0,
                    isMuted: setting.isMuted,
                    meterLevel: meterLevel
                ) {
                    controller.resetApp(app)
                }

                Button {
                    controller.resetApp(app)
                } label: {
                    Text(setting.isMuted ? "MUTE" : "\(Int(round(setting.volume * 100)))%")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(percentageColor)
                        .frame(width: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to reset \(app.name) volume to 100%")
            }

            // Nested per-tab browser controls when companion extension is connected
            if !browserTabs.isEmpty && showTabs {
                VStack(spacing: 5) {
                    ForEach(browserTabs) { tab in
                        BrowserTabVolumeRow(tab: tab, controller: controller)
                    }
                }
                .padding(.leading, 12)
                .padding(.top, 3)
            } else if supportsTabExtension && !isExtensionConnected {
                // Subtle 1-line helper to install the companion extension for per-tab control
                HStack(spacing: 6) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(copiedExtensionHint
                         ? "Folder revealed & URL copied — load unpacked in browser"
                         : "Control individual tabs (e.g. YouTube vs. Meet)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Install Extension") {
                        let isFirefox = SupportedBrowserRegistry.isFirefox(bundleID: app.bundleIdentifier)
                        controller.revealBrowserExtension(forFirefox: isFirefox)
                        copiedExtensionHint = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                }
                .padding(.top, 2)
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isFocused ? Color.accentColor.opacity(0.08) : Color.primary.opacity(isHovering ? 0.055 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.06),
                    lineWidth: 0.75
                )
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var muteSymbol: String {
        if setting.isMuted || setting.volume <= 0.004 {
            return "speaker.slash.fill"
        }
        if setting.volume < 0.5 {
            return "speaker.wave.1.fill"
        }
        if setting.volume <= 1.05 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    private var percentageColor: Color {
        if setting.isMuted {
            return .red
        }
        if isBoosted {
            return .orange
        }
        if abs(setting.volume - 1.0) > 0.01 {
            return .primary
        }
        return .secondary
    }
}
