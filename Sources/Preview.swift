import AppKit
import Metal

/// The panel's preview: a MacBook in three-quarter view whose lid closes as its screen plays the chosen effect, on your
/// own wallpaper (the desktop picture's file, read as an image: no permission needed) or Lidfall's made-up desktop.
/// The frames for an effect are drawn once, off the main thread, by Lidfall's real renderer, and then only played: an
/// open panel costs next to nothing, a closed one (its process gone) nothing at all.
final class PreviewFrames: ObservableObject {
    static let count = 24
    static let size = CGSize(width: 600, height: 380)              // 300 × 190 points
    static let top = 112.0, bottom = 16.0                           // the lid's travel in the preview
    static func angle(_ i: Int) -> Double { top - (top - bottom) * Double(i) / Double(count - 1) }
    static func index(_ angle: Double) -> Int { min(count - 1, max(0, Int(((top - angle) / (top - bottom) * Double(count - 1)).rounded()))) }

    @Published private(set) var frames: [Effect: [CGImage]] = [:]
    private var order: [Effect] = []
    private var making: Set<Effect> = []
    private var start: Double
    private var generation = 0
    private let queue = DispatchQueue(label: "app.lidfall.preview", qos: .userInitiated)
    /// Built on the queue, the first time anything is wanted.
    private var kit: Kit?

    private final class Kit {
        let renderer: Renderer, pixels: CVPixelBuffer, src: MTLTexture, keep: CVMetalTexture, chain: MTLTexture, target: MTLTexture
        let desk: [UInt8], base: CGImage, cam: MacBook.Camera
        init?() {
            let w = 640, h = 416
            guard let r = try? Renderer(), let pb = PreviewFrames.desktop(w, h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { return nil }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            guard let t = r.device.makeTexture(descriptor: d), let b = r.queue.makeCommandBuffer() else { return nil }
            r.buildChain(from: src, into: chain, b)
            b.commit()
            b.waitUntilCompleted()
            (renderer, pixels, self.src, self.keep, self.chain, target) = (r, pb, src, keep, chain, t)
            desk = Check.pixels(pb)
            cam = .panel(PreviewFrames.size)
            base = MacBook.base(size: PreviewFrames.size, cam: cam)
        }
    }

    init(start: Double) { self.start = start }

    /// Makes sure an effect's frames exist (or are on their way). Keeps three effects at most.
    func want(_ e: Effect) {
        guard frames[e] == nil, !making.contains(e) else { return touch(e) }
        making.insert(e)
        let g = generation, start = start
        queue.async { [weak self] in
            guard let self else { return }
            if self.kit == nil { self.kit = Kit() }
            guard let kit = self.kit else { return }
            let made = (0..<PreviewFrames.count).compactMap { i in autoreleasepool { PreviewFrames.frame(kit, e, angle: PreviewFrames.angle(i), start: start) } }
            DispatchQueue.main.async {
                self.making.remove(e)
                guard g == self.generation, made.count == PreviewFrames.count else { return }
                self.frames[e] = made
                self.touch(e)
                while self.order.count > 3, let old = self.order.first { self.order.removeFirst(); self.frames[old] = nil }
            }
        }
    }

    private func touch(_ e: Effect) { order.removeAll { $0 == e }; order.append(e) }

    /// Draws an effect's frames now, on this thread (the off-screen shots). Keeps every effect made this way.
    func makeNow(_ e: Effect) {
        if kit == nil { kit = Kit() }
        guard let kit, frames[e] == nil else { return }
        frames[e] = (0..<PreviewFrames.count).compactMap { i in autoreleasepool { PreviewFrames.frame(kit, e, angle: PreviewFrames.angle(i), start: start) } }
    }

    /// The start angle moved: the dashed lid and where the effect begins change, so the frames are drawn again.
    func setStart(_ s: Double, keep: [Effect]) {
        guard s != start else { return }
        start = s
        generation += 1
        let wanted = keep
        (frames, order, making) = ([:], [], [])
        wanted.forEach(want)
    }

    private static func frame(_ k: Kit, _ e: Effect, angle: Double, start: Double) -> CGImage? {
        let w = k.target.width, h = k.target.height, size = CGSize(width: w, height: h)
        let p = min(1, max(0, (start - angle) / (start - 4)))
        var v = Visual.settled(p, reference: start)
        v.travel = p
        guard let b = k.renderer.queue.makeCommandBuffer() else { return nil }
        k.renderer.encode(e, Uniforms.make(v, look: Look(), size: size, src: size, levels: k.chain.mipmapLevelCount), src: k.src, chain: k.chain, into: k.target, b)
        b.commit()
        b.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: w * h * 4)
        k.target.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        if !e.needsDesktop {                                        // Dusk is drawn over the desktop
            for i in stride(from: 0, to: px.count, by: 4) {
                let a = Double(px[i + 3]) / 255
                for c in 0..<3 { px[i + c] = UInt8(min(255, Double(px[i + c]) + Double(k.desk[i + c]) * (1 - a))) }
                px[i + 3] = 255
            }
        }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let screen = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: MacBook.space, bitmapInfo: info)?.makeImage(),
              let c = CGContext(data: nil, width: Int(PreviewFrames.size.width), height: Int(PreviewFrames.size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: MacBook.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        MacBook.draw(c, size: PreviewFrames.size, cam: k.cam, angle: angle, screen: screen, glow: 0.45 * (1 - p), startAngle: start, base: k.base)
        return c.makeImage()
    }

    /// The built-in display's desktop picture, with a menu bar and a Dock over it; Lidfall's made-up desktop if there's none.
    static func desktop(_ w: Int, _ h: Int) -> CVPixelBuffer? {
        let screen = NSScreen.screens.first { s in ((s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value).map { CGDisplayIsBuiltin($0) != 0 } ?? false } ?? NSScreen.main
        guard !UserDefaults.standard.bool(forKey: "offscreen"), !CommandLine.arguments.contains("--check"), let url = screen.flatMap({ NSWorkspace.shared.desktopImageURL(for: $0) }),
              let s = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
              let pb = Desktop.pixelBuffer(width: w, height: h) else { return Desktop.make(width: w, height: h) }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: MacBook.space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        c.interpolationQuality = .high
        // fill the screen as the desktop does (cropped to its shape, never stretched)
        let k = max(Double(w) / Double(img.width), Double(h) / Double(img.height))
        let dw = Double(img.width) * k, dh = Double(img.height) * k
        c.draw(img, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
        let u = Double(h) / 982
        c.setFillColor(MacBook.col(0xdfe5ff, 0.2))
        c.fill(CGRect(x: 0, y: Double(h) - 24 * u, width: Double(w), height: 24 * u))

        // menu items left of the notch, status icons right of it (light marks, as on a real menu bar)
        c.setFillColor(MacBook.col(0xffffff, 0.7))
        for (i, wd) in [14.0, 26, 22, 30, 26].enumerated() { c.addPath(MacBook.rr(CGRect(x: (24 + Double(i) * 44) * u, y: Double(h) - 16 * u, width: wd * u, height: 7 * u), 3 * u)); c.fillPath() }
        for i in 0..<4 { c.addPath(MacBook.rr(CGRect(x: Double(w) - (40 + Double(i) * 30) * u, y: Double(h) - 17 * u, width: 16 * u, height: 9 * u), 3 * u)); c.fillPath() }
        let dock = CGRect(x: Double(w) / 2 - 220 * u, y: 8 * u, width: 440 * u, height: 58 * u)
        c.addPath(MacBook.rr(dock, 16 * u)); c.setFillColor(MacBook.col(0xe8ecff, 0.22)); c.fillPath()
        for (i, t) in [0x5a8cff, 0xff9e4d, 0x5cd18c, 0xef5d6b, 0x9e76fa, 0xf9d64c].enumerated() {
            c.addPath(MacBook.rr(CGRect(x: dock.minX + 16 * u + Double(i) * 70 * u, y: dock.minY + 7 * u, width: 44 * u, height: 44 * u), 10 * u))
            c.setFillColor(MacBook.col(UInt32(t))); c.fillPath()
        }
        return pb
    }
}
