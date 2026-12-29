#!/bin/bash
# The site's moving pictures: site/media/ (made here, committed and published with the site; about 18 MB, remade from
# the code at any time) and docs/lidfall.webp (the README's loop).
#   tools/site-media.sh
#
# Every frame is drawn by Lidfall itself (Lidfall --check site, Sources/CheckSite.swift): its own 3D MacBook Pro 14
# (Sources/MacBookModel.swift) with its lid closing and opening, and Lidfall's real renderer playing each effect on its
# screen over the made-up desktop, at full Retina size. Nothing in them is anyone else's.
# Needs ffmpeg and webp (Homebrew). Runs under nice.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -x build/Lidfall.app/Contents/MacOS/Lidfall ] || nice -n 10 ./build.sh
mkdir -p site/media
rm -f site/media/frame.css site/media/tile.webp      # (the old frame's layout and picture, if they're still there)
nice -n 10 build/Lidfall.app/Contents/MacOS/Lidfall --check site site/media
mv site/media/readme.webp docs/lidfall.webp        # (the README's, not the site's: kept out of site/media)
echo "site/media: $(du -sh site/media | cut -f1)"
