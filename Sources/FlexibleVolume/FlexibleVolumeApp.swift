import AppKit
import FlexibleVolumeCore
import SwiftUI

@main
struct FlexibleVolumeApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    private var controller: MixerController {
        appDelegate.controller
    }

    var body: some Scene {
        MenuBarExtra {
            MixerContentView(controller: controller, isInPopover: true)
                .frame(width: 390)
        } label: {
            Label {
                Text("Flexible Volume")
            } icon: {
                Image(systemName: menuBarSymbol)
            }
        }
        .menuBarExtraStyle(.window)

        Window("Flexible Volume", id: "mixer-window") {
            MixerContentView(controller: controller, isInPopover: false)
                .frame(minWidth: 380, idealWidth: 410, maxWidth: 520, minHeight: 420, idealHeight: 560)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 410, height: 560)
    }

    private var menuBarSymbol: String {
        if controller.isMasterMuted || controller.masterVolume <= 0.001 {
            return "speaker.slash.fill"
        }
        if !controller.activeTapAppIDs.isEmpty {
            return "slider.horizontal.3"
        }
        if controller.masterVolume < 0.33 {
            return "speaker.wave.1.fill"
        }
        if controller.masterVolume < 0.67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    let controller = MixerController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }
}
