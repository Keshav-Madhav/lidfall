import AppKit
import Combine
import Metal
import SwiftUI

/// `Lidfall --embed <socket>`: Lidfall's live preview on its page in Tidewall's Settings (Tidewall's docs/ADDONS.md,
/// "Live preview"). Tidewall leaves a rectangle on the page the size the manifest's `livePreview` asks for, and asks
/// for it with `app.tidewall.addon.preview` {id, socket}; the agent starts this process, which connects to that socket
/// and draws the window's own stage into the frames Tidewall shows there: the same MacBook, the same chrome round it (the
/// StagePart pieces, drawn by SwiftUI as the window draws them), the same poster at once, the same pointer handling
/// (PreviewDriver's). A process of its own, as the window is, so nothing of it stays in the agent: it ends when
/// Tidewall's page closes (the socket closes), when Tidewall says stop, or when the agent ends.
///
/// The socket carries a line of JSON each way per message. Tidewall: `start` {width, height, scale, dark, shm, stride,
/// slots} once, then `visible` {on}, `dark` {on}, `pointer` {kind: down, drag, up, move or exit, x, y, clicks},
/// `magnify` {by}, `released` {slot}. Lidfall: `hello` {version}, `mapped`, `frame` {slot}, `cursor` {name}. The frames
/// are in POSIX shared memory Tidewall made (`shm`, which it unlinks once this says `mapped`): `slots` pictures of
/// width × scale by height × scale pixels, BGRA, premultiplied, sRGB, `stride` bytes a row, the first at 16384 bytes in.
/// A slot is Lidfall's to draw into until it sends `frame`, and Tidewall's until it sends `released`.
enum EmbedApp {
    static func run(_ socket: String) -> Never {
        let app = NSApplication.shared
        let host = EmbedHost(socket: socket)
        app.delegate = host
        app.setActivationPolicy(.prohibited)
        app.run()
        exit(0)
    }
}

final class EmbedHost: NSObject, NSApplicationDelegate {
    private let socketPath: String
    private var link: LiveLink?
    private let model = PanelModel()
    private var frames: LiveFrames?
    private var stage: StageCompositor?
    private var dark = true
    private var visible = true
    private var pointerIn = false
    private var display: CADisplayLink?
    private var sensor: LidSensor?
    private var bag = Set<AnyCancellable>()
    private var cursor = ""
    /// Something round the MacBook changed: the next tick lays the frame out again even if the MacBook didn't move.
    private var restage = true
    private var parentWatch: DispatchSourceProcess?
    /// (`-verbose`) frames sent and the time laying each out took on the main thread, every 5 s
    private var stats = Stats()
    private struct Stats {
        var n = 0, total = 0.0, most = 0.0, since = 0.0
        mutating func add(_ dt: Double, _ now: Double) {
            if since == 0 { since = now }
            n += 1; total += dt; most = max(most, dt)
            guard now - since >= 5 else { return }
            Addon.log(String(format: "[embed] %.0f s: %d frames, each laid out in %.2f ms (most %.2f) on the main thread", now - since, n, total / Double(n) * 1000, most * 1000))
            (n, total, most, since) = (0, 0, 0, now)
        }
    }

    init(socket: String) { socketPath = socket }

    func applicationDidFinishLaunching(_ n: Notification) {
        Opening.mark("embed launched")
        guard let l = LiveLink(path: socketPath) else { Addon.log("[embed] couldn't reach Tidewall's socket"); exit(1) }
        link = l
        l.onClose = { Addon.log("[embed] Tidewall closed the preview"); exit(0) }
        l.onMessage = { [weak self] m in self?.heard(m) }
        l.send(["t": "hello", "version": Addon.version])
        // the agent's state (settings, permission) as the window has it
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(self, selector: #selector(state(_:)), name: Addon.Name.panelState, object: nil, suspensionBehavior: .deliverImmediately)
        model.act("hello")
        // the agent ends: so does this
        let w = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
        w.setEventHandler { exit(0) }
        w.resume()
        parentWatch = w
        // what the stage shows changes: lay it out again
        model.objectWillChange.sink { [weak self] _ in self?.restage = true }.store(in: &bag)
        model.preview.objectWillChange.sink { [weak self] _ in self?.restage = true }.store(in: &bag)
        if !Addon.isTestCopy, LidSensor.present() {                // (a test copy's preview never follows the real lid)
            let s = LidSensor(passive: true)
            s.onReading = { [weak self] r in self?.model.lid(r) }
            if s.open() { sensor = s }
        }
    }

    @objc private func state(_ n: Notification) {
        guard let info = n.userInfo as? [String: Any], info["id"] as? String == Addon.id else { return }
        model.take(info)
    }

    private func heard(_ m: [String: Any]) {
        let num = { (k: String) in (m[k] as? NSNumber)?.doubleValue ?? 0 }
        switch m["t"] as? String {
        case "start":
            let w = Int(num("width")), h = Int(num("height")), k = max(1, min(3, num("scale")))
            guard w == Int(Scene.pointSize.width), h == Int(Scene.pointSize.height), let name = m["shm"] as? String,
                  let dev = MTLCreateSystemDefaultDevice(),
                  let f = LiveFrames(name: name, width: Int(Double(w) * k), height: Int(Double(h) * k), stride: Int(num("stride")), slots: Int(num("slots")), device: dev)
            else { Addon.log("[embed] the start didn't fit: \(m)"); exit(1) }
            link?.send(["t": "mapped"])
            frames = f
            dark = m["dark"] as? Bool ?? true
            do { stage = try StageCompositor(device: dev, scale: CGFloat(k)) } catch { Addon.log("[embed] \(error)"); exit(1) }
            model.preview.make(scale: CGFloat(k))
            startDisplay()
            Opening.mark("embed started: \(w)×\(h) at \(Int(k))x")
            tick()                                                   // (the poster's frame at once)
        case "visible":
            visible = m["on"] as? Bool ?? true
            model.preview.hidden(!visible)
            display?.isPaused = !visible
            restage = true
            if visible { tick() }
        case "dark":
            dark = m["on"] as? Bool ?? dark
            restage = true
            tick()
        case "released":
            frames?.release(Int(num("slot")))
        case "pointer":
            let p = CGPoint(x: num("x"), y: num("y")), t = CACurrentMediaTime(), d = model.preview
            switch m["kind"] as? String {
            case "down": d.pointerDown(p, clicks: Int(num("clicks")), at: t); pointerIn = true
            case "drag": d.pointerDragged(p, at: t)
            case "up": d.pointerUp(at: t); d.hover(p)
            case "move": pointerIn = true; d.hover(p)
            case "exit": pointerIn = false; d.hover(nil)
            default: break
            }
            restage = true
            say(cursor: !pointerIn ? "arrow" : d.dragging ? (d.draggingLid ? "closedHand" : "turn") : d.over == .lid ? "openHand" : "turn")
        case "magnify":
            model.preview.orbit.magnified(num("by"))
        default: break
        }
    }

    private func say(cursor c: String) {
        guard c != cursor else { return }
        cursor = c
        link?.send(["t": "cursor", "name": c])
    }

    private func startDisplay() {
        let screen = NSScreen.screens.first { s in ((s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value).map { CGDisplayIsBuiltin($0) != 0 } ?? false } ?? NSScreen.main
        guard let screen else { return }
        let l = screen.displayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        display = l
    }

    /// One tick: the MacBook drawn if it changed, the stage laid out again if anything did, into a free slot, sent.
    @objc private func tick() {
        guard visible, let frames, let stage else { return }
        let d = model.preview, now = CACurrentMediaTime()
        let job = d.prepare(now)
        let st = StageState(m: model, driver: d, over: pointerIn)
        stage.prefetch(dark: dark)
        guard job != nil || restage, let slot = frames.take() else { return }
        guard let b = (d.commandQueue ?? stage.queue).makeCommandBuffer() else { frames.release(slot); return }
        guard job != nil || d.poster != nil || stage.hasMacBook else { frames.release(slot); return }   // (nothing to show yet: Tidewall's own picture stays)
        var first: ((Double) -> Void)?
        if let job {
            first = d.render(job.0, job.1, into: stage.macTarget(job.1.size), b)
        } else if let p = d.poster {
            stage.show(poster: p.image)
        }
        let c0 = CACurrentMediaTime()
        stage.compose(st, enabled: model.enabled, dark: dark, into: frames.textures[slot], b)
        stats.add(CACurrentMediaTime() - c0, now)
        restage = false
        // (what the frame shows, for --check embed: Tidewall reads only the slot)
        let info: [String: Any] = ["t": "frame", "slot": slot, "angle": d.motion.angle(at: now), "azimuth": d.orbit.azimuth, "live": d.scene != nil]
        b.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                self?.link?.send(info)
                first?(CACurrentMediaTime())
            }
        }
        b.commit()
    }
}

/// The socket to Tidewall (see EmbedApp): connected once, a line of JSON each way.
final class LiveLink {
    private let fd: Int32
    private var source: DispatchSourceRead?
    private var buffer = Data()
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onClose: () -> Void = {}

    init?(path: String) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in p.copyBytes(from: bytes); p[bytes.count] = 0 }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard r == 0 else { close(fd); return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        self.fd = fd
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in self?.read() }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    private func read() {
        var chunk = [UInt8](repeating: 0, count: 16384)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n <= 0 { source?.cancel(); source = nil; onClose(); return }
        buffer.append(contentsOf: chunk[0..<n])
        while let i = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<i]
            buffer.removeSubrange(buffer.startIndex...i)
            if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { onMessage(m) }
        }
    }

    func send(_ m: [String: Any]) {
        guard source != nil, var d = try? JSONSerialization.data(withJSONObject: m) else { return }
        d.append(10)
        d.withUnsafeBytes { p in
            var off = 0
            while off < p.count { let w = write(fd, p.baseAddress! + off, p.count - off); if w <= 0 { break }; off += w }
        }
    }
}

/// The frames' shared memory (see EmbedApp), mapped, each slot a texture drawn straight into it.
final class LiveFrames {
    let textures: [MTLTexture]
    private var free: [Bool]
    private let base: UnsafeMutableRawPointer, length: Int, buffer: MTLBuffer

    /// `shm_open` takes a mode after its flags only when it creates (it's variadic, which Swift can't call): opening, it
    /// takes the name and the flags.
    private typealias ShmOpen = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
    private static let shmOpen: ShmOpen? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open").map { unsafeBitCast($0, to: ShmOpen.self) }

    init?(name: String, width: Int, height: Int, stride: Int, slots: Int, device: MTLDevice) {
        let page = Int(getpagesize())
        guard slots >= 1, slots <= 4, width > 0, height > 0, stride >= width * 4, stride % 256 == 0,
              let open = LiveFrames.shmOpen else { return nil }
        let fd = open(name, O_RDWR)
        guard fd >= 0 else { Addon.log("[embed] shm_open: \(String(cString: strerror(errno)))"); return nil }
        defer { close(fd) }
        let need = 16384 + stride * height * slots
        var st = stat()
        guard fstat(fd, &st) == 0, Int(st.st_size) >= need, st.st_uid == getuid() else { Addon.log("[embed] the frames' memory is \(st.st_size) bytes, \(need) needed"); return nil }
        length = (Int(st.st_size) + page - 1) / page * page
        guard let p = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { return nil }
        base = p
        guard let b = device.makeBuffer(bytesNoCopy: p, length: length, options: .storageModeShared, deallocator: nil) else { munmap(p, length); return nil }
        buffer = b
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        textures = (0..<slots).compactMap { b.makeTexture(descriptor: d, offset: 16384 + $0 * stride * height, bytesPerRow: stride) }
        free = Array(repeating: true, count: slots)
        guard textures.count == slots else { munmap(p, length); return nil }
    }
    deinit { munmap(base, length) }

    /// A slot that's Lidfall's to draw into (it's Tidewall's from `frame` until `released`), or nil if none is.
    func take() -> Int? {
        guard let i = free.firstIndex(of: true) else { return nil }
        free[i] = false
        return i
    }
    func release(_ i: Int) { if free.indices.contains(i) { free[i] = true } }
}

/// Lays the stage out as the window does: its back, the dashed lid where the effect starts (under the MacBook, and
/// faintly over it), the MacBook, the label, the readout, the line at its foot, the veil when Lidfall is off; then cut
/// to its rounded shape and its hairline drawn round it. Each piece but the MacBook is a picture SwiftUI drew from the
/// window's own StagePart views (at the stage's scale, in the page's appearance), made again only when what it shows
/// changes; the readout's are kept, one an angle (a few dozen small pictures).
final class StageCompositor {
    let queue: MTLCommandQueue
    private let device: MTLDevice
    private let scale: CGFloat
    private let quad: MTLRenderPipelineState, mask: MTLRenderPipelineState
    private var mac: MTLTexture?, macRaw: MTLTexture?
    /// What `macRaw` is now: the poster (until the live scene draws).
    private var posterShown = false
    /// There's a MacBook to lay out (the poster, or the live scene's).
    var hasMacBook: Bool { macRaw != nil }
    private var pieces: [String: (MTLTexture, CGSize)] = [:]
    private var readouts: [String: (MTLTexture, CGSize)] = [:]

    init(device: MTLDevice, scale: CGFloat) throws {
        self.device = device
        self.scale = scale
        guard let q = device.makeCommandQueue(), let url = Bundle.main.url(forResource: "Preview", withExtension: "metal") else { throw Failure("no queue or Preview.metal") }
        queue = q
        let lib = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        func pipe(_ f: String, _ blend: (MTLRenderPipelineColorAttachmentDescriptor) -> Void) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "liveQuad")
            d.fragmentFunction = lib.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = Renderer.format
            d.colorAttachments[0].isBlendingEnabled = true
            blend(d.colorAttachments[0])
            return try device.makeRenderPipelineState(descriptor: d)
        }
        quad = try pipe("liveTex") { c in
            (c.sourceRGBBlendFactor, c.sourceAlphaBlendFactor) = (.one, .one)
            (c.destinationRGBBlendFactor, c.destinationAlphaBlendFactor) = (.oneMinusSourceAlpha, .oneMinusSourceAlpha)
        }
        mask = try pipe("liveMask") { c in
            (c.sourceRGBBlendFactor, c.sourceAlphaBlendFactor) = (.zero, .zero)
            (c.destinationRGBBlendFactor, c.destinationAlphaBlendFactor) = (.sourceAlpha, .sourceAlpha)
        }
    }

    /// The texture the MacBook is drawn into (the scene's size and format), read here through a view of its own values.
    func macTarget(_ size: CGSize) -> MTLTexture {
        if let m = mac, m.width == Int(size.width), m.height == Int(size.height) { return m }
        posterShown = false
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Scene.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .pixelFormatView]
        d.storageMode = .private
        mac = device.makeTexture(descriptor: d)
        macRaw = mac?.makeTextureView(pixelFormat: Renderer.format)
        return mac!
    }

    /// Until the live scene draws: the poster as the MacBook.
    func show(poster: CGImage) {
        guard mac == nil, !posterShown, let t = texture(poster) else { return }
        (macRaw, posterShown) = (t, true)
    }

    func compose(_ st: StageState, enabled: Bool, dark: Bool, into target: MTLTexture, _ b: MTLCommandBuffer) {
        let size = Scene.pointSize
        let ap = dark ? "d" : "l"
        func piece(_ key: String, _ view: () -> AnyView) -> (MTLTexture, CGSize)? {
            if let p = pieces[key] { return p }
            // (a dashed lid or label for another start: only the current one is kept, each a picture of the stage's size)
            for kind in ["dashes-", "label-"] where key.hasPrefix(kind) { pieces = pieces.filter { !$0.key.hasPrefix(kind) } }
            guard let p = render(view(), dark: dark) else { return nil }
            pieces[key] = p
            return p
        }
        let full = CGRect(origin: .zero, size: size)
        var layers: [(MTLTexture, CGRect, Float)] = []
        if let p = piece("back-\(ap)", { AnyView(StagePart.back.frame(width: size.width, height: size.height)) }) { layers.append((p.0, full, 1)) }
        let dashes = piece("dashes-\(ap)-\(st.start)", { AnyView(StagePart.dashes(start: st.start).frame(width: size.width, height: size.height)) })
        if st.dashesUnder, let p = dashes { layers.append((p.0, full, 1)) }
        if let m = macRaw { layers.append((m, full, 1)) }
        if st.dashesOver > 0, let p = dashes { layers.append((p.0, full, Float(st.dashesOver))) }
        if st.showLabel, let p = piece("label-\(ap)-\(st.start)", { AnyView(StagePart.label(start: st.start)) }) {
            let c = st.labelCenter
            layers.append((p.0, CGRect(x: c.x - p.1.width / 2, y: c.y - p.1.height / 2, width: p.1.width, height: p.1.height), 1))
        }
        if st.showReadout {
            let key = "\(ap)-\(st.following)-\(st.shown)"
            let r = readouts[key] ?? render(AnyView(StagePart.readout(following: st.following, angle: st.shown)), dark: dark)
            if let r {
                readouts[key] = r
                layers.append((r.0, CGRect(x: size.width - StagePart.pad - r.1.width, y: StagePart.pad, width: r.1.width, height: r.1.height), 1))
            }
        }
        if let f = st.foot, let p = piece("foot-\(ap)-\(f.icon)-\(f.text)", { AnyView(StagePart.foot(f).padding(4)) }) {
            layers.append((p.0, CGRect(x: (size.width - p.1.width) / 2, y: size.height - StagePart.footPad - p.1.height + 4, width: p.1.width, height: p.1.height), 1))
        }
        if !enabled, let p = piece("veil-\(ap)", { AnyView(StagePart.veil(on: true).frame(width: size.width, height: size.height)) }) { layers.append((p.0, full, 1)) }
        let shape = piece("shape", { AnyView(RoundedRectangle(cornerRadius: StagePart.radius, style: .continuous).fill(Color.white).frame(width: size.width, height: size.height)) })
        let border = piece("border-\(ap)", { AnyView(StagePart.border.frame(width: size.width, height: size.height)) })

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let e = b.makeRenderCommandEncoder(descriptor: rp) else { return }
        var stage = SIMD2<Float>(Float(size.width), Float(size.height))
        func draw(_ t: MTLTexture, _ r: CGRect, _ a: Float, _ p: MTLRenderPipelineState) {
            var rect = SIMD4<Float>(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)), alpha = a
            e.setRenderPipelineState(p)
            e.setVertexBytes(&rect, length: 16, index: 0)
            e.setVertexBytes(&stage, length: 8, index: 1)
            e.setFragmentTexture(t, index: 0)
            e.setFragmentBytes(&alpha, length: 4, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        for (t, r, a) in layers { draw(t, r, a, quad) }
        if let s = shape { draw(s.0, full, 1, mask) }
        if let s = border { draw(s.0, full, 1, quad) }
        e.endEncoding()
    }

    /// The demo's readouts made ahead (a few a tick, from the top of the demo down, then the rest a drag reaches), so
    /// the demo's first run never waits for one: each takes SwiftUI a millisecond or so.
    func prefetch(dark: Bool) {
        guard !prefetched[dark, default: false] else { return }
        let ap = dark ? "d" : "l"
        var made = 0
        for a in Array(stride(from: Int(LidMotion.top), through: Int(LidMotion.bottom), by: -1)) + Array(Int(LidMotion.dragBottom)...Int(LidMotion.dragTop)) {
            let key = "\(ap)-false-\(a)"
            guard readouts[key] == nil else { continue }
            if made == 4 { return }
            readouts[key] = render(AnyView(StagePart.readout(following: false, angle: a)), dark: dark)
            made += 1
        }
        prefetched[dark] = true
    }
    private var prefetched: [Bool: Bool] = [:]

    /// A piece drawn by SwiftUI at the stage's scale in the page's appearance, as a texture of its own sRGB values.
    private func render(_ v: AnyView, dark: Bool) -> (MTLTexture, CGSize)? {
        var img: CGImage?
        let k = scale
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            img = MainActor.assumeIsolated {                         // (Embed runs on the main thread throughout)
                let r = ImageRenderer(content: v.environment(\.colorScheme, dark ? .dark : .light))
                r.scale = k
                return r.cgImage
            }
        }
        guard let img, let t = texture(img) else { return nil }
        return (t, CGSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale))
    }

    private func texture(_ img: CGImage) -> MTLTexture? {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Paint.srgb, bitmapInfo: info) else { return nil }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        return t
    }
}
