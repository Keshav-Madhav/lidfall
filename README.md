<h1 align="center">Lidfall</h1>

<p align="center">Your desktop follows the lid as it closes.<br>
A small macOS app that reads your MacBook's hinge and bends the desktop with it, then gets out of the way.</p>

<p align="center"><img src="docs/lidfall.jpg" width="860" alt="Lidfall's icon, a MacBook with its lid leaning toward you, beside a Midnight MacBook at blue hour"></p>

<p align="center">Free and open source · macOS 14+ on an Apple silicon MacBook · no account, no tracking</p>

<p align="center"><img src="docs/effects.jpg" width="860" alt="Seven ways the desktop moves as the lid comes down: Card, Ghost, Hinge, Roll, Fold, Drain and Dusk"></p>

Start to close the lid and your desktop goes with it: it tips back like a card, folds like a page, rolls up to the
hinge or drains away like water. Open it again and everything is where it was. Hold the lid still at any angle and
the screen clears, so you can keep working at whatever angle you like.

It costs close to nothing while the lid rests. There is no timer and no screen capture then: the lid sensor sends its
reading by itself, at a pace Lidfall asks for, and Lidfall waits for it. Lidfall makes what a fold needs when the lid
starts down, and releases it a few seconds after the lid stops.

## Get it

You need an Apple silicon MacBook with a lid angle sensor (Lidfall's window says so if yours has none) and macOS 14 or
later. Download
[Lidfall.zip](https://github.com/Keshav-Madhav/lidfall/releases/latest/download/Lidfall.zip) from the
[latest release](https://github.com/Keshav-Madhav/lidfall/releases/latest), unzip it, move Lidfall to your
Applications folder and open it. The first time, macOS says it can't check the app for malicious software, because
Lidfall isn't signed with a paid Apple developer certificate: open **System Settings ▸ Privacy & Security**, scroll
down, click **Open Anyway** and enter your password. You only see this once; from then on it keeps itself up to date.
With [Tidewall](https://tidewall.keshav-madhav.com) installed, its Add-ons page gets it for you.

Or build it from source in under a minute, with the Xcode command-line tools (`xcode-select --install`):

    git clone https://github.com/Keshav-Madhav/lidfall.git
    cd lidfall
    ./build.sh install   # builds build/Lidfall.app, copies it to ~/Applications and starts it

It is signed ad hoc with a fixed identity, so macOS keeps the Screen Recording permission across rebuilds and
updates. The catch: another program on this Mac could claim the same identity and inherit that permission. Signing
with your own certificate closes that: `SIGN_ID="My Certificate" ./build.sh install`. A build of your own never
updates itself.

## Use

Open Lidfall and its window opens. On its Effect page a MacBook closes its lid while its screen plays the chosen effect:
point at an effect's tile to see it, click it to use it, and drag the MacBook's lid up or down to move it by any amount.
The dashed lid marks where the effect starts (90° unless you change Starts below). When you move your own lid, the
MacBook follows it. Beside it are the effect's strength, blur and shadow; Settings has when it plays, live or still, and
the optional menu-bar icon. The window stays open while you work elsewhere; closing it ends its process, and Lidfall
carries on. Opening the app again brings the window back.

| Effect | What it does |
|---|---|
| **Card** (the default) | Your desktop tips back from the hinge like a card |
| Ghost | It turns into a glowing outline of itself from the top, then fades |
| Hinge | It swells from the hinge and goes soft as the dark closes in |
| Roll | It rolls up from the top onto a roll that travels down to the hinge |
| Fold | The top half folds down over the bottom like a page |
| Drain | It drains away like water, its level falling to the hinge |
| Dusk | Night comes down from the top, with a light along the hinge |

Every effect is the desktop exactly at the start (nothing jumps when it appears) and black at the end. It starts
only once the lid has dropped 3° below where it rested, so a nudge does nothing, and a small move stays a small
change. Esc or ⌃⌥⌘L stops it at once, and so does a Space change, sleep, the lock or a display change.

The six effects that bend your desktop need **Screen Recording**: macOS asks once. Until you allow it, Dusk plays,
which draws over the desktop and needs nothing. By default the desktop stays live while you fold (a playing video
keeps playing); **Still frame** in Settings takes one picture as the fold starts instead. Either way nothing is
saved or sent anywhere: the picture lives in graphics memory for the length of the fold.

With Reduce Motion on, Lidfall plays Dusk instead of the effect you chose.

## With Tidewall

Lidfall is a Tidewall add-on. With [Tidewall](https://tidewall.keshav-madhav.com) installed, Tidewall starts it, shows
all its settings on its own page, and puts its controls in Tidewall's menu (on or off, the effect, Clear when the lid stops,
Preview Effect). Tidewall offers it only on a Mac that has a lid sensor. Lidfall works exactly the same without Tidewall.

## How it stays light

- **At rest:** the agent holds the lid sensor's reports and nothing else. Left alone the sensor reports once a second
  and never on a change, so Lidfall asks the sensor itself for a pace (no polling): every 100 ms while the lid moves,
  its fastest (it refreshes its reading 10 times a second), and slower at rest, as slow as the lid's angle allows: about
  every 275 ms when you work at 115° with the effect starting at 90°. Between readings the picture glides, so motion
  stays smooth. Measured on a 14-inch MacBook Pro (M5 Pro) with the lid resting (a report every 390 ms): about 0.02%
  of a core and 8.4 MB of memory, of which 8.2 MB is what any AppKit app costs on macOS 27.
- **The settings window** is a separate process that exists only while it's open. Its MacBook is drawn by the GPU, a
  few hundredths of a millisecond a frame, and only while the window can be seen.
- **Updates** are checked by a short-lived process of their own, so the agent never loads the network stack.
- **During a fold:** one still at the display's own size makes the first frame match your desktop exactly. Live adds a
  ScreenCaptureKit stream at half size, at most 30 frames a second, only while folding and for a moment after; its
  frames are drawn once the picture is soft enough that half size looks the same, and the overlay itself drops to half
  size then too. Frames go to Metal as IOSurfaces without a copy; the blur is built on the GPU from each new frame.
  Each effect takes 0.15 to 0.9 ms of GPU per frame at the display's full resolution. Frames are drawn only while
  something visibly changes. Measured off screen (`--check folds`): about 170 MB at the peak of a fold, as Activity Monitor
  counts it, of which 74 MB is the GPU context any app gets on its first Metal frame on this Mac, and about 2% of a core
  averaged over a fold at 60 Hz. (The blur chain is built with render passes only: the first blit encoder a process
  uses costs about 60 MB more.)
- **Frame rate:** your display's own when plugged in, 60 Hz on battery, 30 when the Mac runs hot.
- **After a fold:** the window, layer, pictures, stream and Metal are released; memory is back to about 13 MB within
  seconds.

## Build and test

    ./build.sh            # build/Lidfall.app, a development build
    tools/test.sh         # every offline check, on a release build and a development build

The checks (`Lidfall --check <name>`) need nobody at the Mac and show nothing on screen: a pretend lid drives the
state machine, every effect is drawn off screen at the display's size against a 1 ms GPU budget, the first frame is
compared with the desktop bit for bit, a pretend Tidewall talks to a test copy, the panel is drawn off screen in
light and dark, update signatures and the install helper are tried on copies, and the resting agent is measured.
`tools/make-icon.sh` redraws the icon, which is drawn in code (`tools/icon.swift`).

## Credits

Lidfall was inspired by [Foldbook](https://github.com/shivamchopra7/Macbook-Duo-App) by Shivam Chopra. Lidfall is
written from scratch and contains none of Foldbook's code. The lid sensor's identifiers were documented by Sam Henri
Gold's LidAngleSensor.

## Licence

GNU General Public License, version 3. See [LICENSE](LICENSE).
