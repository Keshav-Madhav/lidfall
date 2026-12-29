import AppKit
import ScreenCaptureKit
import ServiceManagement

/// The resident process. At rest it holds the lid sensor's pushed reports and Tidewall's notices, and nothing else: no
/// timer, no Metal, no window, no capture. When the lid starts down it makes the renderer ready; when a fold begins it
/// takes the desktop's picture (a live stream, or one still), puts the overlay up and draws on display ticks while
/// anything moves; when the lid rests it clears, closes the window, stops the stream a second later and lets Metal go
/// a few seconds after that. Settings are written here only (the panel and Tidewall send `set`).
final class Agent: NSObject, NSApplicationDelegate {
    private let settings = Settings.shared
    private let addon = Addon()
    private let fold = Fold()
    private let hotkeys = Hotkeys()
    private var sensor: LidSensor?
    private var renderer: Renderer?
    private var show: Show?
    private var capture: PictureSource?
    private var display: (id: CGDirectDisplayID, sc: SCDisplay, at: Double)?
    private var deadline: Timer?, linger: Timer?, cool: Timer?, trying: Timer?, updateTimer: Timer?
    private var item: NSStatusItem?
    private var iconShown = false
    private var panel: Process?
    /// Tidewall's live preview of Lidfall, a process of its own while Tidewall's page shows it (Embed.swift).
    private var embed: (process: Process, socket: String)?
    private var updating: Process?
    private var letGo: [(NotificationCenter, NSObjectProtocol)] = []
    private var askedTidewall = false
    private var poke: [DispatchSourceSignal] = []
    /// The last live frame, for a fold that reuses a lingering stream (an unchanged desktop sends no new frame).
    private var lastPicture: Picture?
    private var triggerAt = 0.0
    private(set) var lastFold = ""

    /// A test copy draws nothing: it reads the real sensor (passively) and runs the state machine, and only says what it
    /// would show (--check addon, resident, panel). `-inert YES` makes any copy like that. With `-testDraw YES` a test
    /// copy draws for real, but into an overlay far outside every display that never becomes visible (--check folds):
    /// its pictures come from a pretend stream (`-testPictures synthetic`, the default, needs no permission) or from
    /// ScreenCaptureKit (`-testPictures screen`), and it never registers Esc or ⌃⌥⌘L unless `-testKeys YES`.
    static let testDraw = Addon.isTestCopy && UserDefaults.standard.bool(forKey: "testDraw")
    static let pretendPictures = testDraw && UserDefaults.standard.string(forKey: "testPictures") != "screen"
    let inert = (Addon.isTestCopy && !Agent.testDraw) || UserDefaults.standard.bool(forKey: "inert")
    static var now: Double { CACurrentMediaTime() }
    /// (a test copy that plays its folds itself, --check folds and foldprobe: the real lid, wherever it is, never starts
    /// one. With the lid resting at 87°, under the start angle, it started a second fold after every Try It.)
    static let ignoreLid = Addon.isTestCopy && UserDefaults.standard.bool(forKey: "ignoreLid")
    /// (--check folds) a test copy that keeps its fold through a Space change: whoever uses this Mac may switch Spaces
    /// while the check runs, and that must not cut a measured fold short. Never in a real copy.
    static let ignoreSpaces = Addon.isTestCopy && UserDefaults.standard.bool(forKey: "ignoreSpaces")
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || (Addon.isTestCopy && UserDefaults.standard.bool(forKey: "testReduceMotion")) }
    private var log: (String) -> Void { Addon.log }

    // MARK: launch

    func applicationWillFinishLaunching(_ n: Notification) {
        let e = NSAppleEventManager.shared().currentAppleEvent
        if e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem { launch = .atLogin }
    }

    /// Who started this copy: you (Finder, the Dock, Spotlight, Launchpad), which makes it the active app as it starts
    /// (the app you clicked in yields to it); or something starting it out of sight, which doesn't (Tidewall opens
    /// add-ons without activating them, the login item says so in its open event, an update's relaunch says so in its
    /// arguments). Only you get the settings window. A script asks for it outright: `open Lidfall.app --args
    /// -showSettings YES` (build.sh install does). (1.0 looked at which app was in front 0.3 s after launch, which a
    /// script-run `open` never satisfies: that's how the live session's first open showed nothing. The open event can't
    /// tell either: it's identical both ways, and its sender is the app itself.)
    enum Launch: String { case byYou = "by you", atLogin = "at login", afterUpdate = "after an update", outOfSight = "out of sight" }
    private(set) var launch = Launch.outOfSight
    private var launchDecided = false

    private func decideLaunch(_ then: @escaping (Launch) -> Void) {
        if CommandLine.arguments.contains("--updated-from") { launch = .afterUpdate }
        if UserDefaults.standard.bool(forKey: "showSettings") { launch = .byYou }
        if launch != .outOfSight || NSApp.isActive {
            if launch == .outOfSight { launch = .byYou }
            return then(launch)
        }
        // not active yet: an open by you activates it in a moment (2 s is generous even on a loaded Mac)
        var token: NSObjectProtocol?
        let decide: (Launch) -> Void = { [weak self] l in
            guard let self, !self.launchDecided else { return }
            self.launchDecided = true
            if let token { NotificationCenter.default.removeObserver(token) }
            self.launch = l
            then(l)
        }
        token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in decide(.byYou) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { decide(.outOfSight) }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        addon.onGoverned = { [weak self] _ in self?.syncIcon() }
        addon.onOpen = { [weak self] anchor in
            self?.askedTidewall = false
            self?.openPanel(from: anchor)
        }
        addon.onAction = { [weak self] a in self?.act(a) }
        addon.onPreview = { [weak self] socket in self?.preview(socket) }
        addon.panelExtras = { [weak self] in self?.panelExtras() ?? [:] }
        let resume = UserDefaults.standard.string(forKey: "resumeTidewall")?.split(separator: ":")
        addon.start(following: resume.flatMap { r in r.first.flatMap { Int32($0) }.map { ($0, r.count > 1 ? String(r[1]) : nil) } })
        settings.onChange.append { [weak self] key in self?.changed(key) }
        settings.watchOthers()
        fold.onEvent = { [weak self] e in self?.event(e) }
        hotkeys.onPress = { [weak self] in self?.log("[fold] let go: a key"); self?.fold.stop(at: Agent.now) }
        // quit by a signal (the updater, `kill`): through terminate, so the sensor's pace is set back on the way out
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let p = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            p.setEventHandler { NSApp.terminate(nil) }
            p.resume()
            poke.append(p)
        }
        syncRules()
        syncPower()
        syncIcon()
        startUpdates()
        warmShaderCache()
        if Addon.isTestCopy {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(testEvent(_:)), name: .init("app.lidfall.test"), object: nil,
                                                                suspensionBehavior: .deliverImmediately)
        }
        if Addon.isTestCopy {                       // (--check addon: SIGUSR1 stands in for opening it again, SIGUSR2 for a fold's work)
            for (sig, act) in [(SIGUSR1, { [weak self] in self?.reopen() }), (SIGUSR2, { [weak self] in self?.pretendFold() })] as [(Int32, () -> Void)] {
                signal(sig, SIG_IGN)
                let p = DispatchSource.makeSignalSource(signal: sig, queue: .main)
                p.setEventHandler(handler: act)
                p.resume()
                poke.append(p)
            }
        }
        // opened by you (or the very first time): the settings window. Tidewall, the login item and an update's relaunch
        // start it out of sight.
        let first = !settings.store.bool(forKey: "launchedBefore")
        settings.store.set(true, forKey: "launchedBefore")
        decideLaunch { [weak self] launch in
            guard let self else { return }
            self.log("[agent] started \(launch.rawValue)\(first ? ", the first time" : "")")
            if launch == .byYou || (first && launch != .afterUpdate) {
                if Addon.isTestCopy { self.log("[agent] would show its settings") } else { self.openPanel(from: nil) }
            } else if !self.settings.enabled && launch != .byYou { self.offMeansGone() }
        }
        if !Addon.isTestCopy { DispatchQueue.main.async { Update.cameUp() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { malloc_zone_pressure_relief(nil, 0) }   // (launch's freed pages back to the system)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen()
        return false
    }

    func applicationWillTerminate(_ n: Notification) {
        if show != nil { fold.stop(at: Agent.now) }
        stopStream()
        sensor?.close()
    }

    // MARK: settings

    private func changed(_ key: String) {
        switch key {
        case "enabled": syncPower(); syncIcon()
        case "menuBarIcon": syncIcon()
        case "startAngle", "clearWhenStill", "stillDelay": syncRules()
        case "softness", "shadow", "strength": show?.look = .current; show?.wake()
        case "autoUpdate": if settings.autoUpdate { spawnUpdate(manual: false) }
        default: break
        }
    }

    private func syncRules() {
        fold.rules.startAngle = settings.startAngle
        fold.rules.clearWhenStill = settings.clearWhenStill
        fold.rules.stillDelay = settings.stillDelay
        schedule()                                              // (the display's size is read when a fold begins, not at rest)
    }

    /// On: the sensor opens and the fold is armed. Off: the sensor closes; nothing runs.
    private func syncPower() {
        if settings.enabled && LidSensor.present() {
            if sensor == nil {
                // (a test copy listens only, unless asked: it must never change the real Lidfall's pace)
                let s = LidSensor(passive: Addon.isTestCopy && !UserDefaults.standard.bool(forKey: "sensorWrites"))
                s.onReading = { [weak self] r in self?.reading(r) }
                sensor = s
                settings.store.removeObject(forKey: "sensorCadence")          // (1.0's polling verdict: nothing polls now)
            }
            if sensor?.open() == true {
                fold.arm(at: Agent.now)
                sensor?.want(LidSensor.fastest)                                // (until it has rested a moment)
                log("[fold] armed")
            }
        } else {
            fold.disarm(at: Agent.now)
            sensor?.close()
            sensor = nil
            log("[fold] off")
        }
    }

    // MARK: the lid

    private func reading(_ r: Reading) {
        guard trying == nil else { return }                     // (Try It drives the fold meanwhile)
        if Agent.ignoreLid { return }
        feed(r)
    }

    private func feed(_ r: Reading) {
        fold.read(r)
        pace(r)
        if fold.phase == .armed, let rest = fold.rest, Agent.startsDown(r.angle, rest: rest, start: settings.startAngle, jitter: fold.rules.hysteresis) { warm() }
        show?.wake()
        schedule()
    }

    /// How often the sensor reports. As often as it can (100 ms) while the lid moves, a fold shows, Try It plays or the
    /// settings window is open; at rest, often enough that the first report after the lid starts down arrives about as
    /// it reaches the start angle, closed at a brisk 80° a second, and no more: 3 to 7 a second at a usual working angle
    /// (1.0 polled 10 a second). A report that comes a little late costs nothing visible: the picture glides from where
    /// it was (LidTrack).
    private func pace(_ r: Reading) {
        guard let s = sensor else { return }
        if abs(r.angle - (paceAngle ?? r.angle)) >= 1 { lastChange = r.time }
        paceAngle = r.angle
        let busy = fold.phase != .armed || trying != nil || panel != nil || embed != nil || r.time - lastChange < 1.2
        s.want(busy ? LidSensor.fastest : Agent.restInterval(rest: fold.rest ?? r.angle, start: settings.startAngle))
    }
    private var paceAngle: Double?, lastChange = 0.0

    static func restInterval(rest: Double, start: Double) -> Double {
        min(0.5, max(LidSensor.fastest, (rest - start - 3) / 80))
    }

    /// Whether a reading says the lid has started down, toward a fold (warm Metal now): it has dropped from where it rests
    /// by the sensor's jitter or more, and it's near enough the start angle. (A drop of 1° was enough before 1.0.1: a lid
    /// resting on a degree's edge reads 1° lower every few seconds, and each reading warmed Metal again, so after a fold
    /// it kept Metal, some 25 MB, for as long as the lid stayed there. The fold machine itself takes such a change as
    /// jitter, never motion; a fold starts at 3°.)
    static func startsDown(_ angle: Double, rest: Double, start: Double, jitter: Double) -> Bool {
        angle <= rest - jitter && angle < start + 25
    }

    /// The lid has started down: get the renderer (and the display, for a picture) ready before a fold can begin.
    private func warm() {
        cool?.invalidate()
        cool = nil
        if inert { return }
        if renderer == nil {
            let c = Trace.cpu
            renderer = try? Renderer()
            if Trace.on { log(String(format: "[trace] warm: Metal made in %.1f ms of CPU", (Trace.cpu - c) * 1000)) }
        }
        renderer?.prepare(Agent.reduceMotion ? .dusk : settings.effect)
        if settings.effect.needsDesktop, BuiltIn.permitted, let id = BuiltIn.displayID, display == nil || Agent.now - display!.at > 30 {
            Capture.display(id) { [weak self] d, _ in if let d { self?.display = (id, d, Agent.now) } }
        }
        scheduleCool(6)
    }

    /// Lets Metal and the cached display go once nothing has needed them for a while.
    private func scheduleCool(_ seconds: Double) {
        cool?.invalidate()
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, self.show == nil, self.fold.phase == .armed || self.fold.phase == .off else { return }
            (self.renderer, self.display) = (nil, nil)
            self.stopStream()
            malloc_zone_pressure_relief(nil, 0)
            self.log("[fold] resting: Metal released")
            Trace.mark("Metal released")
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        cool = t
    }

    /// The state machine's timers: one at a time, only while a fold needs one.
    private func schedule() {
        deadline?.invalidate()
        deadline = nil
        guard let d = fold.deadline else { return }
        let t = Timer(timeInterval: max(0.001, d - Agent.now + 0.002), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.fold.tick(Agent.now)
            self.show?.wake()
            self.schedule()
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        deadline = t
    }

    private func event(_ e: Fold.Event) {
        switch e {
        case .begin: begin()
        case .clear: log("[fold] clears"); show?.wake()
        case .end(let failOpen):
            end(failOpen: failOpen)
            if failOpen, let t = trying {                  // (Esc during Try It stops Try It too, not just its fold)
                t.invalidate()
                trying = nil
                log("[try] stopped")
            }
        }
        schedule()
    }

    // MARK: a fold

    private func begin() {
        cool?.invalidate()
        triggerAt = Agent.now
        Trace.start("fold begins\(renderer == nil ? " (no Metal yet)" : "")")
        log(String(format: "[fold] begins at %.0f°, from %.0f°", fold.angle ?? 0, fold.reference))
        if inert { return fold.ready(at: Agent.now) }
        guard let id = BuiltIn.displayID, let screen = NSScreen.screens.first(where: { $0.displayID == id }) else {
            log("[fold] the built-in display is off or mirrored: nothing to show")
            return fold.stop(at: Agent.now)
        }
        var effect = settings.effect
        if Agent.reduceMotion { effect = .dusk }
        if effect.needsDesktop && !BuiltIn.permitted && !Agent.pretendPictures { effect = .dusk }   // no Screen Recording yet: Dusk needs none
        guard let r = renderer ?? (try? Renderer()) else { return fold.stop(at: Agent.now) }
        renderer = r
        Trace.mark("renderer ready")
        let native = BuiltIn.pixels(id), rate = Pace.rate(screen, matchDisplay: settings.matchDisplay)
        fold.rules.visible = 0.25 / Double(native.height)
        if !Addon.isTestCopy || UserDefaults.standard.bool(forKey: "testKeys") {
            let ok = hotkeys.register()
            if Addon.isTestCopy { log(ok ? "[keys] Esc and ⌃⌥⌘L registered" : "[keys] couldn't register Esc and ⌃⌥⌘L") }
        }
        watchForLetGo()
        func open(_ e: Effect, _ cs: CGColorSpace?) -> Show? {
            guard let s = Show(effect: e, renderer: r, screen: screen, native: native, colorSpace: cs, rate: rate) else { return nil }
            s.visual = { [weak self] t in self?.fold.visual(at: t) ?? Visual() }
            show = s
            return s
        }
        func dusk() {
            guard fold.phase == .starting else { return }
            show?.close()
            stopStream()
            open(.dusk, nil)?.orderIn()
            fold.ready(at: Agent.now)
            show?.wake()
        }
        if !(effect.needsDesktop && settings.capture == .live) { stopStream() }   // (a stream lingering from a live fold)
        if !effect.needsDesktop { return dusk() }
        // Both ways start with one still at the display's own size, taken before the overlay exists (nothing to leave
        // out, and about 45 ms, sooner than a stream's first frame): the overlay's first frame is the desktop exactly.
        // Live then adds a stream at half size, whose frames are drawn once the picture is soft enough that half looks
        // the same; until then, and whenever it's sharp again, the still is drawn.
        let live = settings.capture == .live
        func up(_ sample: CMSampleBuffer?) {
            guard fold.phase == .starting else { return }
            Trace.mark("still came")
            guard let sample, let pic = Picture(sample, renderer: r), let s = open(effect, pic.colorSpace) else { return dusk() }
            Trace.mark("overlay made")
            s.setStill(pic)
            s.orderIn()
            Trace.mark("overlay ordered in")
            fold.ready(at: Agent.now)
            s.wake()
            if live { stream(id, native: native, fps: Capture.liveRate) }
            Trace.mark("stream asked for")
        }
        if Agent.pretendPictures { return up(PretendCapture.still(native: native)) }
        withDisplay(id) { d in
            guard let d else { return dusk() }
            Capture.still(display: d, native: native) { sample in up(sample) }      // (a moment's capture: holding self is fine)
        }
    }

    /// The live stream for a fold whose overlay is up: half size, at most 30 frames a second (Capture.liveRate; the
    /// overlay still draws at the display's), leaving all of Lidfall out. A stream lingering from a fold a
    /// moment ago is reused as it is.
    private func stream(_ id: CGDirectDisplayID, native: CGSize, fps: Int) {
        if let c = capture, c.running, c.excludesApp {
            linger?.invalidate()
            if let last = lastPicture { show?.setLive(last) }
            return
        }
        stopStream()
        if Agent.pretendPictures {
            let c = PretendCapture(native: native)
            c.onFrame = { [weak self] sample in self?.frame(sample) }
            capture = c
            c.start(scale: 0.5, fps: fps)
            return
        }
        Capture.display(id) { d, content in
            Trace.mark("stream: shareable content came")
            guard self.show != nil, self.fold.phase == .showing else { return }
            guard let d, let content else { return self.log("[capture] no display: the still stays") }
            let me = content.applications.first { $0.processID == getpid() }
            let mine = content.windows.filter { $0.owningApplication?.processID == getpid() }
            let c = Capture(display: d, native: native)
            c.onFrame = { sample in self.frame(sample) }          // (the agent lives as long as the process)
            self.capture = c
            c.start(excluding: me, windows: mine, scale: 0.5, fps: fps) { error in
                Trace.mark("stream started")
                if let error { self.log("[capture] the stream didn't start: \(error)") }
            }
        }
    }

    /// Stops the live stream and lets go of every frame of it. (A fold that fell back to Dusk once left the last
    /// full-size frame held for good: 23 MB at rest in the live session.)
    private func stopStream() {
        linger?.invalidate()
        linger = nil
        capture?.stop()
        capture = nil
        lastPicture = nil
        renderer?.flush()
    }

    private func withDisplay(_ id: CGDirectDisplayID, _ done: @escaping (SCDisplay?) -> Void) {
        if let d = display, d.id == id { return done(d.sc) }
        Capture.display(id) { [weak self] d, _ in
            if let d { self?.display = (id, d, Agent.now) }
            done(d)
        }
    }

    private func frame(_ sample: CMSampleBuffer) {
        guard let s = show, let r = renderer, let pic = Picture(sample, renderer: r) else { return }
        if lastPicture == nil { Trace.mark("first live frame") }
        lastPicture = pic
        s.setLive(pic)
    }

    private func end(failOpen: Bool) {
        hotkeys.unregister()
        stopWatching()
        if let s = show {
            record(s)
            Trace.summary()
            if Trace.on { log("[trace] " + s.gpuTrace.replacingOccurrences(of: "\n", with: "\n[trace] ")) }
            s.close()
            show = nil
            Trace.mark("overlay closed")
        }
        log("[fold] ends\(failOpen ? " (let go)" : "")")
        // the stream stops a moment after the lid rests (it rested as the clear began), or at once if let go
        linger?.invalidate()
        if failOpen || capture?.running != true { stopStream() }
        else {
            let t = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in
                guard let self, self.show == nil else { return }
                self.stopStream()
            }
            RunLoop.main.add(t, forMode: .common)
            linger = t
        }
        scheduleCool(4)
        updateIfAway()
    }

    /// Esc, a Space change, sleep, the lock, a display change: let go at once.
    private func watchForLetGo() {
        guard letGo.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter, nc = NotificationCenter.default, dc = DistributedNotificationCenter.default()
        let stop: (Notification) -> Void = { [weak self] n in
            if Agent.ignoreSpaces && n.name == NSWorkspace.activeSpaceDidChangeNotification { self?.log("[fold] a Space change, kept (test copy)"); return }
            if self?.show != nil { self?.log("[fold] let go: \(n.name.rawValue)") }
            self?.fold.stop(at: Agent.now)
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            letGo.append((ws, ws.addObserver(forName: name, object: nil, queue: .main, using: stop)))
        }
        letGo.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: stop)))
        letGo.append((dc, dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: stop)))
        lockStop = stop
    }
    /// (--check verify) the lock observer, while a fold watches for one: a test can't lock the screen, and posting the
    /// system's lock notice would reach every app, so it fires this, the observer registered for it.
    private var lockStop: ((Notification) -> Void)?

    /// --check verify: the system events that let go of a fold, delivered to this copy the way the system delivers
    /// them (the Space change, sleep, the displays sleeping and a display change through the very centres the observers
    /// sit on; the lock through its registered observer).
    @objc private func testEvent(_ n: Notification) {
        guard Addon.isTestCopy, n.userInfo?["id"] as? String == Addon.id, let e = n.userInfo?["event"] as? String else { return }
        log("[test] \(e)")
        let ws = NSWorkspace.shared.notificationCenter
        switch e {
        case "space": ws.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        case "sleep": ws.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        case "displaysleep": ws.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
        case "screens": NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        case "lock": if let f = lockStop { f(Notification(name: .init("com.apple.screenIsLocked"))) } else { log("[test] no lock observer: no fold is watching") }
        default: break
        }
    }

    private func stopWatching() {
        letGo.forEach { $0.0.removeObserver($0.1) }
        letGo = []
        lockStop = nil
    }

    /// What the fold cost, for `-stats YES` (~/Library/Logs/Lidfall.log) and the panel.
    private func record(_ s: Show) {
        let gpu = s.stats.gpu.sorted()
        let first = s.stats.firstFrameAt.map { String(format: "%.0f ms", ($0 - triggerAt) * 1000) } ?? "none"
        // (the worst frame is nearly always another app's or WindowServer's GPU work landing inside ours: it falls on
        // ordinary frames at random, 5 to 15 ms, while the same kind of frame takes about 0.1 ms; the 90th percentile
        // says more about our own cost)
        lastFold = String(format: "%@, %@, %d Hz: first frame %@ after the fold began, %d frames, %d pictures, GPU %.2f ms median, %.2f ms p90, %.2f ms worst, %.1f s",
                          s.effect.rawValue, s.effect.needsDesktop ? settings.capture.rawValue.lowercased() : "no picture", s.rate, first, s.stats.frames,
                          s.stats.pictures, gpu.isEmpty ? 0 : gpu[gpu.count / 2], gpu.isEmpty ? 0 : gpu[gpu.count * 9 / 10], gpu.last ?? 0, Agent.now - s.began)
        log("[fold] " + lastFold)
        if Addon.isTestCopy { log(String(format: "[fold] memory: peak %.0f MB footprint, %.0f MB of it graphics; %d drawables, %@ px wide", s.stats.peak, s.stats.peakGraphics, s.stats.drawables.count,
                                         s.stats.widths.sorted().map(String.init).joined(separator: " and "))) }
        guard UserDefaults.standard.bool(forKey: "stats") else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Lidfall.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data((ISO8601DateFormatter().string(from: Date()) + " " + lastFold + "\n").utf8))
            try? h.close()
        }
    }

    /// For --check resident: what a fold does to the process, as a real one does it: Metal made, a native-size picture
    /// on an IOSurface, the blur chain, an overlay window with its CAMetalLayer and two drawables (far outside every
    /// display, never ordered in), 120 frames into them, then all of it let go. Nothing is shown or captured.
    private func pretendFold() {
        guard Addon.isTestCopy else { return }
        log("[fold] pretend fold: drawing off screen")
        let w0 = 3024, h0 = 1964, native = CGSize(width: w0, height: h0)
        guard let r = try? Renderer(), let pb = Desktop.pixelBuffer(width: w0, height: h0), let (src, keep) = r.texture(pb),
              let chain = r.makeChain(width: w0, height: h0) else { return log("[fold] pretend fold failed") }
        renderer = r
        let w = NSPanel(contentRect: NSRect(x: -20000, y: -20000, width: 1512, height: 982), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let l = CAMetalLayer()
        (l.device, l.pixelFormat, l.framebufferOnly, l.maximumDrawableCount, l.drawableSize) = (r.device, Renderer.format, true, 2, native)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 1512, height: 982))
        v.wantsLayer = true
        v.layer = l
        w.contentView = v
        var drawn = 0
        for i in 0..<120 {
            autoreleasepool {
                guard let d = l.nextDrawable(), let b = r.queue.makeCommandBuffer() else { return }
                if i == 0 { r.buildChain(from: src, into: chain, b) }
                r.encode(.ghost, Uniforms.make(.settled(Double(i) / 120), look: .current, size: native, src: native, levels: chain.mipmapLevelCount),
                         src: src, chain: chain, into: d.texture, b)
                b.present(d)
                b.commit()
                b.waitUntilCompleted()
                drawn += 1
            }
        }
        _ = keep
        w.contentView = nil
        w.close()
        log("[fold] pretend fold drawn (\(drawn) frames)")
        scheduleCool(UserDefaults.standard.double(forKey: "coolAfter") > 0 ? UserDefaults.standard.double(forKey: "coolAfter") : 4)
    }

    // MARK: Try It

    /// Plays one fold on the built-in display with a pretend lid: down to 28° over a second, a moment there, and back.
    private func tryIt() {
        // (a Mac with no lid sensor never arms, but Try It needs none: the fold machine is armed for this one play)
        let armedForTry = fold.phase == .off && settings.enabled && !LidSensor.present() && trying == nil
        if armedForTry { fold.arm(at: Agent.now) }
        guard fold.phase == .armed, trying == nil else { return log("[try] not now (\(fold.phase.rawValue))") }
        let top = max(fold.angle ?? 110, settings.startAngle + 8), t0 = Agent.now
        log("[try] plays from \(Int(top))°")
        fold.read(Reading(time: t0, angle: top))
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = Agent.now - t0
            func ease(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
            let a = t < 1.0 ? top - (top - 28) * ease(t / 1.0) : t < 2.2 ? 28 : top - (top - 28) * (1 - ease((t - 2.2) / 0.8))
            self.fold.read(Reading(time: Agent.now, angle: a.rounded()))
            self.show?.wake()
            self.schedule()
            if t > 3.0 && self.fold.phase == .armed {
                timer.invalidate()
                self.trying = nil
                if armedForTry { self.fold.disarm(at: Agent.now) }
                self.log("[try] done")
            } else if t > 6 {                                       // (never hold the real lid off for long)
                timer.invalidate()
                self.trying = nil
                self.fold.stop(at: Agent.now)
                if armedForTry { self.fold.disarm(at: Agent.now) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        trying = t
    }

    // MARK: actions (Tidewall's and the panel's)

    private func act(_ a: String) {
        switch a {
        case "try": tryIt()
        case "checkUpdate": spawnUpdate(manual: true)
        case "restartToUpdate": if !Update.install() { spawnUpdate(manual: true) }
        case "quit": NSApp.terminate(nil)
        case "hello": addon.postPanel()
        case "open": openPanel(from: nil)
        case "loginOn", "loginOff":
            guard !Addon.isTestCopy else { return log("[login] would turn \(a == "loginOn" ? "on" : "off")") }
            if a == "loginOn" { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
            addon.postPanel()
        default: break
        }
    }

    /// What only the agent knows, for the panel.
    private func panelExtras() -> [String: Any] {
        var o: [String: Any] = ["permitted": BuiltIn.permitted, "sensor": LidSensor.present(), "tidewall": addon.tidewall != 0 ? (addon.mode ?? "both") : "none",
                                "update": Update.outcome, "lastFold": lastFold, "testCopy": Addon.isTestCopy,
                                "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion]
        if !Addon.isTestCopy { o["login"] = SMAppService.mainApp.status == .enabled }
        if let a = fold.angle { o["angle"] = a }
        return o
    }

    // MARK: the panel (a process of its own, there only while it's open)

    /// Opened again (Finder, Spotlight) while it runs: the panel, from the icon; while Tidewall's menu carries it, from
    /// Tidewall's button (asked for, answered with `open`), or after 1 s without an answer at the top right.
    private func reopen() {
        if iconShown, let b = item?.button, let w = b.window { return openPanel(from: w.convertToScreen(b.frame), icon: true) }
        guard addon.governed else { return openPanel(from: nil) }
        askedTidewall = true
        addon.request("openPanel")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.askedTidewall else { return }
            self.askedTidewall = false
            self.openPanel(from: nil)
        }
    }

    private func openPanel(from anchor: CGRect?, icon: Bool = false) {
        if let p = panel, p.isRunning {
            // already open: to the front (from macOS 14 an app comes forward only when the active one yields to it, and
            // Lidfall is active just now if you opened it)
            log("[panel] already open: to the front")
            if let app = NSRunningApplication(processIdentifier: p.processIdentifier) { NSApp.yieldActivation(to: app) }
            DistributedNotificationCenter.default().postNotificationName(Addon.Name.panelAction, object: nil, userInfo: ["id": Addon.id, "action": "front"],
                                                                         deliverImmediately: true)
            return
        }
        let where_ = anchor.map { String(format: "under %.0f,%.0f,%.0f,%.0f%@", $0.minX, $0.minY, $0.width, $0.height, icon ? " from its icon" : "") } ?? "at the top right"
        log("[panel] opens \(where_)")
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        var args = ["--panel"]
        if let a = anchor { args += ["-anchor", "\(a.minX),\(a.minY),\(a.width),\(a.height)"] }
        if Addon.isTestCopy { args += ["-addonID", Addon.id, "-offscreen", "YES"] }
        if UserDefaults.standard.bool(forKey: "offscreen") { args += ["-offscreen", "YES"] }
        p.arguments = args
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.panel = nil
                self.addon.panelOpen = self.embed != nil
                self.log("[panel] closed")
                if !self.settings.bool("governedNoteSeen") && self.addon.governed { self.settings.set("governedNoteSeen", true) }
                if !self.settings.bool("closeNoteSeen") { self.settings.note("closeNoteSeen", true) }   // (the sidebar's "keeps running" note: said once; quietly, so no state goes out as the window closes)
                self.offMeansGone()
            }
        }
        do { try p.run() } catch { return log("[panel] couldn't start: \(error)") }
        panel = p
        addon.panelOpen = true
        sensor?.want(LidSensor.fastest)                   // (the window shows the lid live)
    }

    /// Tidewall's page shows Lidfall's live preview (at `socket`), or stopped showing it (nil): the embed process is
    /// started or ended. It ends by itself too, when Tidewall closes the socket.
    private func preview(_ socket: String?) {
        if let e = embed, e.socket != socket { e.process.terminate(); embed = nil }
        guard let socket, embed == nil else { return }
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--embed", socket] + (Addon.isTestCopy ? ["-addonID", Addon.id] : []) + (UserDefaults.standard.bool(forKey: "offscreen") ? ["-offscreen", "YES"] : [])
        p.terminationHandler = { [weak self, weak p] _ in
            DispatchQueue.main.async {
                guard let self, self.embed?.process === p else { return }
                self.embed = nil
                self.addon.panelOpen = self.panel != nil
                self.log("[embed] ended")
            }
        }
        do { try p.run() } catch { return log("[embed] couldn't start: \(error)") }
        embed = (p, socket)
        addon.panelOpen = true
        sensor?.want(LidSensor.fastest)                   // (the preview follows the lid, as the window's does)
        log("[embed] started for Tidewall's page")
    }

    /// Standalone with the power off and no icon, nothing needs Lidfall running: it quits once the panel closes.
    private func offMeansGone() {
        guard !settings.enabled, addon.tidewall == 0, !iconShown, panel == nil, !Addon.isTestCopy || UserDefaults.standard.bool(forKey: "offMeansGone") else { return }
        log("[agent] off, alone, no icon: quits")
        NSApp.terminate(nil)
    }

    // MARK: the menu-bar icon (optional)

    /// Shown when you ask for it (Menu bar icon) and Tidewall's menu doesn't carry Lidfall, or when Tidewall is set to
    /// "Both icons". A test copy only says so.
    private func syncIcon() {
        let want = addon.mode == "both" || (!addon.governed && addon.mode != "tidewall" && settings.menuBarIcon)
        item?.button?.appearsDisabled = !settings.enabled       // (dimmed while off: turning it off with the icon showing didn't)
        guard want != iconShown else { return }
        iconShown = want
        if Addon.isTestCopy && !UserDefaults.standard.bool(forKey: "testIcon") { return log("[icon] \(want ? "shown" : "hidden")") }
        if Addon.isTestCopy { log("[icon] \(want ? "shown" : "hidden") (a real one)") }
        if want {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            i.button?.image = Glyph.image
            i.button?.target = self
            i.button?.action = #selector(iconClicked)
            i.button?.appearsDisabled = !settings.enabled
            i.isVisible = true
            item = i
        } else if let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
        offMeansGone()
    }

    @objc private func iconClicked() {
        if let p = panel, p.isRunning { return p.terminate() }
        if let b = item?.button, let w = b.window { openPanel(from: w.convertToScreen(b.frame), icon: true) }
    }

    // MARK: updates

    private func startUpdates() {
        guard Update.off == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Update.testFeed ? 5 : 60)) { [weak self] in
            if self?.settings.autoUpdate == true { self?.spawnUpdate(manual: false) }
        }
        let t = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            if self?.settings.autoUpdate == true { self?.spawnUpdate(manual: false) }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        updateTimer = t
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.updateIfAway() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.updateIfAway() }
    }

    /// The checking and downloading happen in a process of their own, so this one never loads the network stack.
    private func spawnUpdate(manual: Bool) {
        if let why = Update.off {
            if manual { log("[update] off: \(why)") }
            return
        }
        guard updating == nil else { return }
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--update", manual ? "manual" : "auto"]
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.updating = nil
                self?.addon.changed()
                self?.updateIfAway()
            }
        }
        if (try? p.run()) != nil { updating = p }
    }

    /// An update waiting, automatic updates on, you away (the screen locked or asleep) and no fold showing: install.
    private func updateIfAway() {
        guard settings.autoUpdate, Update.staged != nil, show == nil, Update.cantInstall == nil else { return }
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        guard locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0 else { return }
        _ = Update.install()
    }

    /// The first time a version runs, its shaders are compiled once in a process of its own: the system keeps the result,
    /// so a fold's Metal takes a few milliseconds, and this process never holds a compiler.
    private func warmShaderCache() {
        guard !Addon.isTestCopy, settings.store.string(forKey: "warmed") != Addon.version else { return }
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--warm"]
        p.terminationHandler = { [weak self] p in
            if p.terminationStatus == 0 { DispatchQueue.main.async { self?.settings.store.set(Addon.version, forKey: "warmed") } }
        }
        try? p.run()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}
