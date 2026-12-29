# Changelog

Each release's section is its notes on GitHub and in the update itself (`tools/release-local.sh` needs one).

## [1.0.1]

- **The window's MacBook is there the moment the window opens,** at the angle it rests at, and the demo starts from
  there. Before, the preview stayed empty for up to a second or more, then the MacBook faded in at wherever the demo
  had got to (often nearly shut) while the readout still said 112°. Now the window opens on a picture of its first
  frame, kept from the last time it opened (and made in the background after an update), and the live MacBook takes
  over with that same frame. Hidden behind other windows and shown again, it goes on from where it was.
- **Dragging the lid follows your pointer from any side.** Turned round, the lid answered only to up and down, so from
  the side or behind a drag barely moved it, or moved it the wrong way. Now the point you grab stays under the pointer
  along the lid's arc as you see it: drag toward where the lid's edge goes as it closes and it closes, from the front,
  the side or behind. The pointer says which drag you'll get: an open hand over the lid, turning arrows around it.
- **Lidfall's preview in Tidewall.** With Tidewall 1.9.1, Lidfall's page in Tidewall's Settings shows the same live
  MacBook as Lidfall's own window, playing your effect, with the effect, its strength, blur and shadow and Preview
  Effect beside it; drag the lid or turn it there too. Lidfall draws it in a process of its own only while the page is
  open and in sight.
- The readout no longer shifts sideways as the angle goes from three digits to two.
- **Back to its resting memory after a fold, wherever the lid rests.** With the lid resting on the edge between two
  degrees, the sensor reads one degree lower every few seconds, and Lidfall took each of those as the lid starting down:
  it got its graphics ready again and kept them, about 25 MB more (37 MB instead of 12), for as long as the lid stayed
  there. It now waits for the lid to drop by more than the sensor's jitter (2°, still before a fold starts at 3°).

## [1.0.0]

The first release.

- **Your desktop follows the lid as it closes,** in one of seven effects: Card (the default) tips it back from the
  hinge, Ghost shrinks it away pale and see-through, Hinge swells it toward you as the dark closes in, Roll rolls it up
  like a poster, Fold creases it like a map, Drain drains it away like water, and Dusk lets night fall from the top.
  Each starts from your desktop exactly as it is and ends in black.
- It waits until the lid passes the angle you set (90° to begin with) and has dropped 3° from where it rested, so a
  nudge does nothing. Hold the lid still at any angle and your desktop comes back. Esc or ⌃⌥⌘L stops it at once, and
  so does a Space change, sleep, locking the screen or a display change.
- **Live or still.** As the lid closes the effect shows your screen live, so a video keeps playing under it; Still
  frame in Settings takes one picture instead, for a lighter fold. The picture stays in graphics memory and nothing is
  saved or sent.
- **Dusk needs no permission,** and plays until you allow Screen Recording, which the other six need. With Reduce
  Motion on, Lidfall plays Dusk.
- **A window to choose in.** A 3D 14-inch MacBook Pro closes its lid with your effect on its screen: point at an
  effect to see it, drag the lid, or drag around it to turn it round. When you move your own lid, it follows. Beside
  it are the effect's strength, blur and shadow; Settings has the angle where it starts, Clear when the lid stops,
  live or still frame, the menu-bar icon and Open at login.
- **Next to nothing at rest:** about 0.02% of one core and 14 MB of memory, with no timer and no screen capture until
  the lid moves. A fold peaks at about 170 MB and a few percent of one core, each effect takes under 1 ms of GPU a
  frame, and everything is released within seconds of the lid stopping.
- **A Tidewall add-on.** With Tidewall, its Add-ons page installs Lidfall, starts it alongside, shows its settings on
  a page of its own and puts its controls in Tidewall's menu (on or off, the effect, Clear when the lid stops, Preview
  Effect). Lidfall works the same without Tidewall.
- **Keeps itself up to date** from signed GitHub releases. Check for updates automatically, under Settings, turns
  that off.
