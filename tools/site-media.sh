#!/bin/bash
# The site's moving pictures, in Apple's own MacBook Pro frame: site/media/ (never committed) and docs/lidfall.webp.
#   tools/site-media.sh [frame.png]
#
# The frame is Apple's: "MacBook Pro M5 14-inch Space Black.png" in Bezel-MacBook-Pro-M5.dmg, under Product Bezels in
# Apple Design Resources (https://developer.apple.com/design/resources/). Its licence (in the disk image) allows it for
# mock-ups of apps for Apple's platforms and for showing them in pictures, and Apple's Marketing Guidelines
# (https://developer.apple.com/app-store/marketing/guidelines/#section-products) say how: the frame as it comes (never
# cropped, tilted, animated, shaded or drawn over), the app on its screen as it looks running, and a credit line for
# Apple's trademarks (the site's footer). It may not be redistributed as it is, extracted, or built into an app. So it
# is never in this repository or in Lidfall: this reads it from where you keep it, and only the composited pictures are
# published, with the site. Download the disk image from Apple yourself to remake them.
#
# Lidfall's real renderer draws every frame at the frame's own screen size (Lidfall --check site): see Sources/CheckSite.swift.
# Needs ffmpeg and webp (Homebrew). Runs under nice.
set -euo pipefail
cd "$(dirname "$0")/.."
FRAME="${1:-$HOME/Downloads/apple-design-resources/Bezel-MacBook-Pro-M5/PNG/MacBook Pro M5 14-inch Space Black.png}"
if [ ! -f "$FRAME" ]; then
  echo "No frame at $FRAME. Download Bezel-MacBook-Pro-M5.dmg from developer.apple.com/design/resources (Product Bezels)."
  exit 1
fi
[ -x build/Lidfall.app/Contents/MacOS/Lidfall ] || nice -n 10 ./build.sh
mkdir -p site/media
nice -n 10 build/Lidfall.app/Contents/MacOS/Lidfall --check site "$FRAME" site/media
cp site/media/readme.webp docs/lidfall.webp          # (the README's loop: the screen alone, no frame)
echo "site/media: $(du -sh site/media | cut -f1)"
