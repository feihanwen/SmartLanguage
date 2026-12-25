#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}"

APP_NAME="SmartLanguage"
EXEC_NAME="LangFlow"
DIST_DIR="${PROJECT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

# Prefer MacOSX26.5.sdk on Command Line Tools hosts where MacOSX27.0.sdk lacks SwiftUIMacros
if [[ -z "${SDKROOT:-}" && -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi

echo "Building ${APP_NAME} (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/${EXEC_NAME}"
RESOURCE_BUNDLE_PATH="${BIN_DIR}/LangFlow_LangFlowCore.bundle"

if [[ ! -f "${EXECUTABLE_PATH}" ]]; then
    echo "Error: Built executable not found at ${EXECUTABLE_PATH}" >&2
    exit 1
fi

if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
    echo "Stopping running ${APP_NAME} instance before replacing bundle..."
    osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if ! pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.2
    done
    if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
        pkill -x "${APP_NAME}" >/dev/null 2>&1 || true
        sleep 0.3
    fi
fi

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXECUTABLE_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

# Copy SwiftPM resource bundle and top-level .lproj folders so localization works everywhere
for bundle in "${RESOURCE_BUNDLE_PATH}" "${BIN_DIR}/LangFlowCore_LangFlowCore.bundle"; do
    if [[ -d "${bundle}" ]]; then
        cp -R "${bundle}" "${RESOURCES_DIR}/"
    fi
done
for lproj in "${PROJECT_DIR}/Sources/LangFlowCore/Resources/"*.lproj; do
    if [[ -d "${lproj}" ]]; then
        cp -R "${lproj}" "${RESOURCES_DIR}/"
    fi
done

# Generate AppIcon.icns using native AppKit + iconutil (matches in-app sidebar icon)
echo "Generating AppIcon.icns..."
ICONSET_DIR="$(mktemp -d "${TMPDIR:-/tmp}/SmartLanguage.iconset.XXXXXX")"
mv "${ICONSET_DIR}" "${ICONSET_DIR}.iconset"
ICONSET_DIR="${ICONSET_DIR}.iconset"
swift - "${ICONSET_DIR}" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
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
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let pad = size * 0.08
    let rect = NSRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
    let radius = rect.width * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.08, green: 0.56, blue: 0.96, alpha: 1.0),
        ending: NSColor(srgbRed: 0.14, green: 0.72, blue: 0.72, alpha: 1.0)
    )!
    gradient.draw(in: path, angle: -45)

    let symConfig = NSImage.SymbolConfiguration(pointSize: size * 0.40, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "keyboard.fill", accessibilityDescription: nil)?.withSymbolConfiguration(symConfig) {
        let tinted = NSImage(size: sym.size, flipped: false) { r in
            sym.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let maxW = rect.width * 0.68
        let scale = min(maxW / max(1, sym.size.width), (rect.height * 0.56) / max(1, sym.size.height))
        let drawW = sym.size.width * scale
        let drawH = sym.size.height * scale
        let drawRect = NSRect(x: (size - drawW) / 2, y: (size - drawH) / 2, width: drawW, height: drawH)
        tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}
SWIFT
iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "${ICONSET_DIR}"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>SmartLanguage</string>
    <key>CFBundleExecutable</key>
    <string>SmartLanguage</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.smartlanguage.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
        <string>ja</string>
        <string>ko</string>
        <string>fr</string>
        <string>de</string>
        <string>es</string>
        <string>it</string>
        <string>pt</string>
        <string>ru</string>
    </array>
    <key>CFBundleName</key>
    <string>SmartLanguage</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.3</string>
    <key>CFBundleVersion</key>
    <string>6</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>SmartLanguage reads active browser tabs and document context (Word, PowerPoint, Google Docs) to switch your input method automatically.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "Signing ${APP_BUNDLE} (ad-hoc)..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "Done!"
du -sh "${APP_BUNDLE}"
file "${MACOS_DIR}/${APP_NAME}"
