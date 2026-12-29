#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Flexible Volume"
EXEC_NAME="FlexibleVolume"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "==> Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$EXEC_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Generating AppIcon.icns..."
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICON_TMP/icon_1024.png" <<'SWIFT'
import AppKit
import CoreGraphics

let outPath = CommandLine.arguments[1]
let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }

let rect = CGRect(x: 64, y: 64, width: 896, height: 896)
let bgPath = CGPath(roundedRect: rect, cornerWidth: 205, cornerHeight: 205, transform: nil)

ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()

let colors = [
    CGColor(red: 0.08, green: 0.11, blue: 0.22, alpha: 1.0),
    CGColor(red: 0.14, green: 0.28, blue: 0.58, alpha: 1.0),
    CGColor(red: 0.22, green: 0.56, blue: 0.92, alpha: 1.0)
] as CFArray
if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 120, y: 960),
        end: CGPoint(x: 900, y: 64),
        options: []
    )
}
ctx.restoreGState()

// Subtle inner highlight border
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
ctx.setLineWidth(10)
ctx.addPath(bgPath)
ctx.strokePath()

// Three tactile vertical mixer faders representing independent per-app volume
let tracks: [(x: CGFloat, level: CGFloat, accent: CGColor)] = [
    (310, 0.72, CGColor(red: 0.35, green: 0.92, blue: 0.65, alpha: 1.0)),
    (512, 0.44, CGColor(red: 0.45, green: 0.76, blue: 1.00, alpha: 1.0)),
    (714, 0.86, CGColor(red: 1.00, green: 0.68, blue: 0.28, alpha: 1.0))
]

let trackBottom: CGFloat = 250
let trackHeight: CGFloat = 524
let trackWidth: CGFloat = 46

for t in tracks {
    let trackRect = CGRect(x: t.x - trackWidth / 2, y: trackBottom, width: trackWidth, height: trackHeight)
    let trackPath = CGPath(roundedRect: trackRect, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.addPath(trackPath)
    ctx.fillPath()

    let fillH = trackHeight * t.level
    let fillRect = CGRect(x: t.x - trackWidth / 2, y: trackBottom, width: trackWidth, height: fillH)
    let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil)
    ctx.setFillColor(t.accent)
    ctx.addPath(fillPath)
    ctx.fillPath()

    let knobR: CGFloat = 58
    let knobY = trackBottom + fillH
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: t.x - knobR, y: knobY - knobR, width: knobR * 2, height: knobR * 2))
    ctx.restoreGState()
}

guard let cgImage = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else { exit(1) }
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT

for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$ICON_TMP/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$EXEC_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ICON_TMP/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

# Sync shared extension scripts into Firefox folder & bundle both extensions into .app Resources
if [[ -d "$ROOT_DIR/BrowserExtension" ]]; then
    if [[ -d "$ROOT_DIR/BrowserExtensionFirefox" ]]; then
        cp "$ROOT_DIR/BrowserExtension/background.js" "$ROOT_DIR/BrowserExtensionFirefox/"
        cp "$ROOT_DIR/BrowserExtension/bridge-content.js" "$ROOT_DIR/BrowserExtensionFirefox/"
        cp "$ROOT_DIR/BrowserExtension/page-audio-hook.js" "$ROOT_DIR/BrowserExtensionFirefox/"
        cp "$ROOT_DIR/BrowserExtension/popup.html" "$ROOT_DIR/BrowserExtensionFirefox/"
        cp "$ROOT_DIR/BrowserExtension/popup.js" "$ROOT_DIR/BrowserExtensionFirefox/"
        cp -R "$ROOT_DIR/BrowserExtensionFirefox" "$RESOURCES_DIR/BrowserExtensionFirefox"
    fi
    cp -R "$ROOT_DIR/BrowserExtension" "$RESOURCES_DIR/BrowserExtension"
fi

echo "==> Signing app bundle (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
