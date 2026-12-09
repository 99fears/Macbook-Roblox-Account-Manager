#!/bin/bash
# Builds "Roblox Account Manager.app" into the MacManager folder (one level up), ready to double-click.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build

# Work around a broken Command Line Tools install where a stale
# usr/include/swift/module.modulemap redefines SwiftBridging (breaks every compile).
# The overlay hides that one file from the compiler; nothing on disk is changed.
EXTRA=()
STALE=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
if [ -f "$STALE" ] && [ -f "$(dirname "$STALE")/bridging.modulemap" ]; then
  : > build/empty.modulemap
  printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "directory", "name": "%s", "contents": [ { "type": "file", "name": "module.modulemap", "external-contents": "%s" } ] } ] }\n' \
    "$(dirname "$STALE")" "$(pwd)/build/empty.modulemap" > build/overlay.yaml
  EXTRA=(-vfsoverlay build/overlay.yaml -Xcc -ivfsoverlay -Xcc "$(pwd)/build/overlay.yaml")
fi

swiftc ${EXTRA[@]+"${EXTRA[@]}"} -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -framework SwiftUI -framework AppKit -framework WebKit -framework Security \
  Sources/MacAccountManager/*.swift -o build/MacAccountManager
BIN=build/MacAccountManager

# App icon (rendered once, then reused).
if [ ! -f Resources/AppIcon.icns ]; then
  mkdir -p Resources build/AppIcon.iconset
  swiftc ${EXTRA[@]+"${EXTRA[@]}"} -swift-version 5 tools/make-icon.swift -o build/make-icon
  for s in 16 32 128 256 512; do
    build/make-icon $s build/AppIcon.iconset/icon_${s}x${s}.png
    build/make-icon $((s*2)) build/AppIcon.iconset/icon_${s}x${s}@2x.png
  done
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

APP="build/Roblox Account Manager.app"   # staged here, then installed to /Applications below
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacAccountManager"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Roblox Account Manager</string>
    <key>CFBundleDisplayName</key><string>Roblox Account Manager</string>
    <key>CFBundleIdentifier</key><string>local.macmanager.accountmanager</string>
    <key>CFBundleExecutable</key><string>MacAccountManager</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>NSMicrophoneUsageDescription</key><string>Roblox uses the microphone for voice chat.</string>
    <key>NSAppleEventsUsageDescription</key><string>Sends the game to join to each account's Roblox window, so accounts can join without signing in again.</string>
    <key>NSCameraUsageDescription</key><string>Roblox uses the camera for face tracking.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"

# Install as the single copy in /Applications (quit the app first if it's open).
DEST="/Applications/Roblox Account Manager.app"
rm -rf "$DEST"
ditto "$APP" "$DEST"
rm -rf "$APP"
touch "$DEST"   # refresh Finder's icon cache
echo "Installed: $DEST"
