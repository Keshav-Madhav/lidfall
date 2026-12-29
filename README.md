<h1 align="center">Lidfall</h1>

<p align="center">Your desktop follows the lid as it closes.</p>

<p align="center"><img src="docs/lidfall.webp" width="760" alt="A MacBook closing its lid three times: its desktop drains away like water, shrinks into a pale glowing ghost, then tips back like a card"></p>

<p align="center">Free and open source · macOS 14+ · Apple silicon MacBooks with a lid sensor (see <a href="#get-it">Get it</a>)<br><a href="https://lidfall.keshav-madhav.com">lidfall.keshav-madhav.com</a></p>

Start to close the lid and your desktop goes with it: it tips back like a card or creases like a map, in one of seven
effects. Hold the lid still at any angle and your desktop comes back, so you can keep working.
Open it again and everything is where it was.

## Get it

You need macOS 14 or later and a MacBook with Apple silicon and a lid angle sensor.
[LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor)'s users report it doesn't work on the M1 MacBook Air
or the 13-inch M1 and M2 MacBook Pro. Not sure? Lidfall's window tells you.

1. Download [Lidfall.zip](https://github.com/Keshav-Madhav/lidfall/releases/latest/download/Lidfall.zip) from the
   [latest release](https://github.com/Keshav-Madhav/lidfall/releases/latest) and unzip it.
2. Move Lidfall to your Applications folder and open it.
3. The first time, macOS stops it, because Lidfall isn't notarised by Apple. Open **System Settings ▸ Privacy &
   Security**, click **Open Anyway** and enter your password. You only do this once.
4. Click **Allow Screen Recording** in Lidfall's window and turn Lidfall on under Privacy & Security ▸ Screen
   Recording, then click **Try It** to see your effect.

Lidfall keeps itself up to date.

## Use

<p align="center"><img src="docs/window.jpg" width="860" alt="Lidfall's window: a MacBook closing its lid with Card on its screen, the effect's sliders beside it, and the seven effects below"></p>

- The window shows a MacBook closing its lid with your effect on its screen. Point at an effect below it to see that
  one, and click to use it. You can drag the drawn MacBook's lid too, or drag around it to turn it round, and
  double-click to turn it back. When you move your own lid, it follows.
- Beside it are the effect's strength, blur and shadow. Settings has the angle where it starts, whether your desktop
  comes back when the lid stops, live or still frame, and the menu bar icon.
- Closing the window doesn't stop Lidfall; opening the app again brings the window back. To quit Lidfall, click Quit
  Lidfall on its About page. To remove it, quit it and move it to the Bin.

<p align="center"><img src="docs/effects.jpg" width="860" alt="The seven effects part way through a fold: Card, Ghost, Hinge, Roll, Fold, Drain and Dusk"></p>

| Effect | What it does |
|---|---|
| **Card** (the default) | Tips back, away from you, pivoting on the hinge |
| Ghost | Shrinks away, pale and see-through |
| Hinge | Swells toward you from the hinge as the dark closes in |
| Roll | Rolls up like a poster, from the top down, leaving the dark behind it |
| Fold | Creases into panels, like a map |
| Drain | Drains away from the top down, like water |
| Dusk | Night falls from the top, with a soft light along the bottom |

Every effect starts from your desktop exactly as it is and ends in black. It waits until the lid passes the angle you set
(90° to begin with) and has dropped 3° below where it rested, so a nudge does nothing. Esc or ⌃⌥⌘L stops it at once, and so does a Space change, sleep, locking
the screen or a display change.

With Reduce Motion on, Lidfall plays Dusk instead of the effect you chose.

## Privacy and signing

Six of the effects bend your desktop, so they need **Screen Recording**, which macOS asks for once. Until you allow
it, Lidfall plays Dusk, which needs none. As the lid closes, the effect shows your screen live, so a video keeps
playing under it; **Still frame** in Settings takes one picture instead. The picture stays in graphics memory, nothing
is saved or sent anywhere, and it is released when the effect lifts. The only thing Lidfall asks the
internet is whether there's a new version, and you can turn that off.

Lidfall isn't signed with a paid Apple developer certificate. Its own signature stays the same from one version to the
next, so macOS remembers your Screen Recording permission after updates. An app written on purpose to pose as Lidfall
could get that permission too. If that matters to you, [build it yourself](#build-it-yourself) and sign it with
your own certificate.

## With Tidewall

With [Tidewall](https://tidewall.keshav-madhav.com) installed, its Add-ons page installs Lidfall for you. Lidfall then
starts alongside it, gets its own page in Tidewall's settings and adds its controls to Tidewall's menu (on or off, the
effect, Clear when the lid stops, Preview Effect). From Tidewall 1.9.1 that page also shows Lidfall's live 3D MacBook,
the same as in Lidfall's own window, with the effect and its look beside it: Lidfall draws it (`--embed`, a process of
its own) only while the page is open. Tidewall offers it only on a Mac with a lid sensor. Lidfall works the same
without Tidewall.

## How light it is

- **At rest:** about 0.02% of one core and at most 14 MB of memory, with no timer and no screen capture. Measured on a
  14-inch MacBook Pro (M5 Pro) with the lid resting.
- **During a fold:** about 170 MB at the peak and a few percent of one core. Each effect takes under 1 ms of GPU a
  frame at the display's full size.
- **After a fold:** everything the fold used is released, and memory is back to about 13 MB within seconds.

<details>
<summary>How</summary>

- **The lid sensor.** Left alone it reports once a second and never on a change, so Lidfall asks it for a pace: every
  100 ms while the lid moves (its fastest: it refreshes its reading 10 times a second), and slower at rest, as slow as
  the lid's angle allows (about every 275 ms when you work at 115° with the effect starting at 90°). Between readings
  the picture glides, so motion stays smooth.
- **The window** is a separate process that exists only while it's open. Its MacBook is a 3D model drawn by SceneKit
  at your display's own scale, with your effect drawn by Lidfall's own renderer onto its screen: about half a
  millisecond of GPU a frame, drawn only while its lid moves and the window can be seen, and not at all while the lid
  holds still or under Reduce Motion. When you can't see the window for 2 s (behind others, minimised, on another
  Space) it lets its MacBook go, and the window process drops to about 60 MB; it's made again as soon as you look.
- **Updates** are checked by a short-lived process of their own, so the agent never loads the network stack.
- **During a fold** one still at the display's own size makes the first frame match your desktop exactly. Live adds a
  ScreenCaptureKit stream at half size, at most 30 frames a second, only while folding and for a moment after. Frames
  go to Metal as IOSurfaces without a copy, the blur is built on the GPU from each new frame, and frames are drawn only
  while something visibly changes. Of the 170 MB at the peak (as Activity Monitor counts it, measured off screen with
  `--check folds`), 74 MB is the GPU context any app gets on its first Metal frame.
- **Frame rate:** your display's own when plugged in, 60 Hz on battery, 30 when the Mac runs hot.

</details>

## Build it yourself

You need Xcode's command-line tools (`xcode-select --install`); the shaders are compiled on your Mac when Lidfall
first runs, so Xcode itself isn't needed.

    git clone https://github.com/Keshav-Madhav/lidfall.git
    cd lidfall
    ./build.sh install   # builds Lidfall and starts it from ~/Applications

`SIGN_ID="My Certificate" ./build.sh install` signs it with your own certificate. A build of your own never updates
itself.

    ./build.sh            # build/Lidfall.app, a development build
    tools/test.sh         # every offline check, on a release build and a development build
    tools/release-local.sh 1.2.0 --dry-run   # what a release does, up to publishing it

The checks (`Lidfall --check <name>`) need nobody at the Mac and show nothing on screen: a pretend lid drives the
state machine, every effect is drawn off screen at the display's size against a 1 ms GPU budget, the first frame is
compared with the desktop bit for bit, a pretend Tidewall talks to a test copy, the window is drawn off screen in light
and dark, update signatures and the install helper are tried on copies, and the resting agent is measured. Timing,
CPU and GPU gates are hard on a quiet Mac; in a release run (`--release-gate`), on a busy Mac or in Low Power Mode
they only warn, so a release can be made on battery while the Mac does other work.
`tools/make-icon.sh` redraws the icon, which is drawn in code (`tools/icon.swift`).

## Credits

Lidfall was inspired by [Foldbook](https://github.com/shivamchopra7/Macbook-Duo-App) by Shivam Chopra (MIT licence; its
repository is called Macbook-Duo-App). Lidfall is written from scratch and contains none of Foldbook's code. Sam Henri Gold's
[LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor) first showed how to read the lid sensor.

## Licence

GNU General Public License, version 3. See [LICENSE](LICENSE).
