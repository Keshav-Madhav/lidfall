import AppKit
import Metal

/// A pretend Tidewall for Tidewall's live preview of Lidfall (Embed.swift; Tidewall's docs/ADDONS.md, "Live preview"):
/// the socket and the shared memory as Tidewall makes them, the messages as it sends them, the frames read back.
final class PretendLiveHost {
    let path: String
    let width: Int, height: Int, scale: Int, stride: Int, slots = 3
    private let dir: String, shmName: String
    private var listener: Int32 = -1, conn: Int32 = -1
    private var accept: DispatchSourceRead?, read: DispatchSourceRead?
    private var buffer = Data()
    private var base: UnsafeMutableRawPointer?, length = 0
    private(set) var messages: [[String: Any]] = []
    /// The last frame Lidfall sent, as a picture, and what it said about it.
    private(set) var frame: CGImage?
    private(set) var frameInfo: [String: Any] = [:]
    private(set) var frameCount = 0
    private(set) var firstFrameAt: Double?
    private(set) var closed = false

    /// shm_open(name, flags, mode): variadic in C, which Swift can't call. On arm64 macOS a variadic argument goes on the
    /// stack, so the mode is passed as a ninth argument, after eight that fill the registers (Lidfall is arm64 only).
    private typealias ShmCreate = @convention(c) (UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int, Int, Int) -> Int32

    init(width: Int = 520, height: Int = 392, scale: Int = 2, dark: Bool = true) throws {
        (self.width, self.height, self.scale) = (width, height, scale)
        stride = (width * scale * 4 + 255) / 256 * 256
        var tmpl = Array((NSTemporaryDirectory() + "lfe.XXXXXX").utf8CString)
        guard let d = mkdtemp(&tmpl) else { throw Failure("no temporary folder") }
        dir = String(cString: d)
        path = dir + "/s"
        shmName = "/lfe.\(getpid()).\(Int.random(in: 1000...9999))"
        // the socket
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { p in p.copyBytes(from: bytes); p[bytes.count] = 0 }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        guard ok, listen(listener, 1) == 0 else { throw Failure("couldn't listen on \(path)") }
        // the frames' memory, this user's alone
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open") else { throw Failure("no shm_open") }
        let fd = unsafeBitCast(sym, to: ShmCreate.self)(shmName, O_RDWR | O_CREAT | O_EXCL, 0, 0, 0, 0, 0, 0, 0o600)
        guard fd >= 0 else { throw Failure("no shared memory") }
        let page = Int(getpagesize())
        length = (16384 + stride * height * scale * slots + page - 1) / page * page
        guard ftruncate(fd, off_t(length)) == 0, let p = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { Darwin.close(fd); throw Failure("couldn't map") }
        Darwin.close(fd)
        base = p
        let a = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
        a.setEventHandler { [weak self] in self?.accepted(dark: dark) }
        a.resume()
        accept = a
    }

    private func accepted(dark: Bool) {
        let c = Darwin.accept(listener, nil, nil)
        guard c >= 0, conn < 0 else { if c >= 0 { Darwin.close(c) }; return }
        conn = c
        var on: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let r = DispatchSource.makeReadSource(fileDescriptor: c, queue: .main)
        r.setEventHandler { [weak self] in self?.readable() }
        r.resume()
        read = r
        send(["t": "start", "width": width, "height": height, "scale": scale, "dark": dark, "shm": shmName, "stride": stride, "slots": slots])
    }

    private func readable() {
        var chunk = [UInt8](repeating: 0, count: 16384)
        let n = Darwin.read(conn, &chunk, chunk.count)
        if n <= 0 { closed = true; read?.cancel(); read = nil; return }
        buffer.append(contentsOf: chunk[0..<n])
        while let i = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<i]
            buffer.removeSubrange(buffer.startIndex...i)
            guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            messages.append(m)
            switch m["t"] as? String {
            case "mapped": shm_unlink(shmName)
            case "frame":
                let slot = (m["slot"] as? Int) ?? 0
                frame = picture(slot)
                frameInfo = m
                frameCount += 1
                if firstFrameAt == nil { firstFrameAt = CACurrentMediaTime() }
                send(["t": "released", "slot": slot])
            default: break
            }
        }
    }

    private func picture(_ slot: Int) -> CGImage? {
        guard let base else { return nil }
        let w = width * scale, h = height * scale
        let data = Data(bytes: base + 16384 + slot * stride * h, count: stride * h)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: Paint.srgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func send(_ m: [String: Any]) {
        guard conn >= 0, var d = try? JSONSerialization.data(withJSONObject: m) else { return }
        d.append(10)
        d.withUnsafeBytes { p in _ = write(conn, p.baseAddress!, p.count) }
    }
    func pointer(_ kind: String, _ p: CGPoint, clicks: Int = 1) { send(["t": "pointer", "kind": kind, "x": p.x, "y": p.y, "clicks": clicks]) }
    func last(_ t: String) -> [String: Any]? { messages.last { $0["t"] as? String == t } }

    func close() {
        read?.cancel(); accept?.cancel()
        if conn >= 0 { Darwin.close(conn); conn = -1 }
        if listener >= 0 { Darwin.close(listener); listener = -1 }
        shm_unlink(shmName)
        unlink(path); rmdir(dir)
        if let base { munmap(base, length) }
        base = nil
    }
}

extension Check {
    /// `embed [folder]`: Tidewall's live preview of Lidfall, from a pretend Tidewall (no window, nothing on screen): the
    /// embed process says hello and maps the frames; its first frame comes at once (the poster, on a second opening);
    /// the demo plays; a drag on the lid moves it the way the lid's edge goes, a drag elsewhere turns the MacBook, a
    /// double-click turns it back, and the pointer's shape follows; hidden it sends nothing, and shown again (its scene
    /// let go meanwhile, or not) it goes on from the frame it last sent; the page's appearance changes its stage; when
    /// the socket closes it ends. With a folder, its frames as PNGs.
    static func embed(_ args: [String]) throws {
        _ = NSApplication.shared
        let dir = args.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        func keep(_ name: String, _ h: PretendLiveHost) {
            guard let dir, let img = h.frame, let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name + ".png") as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
        }
        func until(_ secs: Double, _ ok: () -> Bool) -> Bool {
            let t0 = CACurrentMediaTime()
            while !ok() && CACurrentMediaTime() - t0 < secs * slack { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            return ok()
        }
        func pause(_ secs: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: secs)) }
        let id = "testembed"
        try? FileManager.default.removeItem(at: Poster.url(scale: 2).deletingLastPathComponent().appendingPathComponent("\(id)-first-2x.bgra"))

        // two openings: the first makes the poster, the second opens on it
        for round in 1...2 {
            let h = try PretendLiveHost()
            defer { h.close() }
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            p.arguments = ["--embed", h.path, "-addonID", id, "-offscreen", "YES"]   // (the made-up desktop on its screen, not yours)
            let t0 = CACurrentMediaTime()
            try p.run()
            say(until(5) { h.last("mapped") != nil }, "opening \(round): it says hello (\(h.last("hello")?["version"] ?? "?")) and maps the frames")
            say(until(8) { h.frameCount > 0 }, "opening \(round): a first frame comes")
            let first = (h.firstFrameAt ?? CACurrentMediaTime()) - t0, live = h.frameInfo["live"] as? Bool ?? false
            note(String(format: "opening %d: first frame %.0f ms after the process started (%@)", round, first * 1000, live ? "the live scene" : "the poster"))
            if round == 2 {
                say(!live, "opening 2: the first frame is the poster, before the scene is made")
                soft(first < 0.6, String(format: "opening 2: the poster's frame within 600 ms (%.0f ms)", first * 1000))
                keep("1-first", h)
                let firstAngle = h.frameInfo["angle"] as? Double ?? 0
                say(abs(firstAngle - LidMotion.top) < 0.01 && abs((h.frameInfo["azimuth"] as? Double ?? 0) - Orbit.home.azimuth) < 0.01,
                    "opening 2: it shows the lid at \(Int(LidMotion.top))° from the three-quarter view, where the demo starts")
            }
            say(until(8) { h.frameInfo["live"] as? Bool == true }, "opening \(round): the live scene takes over")
            if round == 1 { pause(0.5); p.terminate(); p.waitUntilExit(); continue }
            say(abs((h.frameInfo["angle"] as? Double ?? 0) - LidMotion.top) < 0.01, "the first live frame is the poster's angle (no jump)")
            // (the demo holds the lid open 0.8 s first, drawing nothing new: counted over its first 2.5 s)
            let n0 = h.frameCount
            pause(2.5)
            soft(h.frameCount - n0 >= 60, "the demo plays: \(h.frameCount - n0) frames in its first 2.5 s")
            keep("2-demo", h)

            // a drag on the lid, toward where its top edge goes as it closes
            // (it eases into the top, and draws only when the lid moves: the last frame is within a fraction of it)
            say(until(7) { abs((h.frameInfo["angle"] as? Double ?? 0) - LidMotion.top) < 0.3 }, "the demo comes back to the lid open")
            pause(0.1)
            let v = Scene.view(CGSize(width: Scene.pointSize.width * 2, height: Scene.pointSize.height * 2))
            func pt(_ y: Double, _ a: Double) -> CGPoint { let q = v.project(MacBookModel.lidPoint(0, y, -MacBookModel.Dim.lidT / 2, angle: a)); return CGPoint(x: q.x / 2, y: q.y / 2) }
            let grab = pt(MacBookModel.Dim.lidLen * 0.85, LidMotion.top), toward = pt(MacBookModel.Dim.lidLen * 0.85, 60)
            h.pointer("move", grab)
            say(until(2) { h.last("cursor")?["name"] as? String == "openHand" }, "over the lid the pointer is an open hand")
            h.pointer("down", grab)
            say(until(2) { h.last("cursor")?["name"] as? String == "closedHand" }, "pressed on the lid, a closed hand")
            for i in 1...12 { let k = Double(i) / 12; h.pointer("drag", CGPoint(x: grab.x + (toward.x - grab.x) * k, y: grab.y + (toward.y - grab.y) * k)); pause(1.0 / 60) }
            pause(0.15)
            let dragged = h.frameInfo["angle"] as? Double ?? 0
            say(abs(dragged - 60) < 3, String(format: "dragged to where its edge is at 60°, the lid is at %.1f°", dragged))
            keep("3-drag", h)
            h.pointer("up", toward)
            // a drag beside it turns the MacBook
            let side = CGPoint(x: 30, y: 200)
            h.pointer("move", side)
            say(until(2) { h.last("cursor")?["name"] as? String == "turn" }, "beside the MacBook the pointer turns")
            h.pointer("down", side)
            for i in 1...10 { h.pointer("drag", CGPoint(x: side.x + Double(i) * 10, y: side.y)); pause(1.0 / 60) }
            h.pointer("up", CGPoint(x: side.x + 100, y: side.y))
            pause(0.6)
            let az = h.frameInfo["azimuth"] as? Double ?? 0
            say(az > Orbit.home.azimuth + 20, String(format: "dragged 100 points beside it, it turned to %.0f°", az))
            keep("4-turned", h)
            h.pointer("down", side, clicks: 2); h.pointer("up", side, clicks: 2)
            pause(1)
            say(abs((h.frameInfo["azimuth"] as? Double ?? 0) - Orbit.home.azimuth) < 0.5, "a double-click turns it back")
            h.pointer("exit", CGPoint(x: -1, y: -1))

            // hidden: nothing; shown again: on from the same frame (once with its scene kept, once let go and made again)
            for (wait, what) in [(0.6, "kept"), (3.0, "let go")] {
                pause(0.3)
                h.send(["t": "visible", "on": false])
                pause(0.15)
                let before = h.frameInfo["angle"] as? Double ?? 0, n = h.frameCount
                pause(wait)
                say(h.frameCount - n <= 1, "hidden \(wait) s (its scene \(what)): no frames (\(h.frameCount - n))")
                h.send(["t": "visible", "on": true])
                let n1 = h.frameCount
                _ = until(4) { h.frameCount > n1 + 2 }
                let after = h.messages.filter { $0["t"] as? String == "frame" }.dropFirst(n1).first?["angle"] as? Double ?? -1
                say(abs(after - before) < 0.6, String(format: "shown again, it goes on from the frame it last sent (%.1f° → %.1f°)", before, after))
            }
            // the page's appearance
            h.send(["t": "dark", "on": false])
            pause(0.3)
            keep("5-light", h)
            func corner(_ img: CGImage?) -> Int {
                guard let img, let d = img.dataProvider?.data as Data? else { return -1 }
                let o = 60 * img.bytesPerRow + 60 * 4
                return Int(d[o]) + Int(d[o + 1]) + Int(d[o + 2])
            }
            let light = corner(h.frame)
            h.send(["t": "dark", "on": true])
            pause(0.3)
            say(light > corner(h.frame) + 150, "the stage follows the page's appearance (light \(light), dark \(corner(h.frame)))")
            // the socket closes: it ends
            h.close()
            let gone = until(3) { !p.isRunning }
            say(gone, "Tidewall closes the socket: the embed process ends")
            if !gone { p.terminate() }
        }
    }
}
