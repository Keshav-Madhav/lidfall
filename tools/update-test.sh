#!/bin/bash
# Tests the updater end to end, without touching a Lidfall you use: a throwaway key signs a pretend 9.9.9 made from
# build/Lidfall.app, and the development build fetches it from a file, checks it, stages it beside build/, refuses
# tampered copies of it, and runs the install helper's swap and roll-back on copies. Nothing is installed or opened.
#   tools/update-test.sh          (builds first if there's no build/Lidfall.app)
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/Lidfall.app
[ -x "$APP/Contents/MacOS/Lidfall" ] || ./build.sh >/dev/null
T=$(mktemp -d "${TMPDIR:-/tmp}/lidfall-update-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
swift tools/update-sign.swift keygen "$T/test.key" > "$T/keygen.txt"
pub=$(sed -n 's/^public key: *//p' "$T/keygen.txt")
mkdir "$T/release"
ditto "$APP" "$T/release/Lidfall.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 9.9.9" "$T/release/Lidfall.app/Contents/Info.plist"
codesign --force --sign - -r='designated => identifier "app.lidfall"' "$T/release/Lidfall.app" 2>/dev/null
(cd "$T/release" && ditto -c -k --keepParent Lidfall.app "$T/Lidfall-v9.9.9.zip")
echo "A test release." > "$T/notes.md"
LIDFALL_UPDATE_KEY=$(cat "$T/test.key") swift tools/update-sign.swift sign "$T/Lidfall-v9.9.9.zip" 9.9.9 "file://$T/Lidfall-v9.9.9.zip" "$T/notes.md" > "$T/update.json"
swift tools/update-sign.swift verify "$T/Lidfall-v9.9.9.zip" "$T/update.json" "$pub"
LIDFALL_UPDATE_FEED="file://$T/update.json" LIDFALL_UPDATE_TESTKEY="$pub" "$APP/Contents/MacOS/Lidfall" --check update "$T"
