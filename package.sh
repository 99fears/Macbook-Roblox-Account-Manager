#!/bin/bash
# Makes a shareable "Roblox Account Manager.zip" (app + ReadMe) in ../Share.
# Builds a fresh universal app (Apple Silicon + Intel) with no local paths inside;
# it never copies anything from your own data folder.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
OUT="$ROOT/../Share"
STAGE="$(mktemp -d)/Roblox Account Manager"
APP="$STAGE/Roblox Account Manager.app"

mkdir -p build

EXTRA=()
STALE=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
if [ -f "$STALE" ] && [ -f "$(dirname "$STALE")/bridging.modulemap" ]; then
  : > build/empty.modulemap
  printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "directory", "name": "%s", "contents": [ { "type": "file", "name": "module.modulemap", "external-contents": "%s" } ] } ] }\n' \
    "$(dirname "$STALE")" "$ROOT/build/empty.modulemap" > build/overlay.yaml
  EXTRA=(-vfsoverlay build/overlay.yaml -Xcc -ivfsoverlay -Xcc "$ROOT/build/overlay.yaml")
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc ${EXTRA[@]+"${EXTRA[@]}"} -O -swift-version 5 -target "$arch-apple-macosx14.0" \
    -file-prefix-map "$ROOT=." -debug-prefix-map "$ROOT=." -debug-prefix-map "$HOME=~" \
    -framework SwiftUI -framework AppKit -framework WebKit -framework Security \
    Sources/MacAccountManager/*.swift -o "build/MacAccountManager-$arch"
done
lipo -create build/MacAccountManager-arm64 build/MacAccountManager-x86_64 -output "$APP/Contents/MacOS/MacAccountManager"
strip -x "$APP/Contents/MacOS/MacAccountManager"

# App icon (rendered once, then reused; same as build.sh).
if [ ! -f Resources/AppIcon.icns ]; then
  mkdir -p Resources build/AppIcon.iconset
  swiftc ${EXTRA[@]+"${EXTRA[@]}"} -swift-version 5 tools/make-icon.swift -o build/make-icon
  for s in 16 32 128 256 512; do
    build/make-icon $s build/AppIcon.iconset/icon_${s}x${s}.png
    build/make-icon $((s*2)) build/AppIcon.iconset/icon_${s}x${s}@2x.png
  done
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi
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

mkdir -p "$STAGE/ReadMe"
cp ReadMe.txt "$STAGE/ReadMe/Read Me.txt"
xattr -cr "$STAGE"
codesign --force --deep --sign - "$APP"

mkdir -p "$OUT"
rm -f "$OUT/Roblox Account Manager.zip"
(cd "$(dirname "$STAGE")" && ditto -c -k --norsrc --noextattr --noqtn --keepParent "Roblox Account Manager" "$OUT/Roblox Account Manager.zip")
rm -rf "$(dirname "$STAGE")" build/MacAccountManager-arm64 build/MacAccountManager-x86_64
echo "Made: $OUT/Roblox Account Manager.zip"
