# Changelog

## [Unreleased]

- The window keeps its memory down: about 210 MB while its MacBook moves, and when you can't see the window it lets
  the MacBook go and keeps about 60 MB, making it again as soon as you look.
- The window's MacBook is a 3D model of a 14-inch MacBook Pro, made to Apple's published size and seen from the front
  left: its lid moves with the demo, with your own lid and with a drag, and your effect plays on its screen. It is
  drawn only while something changes, sharp at 1x and 2x, never cut off at any angle.
- Turn the window's MacBook round: drag anywhere off its lid, or scroll with two fingers, to see it from either side;
  pinch to zoom; double-click to turn it back.
- The website shows the same MacBook: the first screen's lid closes and opens with the effects playing, and each
  effect has a loop of its own.
- Roll winds your desktop round its roll, lit as a cylinder. Hinge's light closes in on the hinge as an arch.
- The live stream runs at 30 frames a second, at the display's point size: less work for WindowServer and the GPU
  during a fold, the look the same.
- The window: one note per state with its action, the effect's strength, blur and shadow beside the preview, the
  preview playing Dusk when Dusk stands in, Tidewall's own switches and sliders, Settings in one column.
- Try It works on a Mac with no lid sensor. The menu-bar icon dims when Lidfall is switched off.
- Drain drains away like water, its level falling to the hinge. Ghost's outline is drawn only round shapes, never
  round text. Card, Fold, Roll, Hinge and Dusk are gentler at their ends.
- Tidewall shows Lidfall's settings in the same groups and words as its window, and a catalogue picture of a MacBook
  closing on the effect.
- A proper settings window in the Tidewall family's style, larger, with a bigger MacBook seen from a little lower. It
  stays open while you work elsewhere, and its MacBook is drawn live: drag its lid by any amount, and it follows your
  own lid when that moves.
- The lid sensor now reports at a pace Lidfall asks for, with no polling, and the picture glides between its readings.
- Folds use far less memory: the first frame comes from one still, and the live stream and the overlay run at half
  size once the picture is soft.
- Gentler, cleaner effects: the blur comes in later, Fold's crease and Drain's water were rebuilt, Dusk lost its stars.
- Settings written from outside (`defaults write`) reach Lidfall at once.
- Opening Lidfall yourself always shows its window.
- Card is the default effect now (the one blind critics picked in every round), for new installs.
- Ghost is new: your desktop turns into a glowing outline of itself from the top as the lid comes down, then fades.
  (It held the desktop still in the air before, which looked too much like Card.)
- Every effect fades to black evenly over the second half of the close, instead of all at once at the end. Hinge's dark
  closes in from the sides, Dusk starts with the lid, Roll grows from nothing, Fold's crease comes in gently, and
  Drain lost the ring at its opening.
- A fold's memory at its peak is about a third lower again, and it costs less CPU to start.
- The window: hovering an effect shows it in the card too, the card is as tall as the preview, the dashed lid says
  where the effect plays, and the notes are shorter.

## [1.0.0]

- Your desktop follows the lid as it closes, in seven effects: Ghost, Hinge, Card, Roll, Fold, Drain and Dusk.
- It starts below 90° (Plays below changes that) once the lid drops 3° from where it rested, and clears when you
  hold the lid still.
- The panel shows each effect on a MacBook that closes its lid, on your own wallpaper.
- Live desktop while folding, or one still frame for a lighter fold.
- Dusk needs no permission and plays until Screen Recording is allowed.
- A Tidewall add-on: its settings on Tidewall's Add-ons page and its controls in Tidewall's menu.
- Keeps itself up to date from signed GitHub releases.
