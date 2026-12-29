import AppKit
import Metal

extension Check {
    /// Resident memory (RSS, as `ps` and the live session's tools/measure.sh count it), MB.
    static func rss(_ pid: Int32) -> Double? {
        var info = proc_taskinfo()
        let n = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
        return n == Int32(MemoryLayout<proc_taskinfo>.size) ? Double(info.pti_resident_size) / 1_048_576 : nil
    }

    /// `folds [screen]`: what folds cost the agent, as they really run: a test copy that draws for real into an overlay
    /// far outside every display (`-testDraw YES`, never visible, no keys taken), its pictures from a pretend stream with
    /// ScreenCaptureKit's pool behaviour (or, with `screen`, from ScreenCaptureKit itself: Screen Recording needed, and
    /// macOS shows its recording indicator meanwhile). Try It plays each fold: every effect live, then two stills. Memory
    /// and CPU are sampled every 50 ms throughout, then again once the agent has let go.
    /// Gates: at most 110 MB beyond the GPU context at the peak (PLAN hoped for about 100 MB dirty in all; the sharp
    /// start, with two full-size drawables, costs more; until 2026-12-25 the blur chain's blit encoder added about 60 MB
    /// of driver memory and the clear drew full size again: 126 to 155 MB then, 76 after), at most 5% of a core
    /// averaged over the folds at 60 Hz
    /// (PLAN: 4%; the pretend stream's own work lands in this process), 15.5 MB 3 s after letting go. Before the fixes
    /// of 2026-12-24 a synthetic run peaked at 306 MB and the agent kept a full-size frame for good after a Dusk fold.
    static func folds(_ args: [String]) throws {
        let screen = args.first == "screen"
        guard LidSensor.present() else { return print("SKIP  no lid sensor: a test copy can't arm") }
        guard BuiltIn.displayID != nil else { return print("SKIP  the built-in display is off or mirrored") }
        if screen && !BuiltIn.permitted { return print("SKIP  Screen Recording isn't granted (folds screen)") }
        let id = "testfold"
        scrub(id)
        defer { scrub(id) }
        let context = gpuContext()
        let hz = args.contains("120") ? "Display" : "60"
        let a = try Copy(["-addonID", id, "-testDraw", "YES", "-testPictures", screen ? "screen" : "synthetic", "-enabled", "YES", "-smoothness", hz, "-ignoreLid", "YES",
                             "-ignoreSpaces", "YES"])
        defer { a.quit() }
        guard a.wait(for: "[fold] armed", within: 8) else { return say(false, "the test copy arms") }
        wait(4)
        let armed = measure(a.pid, over: 3)
        note(String(format: "armed: %.1f MB footprint, %.1f MB resident (load average %@)", armed?.mb ?? 0, rss(a.pid) ?? 0, load))
        // sampling, every 50 ms, on a timer of this process's own
        var peakFoot = 0.0, peakRSS = 0.0, samples: [(t: Double, cpu: Double)] = []
        let t0 = CACurrentMediaTime()
        let sampler = Timer(timeInterval: 0.05, repeats: true) { _ in
            guard let u = Usage.of(a.pid) else { return }
            peakFoot = max(peakFoot, u.footprint)
            peakRSS = max(peakRSS, rss(a.pid) ?? 0)
            samples.append((CACurrentMediaTime() - t0, u.cpu))
        }
        RunLoop.main.add(sampler, forMode: .common)
        let plan: [(Effect, CaptureMode)] = Effect.allCases.map { ($0, .live) } + [(.ghost, .still), (.fold, .still)]
        // The copy ignores Space changes (-ignoreSpaces: you switching Spaces while this runs must not count), and a fold
        // the Mac still lets go of (a display change, the lock, sleep: Try It says "stopped") is played again, twice at most
        var played = 0, again = 0
        for (e, mode) in plan {
            post(Addon.Name.set, ["id": id, "key": "effect", "value": e.rawValue])
            post(Addon.Name.set, ["id": id, "key": "capture", "value": mode.rawValue])
            wait(0.3)
            for attempt in 0..<3 {
                let done = a.count("[try] done"), stopped = a.count("[try] stopped")
                post(Addon.Name.panelAction, ["id": id, "action": "try"])
                let end = Date().addingTimeInterval(9 * slack)
                while Date() < end && a.count("[try] done") == done && a.count("[try] stopped") == stopped { wait(0.03) }
                if a.count("[try] done") > done { played += 1; break }
                guard a.count("[try] stopped") > stopped, attempt < 2 else { break }
                again += 1
                wait(1.5)                                   // (back to armed before it plays again)
            }
            wait(0.4)
        }
        let foldsEnd = CACurrentMediaTime() - t0
        say(played == plan.count, "Try It played \(played) of \(plan.count) folds off screen (each effect live, then Ghost and Fold as stills)"
            + (again > 0 ? "; \(again) let go by the Mac and played again" : ""))
        for line in a.lines("[fold] ").filter({ $0.contains(" Hz: first frame") || $0.contains("memory:") || $0.contains("let go:") }) { note(String(line.dropFirst(7))) }
        // the agent's own peak, as each fold measured it (footprint, as Activity Monitor counts it)
        let peaks = a.lines("[fold] memory: peak ").compactMap { l -> Double? in
            l.split(separator: " ").dropFirst(3).first.flatMap { Double($0) }
        }
        let peak = peaks.max() ?? 0
        // CPU: averaged over the folds, and the worst half second (what `ps` would have shown)
        func core(_ from: Double, _ to: Double) -> Double {
            guard let f = samples.last(where: { $0.t <= from }) ?? samples.first, let l = samples.last(where: { $0.t <= to }), l.t > f.t else { return 0 }
            return (l.cpu - f.cpu) / (l.t - f.t) * 100
        }
        let mean = core(0, foldsEnd)
        var worst = 0.0
        var s = 0.0
        while s + 0.5 <= foldsEnd { worst = max(worst, core(s, s + 0.5)); s += 0.1 }
        note(String(format: "any process's first Metal command buffer costs %.0f MB of footprint on this Mac (the GPU context, given back at rest)", context))
        // the pretend stream's buffers are made in the agent itself and count in its footprint; ScreenCaptureKit's are
        // replayd's (mapped here, but no dirty pages: measured). Taken off, so both ways measure the agent alone.
        let n = nativeSize, pretend = screen ? 0 : (n.width * n.height * 4 + 3 * n.width * n.height) / 1_048_576
        if pretend > 0 { note(String(format: "the pretend stream's own buffers (a still and three half-size frames, %.0f MB) are left out below", pretend)) }
        let own = peak - pretend
        say(own - context <= 110, String(format: "while folding: %.0f MB footprint at the peak (%.0f MB sampled from outside, %.0f MB resident), %.0f MB beyond the GPU context (gate 110; PLAN about 100 in all)",
                                              own, peakFoot - pretend, peakRSS, own - context))
        soft(hz != "60" || mean <= 5, String(format: "while folding at %@: %.1f%% of a core averaged over the folds, %.0f%% in the worst half second (gate 5%% at 60 Hz; PLAN 4%%)",
                                                hz == "60" ? "60 Hz" : "the display's rate", mean, worst))
        sampler.invalidate()
        say(a.wait(for: "Metal released", after: 0, within: 10), "after the last fold the agent lets Metal go")
        wait(3)
        if let after = measure(a.pid, over: 3) {
            // (the armed baseline itself wanders by a couple of MB from run to run on a busy Mac: what a fold leaves
            // behind is the difference, so either the absolute gate or at most 6.5 MB over this run's own armed value)
            let base = armed?.mb ?? 8.5
            say(after.mb <= 15.5 || after.mb - base <= 6.5, String(format: "3 s after letting go: %.1f MB footprint, %.1f MB over this run's armed %.1f MB, %.1f MB resident (gate 15.5 MB, or 6.5 MB over armed)",
                                                                  after.mb, after.mb - base, base, rss(a.pid) ?? 0))
            soft(after.core <= 0.1, String(format: "…and %.3f%% of a core", after.core))
        }
    }
}

extension Check {
    /// What this Mac charges any process for its first Metal command buffer, in MB of footprint (the GPU context).
    static func gpuContext() -> Double {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--gpu-context"]
        let out = Pipe()
        p.standardOutput = out
        guard (try? p.run()) != nil else { return 0 }
        p.waitUntilExit()
        return Double(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// `--gpu-context`: prints the footprint one tiny command buffer adds to a fresh process.
    static func printGPUContext() -> Int32 {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { print(0); return 0 }
        let before = Usage.of(getpid())?.footprint ?? 0
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 16, height: 16, mipmapped: false)
        t.usage = .renderTarget
        t.storageMode = .private
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = d.makeTexture(descriptor: t)
        pass.colorAttachments[0].loadAction = .clear
        if let b = q.makeCommandBuffer() { b.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); b.commit(); b.waitUntilCompleted() }
        print(String(format: "%.1f", (Usage.of(getpid())?.footprint ?? 0) - before))
        return 0
    }
}
