import AppKit
import Metal

extension Check {
    /// This process's footprint now and at its highest so far, in MB (what `footprint` and Activity Monitor's Memory count).
    static var footprints: (now: Double, peak: Double) {
        var vm = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Double(vm.phys_footprint) / 1_048_576, Double(vm.ledger_phys_footprint_peak) / 1_048_576)
    }

    /// `panelmem [1|2] [n]`: the memory of the window's MacBook preview, driven as the window drives it (its driver
    /// ticking 60 times a second into a CAMetalLayer of the window's size, off screen; `1` as on a 1x display): made;
    /// opening (its first 8 s: a first frame's GPU work keeps some memory for a few seconds); drawing (the demo, a drag
    /// on the lid, turning it round and letting it coast, springing back); still under Reduce Motion; and hidden (the
    /// window behind others: no ticks at all, the scene let go), then shown again; with `n`, hidden and shown again `n`
    /// times more, to see that nothing grows. Each as this process's footprint. (The GPU driver keeps about 74 MB for
    /// any process that has drawn in the last few seconds, and lets it go some 6 s after its last frame: the still
    /// phases last 8 s.)
    static func panelMem(_ args: [String]) throws {
        _ = NSApplication.shared
        let k: CGFloat = args.first == "1" ? 1 : 2
        let base = footprints.now
        let driver = PreviewDriver()
        driver.make(scale: k)
        let t0 = CACurrentMediaTime()
        while !driver.ready && CACurrentMediaTime() - t0 < 20 { wait(0.05) }
        guard let size = driver.scene?.size else { throw Failure("the preview's scene wasn't made") }       // (no reference kept)
        let made = footprints.now
        note(String(format: "%.0fx: %.0f MB before; the scene made and its first frame drawn in %.0f ms: %.0f MB", k, base, (CACurrentMediaTime() - t0) * 1000, made))
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.pixelFormat = Scene.format
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.colorspace = Paint.srgb
        layer.drawableSize = size
        var drawn = 0
        driver.onFrame = { _ in drawn += 1 }
        func run(_ name: String, _ secs: Double, ticking: Bool = true, _ step: @escaping (Double) -> Void = { _ in }) -> (high: Double, end: Double, frames: Int) {
            let start = CACurrentMediaTime(), d0 = drawn
            var high = footprints.now
            // (each tick in an autorelease pool, as a display link's callback is in the app: the check never runs the
            // application's own event loop, which drains it)
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in autoreleasepool {
                let now = CACurrentMediaTime()
                step(now - start)
                if ticking { driver.tick(layer, now: now) }
                high = max(high, footprints.now)
            } }
            RunLoop.main.add(timer, forMode: .common)
            wait(secs)
            timer.invalidate()
            let end = footprints.now
            note(String(format: "%@: %d frames, up to %.0f MB, %.0f MB at the end", name, drawn - d0, high, end))
            return (high, end, drawn - d0)
        }
        let opening = run("opening: the demo's first 8 s", 8)
        let demo = run("the demo (6 s)", 6)
        var dragFrom: Double?
        let drag = run("dragging the lid down and up (4 s)", 4) { x in
            let now = CACurrentMediaTime()
            if dragFrom == nil { dragFrom = driver.motion.angle(at: now); driver.motion.dragBegan(now) }
            driver.motion.dragged((dragFrom! - (65 + 50 * cos(2 * .pi * x / 2))) * 200 / (LidMotion.top - LidMotion.bottom))
        }
        driver.motion.dragEnded(CACurrentMediaTime())
        driver.orbit.dragBegan(CACurrentMediaTime())
        var letGo = false
        let turn = run("turning it round, then a coast (4 s)", 4) { x in
            if x < 2 { driver.orbit.dragged(5, x < 1 ? 0.6 : -0.6, CACurrentMediaTime()) } else if !letGo { letGo = true; driver.orbit.dragEnded(CACurrentMediaTime()) }
        }
        driver.orbit.reset(CACurrentMediaTime())
        let back = run("springing back to the three-quarter view (2 s)", 2)
        let drawing = max(demo.high, drag.high, turn.high, back.high)
        driver.motion.reduced = true; driver.orbit.reduced = true
        let reduced = run("Reduce Motion, still (8 s)", 8)
        driver.motion.reduced = false; driver.orbit.reduced = false
        _ = run("the demo again (2 s)", 2)
        driver.hidden(true)
        let hidden = run("hidden: no ticks, the scene let go after 2 s (8 s)", 8, ticking: false)
        driver.hidden(false)
        let shown = run("shown again: the scene made again (3 s)", 3)
        say(shown.frames > 0, "shown again, the preview draws again: \(shown.frames) frames in 3 s")
        soft(shown.frames > 60, "…at its pace: over 60 frames in 3 s")
        // (gates a little over what this Mac measured on 2026-12-29: 2x drawing 208 to 212 MB, hidden 46 to 47; before
        // that day's work 275 and 156)
        let gates = (drawing: 235.0, hidden: 70.0)                   // (1x measured the same)
        say(drawing <= gates.drawing, String(format: "drawing, the window's process stays at or under %.0f MB: up to %.0f MB", gates.drawing, drawing))
        say(hidden.end <= gates.hidden, String(format: "hidden, it lets its MacBook go: %.0f MB once the GPU's own memory is gone too (gate %.0f)", hidden.end, gates.hidden))
        if args.count > 1, let n = Int(args[1]) {
            var ends: [Double] = []
            for i in 1...n {
                driver.hidden(true)
                ends.append(run("hidden again, \(i) of \(n) (8 s)", 8, ticking: false).end)
                driver.hidden(false)
                _ = run("shown again (2 s)", 2)
            }
            note("hidden, each time: " + ends.map { String(format: "%.0f MB", $0) }.joined(separator: ", "))
        }
        note(String(format: "SUMMARY %.0fx: drawing up to %.0f MB (opening up to %.0f); still %.0f MB (Reduce Motion), %.0f MB (hidden); peak %.0f MB", k, drawing, opening.high, reduced.end, hidden.end, footprints.peak))
        driver.stop()
    }

    /// `scenediff <out> [<ref>]`: the window's MacBook drawn at 2x and 1x, at every lid angle (the keys' backlight
    /// dimming, the shade under the lid), with every effect, its look settings at their ends, turned to every side and
    /// height and zoomed, into <out> (raw pixels; PNGs too with `-png YES`, or of any picture that differs); with <ref>,
    /// each picture compared with the one there, value by value: the proof that a change draws the same. (Two runs of
    /// one build differ in a few hundred values a picture by up to 6 levels, and in a pixel or two by more: the GPU's
    /// multisampling and soft shadows aren't bit-exact from run to run. So the same means no more than 0.01% of the
    /// values by more than 2 levels, and at most 12 by more than 8.)
    static func sceneDiff(_ args: [String]) throws {
        guard let out = args.first else { throw Failure("scenediff <out> [<ref>]") }
        let ref = args.count > 1 ? args[1] : nil
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let r = try Renderer()
        let png = UserDefaults.standard.bool(forKey: "png")
        var total = 0, same = 0, compared = 0, worst = (max: 0, over2: 0, name: ""), failed: [String] = []
        for k in [2.0, 1.0] {
            let size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k)
            let (dw, dh) = Scene.screenPixels(Scene.view(size), scale: 1.4)
            guard let desk = Wallpaper.desktop(dw, dh) else { throw Failure("no desktop") }
            let s = try Scene(renderer: r, size: size, desktop: desk)
            var shots: [(String, () -> CGImage?)] = []
            for a in [0.0, 4, 8, 14, 20, 30, 40, 47, 52, 55, 58, 64, 72, 80, 90, 100, 106, 112, 118, 125] {
                shots.append(("lid-\(Int(a))", { s.image(angle: a, effect: .card, start: 90) }))
            }
            for e in Effect.allCases { for a in [112.0, 84, 60, 36, 12] { shots.append(("\(e.function)-\(Int(a))", { s.image(angle: a, effect: e, start: 90) })) } }
            shots.append(("look-max", { s.image(angle: 62, effect: .roll, start: 100, look: Look(strength: 1, softness: 1, shadow: 1)) }))
            shots.append(("look-min", { s.image(angle: 62, effect: .roll, start: 100, look: Look(strength: 0, softness: 0, shadow: 0)) }))
            shots.append(("start-140", { s.image(angle: 100, effect: .fold, start: 140) }))
            for az in [-110.0, -75, -40, 0, 34, 70, 110] { for el in [5.0, 22, 50] { for z in (az == 34 ? [0.85, 1, 1.6] : [1.0]) {
                shots.append(("turn-\(Int(az))-\(Int(el))-\(z)", { s.look(azimuth: az, elevation: el, zoom: z); return s.image(angle: el == 22 ? 100 : 18, effect: .drain, start: 110) }))
            } } }
            shots.append(("home-again", { s.look(azimuth: Orbit.home.azimuth, elevation: Orbit.home.elevation, zoom: 1); return s.image(angle: 77, effect: .ghost, start: 90) }))
            for (name, make) in shots {
                guard let img = make(), let data = img.dataProvider?.data as Data? else { continue }
                let file = "\(Int(k))x-\(name)"
                total += 1
                try data.write(to: URL(fileURLWithPath: "\(out)/\(file).raw"))
                if png || ref == nil { try Desktop.write(img, to: "\(out)/\(file).png") }
                guard let ref, let old = try? Data(contentsOf: URL(fileURLWithPath: "\(ref)/\(file).raw")), old.count == data.count else { continue }
                compared += 1
                var mx = 0, over2 = 0, over8 = 0
                old.withUnsafeBytes { (a: UnsafeRawBufferPointer) in data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    for i in 0..<a.count { let d = abs(Int(a[i]) - Int(b[i])); if d > 2 { over2 += 1; if d > 8 { over8 += 1 } }; if d > mx { mx = d } }
                } }
                if mx == 0 { same += 1 }
                if mx > worst.max || (mx == worst.max && over2 > worst.over2) { worst = (mx, over2, file) }
                if Double(over2) > Double(old.count) * 0.0001 || over8 > 12 {
                    failed.append(file)
                    note("\(file): \(over2) values differ by more than 2 levels, \(over8) by more than 8 (up to \(mx))")
                    if !png { try Desktop.write(img, to: "\(out)/\(file).png") }
                }
            }
        }
        note("\(total) pictures drawn into \(out)")
        if ref != nil {
            say(compared == total && failed.isEmpty, "\(compared) of \(total) pictures compared with \(ref!): \(same) identical, the rest within run-to-run noise; the largest difference \(worst.max) levels (\(worst.name), \(worst.over2) values by more than 2)"
                + (failed.isEmpty ? "" : "; \(failed.count) differ: \(failed.prefix(6).joined(separator: ", "))"))
        }
    }
}
