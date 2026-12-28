import AppKit
import ScreenCaptureKit

/// The probes for the live session with the owner (LIVE-SESSION.md). Not in tools/test.sh: they need the lid moved or
/// Screen Recording granted. None of them draws anything on the screen.
///
/// - `lidlog <seconds>`: every report the sensor pushes at the agent's moving pace (100 ms), with its time, while you
///   open and close the lid; then how many came a second while it moved, and how often the reading itself changed.
///   (Its first version counted only changed readings and called a sensor pushing at 60 a second a heartbeat: those 60
///   were Lidfall's own polling. The sensor pushes once a second unless asked, and refreshes its reading 10 times a
///   second at most.)
/// - `stills <n>`: n one-shot pictures of the built-in display at native size, as the Still frame mode takes them;
///   latency p50 and p95 (gate: p95 at most 80 ms), replayd's CPU for them, and this process's memory after.
/// - `stream <seconds>`: a live stream as a fold starts it (half size, BGRA, no cursor, queue depth 3, 30 a second at
///   most): time to the first frame, frames received, and stop.
extension Check {
    static func live(_ name: String, _ arg: Double) throws {
        switch name {
        case "lidlog": lidlog(arg > 0 ? arg : 20)
        case "stills": try stills(Int(arg > 0 ? arg : 20))
        case "stream": try stream(arg > 0 ? arg : 4)
        default: break
        }
    }

    private static func lidlog(_ seconds: Double) {
        guard LidSensor.present() else { return print("SKIP  this Mac has no lid sensor") }
        let s = LidSensor()
        var log: [(Double, Double)] = []
        let t0 = CACurrentMediaTime()
        s.onReading = { r in
            log.append((r.time - t0, r.angle))
            print(String(format: "%7.3f s  %3.0f°", r.time - t0, r.angle)); fflush(stdout)
        }
        guard s.open() else { return say(false, "the sensor opens") }
        s.want(LidSensor.fastest)
        print("move the lid for \(Int(seconds)) s: close it some way and open it again, a few times, slow and fast")
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        s.close()
        // moving: within half a second of a change. Reports while moving (every report counts, changed or not: the
        // sensor reports at the asked pace and its reading refreshes every 100 ms), and how often the reading changed.
        let changes = (1..<max(1, log.count)).filter { log[$0].1 != log[$0 - 1].1 }.map { log[$0].0 }
        let moving = log.filter { r in changes.contains { abs($0 - r.0) <= 0.5 } }
        var span = 0.0
        if let f = moving.first?.0 { var lastT = f; for r in moving.dropFirst() { if r.0 - lastT < 0.6 { span += r.0 - lastT }; lastT = r.0 } }
        let rate = span > 0 ? Double(moving.count - 1) / span : 0
        let gaps = zip(changes.dropFirst(), changes).map { $0 - $1 }.filter { $0 < 0.35 }
        print(String(format: "%d reports, %d of them a new reading; while the lid moved: %.1f reports a second (asked: 10), a new reading every %.0f ms",
                     log.count, changes.count, rate, median(gaps) * 1000))
        say(changes.count > 5, "the lid moved during the probe")
        say(rate >= 9, String(format: "while moving the sensor pushed %.1f reports a second by itself, as asked (no polling)", rate))
    }

    private static func replaydCPU() -> Double {
        let out = Update.run("/bin/ps", ["-axo", "time=,comm="]).output
        guard let line = out.split(separator: "\n").first(where: { $0.hasSuffix("/replayd") || $0.hasSuffix(" replayd") }) else { return 0 }
        let t = line.trimmingCharacters(in: .whitespaces).split(separator: " ")[0].split(separator: ":").compactMap { Double($0) }
        return t.reduce(0) { $0 * 60 + $1 }
    }

    private static func stills(_ n: Int) throws {
        guard BuiltIn.permitted else { return print("SKIP  Screen Recording isn't granted to Lidfall yet") }
        guard let id = BuiltIn.displayID else { return print("SKIP  the built-in display is off or mirrored") }
        let native = BuiltIn.pixels(id)
        var display: SCDisplay?
        Capture.display(id) { d, _ in display = d }
        let end = Date().addingTimeInterval(5)
        while display == nil && Date() < end { wait(0.02) }
        guard let d = display else { return say(false, "ScreenCaptureKit names the built-in display") }
        let mem0 = Usage.of(getpid())?.footprint ?? 0, cpu0 = replaydCPU()
        var times: [Double] = []
        for _ in 0..<n {
            let t = CACurrentMediaTime()
            var got: CMSampleBuffer?, done = false
            Capture.still(display: d, native: native) { s in got = s; done = true }
            while !done { wait(0.002) }
            if got != nil { times.append((CACurrentMediaTime() - t) * 1000) }
            got = nil
            wait(0.25)
        }
        wait(2)
        let s = times.sorted(), p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        say(times.count == n, "\(times.count) of \(n) pictures at \(Int(native.width)) × \(Int(native.height))")
        say(p95 <= 80, String(format: "latency: median %.0f ms, p95 %.0f ms (gate 80 ms)", median(times), p95))
        note(String(format: "replayd: %.2f s of CPU for %d pictures; this process %.0f MB before, %.0f MB after", replaydCPU() - cpu0, n, mem0, Usage.of(getpid())?.footprint ?? 0))
    }

    private static func stream(_ seconds: Double) throws {
        guard BuiltIn.permitted else { return print("SKIP  Screen Recording isn't granted to Lidfall yet") }
        guard let id = BuiltIn.displayID else { return print("SKIP  the built-in display is off or mirrored") }
        let native = BuiltIn.pixels(id)
        var display: SCDisplay?
        let t0 = CACurrentMediaTime()
        Capture.display(id) { d, _ in display = d }
        while display == nil && CACurrentMediaTime() - t0 < 5 { wait(0.005) }
        guard let d = display else { return say(false, "ScreenCaptureKit names the built-in display") }
        let named = CACurrentMediaTime()
        let c = Capture(display: d, native: native)
        var first: Double?, frames = 0, sizes = Set<Int>()
        c.onFrame = { s in
            if first == nil { first = CACurrentMediaTime() }
            frames += 1
            if let p = CMSampleBufferGetImageBuffer(s) { sizes.insert(CVPixelBufferGetWidth(p)) }
        }
        var started = false
        c.start(excluding: nil, windows: [], scale: 0.5, fps: Capture.liveRate) { e in started = e == nil }
        wait(seconds)
        c.stop()
        say(started, "the stream starts")
        say(first != nil, String(format: "first frame %.0f ms after asking for the display (%.0f ms to name it)", ((first ?? named) - t0) * 1000, (named - t0) * 1000))
        note("\(frames) frames in \(Int(seconds)) s (an unchanging desktop sends few); sizes seen: \(sizes.sorted().map(String.init).joined(separator: ", ")) px wide")
    }
}
