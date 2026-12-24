#!/bin/bash
# Builds build/Lidfall.app. `./build.sh install` also copies it to ~/Applications and starts it.
# Ad-hoc signed with a fixed requirement, so macOS keeps the Screen Recording permission across rebuilds and updates.
# The catch: another program on this Mac could call itself app.lidfall and inherit that permission.
# SIGN_ID="My Certificate" ./build.sh closes that gap by signing with a certificate of yours.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(tr -d ' \n' < VERSION)          # the one place the version lives
APP=build/Lidfall.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# RELEASE=1 makes a release build; anything else is a development build, which never updates itself and is the only
# kind that honours the LIDFALL_UPDATE_* test variables
DEV="-D LIDFALL_DEV"; [ "${RELEASE:-}" = 1 ] && DEV=""
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 $DEV Sources/*.swift -o "$APP/Contents/MacOS/Lidfall"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $VERSION" \
  -c "Add :CFBundleVersion string $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
cp Resources/Shaders.metal Resources/Preview.metal "$APP/Contents/Resources/"
# the icon (drawn in code: tools/icon.swift makes it, assets/icon keeps the pictures)
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Tidewall reads this to show Lidfall on its Add-ons page (its keys must match Settings.swift: --check manifest)
plutil -convert json -o /dev/null Resources/TidewallAddon.json
cp Resources/TidewallAddon.json "$APP/Contents/Resources/"
[ -f Resources/Preview.jpg ] && cp Resources/Preview.jpg "$APP/Contents/Resources/"
KC=(); [ -n "${SIGN_KEYCHAIN:-}" ] && KC=(--keychain "$SIGN_KEYCHAIN")
if [ -n "${SIGN_ID:-}" ]; then codesign --force --timestamp=none ${KC[@]+"${KC[@]}"} --sign "$SIGN_ID" "$APP"
else codesign --force --sign - -r='designated => identifier "app.lidfall"' "$APP"; fi
echo "Built $APP ($VERSION)"
if [ "${1:-}" = install ]; then
  osascript -e 'quit app id "app.lidfall"' >/dev/null 2>&1 || true
  sleep 1
  mkdir -p ~/Applications
  rm -rf ~/Applications/Lidfall.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Lidfall.app --args -showSettings YES      # (opened by a script: say so, or it starts out of sight)
  echo "Installed and started ~/Applications/Lidfall.app"
fi
