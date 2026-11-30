#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -z "${DEVELOPER_DIR:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]] && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

APP_NAME="MacDownloader"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"

echo "Building $APP_NAME (release)..."
swift build -c release --disable-sandbox

BIN_PATH="$(swift build -c release --disable-sandbox --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Built binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE" "$ICONSET_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$ICONSET_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

echo "Generating AppIcon.icns..."
ICON_SWIFT="$BUILD_DIR/generate_icon.swift"
cat > "$ICON_SWIFT" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let icnsPath = CommandLine.arguments[2]
let specs: [(name: String, chunk: String, px: Int)] = [
    ("icon_16x16.png", "icp4", 16),
    ("icon_16x16@2x.png", "ic11", 32),
    ("icon_32x32.png", "icp5", 32),
    ("icon_32x32@2x.png", "ic12", 64),
    ("icon_128x128.png", "ic07", 128),
    ("icon_128x128@2x.png", "ic13", 256),
    ("icon_256x256.png", "ic08", 256),
    ("icon_256x256@2x.png", "ic14", 512),
    ("icon_512x512.png", "ic09", 512),
    ("icon_512x512@2x.png", "ic10", 1024),
]

func renderIcon(px: Int, to url: URL) throws -> Data {
    let size = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: size * 0.06, y: size * 0.06, width: size * 0.88, height: size * 0.88)
    let cornerRadius = size * 0.21
    let squircle = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.10, green: 0.45, blue: 0.96, alpha: 1.0),
        NSColor(calibratedRed: 0.07, green: 0.24, blue: 0.68, alpha: 1.0),
    ])!
    gradient.draw(in: squircle, angle: -90)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    squircle.lineWidth = max(1.0, size * 0.015)
    squircle.stroke()

    let symbolConfig = NSImage.SymbolConfiguration(pointSize: size * 0.44, weight: .bold)
    if let baseSymbol = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(symbolConfig) {
        let tinted = NSImage(size: baseSymbol.size)
        tinted.lockFocus()
        NSColor.white.set()
        let symRect = NSRect(origin: .zero, size: baseSymbol.size)
        baseSymbol.draw(in: symRect)
        symRect.fill(using: .sourceAtop)
        tinted.unlockFocus()

        let drawRect = NSRect(
            x: (size - baseSymbol.size.width) / 2.0,
            y: (size - baseSymbol.size.height) / 2.0,
            width: baseSymbol.size.width,
            height: baseSymbol.size.height
        )
        tinted.draw(in: drawRect)
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    try png.write(to: url)
    return png
}

var chunks = Data()
for spec in specs {
    let png = try renderIcon(px: spec.px, to: URL(fileURLWithPath: "\(outDir)/\(spec.name)"))
    chunks.append(Data(spec.chunk.utf8.prefix(4)))
    var len = UInt32(8 + png.count).bigEndian
    chunks.append(Data(bytes: &len, count: 4))
    chunks.append(png)
}

var icnsData = Data("icns".utf8)
var totalLen = UInt32(8 + chunks.count).bigEndian
icnsData.append(Data(bytes: &totalLen, count: 4))
icnsData.append(chunks)
try icnsData.write(to: URL(fileURLWithPath: icnsPath))
SWIFT

swift "$ICON_SWIFT" "$ICONSET_DIR" "$RESOURCES_DIR/AppIcon.icns"
rm -f "$ICON_SWIFT"
if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" 2>/dev/null || true
fi
rm -rf "$ICONSET_DIR"

echo "Signing $APP_BUNDLE (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built app bundle at: $APP_BUNDLE"
echo "Run: open \"$APP_BUNDLE\""
