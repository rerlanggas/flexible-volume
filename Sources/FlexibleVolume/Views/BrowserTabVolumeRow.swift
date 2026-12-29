import FlexibleVolumeCore
import SwiftUI

struct BrowserTabVolumeRow: View {
    let tab: BrowserTab
    let controller: MixerController

    @State private var isHovering = false

    private var setting: BrowserTabVolumeSetting {
        controller.tabSetting(for: tab.id)
    }

    private var isFocused: Bool {
        controller.focusedTabID == tab.id
    }

    private var isBoosted: Bool {
        !setting.isMuted && setting.volume > 1.01
    }

    private var volumeBinding: Binding<Float> {
        Binding(
            get: { setting.volume },
            set: { newValue in
                controller.setTabVolume(newValue, for: tab)
            }
        )
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: siteSymbol.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(siteSymbol.color)
                        .frame(width: 22, height: 22)
                        .background(siteSymbol.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    if tab.isAudible {
                        Circle()
                            .fill(setting.isMuted ? Color.secondary : Color.green)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
                            )
                            .offset(x: 2, y: 2)
                    }
                }

                Button {
                    controller.jumpToTab(tab)
                } label: {
                    VStack(alignment: .leading, spacing: 0.5) {
                        HStack(spacing: 4) {
                            Text(tab.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if isFocused {
                                Text("FOCUS")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            } else if isBoosted {
                                Text("BOOST")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.18), in: Capsule())
                                    .foregroundStyle(Color.orange)
                            }
                        }

                        Text(tab.domain)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Switch to tab: \(tab.title)")

                // Focus Mode on this specific browser tab (ducks other tabs AND other apps like Spotify!)
                Button {
                    controller.toggleFocus(for: tab)
                } label: {
                    Image(systemName: isFocused ? "person.wave.2.fill" : "person.wave.2")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isFocused ? Color.white : Color.secondary)
                        .frame(width: 22, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isFocused ? Color.accentColor : Color.primary.opacity(isHovering ? 0.08 : 0.04))
                        )
                }
                .buttonStyle(.plain)
                .help(isFocused ? "Exit Focus Mode" : "Focus this tab (duck all other tabs and apps to 15%)")
            }

            HStack(spacing: 7) {
                Button {
                    controller.toggleTabMute(for: tab)
                } label: {
                    Image(systemName: muteSymbol)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(setting.isMuted ? Color.red : Color.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(setting.isMuted ? "Unmute tab" : "Mute tab")

                VolumeSlider(
                    value: volumeBinding,
                    range: 0.0...2.0,
                    unityValue: 1.0,
                    isMuted: setting.isMuted
                ) {
                    controller.resetTab(tab)
                }

                Button {
                    controller.resetTab(tab)
                } label: {
                    Text(setting.isMuted ? "MUTE" : "\(Int(round(setting.volume * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(percentageColor)
                        .frame(width: 40, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to reset tab volume to 100%")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? Color.accentColor.opacity(0.09) : Color.primary.opacity(isHovering ? 0.05 : 0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.05),
                    lineWidth: 0.75
                )
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var siteSymbol: (name: String, color: Color) {
        let host = tab.domain.lowercased()
        if host.contains("meet.google") || host.contains("zoom.us") || host.contains("teams.microsoft") || host.contains("whereby") {
            return ("video.fill", .green)
        }
        if host.contains("music.youtube") {
            return ("music.note", .red)
        }
        if host.contains("youtube") || host.contains("youtu.be") {
            return ("play.rectangle.fill", .red)
        }
        if host.contains("spotify") {
            return ("music.note", .green)
        }
        if host.contains("twitch") {
            return ("tv.fill", .purple)
        }
        if host.contains("soundcloud") {
            return ("waveform", .orange)
        }
        if host.contains("discord") {
            return ("headphones", .indigo)
        }
        if host.contains("netflix") || host.contains("disneyplus") || host.contains("primevideo") {
            return ("film.fill", .red)
        }
        return ("globe", .accentColor)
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
