#!/bin/bash
# Redraws the icon (tools/icon.swift, all in code) into assets/icon and makes Resources/AppIcon.icns from it.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf assets/icon/AppIcon.iconset
nice -n 10 swift tools/icon.swift assets/icon
iconutil -c icns assets/icon/AppIcon.iconset -o Resources/AppIcon.icns
echo "Resources/AppIcon.icns: $(stat -f %z Resources/AppIcon.icns) bytes"
