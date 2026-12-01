#!/bin/zsh
# Build Versace and package it as build/Versace.app (ad-hoc signed, for personal use).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64

APP=build/Versace.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/arm64-apple-macosx/release/Versace "$APP/Contents/MacOS/Versace"

# App icon: drawn by the app itself (monochrome Sculpted Arch V on an obsidian squircle) -> AppIcon.icns.
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$APP/Contents/MacOS/Versace" --make-icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

# Scripts for the optional PDF sidecar (run only when you use a conversion that needs it).
mkdir -p "$APP/Contents/Resources/pdf-sidecar"
cp Tools/pdf_sidecar.py Tools/setup-pdf-sidecar.sh Tools/pdf-sidecar-requirements.txt "$APP/Contents/Resources/pdf-sidecar/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Versace</string>
    <key>CFBundleDisplayName</key><string>Versace</string>
    <key>CFBundleExecutable</key><string>Versace</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.versace.app</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Versace watches your screenshot folder so new screenshots appear on the Shelf automatically.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Versace watches Downloads so finished downloads appear on the Shelf automatically.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Versace uses System Audio Recording only when you change an app's volume or output device in the Sound mixer.</string>
    <!-- PDF Tools: lets "HTML to PDF" load a plain http:// page that you asked it to convert. -->
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
    </dict>
</dict>
</plist>
PLIST

# Sign with a stable identity when one exists (keeps TCC grants across rebuilds); otherwise ad-hoc.
SIGN_ID="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"versace-dev"'; then
    SIGN_ID="versace-dev"
elif DEV_HASH=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/{print $2; exit}'); then
    if [[ -n "${DEV_HASH:-}" ]]; then SIGN_ID="$DEV_HASH"; fi
fi

codesign --force --deep -s "$SIGN_ID" "$APP"
echo "OK ($SIGN_ID) -> $PWD/$APP"
