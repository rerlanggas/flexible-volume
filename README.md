<div align="center">

# Flexible Volume

**Native macOS menu bar audio mixer for independent per-app & per-tab browser volume control.**

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](https://developer.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Core Audio Process Taps](https://img.shields.io/badge/Core%20Audio-Process%20Taps-2563EB)](#how-it-works)
[![Zero Virtual Drivers](https://img.shields.io/badge/Drivers-None%20Required-10B981)](#features)

<br />

<a href="marketing/Flexible_Volume_Demo.mp4">
  <img src="marketing/demo.gif" alt="Flexible Volume Interactive Demo" width="840" />
</a>

*<sub>Preview (autoplay GIF) — <a href="marketing/Flexible_Volume_Demo.mp4">Download / watch full 1080p MP4 with audio</a></sub>*

</div>

---

## Why Flexible Volume?

macOS gives you a single master volume slider for the entire system. When you're on a **Google Meet** call in Chrome while **YouTube** or **Spotify** is playing in the background, balancing audio shouldn't mean hunting through separate apps or installing invasive virtual audio drivers.

**Flexible Volume** sits quietly in your macOS Menu Bar (or pops out into a floating window) and gives you instant, independent volume control over **every active app** and **every individual browser tab**.

## Features

- **Per-App Volume (0% – 200%)**: Independently adjust every running audio app with a perceptual volume curve, tactile 100% snap detent, and double-click reset.
- **Soft-Clipped Boost (up to 200%)**: Boost quiet voices in meetings up to 200% with real-time soft-clipping to prevent harsh distortion.
- **Per-Tab Browser Control**: Separate individual tabs (e.g., **Google Meet** vs. **YouTube** inside the same Chrome window) via a lightweight companion extension for **Chrome, Arc, Brave, Edge, Vivaldi, Opera, and Firefox**.
- **1-Click Focus Mode**: Focus any app or browser tab to automatically duck all other apps and tabs down to 15% — click again to restore every volume level.
- **Per-App Output Routing**: Send Google Chrome meetings to **AirPods** while keeping Spotify on your **MacBook Speakers**, or follow the System Default automatically.
- **Master Volume & Output Switcher**: Switch output devices and control master volume directly from the menu bar, synced live with macOS hardware volume keys.
- **Zero Virtual Drivers**: Built directly on Apple's **Core Audio Process Taps** API (`AudioHardwareCreateProcessTap`) with a lock-free real-time DSP engine and automatic helper-process grouping (`Google Chrome Helper (Audio)`, `Spotify Helper`, `WebKit GPU`, Electron apps).

## Build & Run

Requirements: **macOS 15.0+** (Sequoia / Tahoe) and **Xcode / Swift 6.2+**.

```bash
# Run unit tests
swift test

# Build & package Flexible Volume.app
./scripts/build-app.sh

# Launch the app
open "build/Flexible Volume.app"
```

You can also copy `build/Flexible Volume.app` into `/Applications`.

## Companion Browser Extension (Per-Tab Control)

Per-app control works out of the box. To also split individual browser tabs (like **YouTube** vs. **Google Meet** inside Chrome):

1. **Google Chrome / Arc / Brave / Edge / Vivaldi / Opera**:
   - Open `chrome://extensions` (or click **Install Extension** on the browser row inside Flexible Volume).
   - Enable **Developer mode** in the top-right corner.
   - Click **Load unpacked** and select the [`BrowserExtension`](BrowserExtension) folder.
2. **Firefox / Zen Browser**:
   - Open `about:debugging#/runtime/this-firefox`.
   - Click **Load Temporary Add-on…** and select [`BrowserExtensionFirefox/manifest.json`](BrowserExtensionFirefox/manifest.json).

## macOS Audio Permission

The first time you adjust a native app's volume, macOS prompts for **System Audio Recording Only** (*System Settings → Privacy & Security → Screen & System Audio Recording*). Enable **Flexible Volume** to activate Core Audio Process Taps.

## How It Works

```text
Native macOS Apps (Spotify, Chrome, Music, Discord, ...)
  └─► Core Audio Process Tap (CATapDescription, mutedWhenTapped)
        └─► Private Aggregate Device + Lock-Free Real-Time IOProc DSP
              └─► Target Hardware Output Device (Default or Per-App Override)

Browser Tabs (Google Meet, YouTube, Spotify Web, ...)
  └─► Companion Extension (MAIN-world Media + WebRTC + Web Audio Hook)
        └─► Loopback WebSocket Bridge (ws://127.0.0.1:48921)
              └─► Flexible Volume Menu Bar Mixer (Nested under Parent Browser)
```
