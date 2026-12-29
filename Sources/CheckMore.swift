import AppKit
import CryptoKit
import SwiftUI

extension Check {
    // MARK: motion: a pretend lid drives the state machine

    /// A pretend lid on a pretend clock: readings at `rate` while it moves (whole degrees, as the sensor gives), a
    /// heartbeat once a second at rest, the machine's timers run at their deadlines, and frames sampled at 120 Hz.
    final class Lid {
        let fold = Fold()
        var t = 0.0, angle: Double
        var events: [(t: Double, e: Fold.Event)] = []
        var frames: [(t: Double, v: Visual)] = []
        private var lastBeat = -1.0, lastSent: Double?
        var autoReady = true

        init(at a: Double, rules: (inout FoldRules) -> Void = { _ in }) {
            angle = a
            rules(&fold.rules)
            fold.onEvent = { [unowned self] e in
                self.events.append((self.t, e))
                if e == .begin && self.autoReady { self.fold.ready(at: self.t) }
            }
            fold.arm(at: 0)
            fold.read(Reading(time: 0, angle: a))
        }

        /// Advances to `until`, the lid moving linearly to `to`; readings on every whole-degree change (`rate` per
        /// second at most) and the heartbeat.
        func move(to: Double, over seconds: Double, rate: Double = 120, heartbeatOnly: Bool = false) {
            let from = angle, start = t, end = t + seconds
            let dt = 1.0 / 240
            while t < end - 1e-9 {
                t = min(end, t + dt)
                let a = (from + (to - from) * ((t - start) / max(seconds, 1e-9))).rounded()
                if heartbeatOnly {
                    if t - lastBeat >= 1 { send(a) }
                } else if a != angle || t - lastBeat >= 1 {
                    if lastSent == nil || t - lastSent! >= 1 / rate || t - lastBeat >= 1 { send(a) }
                }
                angle = a
                step()
            }
        }

        func hold(_ seconds: Double, jitter: Bool = false) {
            let end = t + seconds, base = angle
            var i = 0
            while t < end - 1e-9 {
                t = min(end, t + 1.0 / 240)
                if jitter && Int(t * 10) != i { i = Int(t * 10); send(base + Double([0, 1, -1, 1, 0, -1][i % 6])) }
                else if t - lastBeat >= 1 { send(angle) }
                step()
            }
        }

        func gap(_ seconds: Double) {
            let end = t + seconds
            while t < end - 1e-9 { t = min(end, t + 1.0 / 240); step() }
        }

        private func send(_ a: Double) {
            fold.read(Reading(time: t, angle: a))
            lastBeat = t
            lastSent = t
        }

        private var lastFrame = -1.0
        private func step() {
            if let d = fold.deadline, t >= d { fold.tick(t) }
            if t - lastFrame >= 1.0 / 120 - 1e-9 {
                lastFrame = t
                if fold.phase == .showing || fold.phase == .clearing { frames.append((t, fold.visual(at: t))) }
            }
        }

        var begins: [Double] { events.filter { $0.e == .begin }.map(\.t) }
        func count(_ e: Fold.Event) -> Int { events.filter { $0.e == e }.count }
    }

    static func motion() {
        // the agent warms Metal as the lid starts down, never on the sensor's jitter (a lid resting at 107° reads 106° now
        // and then: that kept Metal after a fold for as long as the lid stayed there)
        let jitter = FoldRules().hysteresis
        say(!Agent.startsDown(106, rest: 107, start: 90, jitter: jitter) && Agent.startsDown(105, rest: 107, start: 90, jitter: jitter)
            && FoldRules().deadBand > jitter && !Agent.startsDown(118, rest: 125, start: 90, jitter: jitter),
            "the lid reading 1° under where it rests is jitter, no warming; 2° under is the start down, warmed before a fold begins at 3°; far above the start angle, nothing")
        // a full fold: rest at 110, close to 20, hold, the desktop comes back
        let lid = Lid(at: 110)
        lid.hold(3)
        say(lid.events.isEmpty && lid.fold.rest == 110, "resting at 110° with the heartbeat: nothing starts, and it rests at 110°")
        lid.move(to: 20, over: 1.2)
        say(lid.begins.count == 1, "closing from 110° to 20°: one fold begins")
        let beganAt = lid.fold.reference
        say(beganAt == 90, "it starts from the start angle (90°), since it rested above it")
        let closing = lid.frames.map(\.v.progress)
        var monotone = true
        for i in 1..<closing.count where closing[i] < closing[i - 1] - 1e-9 { monotone = false }
        say(monotone, "while the lid closes the picture only moves one way (\(closing.count) frames)")
        let stoppedAt = lid.t
        lid.hold(1.2)
        let target = (90.0 - 20) / (90 - 4)
        let settled = lid.frames.last { $0.t <= stoppedAt + 1.0 }
        say(abs((settled?.v.progress ?? 0) - target) < 1e-6, String(format: "it settles exactly where the lid is (%.3f, the lid says %.3f)", settled?.v.progress ?? 0, target))
        let lastMoving = lid.frames.last { $0.v.moving && $0.t > stoppedAt && $0.t < stoppedAt + 1.1 }
        let pause = (lastMoving?.t ?? stoppedAt) - stoppedAt
        say(pause < 0.3, String(format: "frames stop %.0f ms after the lid does (a quarter-pixel change is the line)", pause * 1000))
        // steps of whole degrees never show: the smoothed picture moves in smaller steps than the readings
        var rawMax = 0.0, smoothMax = 0.0
        let during = lid.frames.filter { $0.t < stoppedAt }
        for i in 1..<during.count {
            rawMax = max(rawMax, abs(during[i].v.target - during[i - 1].v.target))
            smoothMax = max(smoothMax, abs(during[i].v.progress - during[i - 1].v.progress))
        }
        say(smoothMax < rawMax, String(format: "whole-degree steps are smoothed: largest frame-to-frame change %.4f against the lid's %.4f", smoothMax, rawMax))
        lid.hold(1.0)
        say(lid.count(.clear) == 1, String(format: "held still for 2 s: the desktop comes back (cleared at %.2f s after the lid stopped)", (lid.events.first { $0.e == .clear }?.t ?? 0) - stoppedAt))
        lid.hold(0.6)
        let cover = lid.frames.filter { $0.t > (lid.events.first { $0.e == .clear }?.t ?? 0) }.map(\.v.coverage)
        say(lid.count(.end(failOpen: false)) == 1 && (cover.last ?? 1) < 0.02 && lid.fold.rest == 20 && lid.fold.phase == .armed,
            "the overlay fades out in 0.45 s, then rests at 20° and waits for the next move")

        // nudges from a resting angle below the start angle stay small
        let n = Lid(at: 60)
        n.hold(3)
        n.move(to: 58, over: 0.3)
        n.hold(1)
        say(n.begins.isEmpty, "resting at 60°, a 2° nudge: nothing (the dead band is 3°)")
        n.move(to: 56, over: 0.3)
        n.hold(0.5)
        let p = n.frames.last?.v.progress ?? 1
        say(n.begins.count == 1 && n.fold.reference == 60 && abs(p - 4.0 / 56) < 1e-6,
            String(format: "a 4° nudge starts from where it rested (60°), and stays a 4° change: progress %.3f", p))

        // jitter never counts
        let j = Lid(at: 105)
        j.hold(10, jitter: true)
        say(j.events.isEmpty, "10 s of ±1° jitter at rest: nothing starts")

        // back open: clears at once; a gap: lets go; Esc: lets go
        let o = Lid(at: 110)
        o.hold(2)
        o.move(to: 80, over: 0.5)
        o.move(to: 93, over: 0.4)
        say(o.count(.clear) == 1, "opened back above where it started: the desktop comes back at once, not after the dwell")
        let g = Lid(at: 110) { $0.clearWhenStill = false }            // (so stillness can't clear it first)
        g.hold(2)
        g.move(to: 70, over: 0.5)
        g.gap(3)
        say(g.count(.end(failOpen: true)) == 1, "no reading for 2.5 s mid-fold: it lets go at once")
        let e = Lid(at: 110)
        e.hold(2)
        e.move(to: 70, over: 0.5)
        e.fold.stop(at: e.t)
        say(e.count(.end(failOpen: true)) == 1 && e.fold.phase == .armed, "Esc mid-fold: it lets go at once, and stays armed")

        // clear when still off: it waits for the lid to open
        let k = Lid(at: 110) { $0.clearWhenStill = false }
        k.hold(2)
        k.move(to: 50, over: 0.6)
        k.hold(6)
        say(k.count(.clear) == 0, "Clear when still off: held 6 s, it stays")
        k.move(to: 95, over: 0.5)
        say(k.count(.clear) == 1, "…and clears once the lid opens back")

        // slow, steady closing still counts; the start angle moves where it begins
        let s = Lid(at: 110)
        s.hold(3)
        s.move(to: 60, over: 25, rate: 2)
        say(s.begins.count == 1 && s.count(.clear) == 0, "closing slowly (2° a second) still starts one fold, and it doesn't clear on the way")
        let st = Lid(at: 130) { $0.startAngle = 120 }
        st.hold(2)
        st.move(to: 100, over: 0.5)
        say(st.begins.count == 1 && st.fold.reference == 120, "a start angle of 120°: the fold starts from 120°")

        // the picture not coming: let go
        let r = Lid(at: 110)
        r.autoReady = false
        r.hold(2)
        r.move(to: 70, over: 0.4)
        r.hold(1.2)
        say(r.count(.end(failOpen: true)) == 1, "the desktop's picture doesn't come within a second: it lets go")

        // softness by degrees: barely there at first, strong by 15°
        let d5 = Visual.settled(5 / 86, reference: 90).defocus, d30 = Visual.settled(30 / 86, reference: 90).defocus, d60 = Visual.settled(60 / 86, reference: 90).defocus
        say(d5 < 0.04 && abs(d30 - 0.5) < 0.01 && d60 > 0.75, String(format: "soft by degrees: %.2f at 5°, %.2f at 30°, %.2f at 60°", d5, d30, d60))

        // the sensor as it really is: a fresh reading every 100 ms, in whole degrees (the 60-a-second reports of the
        // live session were Lidfall's own polling, each fresh value repeated six times)
        func tenHz(speed: Double, from a0: Double, to a1: Double, hold: Double = 1.5) -> (frames: [(t: Double, v: Visual)], stopAt: Double, lid: (Double) -> Double) {
            let f = Fold()
            f.onEvent = { e in if e == .begin { f.ready(at: f.track.start) } }
            f.arm(at: 0)
            var t = 0.0
            f.read(Reading(time: 0, angle: a0))
            let moveFor = abs(a1 - a0) / speed, stopAt = 2 + moveFor
            func lid(_ t: Double) -> Double { t < 2 ? a0 : t < stopAt ? a0 + (a1 - a0) * (t - 2) / moveFor : a1 }
            var frames: [(t: Double, v: Visual)] = [], nextReport = 0.1, nextFrame = 0.0, k = 0
            while t < stopAt + hold {
                t += 1.0 / 960
                // (reports 100 ms apart, give or take 8 ms: they don't arrive like clockwork)
                if t >= nextReport { f.read(Reading(time: t, angle: lid(t).rounded())); k += 1; nextReport += 0.1 + 0.008 * sin(Double(k) * 2.4) }
                if let d = f.deadline, t >= d { f.tick(t) }
                if t >= nextFrame { nextFrame += 1.0 / 120; if f.phase == .showing { frames.append((t, f.visual(at: t))) } }
            }
            return (frames, stopAt, lid)
        }
        // a steady close at 50° a second (5° per reading): the picture moves at a steady speed, not in fits
        let steady = tenHz(speed: 50, from: 110, to: 30)
        let mid = steady.frames.filter { $0.t > 2.9 && $0.t < steady.stopAt - 0.1 }.map(\.v.progress)
        let steps = zip(mid.dropFirst(), mid).map { $0 - $1 }
        let mean = steps.reduce(0, +) / Double(max(1, steps.count))
        let sd = (steps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(1, steps.count))).squareRoot()
        say(steps.count > 40 && sd / max(mean, 1e-9) < 0.25, String(format: "a steady close read 10 times a second: the picture's speed varies %.0f%% frame to frame at 120 Hz (gate 25%%; following each 5° step as it came: %.0f%%)",
                                                              sd / max(mean, 1e-9) * 100, Check.stepwiseVariation()))
        // how far behind: the drawn angle against the real lid, while it moves
        let lags = steady.frames.filter { $0.t > 3 && $0.t < steady.stopAt - 0.05 }.map { fr -> Double in
            let drawn = fr.v.angle, real = steady.lid(fr.t)
            return (drawn - real) / 50                                    // seconds, at 50° a second
        }
        let lag = lags.reduce(0, +) / Double(max(1, lags.count))
        say(lag > 0 && lag < 0.2, String(format: "…it's drawn %.0f ms behind the real lid (one reading's interval, and the filter's rounding)", lag * 1000))
        // it stops where the lid stopped, and never goes past it
        let after = steady.frames.filter { $0.t > steady.stopAt }
        let deepest = after.map(\.v.angle).min() ?? 0
        say(deepest >= 30 - 0.3 && abs((after.last?.v.angle ?? 0) - 30) < 0.01, String(format: "when the lid stops at 30°, the picture stops there too (it never went past: lowest %.2f°)", deepest))
        // a fast close (110° a second, 11° per reading): still no overshoot
        let fast = tenHz(speed: 110, from: 115, to: 20)
        let low = fast.frames.filter { $0.t > fast.stopAt }.map(\.v.angle).min() ?? 0
        say(low >= 20 - 0.3, String(format: "a fast close (11° a reading) stops at 20° too, without overshooting (lowest %.2f°)", low))
        // at rest the sensor is asked for no more than it needs
        say(Agent.restInterval(rest: 117, start: 90) > 0.25 && Agent.restInterval(rest: 92, start: 90) == LidSensor.fastest && Agent.restInterval(rest: 160, start: 40) == 0.5,
            String(format: "resting at 117° (start 90°) the sensor reports every %.0f ms; near or below the start angle, every 100 ms", Agent.restInterval(rest: 117, start: 90) * 1000))
    }

    /// How unsteady the picture's speed was when it followed each 10 Hz step through the old spring alone (for the
    /// motion check's comparison): the coefficient of variation of frame-to-frame progress, in %.
    static func stepwiseVariation() -> Double {
        var tilt = 0.0, speed = 0.0, t = 0.0, frames: [Double] = [], next = 0.0, nextReport = 0.1, k = 0, target = 0.0
        let omega = 30.0
        while t < 2 {
            if t >= nextReport { target = (t * 50).rounded() / 86; k += 1; nextReport += 0.1 + 0.008 * sin(Double(k) * 2.4) }   // the same reports
            let h = 1.0 / 960
            speed += (omega * omega * (target - tilt) - 2 * omega * speed) * h
            tilt += speed * h
            t += h
            if t >= next { next += 1.0 / 120; if t > 0.5 { frames.append(tilt) } }
        }
        let d = zip(frames.dropFirst(), frames).map { $0 - $1 }
        let m = d.reduce(0, +) / Double(d.count)
        return (d.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(d.count)).squareRoot() / m * 100
    }

    // MARK: sensor

    static func sensor() {
        let tests: [([UInt8], Int?)] = [([1, 0x6a, 0], 106), ([1, 0x68, 0x01], 360), ([1, 0, 0], 0), ([2, 0x6a, 0], nil), ([1, 0x6a], nil), ([1, 0xff, 0x01], nil)]
        let ok = tests.allSatisfy { b, want in b.withUnsafeBufferPointer { LidSensor.angle($0.baseAddress!, b.count) } == want }
        say(ok, "reports decode: report 1, 9 bits of whole degrees, 0 to 360; anything else is ignored")
        guard LidSensor.present() else { return print("SKIP  this Mac has no lid sensor") }
        say(true, "this Mac has the lid sensor (found in the IORegistry, nothing opened)")
        let s = LidSensor()
        var pushed: [Reading] = []
        s.onReading = { pushed.append($0) }
        guard s.open() else { return say(false, "the sensor opens (shared, read only)") }
        let a = s.readNow()
        let end = Date().addingTimeInterval(2.5)
        while pushed.isEmpty && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        s.close()
        say(a != nil, "one read: the lid is at \(a.map { "\($0)°" } ?? "?")")
        say(!pushed.isEmpty, "a report pushed by the sensor itself within 2.5 s (\(pushed.first.map { "\(Int($0.angle))°" } ?? "none")): no polling needed at rest")
        // its pace, asked of the driver: no lid needs to move, the sensor reports unchanged readings at the interval too
        // (the real Lidfall, if it runs, asks again for its own pace when it sees reports come slower)
        func count(_ interval: Double, for seconds: Double) -> Int {
            let p = LidSensor()
            var n = 0
            p.onReading = { _ in n += 1 }
            guard p.open() else { return -1 }
            p.want(interval)
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))       // (the old pace's last report may still come)
            n = 0
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            p.close()
            return n
        }
        // (the pace is the sensor's, shared: a running Lidfall asks for its own again when it sees reports come slower
        // than it asked, so with one running only the fastest pace can be checked)
        let agentRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "app.lidfall").isEmpty
        let fast = count(LidSensor.fastest, for: 2)
        say(fast >= 17 && fast <= 22, "asked for 100 ms, the sensor pushes \(fast) reports in 2 s by itself (no polling)")
        if agentRunning { print("SKIP  asked for 250 ms: Lidfall itself is running and keeps its own pace on the shared sensor") }
        else { let rest = count(0.25, for: 2); say(rest >= 7 && rest <= 9, "asked for 250 ms, \(rest) in 2 s") }
        let p = LidSensor(passive: true)
        var n = 0
        p.onReading = { _ in n += 1 }
        if p.open() {
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            n = 0
            RunLoop.main.run(until: Date().addingTimeInterval(2.2))
            p.close()
            let agentRuns = !NSRunningApplication.runningApplications(withBundleIdentifier: "app.lidfall").isEmpty
            say(n <= 3 || agentRuns, "closed, it sets the sensor back to its own once a second (\(n) reports in 2.2 s\(agentRuns ? "; Lidfall itself is running and sets its own pace" : ""))")
        }
    }

    // MARK: manifest

    static func manifest() throws {
        guard let url = Bundle.main.url(forResource: "TidewallAddon", withExtension: "json"),
              let m = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw Failure("no TidewallAddon.json in the bundle") }
        let info = Bundle.main.infoDictionary ?? [:]
        say(m["id"] as? String == "lidfall" && m["name"] as? String == "Lidfall" && m["bundleId"] as? String == Bundle.main.bundleIdentifier,
            "id lidfall, name Lidfall, bundleId \(Bundle.main.bundleIdentifier ?? "?")")
        let req = m["requires"] as? [String: Any]
        say(req?["macOS"] as? String == info["LSMinimumSystemVersion"] as? String && req?["arch"] as? [String] == ["arm64"] && req?["hardware"] as? [String] == ["lidAngle"],
            "requires macOS \(info["LSMinimumSystemVersion"] ?? "?") on arm64, and a lid sensor (hardware lidAngle: Tidewall hides it elsewhere)")
        say([m["tagline"], m["homepage"], m["license"]].allSatisfy { !(($0 as? String) ?? "").isEmpty } && (m["size"] as? Int ?? 0) > 0
            && ((m["features"] as? [[String: String]]) ?? []).count == 3 && ((m["tint"] as? [String]) ?? []).count == 2 && m["license"] as? String == "GPL-3.0",
            "tagline, homepage, GPL-3.0, size, three features, tint")
        if let name = m["preview"] as? String, let pic = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: (name as NSString).pathExtension),
           let src = CGImageSourceCreateWithURL(pic as CFURL, nil), let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            let bytes = (try? FileManager.default.attributesOfItem(atPath: pic.path)[.size] as? Int) ?? 0
            say(w >= 1100 && w <= 1300 && h >= 680 && h <= 820 && bytes < 300_000, "preview \(name): \(w)×\(h), \(bytes / 1000) KB")
        } else { say(false, "the manifest's preview is in the bundle") }
        let live = m["livePreview"] as? [String: Any]
        say(live?["width"] as? Int == Int(Scene.pointSize.width) && live?["height"] as? Int == Int(Scene.pointSize.height) && !((live?["label"] as? String) ?? "").isEmpty
            && !((live?["hint"] as? String) ?? "").isEmpty && live?["caption"] as? String == "effect" && live?["controls"] as? [String] == ["strength", "softness", "shadow"],
            "livePreview: \(Int(Scene.pointSize.width))×\(Int(Scene.pointSize.height)), the window's stage (Embed draws it for Tidewall), with a label, a hint, the effect as its caption and its look beside it")
        let power = m["power"] as? [String: Any] ?? [:]
        var items: [[String: Any]] = [power.merging(["type": "toggle", "label": m["name"] ?? ""]) { a, _ in a }]
        for sec in m["sections"] as? [[String: Any]] ?? [] {
            say(!((sec["title"] as? String) ?? "").isEmpty, "a section with a title: \(sec["title"] ?? "?")")
            items += sec["items"] as? [[String: Any]] ?? []
        }
        let keys = items.compactMap { $0["key"] as? String }, fields = Set(Settings.fields.map(\.key))
        say(keys.count == items.count && Set(keys).count == keys.count, "every item has a key, each once")
        say(Set(keys) == fields, "the manifest names exactly Settings' fields (\(keys.count))" + (Set(keys) == fields ? "" : ": missing \(fields.subtracting(keys).sorted()), unknown \(Set(keys).subtracting(fields).sorted())"))
        let menu = m["menu"] as? [String] ?? []
        say(!menu.isEmpty && menu.allSatisfy { k in keys.contains(k) && ["toggle", "choice"].contains(items.first { $0["key"] as? String == k }?["type"] as? String ?? "") },
            "the menu names toggles and choices it has (\(menu.joined(separator: ", ")))")
        let actions = m["actions"] as? [[String: Any]] ?? []
        say(actions.allSatisfy { a in (a["action"] as? String).map(Addon.actions.contains) == true && !((a["label"] as? String) ?? "").isEmpty && a["action"] as? String != "open" }
            && actions.contains { $0["action"] as? String == "try" }, "actions name ones it takes, each labelled, Try It among them")
        func number(_ v: Any?) -> Double? { (v as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue } }
        func isBool(_ v: Any?) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }
        let s = Settings.shared
        var problems = 0
        func check(_ ok: Bool, _ what: String) { if !ok { problems += 1; say(false, what) } }
        for it in items {
            guard let key = it["key"] as? String, let f = Settings.field(key) else { continue }
            let type = it["type"] as? String ?? "", d = it["default"]
            check(it["label"] as? String == f.label, "\(key): label \"\(it["label"] ?? "")\" is the panel's \"\(f.label)\"")
            check(it["help"] as? String == f.help, "\(key): help is the panel's")
            switch f.kind {
            case .toggle:
                check(type == "toggle" && isBool(d) && d as? Bool == Settings.defaults[key] as? Bool, "\(key): a toggle, default \(Settings.defaults[key] ?? "?")")
                check(s.wire(key) as? Bool == d as? Bool, "\(key): the state sends its default")
            case .choice(let options):
                let raw = it["options"] as? [Any] ?? []
                let values = raw.map { ($0 as? String) ?? (($0 as? [String: Any])?["value"] as? String) ?? "?" }
                let words = raw.map { ($0 as? String) ?? (($0 as? [String: Any])?["label"] as? String) ?? "?" }
                check(type == "choice" && values == options, "\(key): a choice of \(options.joined(separator: ", ")) (is \(values.joined(separator: ", ")))")
                check(words == (f.words ?? options), "\(key): its choices read \((f.words ?? options).joined(separator: ", "))")
                if key == "effect" {           // (each effect's line beside Tidewall's live preview: the window's own words)
                    let helps = raw.map { ($0 as? [String: Any])?["help"] as? String ?? "" }
                    check(helps == options.map { o in Effect(rawValue: o).map { $0.about + ($0.needsDesktop ? " Uses Screen Recording." : " No permission needed.") } ?? "?" },
                          "effect: each option's help is its lines in the window (what it does, what it needs)")
                }
                check(d as? String == Settings.defaults[key] as? String && s.wire(key) as? String == d as? String, "\(key): default \(d ?? "none") is Settings' and the state's")
            case .slider(let r):
                check(type == "slider" && number(it["min"]) == r.lowerBound && number(it["max"]) == r.upperBound && (number(it["step"]) ?? 0) > 0,
                      "\(key): a slider from \(r.lowerBound) to \(r.upperBound)")
                check(number(d) == Settings.defaults[key] as? Double && s.wire(key) as? Double == number(d), "\(key): default \(d ?? "none") is Settings' and the state's")
            }
            if let dep = it["dependsOn"] {
                func holds(_ x: Any) -> Bool {
                    if let k = x as? String { return keys.contains(k) }
                    if let list = x as? [Any] { return list.allSatisfy(holds) }
                    guard let o = x as? [String: Any], let k = o["key"] as? String, let df = Settings.field(k) else { return false }
                    guard let v = o["is"] ?? o["not"] else { return true }
                    if case .choice(let options) = df.kind { return (v as? String).map(options.contains) ?? false }
                    return true
                }
                check(holds(dep), "\(key): dependsOn names settings and values it has")
            }
        }
        say(problems == 0, "every item's label, help, kind, range, default and words match Settings (\(items.count) items)")
    }

    // MARK: a test copy of the agent

    /// Reads a test copy's lines as they come.
    final class Copy {
        let process = Process()
        private(set) var said = ""
        init(_ args: [String]) throws {
            let out = Pipe()
            process.executableURL = Bundle.main.executableURL
            process.arguments = args + ["-ApplePersistenceIgnoreState", "YES"]
            process.standardOutput = out
            out.fileHandleForReading.readabilityHandler = { [weak self] h in
                let text = String(decoding: h.availableData, as: UTF8.self)
                DispatchQueue.main.async { self?.said += text }
            }
            try process.run()
        }
        var pid: Int32 { process.processIdentifier }
        func lines(_ prefix: String) -> [String] { said.components(separatedBy: "\n").filter { $0.hasPrefix(prefix) } }
        /// Waits until a line containing `text` appears after the `after`th line with that text.
        @discardableResult
        func wait(for text: String, after n: Int = 0, within seconds: Double) -> Bool {
            let end = Date().addingTimeInterval(seconds * Check.slack)
            while Date() < end {
                if said.components(separatedBy: "\n").filter({ $0.contains(text) }).count > n { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            return false
        }
        func count(_ text: String) -> Int { said.components(separatedBy: "\n").filter { $0.contains(text) }.count }
        func quit() {
            guard process.isRunning else { return }
            process.terminate()
            let end = Date().addingTimeInterval(3)
            while process.isRunning && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    final class Ear: NSObject {
        let id: String
        private(set) var states: [[String: Any]] = []
        init(_ id: String, _ name: Notification.Name) {
            self.id = id
            super.init()
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(heard(_:)), name: name, object: nil, suspensionBehavior: .deliverImmediately)
        }
        @objc private func heard(_ n: Notification) {
            if let i = n.userInfo as? [String: Any], i["id"] as? String == id { states.append(i) }
        }
        /// The first state since `since` that passes `ok`, waiting up to `seconds` (stretched by Check.slack where timing
        /// only warns). `stretch: false` for a wait that must come back empty ("nothing arrives within 1 s"): stretched,
        /// it would only catch the next ordinary state, and push every later step past the pretend Tidewall's hello.
        func state(since: Int, within seconds: Double, stretch: Bool = true, _ ok: ([String: Any]) -> Bool = { _ in true }) -> [String: Any]? {
            let end = Date().addingTimeInterval(seconds * (stretch ? Check.slack : 1))
            repeat {
                if let s = states.dropFirst(since).first(where: ok) { return s }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < end
            return nil
        }
    }

    static func post(_ name: Notification.Name, _ info: [String: Any]) {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: info, deliverImmediately: true)
    }

    /// Clears a test copy's settings and caches, before and after.
    static func scrub(_ id: String) {
        UserDefaults.standard.removePersistentDomain(forName: "app.lidfall.test-" + id)
        try? FileManager.default.removeItem(at: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("app.lidfall.test-" + id))
    }

    // MARK: addon: a pretend Tidewall

    static func addon() throws {
        let id = "testfall"
        precondition(id != "lidfall")
        scrub(id)
        defer { scrub(id) }
        func values(_ s: [String: Any]?) -> [String: Any] { s?["values"] as? [String: Any] ?? [:] }
        func set(_ key: String, _ value: Any, to: String = id) { post(Addon.Name.set, ["id": to, "key": key, "value": value]) }
        func hello(_ pid: Int32, _ mode: String?) { post(Addon.Name.hello, ["pid": Int(pid), "menuBar": mode.map { [id: $0] } ?? [String: String]()]) }
        func sleeper() throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sleep")
            p.arguments = ["120"]
            try p.run()
            return p
        }
        guard let url = Bundle.main.url(forResource: "TidewallAddon", withExtension: "json"),
              let m = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw Failure("no manifest in the bundle") }
        let items = ((m["sections"] as? [[String: Any]]) ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] }
        let keys = Set(items.compactMap { $0["key"] as? String } + [(m["power"] as? [String: Any])?["key"] as? String ?? ""])

        let ear = Ear(id, Addon.Name.state), asks = Ear(id, Addon.Name.request), panelEar = Ear(id, Addon.Name.panelState)
        let app = try Copy(["-addonID", id, "-menuBarIcon", "YES", "-helloTimeout", "4"])     // (on: it reads the lid, passively, and never draws)
        defer { app.quit() }
        let first = ear.state(since: 0, within: 15)
        say(first != nil, "a state at launch")
        guard let first else { return }
        say(Set(first.keys) == ["id", "pid", "version", "values", "menuHidden"], "the state holds id, pid, version, values and menuHidden, nothing else")
        say((first["pid"] as? NSNumber)?.int32Value == app.pid && first["version"] as? String == Addon.version && first["menuHidden"] as? Bool == false,
            "its pid and version (\(first["version"] ?? "?")), and its icon isn't hidden")
        let v = values(first)
        say(Set(v.keys) == keys, "values name exactly the manifest's keys (\(v.count))")
        say(v.values.allSatisfy { PropertyListSerialization.propertyList($0, isValidFor: .binary) }, "every value is a property-list value")
        say(v["enabled"] as? Bool == true && v["effect"] as? String == "Card" && v["startAngle"] as? Double == 90 && v["capture"] as? String == "Live",
            "the defaults: on, Card, 90°, live desktop")
        say(app.wait(for: "[icon] shown", within: 3), "its own icon shows (Menu bar icon on, no Tidewall); a test copy only says so")

        var tidewall = try sleeper()
        defer { if tidewall.isRunning { tidewall.terminate() } }
        var n = ear.states.count
        hello(tidewall.processIdentifier, "tidewall")
        say(ear.state(since: n, within: 3) { $0["menuHidden"] as? Bool == true } != nil && app.wait(for: "[icon] hidden", within: 2),
            "hello with \"tidewall\": the icon hides")

        func check(_ what: String, _ key: String, _ value: Any, _ ok: @escaping (Any?) -> Bool) {
            let n = ear.states.count
            set(key, value)
            let s = ear.state(since: n, within: 3)
            say(s != nil && ok(values(s)[key]), "\(what): \(key) is \(values(s)[key] ?? "missing")")
        }
        check("set a number", "softness", 0.25) { $0 as? Double == 0.25 }
        check("too big: brought into range", "startAngle", 500) { $0 as? Double == 140 }
        check("too small: brought into range", "startAngle", 3) { $0 as? Double == 40 }
        check("a switch's value for a number: ignored", "startAngle", true) { $0 as? Double == 40 }
        check("a word for a switch: ignored", "clearWhenStill", "yes") { $0 as? Bool == true }
        check("set a switch", "clearWhenStill", false) { $0 as? Bool == false }
        check("set a choice", "effect", "Fold") { $0 as? String == "Fold" }
        check("a choice it doesn't have: ignored", "effect", "Iris") { $0 as? String == "Fold" }
        check("set a choice whose words differ from its values", "capture", "Still") { $0 as? String == "Still" }
        check("a choice's words instead of its value: ignored", "capture", "Still frame (lighter)") { $0 as? String == "Still" }
        n = ear.states.count
        set("nope", 1)
        say(ear.state(since: n, within: 3).map { values($0)["nope"] == nil && values($0).count == keys.count } ?? false, "an unknown key: ignored")
        n = ear.states.count
        set("menuBarIcon", false)
        say(ear.state(since: n, within: 2).map { values($0)["menuBarIcon"] == nil } ?? false && !app.said.contains("[addon] set menuBarIcon: applied"),
            "the panel's own settings can't be set by Tidewall")
        n = ear.states.count
        set("softness", 0.9, to: "otherfall")
        say(ear.state(since: n, within: 1, stretch: false) == nil && values(ear.states.last)["softness"] as? Double == 0.25, "a set for another add-on: not taken")

        // opened again (SIGUSR1 stands in): it asks Tidewall for its anchor, and opens its panel from it. The agent waits
        // 1 s for Tidewall's answer, then opens at the top right (as it should). On a busy Mac the notices can take longer
        // than that: where timing only warns (`soft`), a lost race is closed and tried again, 3 times at most, and then is
        // a WARN; that it asked, and that a panel opened, stay hard.
        let screen = NSScreen.screens[0], anchor = CGRect(x: screen.frame.midX - 15, y: screen.frame.maxY - 24, width: 30, height: 24)
        let under = String(format: "[panel] opens under %.0f,%.0f,30,24", anchor.minX, anchor.minY), topRight = "[panel] opens at the top right"
        var askedOK = false, fromAnchor = false, opened = false, tries = 0
        repeat {
            tries += 1
            let k = asks.states.count, u = app.count(under), t = app.count(topRight), c = app.count("[panel] closed")
            kill(app.pid, SIGUSR1)
            let asked = asks.state(since: k, within: 1.5)
            askedOK = asked?["request"] as? String == "openPanel" && Set(asked?.keys.map { $0 } ?? []) == ["id", "request"]
            if askedOK { post(Addon.Name.action, ["id": id, "action": "open", "anchor": [anchor.minX, anchor.minY, anchor.width, anchor.height]]) }
            let end = Date().addingTimeInterval(2 * slack)
            while Date() < end && app.count(under) == u && app.count(topRight) == t { wait(0.03) }
            fromAnchor = app.count(under) > u
            opened = fromAnchor || app.count(topRight) > t
            if !fromAnchor && opened && relaxed != nil && tries < 3 {
                post(Addon.Name.panelAction, ["id": id, "action": "closePanel"])
                _ = app.wait(for: "[panel] closed", after: c, within: 5)
                wait(0.5)
                continue
            }
            break
        } while true
        say(askedOK, "opened again while governed: it asks Tidewall for its anchor")
        if fromAnchor { say(true, "Tidewall answers with open and its anchor: the panel opens from it" + (tries > 1 ? " (try \(tries))" : "")) }
        else {
            say(opened, "…and a panel opens all the same (at the top right, when Tidewall's answer comes too late)")
            soft(false, "Tidewall answers with open and its anchor: the panel opens from it (\(tries) tries: the answer came after the 1 s the agent waits)")
        }
        let p0 = panelEar.states.count
        say(panelEar.state(since: p0 > 0 ? p0 - 1 : 0, within: 10) { $0["governed"] as? Bool == true } != nil, "the panel process says hello and the agent answers with the panel's state")
        var closed = app.count("[panel] closed")
        post(Addon.Name.panelAction, ["id": id, "action": "closePanel"])
        say(app.wait(for: "[panel] closed", after: closed, within: 5), "the panel closes, and its process ends")
        let k = asks.states.count, t = app.count(topRight)
        kill(app.pid, SIGUSR1)
        say(asks.state(since: k, within: 1) != nil && app.wait(for: topRight, after: t, within: 2.5),
            "no answer within a second: it opens at the top right of the main screen")
        closed = app.count("[panel] closed")
        post(Addon.Name.panelAction, ["id": id, "action": "closePanel"])
        _ = app.wait(for: "[panel] closed", after: closed, within: 5)

        // the panel's own setting goes through the panel's channel
        n = panelEar.states.count
        post(Addon.Name.panelSet, ["id": id, "key": "menuBarIcon", "value": false])
        say(app.wait(for: "[panel] set menuBarIcon: applied", within: 2), "the panel can set its own settings (Menu bar icon)")

        n = ear.states.count
        hello(tidewall.processIdentifier, "tidewall")
        _ = ear.state(since: n, within: 3)
        n = ear.states.count
        let t0 = Date()
        tidewall.terminate()
        say(ear.state(since: n, within: 3) { $0["menuHidden"] as? Bool == false } != nil, String(format: "Tidewall quits: no longer governed in %.2f s", Date().timeIntervalSince(t0)))
        tidewall = try sleeper()
        n = ear.states.count
        let shownBefore = app.count("[icon] shown")
        hello(tidewall.processIdentifier, "both")
        say(ear.state(since: n, within: 3).map { $0["menuHidden"] as? Bool == false } ?? false && app.wait(for: "[icon] shown", after: shownBefore - 1, within: 2),
            "hello with \"both\": its own icon shows (the switch you flipped in Tidewall), even with Menu bar icon off")
        n = ear.states.count
        hello(tidewall.processIdentifier, "tidewall")
        say(ear.state(since: n, within: 3).map { $0["menuHidden"] as? Bool == true } ?? false, "hello with \"tidewall\" again: governed")
        let other = try sleeper()
        defer { if other.isRunning { other.terminate() } }
        n = ear.states.count
        hello(other.processIdentifier, nil)
        say(ear.state(since: n, within: 1, stretch: false) == nil, "a hello from another Tidewall that doesn't name it: not for it")
        n = ear.states.count
        let t1 = Date()
        say(ear.state(since: n, within: 8) { $0["menuHidden"] as? Bool == false } != nil,
            String(format: "no hello for the timeout (4 s here, 150 s really): no longer governed after %.1f s", Date().timeIntervalSince(t1)))

        // Try It: a pretend lid, through the real state machine (a test copy draws nothing)
        let offs = app.count("[fold] off"), arms = app.count("[fold] armed")
        set("enabled", false)
        say(app.wait(for: "[fold] off", after: offs, within: 3), "switched off from Tidewall: the sensor closes and nothing runs")
        set("enabled", true)
        let armed = app.wait(for: "[fold] armed", after: arms, within: 3)
        if LidSensor.present() { say(armed, "switched on again: armed") }
        if armed {
            post(Addon.Name.action, ["id": id, "action": "try"])
            say(app.wait(for: "[try] plays", within: 2) && app.wait(for: "[fold] begins", within: 3) && app.wait(for: "[fold] clears", within: 5)
                && app.wait(for: "[fold] ends", within: 3) && app.wait(for: "[try] done", within: 3),
                "Try It: the try action plays one fold through the state machine: begins, clears, ends")
        } else { print("SKIP  Try It: no lid sensor here, so nothing arms") }
        post(Addon.Name.action, ["id": id, "action": "checkUpdate"])
        say(app.wait(for: "[addon] action checkUpdate", within: 2) && app.wait(for: "[update] off", within: 2), "the checkUpdate action arrives (a test copy never updates)")
        post(Addon.Name.action, ["id": id, "action": "quit"])
        let end = Date().addingTimeInterval(5)
        while app.process.isRunning && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        say(!app.process.isRunning, "the quit action quits it")
        let again = try Copy(["-addonID", id])
        defer { again.quit() }
        n = ear.states.count
        let v2 = values(ear.state(since: n, within: 15))
        say(v2["softness"] as? Double == 0.25 && v2["startAngle"] as? Double == 40 && v2["effect"] as? String == "Fold" && v2["capture"] as? String == "Still",
            "started again: the settings Tidewall changed were saved")
        say(Addon.rect([10, 20, 30, 24] as [NSNumber]) == CGRect(x: 10, y: 20, width: 30, height: 24) && Addon.rect(["a"]) == nil && Addon.rect([1, 2, -3, 4] as [NSNumber]) == nil,
            "anchors are read, and nonsense is not")
    }
}
