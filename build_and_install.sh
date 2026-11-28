#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="QuotaBar"
BUNDLE_DIR="$SCRIPT_DIR/dist/${APP_NAME}.app"
INSTALL_MODE="${1:-}"
ARCH="$(uname -m)"
SDK_PATH="$(xcrun --show-sdk-path)"

echo "Building ${APP_NAME} v3.0.0 (release, ${ARCH})..."
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources"

swiftc \
  -O \
  -parse-as-library \
  -target "${ARCH}-apple-macosx13.0" \
  -sdk "$SDK_PATH" \
  -lsqlite3 \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework ServiceManagement \
  -framework UserNotifications \
  -framework Carbon \
  -o "$BUNDLE_DIR/Contents/MacOS/${APP_NAME}" \
  "$SCRIPT_DIR"/Sources/QuotaBar/*.swift

chmod +x "$BUNDLE_DIR/Contents/MacOS/${APP_NAME}"

# Generate a custom native macOS squircle AppIcon.icns
ICONSET_DIR="/tmp/QuotaBar_AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

cat > /tmp/gen_quotabar_icon.swift << 'SWIFT'
import AppKit

func renderIcon(size: CGFloat, to path: String) {
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let pad = size * 0.08
        let card = rect.insetBy(dx: pad, dy: pad)
        let radius = card.width * 0.225
        let bgPath = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)

        // Deep obsidian-sapphire Liquid Glass gradient background
        let bgGrad = NSGradient(colors: [
            NSColor(red: 0.12, green: 0.16, blue: 0.28, alpha: 1.0),
            NSColor(red: 0.06, green: 0.08, blue: 0.15, alpha: 1.0)
        ])!
        bgGrad.draw(in: bgPath, angle: -90)

        // Subtle specular top rim
        NSColor.white.withAlphaComponent(0.28).setStroke()
        bgPath.lineWidth = max(1.0, size * 0.012)
        bgPath.stroke()

        // Tri-color concentric Apple-style quota rings
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let specs: [(CGFloat, CGFloat, CGFloat, NSColor)] = [
            (0.31, 0.058, 0.78, NSColor(red: 0.94, green: 0.50, blue: 0.34, alpha: 1.0)), // Claude
            (0.22, 0.052, 0.64, NSColor(red: 0.30, green: 0.58, blue: 1.00, alpha: 1.0)), // Antigravity
            (0.135, 0.046, 0.88, NSColor(red: 0.16, green: 0.82, blue: 0.58, alpha: 1.0)) // Codex
        ]
        for (rFrac, lwFrac, fillFrac, color) in specs {
            let r = size * rFrac
            let lw = size * lwFrac
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: r, startAngle: 0, endAngle: 360)
            track.lineWidth = lw
            NSColor.white.withAlphaComponent(0.10).setStroke()
            track.stroke()

            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: r, startAngle: 90, endAngle: 90 - 360 * fillFrac, clockwise: true)
            arc.lineWidth = lw
            arc.lineCapStyle = .round
            color.setStroke()
            arc.stroke()
        }
        return true
    }
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: path))
}

let dir = CommandLine.arguments[1]
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, sz) in sizes {
    renderIcon(size: sz, to: "\(dir)/\(name)")
}
SWIFT

if swiftc -sdk "$SDK_PATH" -framework AppKit -o /tmp/gen_quotabar_icon /tmp/gen_quotabar_icon.swift 2>/dev/null; then
  /tmp/gen_quotabar_icon "$ICONSET_DIR"
  iconutil -c icns "$ICONSET_DIR" -o "$BUNDLE_DIR/Contents/Resources/AppIcon.icns" 2>/dev/null || true
fi
rm -rf "$ICONSET_DIR" /tmp/gen_quotabar_icon /tmp/gen_quotabar_icon.swift

cat > "$BUNDLE_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>QuotaBar</string>
    <key>CFBundleDisplayName</key>
    <string>QuotaBar</string>
    <key>CFBundleIdentifier</key>
    <string>com.quotabar.app</string>
    <key>CFBundleVersion</key>
    <string>9</string>
    <key>CFBundleShortVersionString</key>
    <string>4.2.1</string>
    <key>CFBundleExecutable</key>
    <string>QuotaBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "Ad-hoc signing ${APP_NAME}.app..."
codesign --force --deep --sign - "$BUNDLE_DIR" >/dev/null 2>&1 || true

echo "Built: $BUNDLE_DIR"

if [[ "$INSTALL_MODE" == "--install" ]]; then
  DEST="/Applications/${APP_NAME}.app"
  echo "Installing to $DEST..."
  killall "$APP_NAME" 2>/dev/null || true
  rm -rf "$DEST"
  cp -R "$BUNDLE_DIR" "$DEST"
  echo "Launching $DEST..."
  open "$DEST"
else
  echo "Run './build_and_install.sh --install' to copy to /Applications and launch, or run: open \"$BUNDLE_DIR\""
fi
