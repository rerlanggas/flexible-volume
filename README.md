# Flexible Volume

A native macOS menu bar and floating-window audio mixer for controlling volume independently across every running application **and individual browser tab** — for example, turning down a YouTube tab and Spotify while on a Google Meet call — powered by macOS **Core Audio Process Taps** with no virtual audio driver required.

## Features
- **Per-Application Volume (0% – 200%)**: Independently adjust volume for every active audio app, with soft-clipped boost up to 200%, tactile 100% snap detent, and instant double-click reset.
- **Per-Tab Browser Control (YouTube vs. Google Meet, etc.)**: With the lightweight companion extension, individual tabs in **Google Chrome, Arc, Brave, Microsoft Edge, Vivaldi, Opera, and Firefox** appear nested beneath their browser with independent 0%–200% sliders, mute, Focus Mode, and click-to-switch tab navigation.
- **1-Click Cross-App & Cross-Tab Focus Mode**: Click Focus on a Google Meet tab to automatically duck YouTube, Spotify, and all other apps/tabs to 15%; click again to restore every volume level.
- **Per-App Output Device Routing**: Route individual apps to dedicated output devices (e.g., Google Chrome to AirPods, Spotify to Speakers) or follow the System Default.
- **Master Volume & Output Switcher**: Switch output devices and control master volume directly from the menu bar, synced live with macOS volume keys.

## Build & Run
```bash
# Run unit tests
swift test

# Build & bundle Flexible Volume.app
./scripts/build-app.sh

# Launch the app
open "build/Flexible Volume.app"
```

## Installing the Companion Browser Extension
1. **Google Chrome / Arc / Brave / Edge / Vivaldi / Opera**:
   - Open `chrome://extensions` (or click **Install Extension** on the browser row inside Flexible Volume).
   - Enable **Developer mode** in the top-right corner.
   - Click **Load unpacked** and select the `BrowserExtension` folder.
2. **Firefox / Zen Browser**:
   - Open `about:debugging#/runtime/this-firefox`.
   - Click **Load Temporary Add-on…** and select `BrowserExtensionFirefox/manifest.json`.

## macOS Audio Permission
The first time you adjust a native app's volume, macOS will prompt for **System Audio Recording Only** (*System Settings → Privacy & Security → Screen & System Audio Recording*). Enable **Flexible Volume** to activate per-app Core Audio Process Taps.
