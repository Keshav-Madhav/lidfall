import AppKit
import CryptoKit

extension Check {
    // MARK: what a process costs

    struct Usage {
        let footprint: Double      // MB, as Activity Monitor's Memory column counts it
        let cpu: Double            // seconds
        let wakeups: UInt64
        static func of(_ pid: Int32) -> Usage? {
            var info = rusage_info_v4()
            let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
            guard r == 0 else { return nil }
            var tb = mach_timebase_info_data_t()
            mach_timebase_info(&tb)
            let ticks = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom)
            return Usage(footprint: Double(info.ri_phys_footprint) / 1_048_576, cpu: ticks / 1e9, wakeups: info.ri_interrupt_wkups + info.ri_pkg_idle_wkups)
        }
    }

    static func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Memory now, and CPU and wake-ups over `seconds` (the lowest memory of three looks: a sample can land mid-alloc).
    static func measure(_ pid: Int32, over seconds: Double) -> (mb: Double, core: Double, wakes: Double)? {
        guard let a = Usage.of(pid) else { return nil }
        wait(seconds)
        guard let b = Usage.of(pid) else { return nil }
        var mb = b.footprint
        for _ in 0..<2 { wait(0.3); if let u = Usage.of(pid) { mb = min(mb, u.footprint) } }
        return (mb, (b.cpu - a.cpu) / seconds * 100, Double(b.wakeups - a.wakeups) / seconds)
    }

    // MARK: resident: the agent at rest

    /// The resident process, as it lives: a test copy (it draws nothing) with the real lid sensor read passively.
    static func resident() throws {
        let id = "testres"
        scrub(id)
        defer { scrub(id) }
        print("load average \(load) (the machine's own load lands in CPU figures; memory doesn't care)")
        // off (governed by Tidewall it stays, sensor closed)
        let off = try Copy(["-addonID", id, "-enabled", "NO"])
        wait(6)
        if let m = measure(off.pid, over: 15) {
            soft(m.core < 0.05, String(format: "off: %.1f MB, %.3f%% of a core, %.1f wake-ups a second (sensor closed, no timers)", m.mb, m.core, m.wakes))
        }
        off.quit()
        // the floor: this same binary as an empty AppKit app (no sensor, no Tidewall, nothing)
        let bare = Process()
        bare.executableURL = Bundle.main.executableURL
        bare.arguments = ["--bare", "-ApplePersistenceIgnoreState", "YES"]
        try bare.run()
        wait(6)
        let floor = measure(bare.processIdentifier, over: 2)?.mb ?? 8
        bare.terminate()
        note(String(format: "floor: this binary as an empty AppKit app, %.1f MB", floor))
        guard LidSensor.present() else { return print("SKIP  armed: this Mac has no lid sensor") }
        // (it sets the sensor's pace as the real agent does, so the cost measured is the real one; with the real Lidfall
        // running, that one sets the pace for both, and two setters would only fight over the shared sensor)
        let agentRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "app.lidfall").isEmpty
        let a = try Copy(["-addonID", id, "-enabled", "YES", "-coolAfter", "2"] + (agentRunning ? [] : ["-sensorWrites", "YES"]))
        defer { a.quit() }
        say(a.wait(for: "[fold] armed", within: 6), "armed: the sensor opens and the machine waits")
        wait(6)
        guard let m = measure(a.pid, over: 30) else { throw Failure("can't read the test copy's usage") }
        say(m.mb - floor <= 1.5, String(format: "armed, lid resting: %.1f MB, %.1f MB over an empty AppKit app (gate 1.5 MB over; PLAN asked 8 MB in all; Foldbook's agent: 12 to 15 MB)", m.mb, m.mb - floor))
        let pace = Agent.restInterval(rest: Double(LidSensor(passive: true).readOnce() ?? 110), start: 90)
        soft(m.core <= 0.05 * max(1, 0.25 / pace), String(format: "armed, lid resting: %.4f%% of a core over 30 s (gate 0.05%% at 4 reports a second, scaled to the pace), %.1f wake-ups a second (the lid's angle asks for a report every %.0f ms)",
                                                       m.core, m.wakes, pace * 1000))
        // a fold's work, then rest
        kill(a.pid, SIGUSR2)
        var peak = 0.0
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if let u = Usage.of(a.pid) { peak = max(peak, u.footprint) }
            wait(0.1)
            if a.count("pretend fold drawn") > 0 { break }
        }
        say(a.wait(for: "pretend fold drawn", within: 5), String(format: "a fold's work (Metal, a native picture, blur chain, 120 frames off screen): peak %.0f MB", peak))
        say(a.wait(for: "Metal released", within: 6), "a few seconds after the fold, Metal is let go")
        wait(3)
        if let after = measure(a.pid, over: 10) {
            say(after.mb <= 15.5, String(format: "3 s after letting go: %.1f MB (gate 15.5 MB; the driver frees memory late)", after.mb))
            soft(after.core <= 0.05 * max(1, 0.25 / pace), String(format: "…and back to %.4f%% of a core (the same gate as armed, scaled to the pace)", after.core))
        }
    }

    // MARK: panel: open and close it 20 times

    static func panelCycles() throws {
        let id = "testpan"
        scrub(id)
        defer { scrub(id) }
        let a = try Copy(["-addonID", id, "-enabled", "NO"])
        defer { a.quit() }
        let ear = Ear(id, Addon.Name.panelState)
        _ = Ear(id, Addon.Name.state).state(since: 0, within: 15)
        wait(4)
        guard let before = measure(a.pid, over: 2) else { throw Failure("can't read the test copy") }
        var times: [Double] = [], closed = 0
        for i in 1...20 {
            let n = ear.states.count, t0 = Date()
            post(Addon.Name.action, ["id": id, "action": "open"])
            guard ear.state(since: n, within: 10) != nil else { say(false, "cycle \(i): the panel came up"); break }
            times.append(Date().timeIntervalSince(t0))
            post(Addon.Name.panelAction, ["id": id, "action": "closePanel"])
            if a.wait(for: "[panel] closed", after: i - 1, within: 5) { closed += 1 }
        }
        say(closed == 20, String(format: "20 times the panel opened (its process up and talking in %.2f s median) and closed, its process gone each time", median(times)))
        let left = Update.run("/usr/bin/pgrep", ["-f", "--", "--panel -addonID \(id)"]).output.split(separator: "\n").count
        say(left == 0, "no panel process left behind (\(left))")
        wait(3)
        if let after = measure(a.pid, over: 2) {
            say(after.mb - before.mb <= 0.3, String(format: "the agent's memory is unchanged: %.2f MB before, %.2f MB after 20 panels", before.mb, after.mb))
        }
    }

    // MARK: update

    static func update(_ dir: String?) throws {
        let key = Curve25519.Signing.PrivateKey(), pub = key.publicKey.rawRepresentation.base64EncodedString()
        func feed(_ m: Data, notes: String = "notes") throws -> [String: Any] {
            ["version": "2.0.0", "url": "https://github.com/x/y.zip", "sha256": String(repeating: "ab", count: 32), "size": 1000,
             "minimumSystemVersion": "14.0", "notes": notes, "signature": try key.signature(for: m).base64EncodedString()]
        }
        let right = Release.message(version: "2.0.0", sha: String(repeating: "ab", count: 32), size: 1000, minOS: "14.0", notes: "notes")
        func other(_ line: String) -> Data { Data(String(decoding: right, as: UTF8.self).replacingOccurrences(of: "lidfall-update-v1", with: line).utf8) }
        say(Release(feed: try feed(right))?.isSigned(by: [pub]) == true, "a release signed with the key is taken")
        say(Release(feed: try feed(right))?.isSigned(by: [Update.publicKey]) == false, "…and not with another key")
        say(Release(feed: try feed(right, notes: "other notes"))?.isSigned(by: [pub]) == false, "changed notes break the signature")
        say(try Release(feed: feed(other("tidewall-update-v1")))?.isSigned(by: [pub]) == false && Release(feed: feed(other("afterglow-update-v1")))?.isSigned(by: [pub]) == false,
            "a signature made for Tidewall's or Afterglow's updates doesn't pass as Lidfall's")
        say(Data(base64Encoded: Update.publicKey)?.count == 32 && (try? Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: Update.publicKey)!)) != nil,
            "the app ships a real Ed25519 public key")
        let keyFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/lidfall/update-signing.key")
        if let text = try? String(contentsOf: keyFile, encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
           let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: keyFile.path)
            say(k.publicKey.rawRepresentation.base64EncodedString() == Update.publicKey && (attrs?[.posixPermissions] as? Int) == 0o600,
                "the update key in ~/.config/lidfall is the app's (its public half matches; mode 600)")
        } else { print("SKIP  no update key on this Mac (only the release Mac has one)") }
        say(Update.newer("1.10.0", than: "1.9.2") && !Update.newer("1.1", than: "1.1.0") && Update.mayDownload(URL(string: "https://github.com/a")!)
            && (Update.testFeed || !Update.mayDownload(URL(string: "https://example.com/a")!)), "versions compare; only GitHub over https")
        if !Update.devBuild {
            let set = ProcessInfo.processInfo.environment.keys.filter { $0.hasPrefix("LIDFALL_UPDATE_") }.sorted()
            say(Update.env.isEmpty && !Update.mayDownload(URL(fileURLWithPath: "/tmp/Lidfall-v9.9.9.zip")),
                "a release build ignores the LIDFALL_UPDATE_* test variables (set here: \(set.isEmpty ? "none" : set.joined(separator: ", ")))")
        }
        guard let dir, let feedFile = ProcessInfo.processInfo.environment["LIDFALL_UPDATE_FEED"].flatMap(URL.init(string:)) else {
            return print("(no test feed: tools/update-test.sh runs the rest)")
        }
        guard Update.devBuild else { throw Failure("a release build ignores test feeds") }
        let fm = FileManager.default
        defer { try? fm.removeItem(at: Update.work); try? fm.removeItem(at: Update.caches) }
        func fresh() -> (String, String) { try? fm.removeItem(at: Update.stagedFile); return Update.check(manual: false) }
        let got = fresh(), staged = Update.work.appendingPathComponent("9.9.9/Lidfall.app")
        say(got.0 == "ready" && fm.fileExists(atPath: staged.path) && Update.staged?.version == "9.9.9", "the test release is fetched, checked and staged (\(got.0): \(got.1))")
        let zip = URL(fileURLWithPath: dir).appendingPathComponent("Lidfall-v9.9.9.zip"), good = try Data(contentsOf: zip)
        var bad = good
        bad[bad.count / 2] ^= 0xff
        try bad.write(to: zip)
        let tampered = fresh()
        try good.write(to: zip)
        say(tampered.0 == "failed" && tampered.1 == "checksum mismatch", "a changed zip is refused (\(tampered.1))")
        let json = try Data(contentsOf: feedFile)
        var j = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        j["notes"] = "something else"
        try JSONSerialization.data(withJSONObject: j).write(to: feedFile)
        let unsigned = fresh()
        try json.write(to: feedFile)
        say(unsigned.0 == "failed" && unsigned.1.contains("isn’t signed"), "changed update information is refused (\(unsigned.1))")
        _ = fresh()
        let hash = Update.codeHash(staged) ?? ""
        say(!hash.isEmpty, "the staged copy's code signature verifies")
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
        for comesUp in [true, false] {
            let place = URL(fileURLWithPath: dir).appendingPathComponent(comesUp ? "swap-ok" : "swap-back"), app = place.appendingPathComponent("Lidfall.app")
            try? fm.removeItem(at: place)
            try fm.createDirectory(at: place, withIntermediateDirectories: true)
            Update.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, app.path])
            let new = place.appendingPathComponent("new/Lidfall.app")
            Update.run("/usr/bin/ditto", [staged.path, new.path])
            let alive = place.appendingPathComponent("alive"), result = place.appendingPathComponent("result")
            let script = Update.installScript(app: app, new: new, previous: place.appendingPathComponent("previous.app"), alive: alive, result: result,
                                              version: "9.9.9", hash: hash, from: Addon.version, pid: ended.processIdentifier, waits: 15, opener: "/usr/bin/true")
            let sh = Process()
            sh.executableURL = URL(fileURLWithPath: "/bin/sh")
            sh.arguments = ["-c", script]
            try sh.run()
            let end = Date().addingTimeInterval(10)
            while sh.isRunning && Date() < end {
                if comesUp, version(app) == "9.9.9", !fm.fileExists(atPath: alive.path) { try "9.9.9".write(to: alive, atomically: true, encoding: .utf8) }
                wait(0.1)
            }
            let said = (try? String(contentsOf: result, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nothing"
            if comesUp {
                say(said == "ok 9.9.9" && version(app) == "9.9.9" && !fm.fileExists(atPath: place.appendingPathComponent("previous.app").path),
                    "the helper swaps the new copy in and lets the old one go once it's up (\(said))")
            } else {
                say(said == "rolledback 9.9.9" && version(app) == Addon.version, "a new copy that never comes up is replaced by the old one again (\(said))")
            }
            try? fm.removeItem(at: place)
        }
    }
}
