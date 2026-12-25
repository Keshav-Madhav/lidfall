import AppKit

/// Where a fold's time and memory go, moment by moment: a test copy started with `-trace YES` logs each step of a fold
/// (`[trace]` lines: time since the fold began, CPU this process spent since then, its footprint), and
/// `--check foldprobe` reads them back. Only test copies trace; the real agent never pays for it.
enum Trace {
    static let on = Addon.isTestCopy && UserDefaults.standard.bool(forKey: "trace")
    private static var t0 = 0.0, c0 = 0.0, frames = 0, frameCPU = 0.0

    static var cpu: Double {
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        return Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
    }
    static var threadCPU: Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }
    static var footprint: Double {
        var vm = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return kr == KERN_SUCCESS ? Double(vm.phys_footprint) / 1_048_576 : 0
    }

    static func start(_ what: String) {
        guard on else { return }
        (t0, c0, frames, frameCPU) = (CACurrentMediaTime(), cpu, 0, 0)
        threadsAtStart = threads()
        mark(what)
    }

    /// Every thread's CPU so far (seconds) and its name, by thread id.
    private static var threadsAtStart: [UInt64: (String, Double)] = [:]
    static func threads() -> [UInt64: (String, Double)] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [:] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)) }
        var out: [UInt64: (String, Double)] = [:]
        for i in 0..<Int(count) {
            let th = list[i]
            defer { mach_port_deallocate(mach_task_self_, th) }
            var basic = thread_basic_info()
            var n = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            guard withUnsafeMutablePointer(to: &basic, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_info(th, thread_flavor_t(THREAD_BASIC_INFO), $0, &n) } }) == KERN_SUCCESS else { continue }
            var ident = thread_identifier_info()
            var m = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
            guard withUnsafeMutablePointer(to: &ident, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(m)) { thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &m) } }) == KERN_SUCCESS else { continue }
            var name = [CChar](repeating: 0, count: 64)
            if let pt = pthread_from_mach_thread_np(th) { pthread_getname_np(pt, &name, 64) }
            var label = String(cString: name)
            if label.isEmpty, ident.dispatch_qaddr != 0, let q = UnsafePointer<UnsafeRawPointer?>(bitPattern: UInt(ident.dispatch_qaddr))?.pointee {
                label = String(cString: __dispatch_queue_get_label(unsafeBitCast(q, to: DispatchQueue.self)))
            }
            let secs = Double(basic.user_time.seconds + basic.system_time.seconds) + Double(basic.user_time.microseconds + basic.system_time.microseconds) / 1e6
            out[ident.thread_id] = (label.isEmpty ? "thread \(ident.thread_id)" : label, secs)
        }
        return out
    }

    static func mark(_ what: String) {
        guard on else { return }
        Addon.log(String(format: "[trace] %7.1f ms  cpu %6.1f ms  %6.1f MB  %@", (CACurrentMediaTime() - t0) * 1000, (cpu - c0) * 1000, footprint, what))
    }

    /// One frame's main-thread work, in seconds of this thread's CPU.
    static func frame(_ seconds: Double) {
        guard on else { return }
        frames += 1
        frameCPU += seconds
    }

    static func summary() {
        guard on, frames > 0 else { return }
        let now = threads()
        var by: [String: Double] = [:]
        for (id, (name, secs)) in now { by[name, default: 0] += secs - (threadsAtStart[id]?.1 ?? 0) }
        mark("CPU by thread: " + by.sorted { $0.value > $1.value }.prefix(7).map { String(format: "%@ %.1f ms", $0.key, $0.value * 1000) }.joined(separator: ", "))
        mark(String(format: "%d frames, %.3f ms of main-thread CPU each on average", frames, frameCPU / Double(frames) * 1000))
    }
}

extension Check {
    /// `foldprobe [effect] [120] [still]`: one fold played by Try It in a test copy that draws off screen (as `folds`
    /// does), with its trace, and `footprint`'s breakdown of the agent at three moments of the fold (the largest is kept).
    /// For finding where a fold's CPU and memory go; not a gate, so not in tools/test.sh.
    static func foldprobe(_ args: [String]) throws {
        guard LidSensor.present(), BuiltIn.displayID != nil else { return print("SKIP  no lid sensor or no built-in display") }
        let effect = args.compactMap { a in Effect.allCases.first { $0.rawValue.lowercased() == a.lowercased() } }.first ?? .ghost
        let hz = args.contains("120") ? "Display" : "60", mode: CaptureMode = args.contains("still") ? .still : .live
        let screen = args.contains("screen")
        let id = "testprobe"
        scrub(id)
        defer { scrub(id) }
        let a = try Copy(["-addonID", id, "-testDraw", "YES", "-testPictures", screen ? "screen" : "synthetic", "-enabled", "YES", "-smoothness", hz,
                          "-trace", "YES", "-effect", effect.rawValue, "-capture", mode.rawValue, "-ignoreLid", "YES"])
        defer { a.quit() }
        guard a.wait(for: "[fold] armed", within: 8) else { return say(false, "the test copy arms") }
        wait(4)
        let repeats = Int(args.first { Int($0) != nil && $0 != "120" } ?? "") ?? 1
        var best: (mb: Double, text: String) = (0, "")
        for n in 0..<repeats {
            post(Addon.Name.panelAction, ["id": id, "action": "try"])
            let t0 = Date()
            if args.contains("sample"), n == repeats - 1 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                p.arguments = ["\(a.pid)", "2", "1", "-file", NSTemporaryDirectory() + "lidfall-probe-sample.txt"]
                p.standardOutput = Pipe(); p.standardError = Pipe()
                try p.run()
            }
            for at in [0.45, 0.9, 1.6] where n == repeats - 1 && !args.contains("sample") {
                while Date().timeIntervalSince(t0) < at { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
                p.arguments = ["\(a.pid)"]
                p.standardOutput = out
                p.standardError = Pipe()
                try p.run()
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                let total = text.components(separatedBy: "\n").first { $0.contains("Footprint:") }
                    .flatMap { l in l.components(separatedBy: "Footprint: ").last?.split(separator: " ").first.flatMap { Double($0) } } ?? 0
                if total > best.mb { best = (total, text) }
            }
            a.wait(for: "[try] done", after: n, within: 9)
            wait(1.2)
        }
        for l in a.lines("[trace]") + a.lines("[fold] ") where !l.contains("armed") { print(l) }
        print(best.text.components(separatedBy: "\n").prefix(24).joined(separator: "\n"))
    }
}

import ScreenCaptureKit

extension Check {
    /// `scktime`: what asking ScreenCaptureKit for the shareable content costs this process (CPU and time), both ways:
    /// everything on screen, and only this process's own. Captures nothing (no recording indicator); SKIP without
    /// Screen Recording, since asking without it would prompt.
    static func scktime() throws {
        guard CGPreflightScreenCaptureAccess() else { return print("SKIP  Screen Recording isn't granted to this process") }
        func time(_ name: String, _ ask: (@escaping () -> Void) -> Void) {
            var walls: [Double] = [], cpus: [Double] = []
            for _ in 0..<6 {
                let t = CACurrentMediaTime(), c = Trace.cpu
                var done = false
                ask { done = true }
                while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
                walls.append((CACurrentMediaTime() - t) * 1000); cpus.append((Trace.cpu - c) * 1000)
                wait(0.2)
            }
            note(String(format: "%@: %.1f ms (median of 6), %.1f ms of this process's CPU; first %.1f ms, %.1f ms CPU", name, median(walls), median(cpus), walls[0], cpus[0]))
        }
        time("all shareable content") { done in SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in DispatchQueue.main.async { done() } } }
        if #available(macOS 14.4, *) {
            time("this process's own") { done in SCShareableContent.getCurrentProcessShareableContent { c, e in
                DispatchQueue.main.async { note("  own: \(c?.displays.count ?? -1) displays, \(c?.applications.count ?? -1) apps, \(c?.windows.count ?? -1) windows\(e.map { ", \($0)" } ?? "")"); done() } } }
        }
    }
}
