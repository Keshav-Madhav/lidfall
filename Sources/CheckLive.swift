import AppKit
import ScreenCaptureKit

/// The probes for the live session with the owner (LIVE-SESSION.md). Not in tools/test.sh: they need the lid moved or
/// Screen Recording granted. None of them draws anything on the screen.
///
/// - `lidlog <seconds>`: every report the sensor pushes, with its time, while you open and close the lid; then how many
///   came a second while it moved, and whether it pushes each change (no polling) or only beats once a second.
/// - `stills <n>`: n one-shot pictures of the built-in display at native size, as the Still frame mode takes them;
///   latency p50 and p95 (gate: p95 at most 80 ms), replayd's CPU for them, and this process's memory after.
/// - `stream <seconds>`: a live stream as a fold starts it (native size, BGRA, no cursor, queue depth 3): time to the
///   first frame, frames received, a switch to half size and back, and stop.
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
        print("move the lid for \(Int(seconds)) s: close it some way and open it again, a few times, slow and fast")
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        s.close()
        var moving: [Double] = []
        for i in 1..<max(1, log.count) where log[i].1 != log[i - 1].1 { moving.append(log[i].0 - log[i - 1].0) }
        let rate = moving.isEmpty ? 0 : 1 / median(moving)
        print(String(format: "%d reports, %d with a change; while moving, a report every %.1f ms (%.0f a second); verdict: %@", log.count, moving.count,
                     median(moving) * 1000, rate, s.cadence.verdict.rawValue))
        say(moving.count > 5, "the lid moved during the probe")
        say(rate >= 60, "the sensor pushes changes at 60 a second or more while moving (PLAN's Phase 0 gate; else Lidfall polls)")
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
        c.start(excluding: nil, windows: [], scale: 1, fps: 60) { e in started = e == nil }
        let end = Date().addingTimeInterval(seconds)
        var halved = false
        while Date() < end {
            wait(0.05)
            if !halved && Date() > end.addingTimeInterval(-seconds / 2) { c.resize(0.5, fps: 60); halved = true }
        }
        c.resize(1, fps: 60)
        wait(0.5)
        c.stop()
        say(started, "the stream starts")
        say(first != nil, String(format: "first frame %.0f ms after asking for the display (%.0f ms to name it)", ((first ?? named) - t0) * 1000, (named - t0) * 1000))
        note("\(frames) frames in \(Int(seconds)) s (an unchanging desktop sends few); sizes seen: \(sizes.sorted().map(String.init).joined(separator: ", ")) px wide")
    }
}
