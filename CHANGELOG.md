# Changelog

## [Unreleased]

- A proper settings window in the Tidewall family's style, larger, with a bigger MacBook seen from a little lower. It
  stays open while you work elsewhere, and its MacBook is drawn live: drag its lid by any amount, and it follows your
  own lid when that moves.
- The lid sensor now reports at a pace Lidfall asks for, with no polling, and the picture glides between its readings.
- Folds use far less memory: the first frame comes from one still, and the live stream and the overlay run at half
  size once the picture is soft.
- Gentler, cleaner effects: the blur comes in later, Fold's crease and Drain's water were rebuilt, Dusk lost its stars.
- Settings written from outside (`defaults write`) reach Lidfall at once.
- Opening Lidfall yourself always shows its window.

## [1.0.0]

- Your desktop follows the lid as it closes, in seven effects: Ghost, Hinge, Card, Roll, Fold, Drain and Dusk.
- It starts below 90° (Plays below changes that) once the lid drops 3° from where it rested, and clears when you
  hold the lid still.
- The panel shows each effect on a MacBook that closes its lid, on your own wallpaper.
- Live desktop while folding, or one still frame for a lighter fold.
- Dusk needs no permission and plays until Screen Recording is allowed.
- A Tidewall add-on: its settings on Tidewall's Add-ons page and its controls in Tidewall's menu.
- Keeps itself up to date from signed GitHub releases.
