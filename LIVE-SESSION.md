# Live session 4 (about 2 minutes, only the lid)

What changed since session 3: the live stream runs at 30 frames a second and is captured at the display's point size,
so WindowServer composites less, and Card's blur chain is rebuilt half as often (off screen at 120 Hz: GPU per frame
1.36 → 0.85 ms median, 4.8 → 3.5 ms p90, under load). WindowServer at rest was about 52% on 2026-12-28 while another
session captured video, so it's measured against its own baseline taken just before, on the same Mac.

Best on power, with the Mac quiet (no other session capturing or building: `sysctl -n vm.loadavg` under about 10).
The development build is installed and running fresh (`./build.sh install`, its window closed).

1. Baseline, lid still (20 s): `tools/measure.sh Lidfall 20 rest`. Note WindowServer's mean.
2. Say "Ready", then `tools/measure-folds.sh 60 live-4` (60 s) and fold with Card, live: slowly down to about 30° and
   back; fast down and back; down, a pause halfway for 3 s, then on down and back; a small nudge; two fast folds one
   straight after the other.
3. It prints the agent's CPU (mean and peak) beside WindowServer's and replayd's, the agent's lifetime peak footprint
   and each fold's log line (GPU median, p90). Gates: WindowServer's mean no more than about 10 points over step 1's;
   agent CPU peak under today's 16.5%; peak footprint under 180 MB; GPU p90 under 1 ms on a quiet Mac.

---

# Live session 3 (about 2 minutes, only the lid; superseded by 4)

The fold's memory and CPU were cut and Ghost is new (see the CHANGELOG). Off screen, `--check folds` measures the peak
at 150 MB with the GPU context (223 before). What only the lid can show is the real number, with real capture, on
screen, at 120 Hz. The installed development build is started fresh first (`./build.sh install`, then its window
closed), so the agent's lifetime peak is this session's.

1. Start `tools/measure-folds.sh 60 live-3` (60 s).
2. Fold the lid with Ghost (the command sets it, and Card, the default, back after), live: slowly down to about 30° and back; fast down and back; down, a pause
   halfway for 3 s, then on down and back; a small nudge; then two fast folds one straight after the other.
3. It prints the agent's CPU (mean and peak) beside WindowServer's and replayd's, the agent's lifetime peak footprint
   (vmmap) and each fold's line from ~/Library/Logs/Lidfall.log. Gates: the peak under about 160 MB (live session 2:
   287), the agent's CPU peak below session 2's 16.7% (off screen at 120 Hz a fold now averages about 8%), GPU p90
   under 1 ms (the worst frame is other GPU work landing in ours).

---

# Live session 2 (about 10 minutes, only the lid)

Everything else is proven without hands now: `tools/test.sh` (folds drawn off screen with real numbers, the window in
every state, the sensor's pace) and `Lidfall --check verify` (the menu-bar icon on and off through Accessibility, Esc and
⌃⌥⌘L pressed for real during a fold, a Space change, sleep, the displays sleeping, a display change and the lock
letting go, Try It, Reduce Motion playing Dusk). What only the lid can show, with the installed build running:

1. **Cold start** (2 min). Leave the lid still for a minute, then `$B --check lidlog 40` and close it in one go to about
   45°, hold 3 s, open. Then slowly, then fast, twice each. Gate: about 10 reports a second while it moves (asked of
   the sensor, no polling), a new reading every ~100 ms, and the first change seen within the rest pace (~300 ms).
2. **Real folds, measured** (4 min). `tools/measure.sh Lidfall 60 live-2` (the agent, its window and helpers now
   counted apart) while you fold four times: slow, fast, a pause halfway, a nudge. Then `tail -4 ~/Library/Logs/Lidfall.log`.
   Gates: the agent under about 210 MB at the peak and back to about 15 MB at rest; first frame about 50 ms after
   the fold begins; nothing steps or jumps while the lid moves (by eye: Ghost, then Card).
3. **The lid shut** (2 min). Close the lid fully for 3 s and open it: the overlay is gone and the desktop is as it was.
4. **The window following your lid** (1 min). With Lidfall's window open, move the lid: the MacBook follows it.

---

# The live session (about 50 minutes, with you at the Mac)

Everything that could be built and proven offline is done: `tools/test.sh` passes on the release and development
builds. What's left needs the lid moved, Screen Recording granted, overlays on the real screen, or GitHub. Each step
says what you do, what we measure and the gate it must pass. B is `build/Lidfall.app/Contents/MacOS/Lidfall`.
Each step that needs your hands is asked for when we reach it; nothing waits on this file being read.

## 0. Setup (3 min)

1. Pause Foldbook for the session (its menu, or quit it), so two overlays never stack. We put it back at the end.
2. `./build.sh install` (a development build into ~/Applications), then quit it from its panel so the probes run alone.
3. `defaults write app.lidfall stats -bool YES` (every fold appends a line to ~/Library/Logs/Lidfall.log).

## 1. Phase 0 probes (10 min)

1. **Sensor while moving** (2 min). `$B --check lidlog 20`, and you close the lid part way and open it, slow then fast,
   a few times. Gate: reports at 60 a second or more while moving ("pushes"). If it says "heartbeat", Lidfall polls
   at 10 Hz at rest and 60 while moving, by itself, and remembers it.
2. **Grant Screen Recording** (2 min). Open Lidfall, choose Ghost, press Allow… in the panel, and switch Lidfall on in
   System Settings. It's keyed to the identifier `app.lidfall`, so it survives rebuilds and updates.
3. **One-shot capture** (2 min). `$B --check stills 20`. Gates: p95 at most 80 ms; replayd's CPU for 20 pictures noted;
   memory back after.
4. **Stream start** (1 min). `$B --check stream 4`. Note the time to the first frame and that the half-size switch
   arrives.
5. **Foldbook baseline, same harness** (3 min). Resume Foldbook; `tools/measure.sh MacbookDuo 30 foldbook` while
   you fold four times; pause Foldbook again.

## 2. Phase 1 and 2 gates on the real screen (15 min)

Open Lidfall. For each effect (Ghost, Hinge, Card, Roll, Fold, Drain, Dusk), live desktop first:

1. `tools/measure.sh Lidfall 25 <effect>-live` while you fold three times: down slowly, hold 3 s, open; down fast to
   about 30°, open; down, pause halfway, carry on.
2. Read the last lines of ~/Library/Logs/Lidfall.log: first frame after the fold began, frames, GPU median and worst.

Gates: first overlay frame at most 120 ms after the fold begins; GPU at most 1 ms a frame; Lidfall at most 4% of a
core at 60 Hz; WindowServer at most +10 points at 60 Hz (live costs more: note how much); the overlay appears with no
visible change (exact passthrough) and the screen is black just before it shuts; holding still clears it after 2 s.

Then Ghost and Fold again with More ▸ Desktop ▸ Still frame (lighter): replayd should show one burst per fold.

And: Esc and ⌃⌥⌘L stop a fold; a Space change, the lock and closing the lid fully let go; on battery it runs at 60 Hz
(the log says the rate); Reduce Motion plays Dusk; Try It plays one fold.

## 3. Memory after folds and leaks (5 min)

1. Note Lidfall's memory in Activity Monitor armed, then fold ten times, wait 5 s: gate 15.5 MB or less.
2. `leaks Lidfall` after 50 folds (Try It in a loop: `for i in $(seq 50); do osascript -e 'tell application id "app.lidfall" to activate'; …`, or just fold by hand while we talk). Gate: no leaks.

## 4. The panel and standalone (7 min)

1. Open from Finder and Spotlight: the panel drops at the top right; the MacBook preview loops the effect on your
   wallpaper, a hover previews another, dragging moves its lid, "Your lid" follows the real lid; light and dark; Esc and a click outside close it, and its process is gone (`pgrep -fl -- --panel`).
2. First run: with Lidfall's settings reset (`defaults delete app.lidfall`), Dusk plays before Screen Recording is
   allowed.
3. Menu bar icon on, then off; Open at login on (System Settings ▸ General ▸ Login Items shows it), then off.
4. Power off with no icon and no Tidewall: closing the panel quits Lidfall.
5. Whether "opened by you" is told apart from a background launch (Tidewall's start, the login item): it should show
   the panel only when you open it.

## 5. Tidewall (8 min)

On the `lidfall-addon` branch in ~/Repositories/driftland-lidfall (worktree):

1. Quit the running Tidewall. `tools/dev-build.sh`, then `tools/addon-test.sh` (the contract with the pretend add-on).
2. `./tidewall --ui-only --themes "$PWD/themes" --page addons`: Lidfall is in the catalogue with its icon, preview and
   disclosure; Get is offered (this Mac has a lid sensor).
3. With Lidfall installed: its page, its menu section (on or off, Effect, Clear when still, Open Lidfall, Try It),
   "Tidewall only" hides Lidfall's own icon and "Both icons" shows it.
4. Start your own Tidewall again.

## 6. GitHub and the release (5 min, only when you say so)

1. Create the public repo `Keshav-Madhav/lidfall` and push main.
2. `tools/release-local.sh 1.0.0`: tests, zip, signed update.json (the key is in ~/.config/lidfall), release.
3. Put the website up (site/, the family's GitHub Pages setup) and fill the catalogue's `size` with the real zip size.
4. A Tidewall release with the catalogue entry, when you're ready (not before Lidfall's own release exists).

At the end: resume Foldbook, or leave it paused if Lidfall replaces it.
