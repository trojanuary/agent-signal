#!/bin/bash
# Builds AgentSignal.app into ./build. Pass --install to also copy it to /Applications and open it.
# Set DEVELOPER_ID to sign it for release (see below); without it, it needs no Apple account.
# Release sets VERSION. Without it the version is 0.0.0, which never offers updates (Updater.swift).
# CI sets ARCH=arm64 to build for Apple silicon on an Intel Mac. Without it, it builds for this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD=(swift build -c release ${ARCH:+--arch "$ARCH"})
"${BUILD[@]}"
APP=build/AgentSignal.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$("${BUILD[@]}" --show-bin-path)/AgentSignal" "$APP/Contents/MacOS/AgentSignal"

# App icon: every size macOS wants, made from the one 1024 px PNG.
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.agentsignal.AgentSignal</string>
    <key>CFBundleName</key><string>AgentSignal</string>
    <key>CFBundleDisplayName</key><string>AgentSignal</string>
    <key>CFBundleExecutable</key><string>AgentSignal</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION:-0.0.0}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>AgentSignal brings the terminal tab of an agent session to the front.</string>
</dict>
</plist>
PLIST

# Signing, the first that applies:
# - DEVELOPER_ID set (release builds): that Developer ID certificate, with the hardened runtime and a
#   secure timestamp, which notarization needs. "Developer ID Application" is enough if the keychain
#   has only one. Then run scripts/notarize.sh on the app.
# - The local "AgentSignal Local" certificate if this Mac has one, so the app keeps the same identity
#   from build to build (macOS ties notification permission to it).
# - Otherwise ad hoc. Fine for running your own build; Gatekeeper blocks it on other Macs.
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
        --entitlements Resources/AgentSignal.entitlements "$APP"
else
    IDENTITY="-"
    # "Agent Deck Local" is the same certificate from before the rename.
    for NAME in "AgentSignal Local" "Agent Deck Local"; do
        if security find-certificate -c "$NAME" >/dev/null 2>&1; then IDENTITY="$NAME"; break; fi
    done
    codesign --force --sign "$IDENTITY" "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x AgentSignal || true
    while pgrep -x AgentSignal >/dev/null; do sleep 0.2; done   # wait until the old copy has quit
    rm -rf /Applications/AgentSignal.app
    # Move, not copy: with a second copy around, macOS can mix them up and block notifications.
    mv "$APP" /Applications/
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$APP" 2>/dev/null || true
    open /Applications/AgentSignal.app
    echo "Installed to /Applications/AgentSignal.app"
fi
