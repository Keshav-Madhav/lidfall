# Changelog

Each release's section is its notes on GitHub and in the update itself (`tools/release-local.sh` needs one).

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
