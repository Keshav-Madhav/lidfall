import AppKit

extension Check {
    /// `scene <folder>`: the settings window's MacBook (Scene: the 3D model), drawn off screen at 2x and 1x: that it never
    /// leaves its stage or reaches into the readout above it or the hint below it at any lid angle the preview shows,
    /// that the dashed lid where the effect starts stays inside the stage at every start angle, a frame's cost, and
    /// pictures to look at (each effect at four angles, a fold's frames, both scales).
    static func scene(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = try Renderer()
        func make(_ k: CGFloat) throws -> Scene {
            let size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k), (dw, dh) = Scene.screenPixels(size)
            guard let desk = Wallpaper.desktop(dw, dh) else { throw Failure("no desktop") }
            return try Scene(renderer: r, size: size, desktop: desk)
        }
        let t0 = CACurrentMediaTime()
        let s = try make(2)
        let made = CACurrentMediaTime() - t0
        s.warm()
        let warmed = CACurrentMediaTime() - t0 - made
        let s1 = try make(1)
        let size = s.size
        note(String(format: "the 2x scene made in %.0f ms, its first frame in %.0f ms (%d × %d px; the effect's screen %d × %d)", made * 1000, warmed * 1000,
                    Int(size.width), Int(size.height), Scene.screenPixels(size).0, Scene.screenPixels(size).1))

        // nothing clipped: clear all round its edge (2 px), and nothing of the MacBook in the readout's band (the top 44
        // points) or the hint's (the bottom 44; its shadow on the card may reach in under the hint, the MacBook itself, opaque,
        // may not), at every angle
        func alphaRows(_ img: CGImage) -> (border: Int, band: Int) {
            guard let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return (255, 255) }
            let w = img.width, h = img.height, row = img.bytesPerRow, k = Int(Double(w) / Scene.pointSize.width)
            var border = 0, band = 0
            for y in 0..<h { for x in 0..<w {
                let a = Int(p[y * row + x * 4 + 3])
                if a == 0 { continue }
                if x < 2 || x >= w - 2 || y < 2 || y >= h - 2 { border = max(border, a) }
                if y < 44 * k || (y >= h - 44 * k && a >= 160) { band = max(band, a) }
            } }
            return (border, band)
        }
        for (scene, label) in [(s, "2x"), (s1, "1x")] {
            var worst = (border: 0, band: 0, at: 0.0)
            for a in stride(from: 0.0, through: Scene.reach, by: 5) {
                guard let img = scene.image(angle: a, effect: .card, start: 90) else { continue }
                let m = alphaRows(img)
                if m.border > worst.border || m.band > worst.band {
                    worst = (max(worst.border, m.border), max(worst.band, m.band), a)
                    try Desktop.write(img, to: (dir as NSString).appendingPathComponent("clipped-\(label)-\(Int(a)).png"))     // (to see what reached out)
                }
            }
            say(worst.border == 0 && worst.band == 0, "\(label): the MacBook stays inside its stage, below the readout and above the hint, at every lid angle (0° to \(Int(Scene.reach))°)"
                + (worst.border + worst.band > 0 ? ": reaches the edge (\(worst.border)) or a band (\(worst.band)) at \(Int(worst.at))°" : ""))
        }
        // turned round it (a drag, a scroll, a pinch out): never clipped, from every side and height it can be turned to,
        // the lid shut, part way and open
        for (scene, label) in [(s, "2x"), (s1, "1x")] {
            var worst = (border: 0, at: "")
            for az in Array(stride(from: Orbit.azimuths.lowerBound, through: Orbit.azimuths.upperBound, by: 20)) + [Orbit.azimuths.upperBound] {
                for el in [Orbit.elevations.lowerBound, 22, Orbit.elevations.upperBound] {
                for zoom in [Orbit.zooms.lowerBound, 1] {
                    scene.look(azimuth: az, elevation: el, zoom: zoom)
                    for a in [0.0, 60, Scene.reach] {
                        guard let img = scene.image(angle: a, effect: .card, start: 90) else { continue }
                        let m = alphaRows(img)
                        if m.border > worst.border {
                            worst = (m.border, "azimuth \(Int(az))°, elevation \(Int(el))°, zoom \(zoom), lid \(Int(a))°")
                            try Desktop.write(img, to: (dir as NSString).appendingPathComponent("clipped-turned-\(label)-\(Int(az))-\(Int(el))-\(Int(a)).png"))
                        }
                    }
                }
            } }
            scene.look(azimuth: Orbit.home.azimuth, elevation: Orbit.home.elevation, zoom: 1)
            say(worst.border == 0, "\(label): turned to any side and height it reaches (azimuth \(Int(Orbit.azimuths.lowerBound))° to \(Int(Orbit.azimuths.upperBound))°, elevation \(Int(Orbit.elevations.lowerBound))° to \(Int(Orbit.elevations.upperBound))°, zoomed out), the MacBook and its shadow stay inside the stage"
                + (worst.border > 0 ? ": reaches the edge (\(worst.border)) at \(worst.at)" : ""))
        }
        // the turning itself, with a pretend clock: a flick coasts and stops, a double-click springs back, Reduce Motion
        // neither coasts nor springs
        do {
            let o = Orbit()
            o.dragBegan(0); for i in 1...6 { o.dragged(12, 0, Double(i) / 60) }; o.dragEnded(6.0 / 60)
            let let0 = o.azimuth
            var t = 6.0 / 60; for _ in 0..<240 { t += 1.0 / 60; o.step(t) }
            let coasted = o.azimuth - let0, still = o.azimuth
            o.step(t + 1)
            let stopped = o.azimuth == still
            o.reset(t + 1); for i in 1...50 { o.step(t + 1 + Double(i) / 60) }
            let home = o.atHome
            let r = Orbit(); r.reduced = true
            r.dragBegan(0); for i in 1...6 { r.dragged(12, 0, Double(i) / 60) }; r.dragEnded(6.0 / 60)
            let a0 = r.azimuth; r.step(0.5)
            let noCoast = r.azimuth == a0
            r.reset(1); let instant = r.atHome
            r.dragBegan(2); r.dragged(0, 4000, 2.1); r.dragEnded(2.1)
            r.dragBegan(3); r.dragged(4000, 0, 3.1); r.dragEnded(3.1)
            let clamped = r.elevation == Orbit.elevations.upperBound && r.azimuth == Orbit.azimuths.upperBound
            say(coasted > 5 && stopped && home && noCoast && instant && clamped, String(format: "turning: a flick coasts %.0f° on and stops; a double-click springs back to the three-quarter view; under Reduce Motion it neither coasts nor springs; it never goes past %.0f° up or %.0f° round", coasted, Orbit.elevations.upperBound, Orbit.azimuths.upperBound))
        }

        // the dashed lid, at every start angle Settings offers
        var out = [Int]()
        for start in stride(from: 40, through: 140, by: 5) {
            let g = Scene.guide(start: Double(start))
            let spots = [20.0, 60, 100, 125].map { Scene.labelSpot(start: Double(start), lid: $0) }
            let inside = (g.outline + spots.flatMap { [CGPoint(x: $0.x, y: $0.y - 8), CGPoint(x: $0.x + 132, y: $0.y + 8)] }).allSatisfy {
                $0.x >= 2 && $0.x <= Scene.pointSize.width - 2 && $0.y >= 2 && $0.y <= Scene.pointSize.height - 2
            }
            if !inside { out.append(start) }
        }
        say(out.isEmpty, "the dashed lid where the effect starts, and its label, stay inside the stage at every start angle (40° to 140°)" + (out.isEmpty ? "" : ": not at \(out)"))

        // a frame's cost, at 2x: the lid moving (each frame new), GPU from the command buffer, CPU to encode it
        var gpu: [Double] = [], cpu: [Double] = []
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Scene.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let target = r.device.makeTexture(descriptor: d)!
        for i in 0..<90 {
            let c0 = CACurrentMediaTime()
            let b = r.queue.makeCommandBuffer()!
            s.draw(angle: 112 - Double(i % 45) * 2.2, effect: .ghost, start: 90, look: Look(), into: target, b)
            b.commit()
            let c1 = CACurrentMediaTime()
            b.waitUntilCompleted()
            if i >= 10 { gpu.append((b.gpuEndTime - b.gpuStartTime) * 1000); cpu.append((c1 - c0) * 1000) }
        }
        gpu.sort(); cpu.sort()
        let low = gpu[gpu.count / 10]
        // (the 10th percentile gates: other apps' GPU work lands in a frame's time on a busy Mac, never below it)
        soft(low < 2.5, String(format: "a frame of the window's MacBook at 2x: GPU %.2f ms (10th percentile; median %.2f), CPU to encode %.2f ms (median)", low, median(gpu), median(cpu)))
        note(String(format: "Metal memory this process has allocated: %.0f MB (two scenes, 2x and 1x)", Double(r.device.currentAllocatedSize) / 1_048_576))

        for e in Effect.allCases {
            for a in [112.0, 80, 56, 34] {
                guard let img = s.image(angle: a, effect: e, start: 90) else { continue }
                try Desktop.write(img, to: (dir as NSString).appendingPathComponent("\(e.function)-\(Int(a)).png"))
            }
        }
        for a in [112.0, 70, 30] {
            if let img = s1.image(angle: a, effect: .card, start: 90) { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("card-\(Int(a))-1x.png")) }
        }
        // turned round it: every side at three heights, and the nearest and furthest it zooms (to look at)
        for az in [Orbit.azimuths.lowerBound, -60, 0, 60, Orbit.azimuths.upperBound] { for el in [Orbit.elevations.lowerBound, 22, Orbit.elevations.upperBound] {
            s.look(azimuth: az, elevation: el, zoom: 1)
            if let img = s.image(angle: 100, effect: .fold, start: 120) { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("turned-\(Int(az))-\(Int(el)).png")) }
        } }
        for zoom in [Orbit.zooms.lowerBound, Orbit.zooms.upperBound] {
            s.look(azimuth: Orbit.home.azimuth, elevation: Orbit.home.elevation, zoom: zoom)
            if let img = s.image(angle: 100, effect: .fold, start: 120) { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("zoom-\(zoom).png")) }
        }
        s1.look(azimuth: 100, elevation: 30, zoom: 1)
        if let img = s1.image(angle: 100, effect: .fold, start: 120) { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("turned-100-30-1x.png")) }
        s.look(azimuth: Orbit.home.azimuth, elevation: Orbit.home.elevation, zoom: 1)
        s1.look(azimuth: Orbit.home.azimuth, elevation: Orbit.home.elevation, zoom: 1)
        // one effect's fold as a strip of frames
        let strip = Effect(rawValue: UserDefaults.standard.string(forKey: "stripEffect") ?? "") ?? .ghost
        let frames = stride(from: 112.0, through: 8, by: -13).compactMap { s.image(angle: $0, effect: strip, start: 90) }
        let fw = Int(size.width) / 2, fh = Int(size.height) / 2
        if let c = CGContext(data: nil, width: fw * 3, height: fh * ((frames.count + 2) / 3), bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.94, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
            c.interpolationQuality = .high
            for (i, f) in frames.enumerated() { c.draw(f, in: CGRect(x: (i % 3) * fw, y: c.height - (i / 3 + 1) * fh, width: fw, height: fh)) }
            if let img = c.makeImage() { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("strip-\(strip.function).png")) }
        }
        print("drew \(dir)")
    }
}

extension Check {
    /// `previewcost`: what the window's live preview costs, in this process, drawn as the window draws it (its driver,
    /// ticking 60 times a second into a CAMetalLayer of the window's 2x size, off screen): the demo looping (the window
    /// open, nobody touching it), a drag (the lid down and up, continuously), and Reduce Motion (a still). For each: the
    /// frames drawn, GPU time a frame, CPU (all of this process's threads, as a share of one core) and memory.
    static func previewCost() throws {
        _ = NSApplication.shared
        let mb0 = Trace.footprint
        let driver = PreviewDriver()
        driver.make(scale: 2)
        let t0 = CACurrentMediaTime()
        while !driver.ready && CACurrentMediaTime() - t0 < 20 { wait(0.05) }
        guard let scene = driver.scene else { throw Failure("the preview's scene wasn't made") }
        note(String(format: "the scene made (and its first frame drawn) in %.0f ms; memory %.0f MB before, %.0f MB after", (CACurrentMediaTime() - t0) * 1000, mb0, Trace.footprint))
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.pixelFormat = Scene.format
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.colorspace = Paint.srgb
        layer.drawableSize = scene.size
        var gpu: [Double] = []
        let lock = NSLock()
        driver.onFrame = { b in b.addCompletedHandler { b in lock.lock(); gpu.append((b.gpuEndTime - b.gpuStartTime) * 1000); lock.unlock() } }
        var dragFrom = 0.0, turnedLetGo = false
        struct Phase { let name: String; let secs: Double; let begin: (PreviewDriver, Double) -> Void; let step: (PreviewDriver, Double) -> Void; let end: (PreviewDriver, Double) -> Void }
        let phases = [
            Phase(name: "demo looping (the window open, untouched)", secs: LidMotion.cycle * 2, begin: { _, _ in }, step: { _, _ in }, end: { _, _ in }),
            // (the lid dragged between 100° and 30° and back, twice: never at its limits, where a drag changes nothing)
            Phase(name: "dragging the lid down and up", secs: 6, begin: { d, t in dragFrom = d.motion.angle(at: t); d.motion.dragBegan(t) },
                  step: { d, x in d.motion.dragged((dragFrom - (65 + 35 * cos(2 * .pi * x / 3))) * 200 / (LidMotion.top - LidMotion.bottom)) },
                  end: { d, t in d.motion.dragEnded(t) }),
            // (turned round by a drag for 2 s, let go with speed to coast, the lid held still meanwhile)
            Phase(name: "turning it round (a drag, then a coast)", secs: 4, begin: { d, t in d.motion.dragBegan(t); d.orbit.dragBegan(t) },
                  step: { d, x in if x < 2 { d.orbit.dragged(6, 0.5, CACurrentMediaTime()) } else if !turnedLetGo { turnedLetGo = true; d.orbit.dragEnded(CACurrentMediaTime()) } },
                  end: { d, t in d.motion.dragEnded(t) }),
            Phase(name: "Reduce Motion (a still)", secs: 4, begin: { d, _ in d.motion.reduced = true; d.orbit.reduced = true }, step: { _, _ in }, end: { _, _ in }),
        ]
        var drawnStill = 0
        for ph in phases {
            lock.lock(); gpu.removeAll(); lock.unlock()
            let start = CACurrentMediaTime(), c0 = Trace.cpu
            ph.begin(driver, start)
            var ticks = 0, inTick = 0.0, worstTick = 0.0
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                let now = CACurrentMediaTime()
                ph.step(driver, now - start)
                driver.tick(layer, now: now)
                let took = CACurrentMediaTime() - now
                ticks += 1; inTick += took; worstTick = max(worstTick, took)
            }
            RunLoop.main.add(timer, forMode: .common)
            wait(ph.secs)
            timer.invalidate()
            let wall = CACurrentMediaTime() - start, cpu = (Trace.cpu - c0) / wall * 100
            ph.end(driver, CACurrentMediaTime())
            wait(0.2)
            lock.lock(); let g = gpu.sorted(); lock.unlock()
            let fps = Double(g.count) / wall
            if ph.name.hasPrefix("Reduce") { drawnStill = g.count }
            note(String(format: "  %d ticks, %.2f ms in each on average, the longest %.1f ms", ticks, inTick / Double(max(1, ticks)) * 1000, worstTick * 1000))
            note(String(format: "%@: %d frames drawn (%.0f a second), GPU %@ a frame, CPU %.1f%% of a core, memory %.0f MB", ph.name, g.count, fps,
                        g.isEmpty ? "-" : String(format: "%.2f ms (10th percentile; median %.2f, 90th %.2f)", g[g.count / 10], g[g.count / 2], g[g.count * 9 / 10]), cpu, Trace.footprint))
            // (against the ticks there were: on a busy Mac the timer itself fires less than 60 times a second)
            let share = Double(g.count) / Double(max(1, ticks))
            // (drawing too often is a fault anywhere: a hard gate; drawing too little is what a busy Mac does: `soft`)
            if ph.name.hasPrefix("demo") {
                say(share < 0.92, String(format: "the demo draws only while its lid moves: %d frames for %d ticks (%.0f a second)", g.count, ticks, fps))
                soft(share > 0.55, String(format: "…and draws on most ticks while it moves: %.0f%% of them (gate 55%%)", share * 100))
            }
            if ph.name.hasPrefix("drag") { soft(share > 0.9, String(format: "a drag draws on every tick: %d frames for %d ticks (%.0f a second)", g.count, ticks, fps)) }
            if ph.name.hasPrefix("turning") {
                say(share < 0.95, String(format: "turning it draws while it turns and coasts, then stops: %d frames for %d ticks", g.count, ticks))
                soft(share > 0.45, String(format: "…and draws on most ticks while it turns: %.0f%% of them (gate 45%%)", share * 100))
            }
            if !g.isEmpty && !ph.name.hasPrefix("Reduce") { soft(g[g.count / 10] < 2.5, String(format: "%@: GPU %.2f ms a frame (10th percentile), under 2.5", ph.name, g[g.count / 10])) }
        }
        say(drawnStill <= 1, "under Reduce Motion the preview holds a still: \(drawnStill) frame drawn in 4 s")
        driver.stop()
    }
}
