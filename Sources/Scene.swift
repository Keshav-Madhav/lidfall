import AppKit
import Metal
import SceneKit
import simd

/// The settings window's MacBook: the 3D MacBook Pro 14 (MacBookModel, the model the owner approved) in its
/// three-quarter view, from the front left and a little above, its lid at any angle and its screen playing the effect
/// on your wallpaper. Each frame Lidfall's own renderer draws the effect into the screen's texture (and its mipmap
/// levels, so the desktop stays smooth as the lid tilts away), then SceneKit draws the MacBook with that texture on its
/// screen, in the same command buffer. Drawn at the display's own scale with 8x multisampling at 2x; on a 1x display
/// it is drawn at 2x with 4x multisampling and halved, so thin edges stay whole. The same code draws the window's live preview and the pictures the
/// checks and critics look at.
final class Scene {
    /// The window's preview, in points.
    static let pointSize = CGSize(width: 520, height: 392)
    /// What the drawing is drawn in (SceneKit's colour is sRGB; the layer shows it as sRGB).
    static let format: MTLPixelFormat = .bgra8Unorm_srgb
    /// Multisampling: 8 for pictures drawn at their own size (the window at 2x, the site), 4 when drawn twice as big.
    let samples: Int
    /// The furthest the lid goes in the preview: the demo opens to 112°, a drag to 120°, your lid is followed to 125°.
    static let reach = 125.0
    /// Room kept clear round the MacBook, in points of a picture `pointSize` big: the readout above it, a hint below it.
    struct Margins { var top = 48.0, bottom = 48.0, side = 12.0 }

    /// The size drawn, in pixels (the drawable's), and the camera for it.
    let size: CGSize
    private(set) var view: MacBookModel.View
    /// The view it starts from (the three-quarter view), and what the camera is fitted to.
    let home: MacBookModel.View
    private let margins: Margins, reach: Double
    let model: MacBookModel
    private let renderer: Renderer
    private let device: MTLDevice
    private let scn: SCNRenderer
    /// The effect's target, with its mipmap levels, and views of each level for the passes that fill them.
    private let screen: MTLTexture
    private let levels: [MTLTexture]
    private var mixed: MTLTexture?
    private let deskPixels: CVPixelBuffer, desk: MTLTexture, deskKeep: CVMetalTexture, chain: MTLTexture
    private let halve: MTLRenderPipelineState, halveSRGB: MTLRenderPipelineState, over: MTLRenderPipelineState
    /// Drawn at twice `size` and halved (a 1x display).
    private let twice: Bool
    private var msaa: MTLTexture?, depth: MTLTexture?, big: MTLTexture?
    private var clockStarted = false

    /// The camera for a picture this size (pixels), the MacBook as large as the margins allow with its lid anywhere up to
    /// `reach`.
    static func view(_ size: CGSize, _ m: Margins = Margins(), reach: Double = Scene.reach) -> MacBookModel.View {
        MacBookModel.view(size: size, margin: m.side / Double(pointSize.width), marginY: max(m.top, m.bottom) / Double(pointSize.height), maxAngle: reach)
    }

    /// The effect's texture size for a picture this size: the screen's longest edge on the picture at any angle the
    /// preview shows, a little over (its own shape, 3024 × 1964), so the screen is never magnified.
    static func screenPixels(_ size: CGSize, _ m: Margins = Margins(), reach: Double = Scene.reach) -> (Int, Int) {
        screenPixels(view(size, m, reach: reach), reach: reach)
    }
    static func screenPixels(_ v: MacBookModel.View, reach: Double = Scene.reach, scale: Double = 1) -> (Int, Int) {
        let D = MacBookModel.Dim.self
        let sx = D.screenW / 2, top = D.lidLen - D.bezelTop, bottom = top - D.screenH
        var w = 0.0
        for a in stride(from: 40.0, through: reach, by: 5) {
            let c = [(-sx, bottom), (sx, bottom), (sx, top), (-sx, top)].map { v.project(MacBookModel.lidPoint($0.0, $0.1, angle: a)) }
            func len(_ p: CGPoint, _ q: CGPoint) -> Double { hypot(Double(p.x - q.x), Double(p.y - q.y)) }
            w = max(w, len(c[0], c[1]), len(c[3], c[2]), len(c[0], c[3]) * 3024 / 1964, len(c[1], c[2]) * 3024 / 1964)
        }
        let W = Int((w * 1.1 * scale / 2).rounded(.up)) * 2
        return (W, Int((Double(W) * 1964 / 3024 / 2).rounded(.up)) * 2)
    }

    /// `desktop`: the picture on its screen (`screenPixels` big). `detail`: the model's texture detail (the window's is
    /// lighter; pictures drawn larger take 1).
    init(renderer: Renderer, size: CGSize, desktop: CVPixelBuffer, margins: Margins = Margins(), reach: Double = Scene.reach,
         detail: Double = 0.25, view given: MacBookModel.View? = nil, background: Any? = nil, samples: Int? = nil) throws {
        (self.renderer, self.size, device) = (renderer, size, renderer.device)
        // a 1x picture is drawn at 2x and halved, so thin edges stay whole; the window's 2x picture takes 8x multisampling
        // (with 4x, an edge's highlight a pixel or two across broke into dots, to critics; drawn twice as big instead it
        // held too, at three times the GPU time a frame, measured)
        twice = size.width < Scene.pointSize.width * 1.5
        self.samples = samples ?? (twice ? 4 : 8)
        let drawn = self.twice ? CGSize(width: size.width * 2, height: size.height * 2) : size
        view = given.map { MacBookModel.View(eye: $0.eye, target: $0.target, fov: $0.fov, size: drawn) } ?? Scene.view(drawn, margins, reach: reach)
        (home, self.margins, self.reach) = (view, margins, reach)
        model = MacBookModel(background: background, detail: detail, timedBacklight: true)
        model.floorGlow.isHidden = background == nil                 // (the window's card is the table)
        model.place(view)
        scn = SCNRenderer(device: device, options: nil)
        scn.scene = model.scene
        scn.pointOfView = model.cameraNode
        scn.autoenablesDefaultLighting = false
        // the small passes round SceneKit's (Preview.metal)
        guard let url = Bundle.main.url(forResource: "Preview", withExtension: "metal") else { throw Failure("Preview.metal is missing") }
        let dev = renderer.device
        let lib = try dev.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        func pipe(_ f: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "previewFull")
            d.fragmentFunction = lib.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = format
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        halve = try pipe("previewHalve", Renderer.format)
        halveSRGB = try pipe("previewHalve", Scene.format)
        over = try pipe("previewOver", Renderer.format)
        // the effect's target and the desktop under it
        let w = CVPixelBufferGetWidth(desktop), h = CVPixelBufferGetHeight(desktop)
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: true)
        sd.mipmapLevelCount = min(sd.mipmapLevelCount, 7)
        sd.usage = [.renderTarget, .shaderRead, .pixelFormatView]
        sd.storageMode = .private
        guard let s = dev.makeTexture(descriptor: sd), let srgb = s.makeTextureView(pixelFormat: .bgra8Unorm_srgb),
              let (dt, keep) = renderer.texture(desktop), let ch = renderer.makeChain(width: w, height: h),
              let b = renderer.queue.makeCommandBuffer() else { throw Failure("no textures") }
        levels = (0..<s.mipmapLevelCount).compactMap { s.makeTextureView(pixelFormat: s.pixelFormat, textureType: .type2D, levels: $0..<($0 + 1), slices: 0..<1) }
        renderer.buildChain(from: dt, into: ch, b)
        b.commit()
        (screen, deskPixels, desk, deskKeep, chain) = (s, desktop, dt, keep, ch)
        model.screen.diffuse.contents = srgb
    }

    /// One frame: the lid at `angle` degrees, the effect at the progress that angle means from `start`, into `target`
    /// (`size`, in `Scene.format`).
    func draw(angle: Double, effect: Effect, start: Double, look: Look, into target: MTLTexture, _ b: MTLCommandBuffer) {
        // the effect on its screen
        let p = min(1, max(0, (start - angle) / (start - 4)))
        var v = Visual.settled(p, reference: start)
        v.defocus *= 0.6                                          // (a screen this small: less blur reads as the same)
        let sz = CGSize(width: screen.width, height: screen.height)
        let u = Uniforms.make(v, look: look, size: sz, src: sz, levels: chain.mipmapLevelCount)
        if effect.needsDesktop {
            renderer.encode(effect, u, src: desk, chain: chain, into: levels[0], b)
        } else {
            // (Dusk is see-through: drawn, then laid over the desktop)
            if mixed == nil {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: screen.width, height: screen.height, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
                mixed = device.makeTexture(descriptor: d)
            }
            guard let mixed else { return }
            renderer.encode(effect, u, src: desk, chain: chain, into: mixed, b)
            pass(over, into: levels[0], b) { $0.setFragmentTexture(mixed, index: 0); $0.setFragmentTexture(self.desk, index: 1) }
        }
        for k in 1..<levels.count { pass(halve, into: levels[k], b) { $0.setFragmentTexture(self.levels[k - 1], index: 0) } }
        // the MacBook
        model.angle = angle
        SCNTransaction.flush()                                    // (now, not at the end of this run loop turn: no frame late)
        let w = Int(view.size.width), h = Int(view.size.height)
        if msaa == nil || msaa!.width != w || msaa!.height != h {
            func tex(_ f: MTLPixelFormat, _ n: Int, _ usage: MTLTextureUsage, _ mode: MTLStorageMode) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
                if n > 1 { d.textureType = .type2DMultisample; d.sampleCount = n }
                d.usage = usage; d.storageMode = mode
                return device.makeTexture(descriptor: d)
            }
            msaa = tex(Scene.format, samples, .renderTarget, .memoryless)
            depth = tex(.depth32Float, samples, .renderTarget, .memoryless)
            big = twice ? tex(Scene.format, 1, [.renderTarget, .shaderRead], .private) : nil
        }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = msaa
        rp.colorAttachments[0].resolveTexture = twice ? big : target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .multisampleResolve
        rp.depthAttachment.texture = depth
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.storeAction = .dontCare
        // (the keys' backlight is the time it's drawn at, counted from the first frame: see MacBookModel.timedBacklight)
        let viewport = CGRect(x: 0, y: 0, width: w, height: h)
        if !clockStarted { scn.render(atTime: MacBookModel.clock, viewport: viewport, commandBuffer: b, passDescriptor: rp); clockStarted = true }
        scn.render(atTime: MacBookModel.clock + model.backlightLevel, viewport: viewport, commandBuffer: b, passDescriptor: rp)
        if twice, let big { pass(halveSRGB, into: target, b) { $0.setFragmentTexture(big, index: 0) } }
    }

    private func pass(_ p: MTLRenderPipelineState, into t: MTLTexture, _ b: MTLCommandBuffer, _ set: (MTLRenderCommandEncoder) -> Void) {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = t
        d.colorAttachments[0].loadAction = .dontCare
        d.colorAttachments[0].storeAction = .store
        guard let e = b.makeRenderCommandEncoder(descriptor: d) else { return }
        e.setRenderPipelineState(p)
        set(e)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    /// Turns the camera round the MacBook: `azimuth` degrees round from straight ahead (34 is the three-quarter view, 180
    /// behind it), `elevation` above the table, `zoom` nearer (more than 1) or further. Each view is fitted to the
    /// MacBook as it looks from there, its lid anywhere in its reach, but never nearer than the three-quarter view, so
    /// its size holds as it turns and nothing of it ever leaves the picture.
    func look(azimuth: Double, elevation: Double, zoom: Double) {
        // a turntable: the MacBook and its table turn about the three-quarter view's centre while the camera and the
        // studio's lights stay put, so it is lit from every side as it is from the front (with the camera going round
        // instead, its back and far sides fell into the dark, to critics); the camera only rises and falls
        let turn = (azimuth - Orbit.home.azimuth) * .pi / 180
        let c = SIMD3<Float>(Float(home.target.x), 0, Float(home.target.z))
        model.stand.simdTransform = turn == 0 ? matrix_identity_float4x4
            : simd_float4x4(translation: c) * simd_float4x4(simd_quatf(angle: Float(turn), axis: SIMD3(0, 1, 0))) * simd_float4x4(translation: -c)
        if abs(elevation - Orbit.home.elevation) < 1e-6 && abs(zoom - 1) < 1e-6 && turn == 0 {
            view = home; model.place(home); return                                 // (home is the three-quarter view exactly)
        }
        // (the camera's height counted from where the three-quarter view's camera really is: its fit moved its centre)
        let h = home.eye - home.target, dist = simd_length(h), hd = h / dist
        let az = atan2(-hd.x, hd.z), el = (elevation - Orbit.home.elevation) * .pi / 180 + asin(hd.y)
        let eye = home.target + SIMD3(-sin(az) * cos(el), sin(el), cos(az) * cos(el)) * dist
        let f = simd_normalize(home.target - eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
        var half = SIMD2(0.0, 0.0)
        let m = model.stand.simdTransform
        for p in extent {
            let q = m * SIMD4<Float>(Float(p.x), Float(p.y), Float(p.z), 1), d = SIMD3<Double>(Double(q.x), Double(q.y), Double(q.z)) - eye, z = simd_dot(d, f)
            half = simd_max(half, SIMD2(abs(simd_dot(d, r) / z), abs(simd_dot(d, u) / z)))
        }
        let aspect = Double(view.size.width / view.size.height)
        let mx = margins.side / Double(Scene.pointSize.width), my = max(margins.top, margins.bottom) / Double(Scene.pointSize.height)
        let need = 2 * atan(max(half.y / (1 - 2 * my), half.x / aspect / (1 - 2 * mx))) * 180 / .pi
        let fit = max(need, home.fov)
        let v = MacBookModel.View(eye: eye, target: home.target, fov: 2 * atan(tan(fit * .pi / 360) / zoom) * 180 / .pi, size: view.size)
        view = v
        model.place(v)
    }
    private lazy var extent = MacBookModel.extent(maxAngle: reach)

    /// Whether a point of the picture (in points of the preview from its top left) falls on the lid as it is now:
    /// inside the outline of its face and its back, as the camera sees them.
    func onLid(_ p: CGPoint, angle: Double) -> Bool {
        let D = MacBookModel.Dim.self, k = Double(view.size.width / Scene.pointSize.width)
        var pts: [CGPoint] = []
        for z in [0.0, -D.lidT] { for (x, y) in [(-D.width / 2, 0.0), (D.width / 2, 0.0), (D.width / 2, D.lidLen), (-D.width / 2, D.lidLen)] {
            let w = MacBookModel.lidPoint(x, y, z, angle: angle), t = model.stand.simdTransform * SIMD4<Float>(Float(w.x), Float(w.y), Float(w.z), 1)
            let q = view.project(SIMD3(Double(t.x), Double(t.y), Double(t.z)))
            pts.append(CGPoint(x: q.x / k, y: q.y / k))
        } }
        // (the convex hull of the eight corners, then which side of each of its edges the point is on)
        let s = pts.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var hull: [CGPoint] = []
        for pass in [s, s.reversed()] {
            let start = hull.count
            for q in pass {
                while hull.count >= start + 2 && cross(hull[hull.count - 2], hull[hull.count - 1], q) <= 0 { hull.removeLast() }
                hull.append(q)
            }
            hull.removeLast()
        }
        guard hull.count >= 3 else { return false }
        return (0..<hull.count).allSatisfy { cross(hull[$0], hull[($0 + 1) % hull.count], p) >= -0.5 }
    }

    // MARK: dragging the lid

    /// A point of the lid (its own frame: x across from its middle, y up from its bottom end, z out of the glass) with
    /// the lid at `angle` and the MacBook turned as it is now, in points of the preview from its top left.
    func lidOnScreen(_ x: Double, _ y: Double, _ z: Double = -MacBookModel.Dim.lidT / 2, angle: Double) -> CGPoint {
        let k = Double(view.size.width / Scene.pointSize.width)
        let w = MacBookModel.lidPoint(x, y, z, angle: angle), t = model.stand.simdTransform * SIMD4<Float>(Float(w.x), Float(w.y), Float(w.z), 1)
        let q = view.project(SIMD3(Double(t.x), Double(t.y), Double(t.z)))
        return CGPoint(x: q.x / k, y: q.y / k)
    }

    /// Where a point of the preview (points from its top left) meets the lid at `angle`, on its middle plane, in the lid's
    /// own frame (kept on the lid: a point just off its outline, still inside onLid's, takes the nearest edge).
    func lidSpot(_ p: CGPoint, angle: Double) -> SIMD2<Double> {
        let D = MacBookModel.Dim.self, v = view, k = Double(v.size.width / Scene.pointSize.width)
        let f = simd_normalize(v.target - v.eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
        let focal = Double(v.size.height) / 2 / tan(v.fov * .pi / 360)
        let d = f + r * ((Double(p.x) * k - Double(v.size.width) / 2) / focal) + u * ((Double(v.size.height) / 2 - Double(p.y) * k) / focal)
        // the ray in the MacBook's own frame (the turntable turns it under the camera)
        let inv = model.stand.simdTransform.inverse
        let o4 = inv * SIMD4<Float>(Float(v.eye.x), Float(v.eye.y), Float(v.eye.z), 1), d4 = inv * SIMD4<Float>(Float(d.x), Float(d.y), Float(d.z), 0)
        let o = SIMD3<Double>(Double(o4.x), Double(o4.y), Double(o4.z)), dir = SIMD3<Double>(Double(d4.x), Double(d4.y), Double(d4.z))
        let t = angle * .pi / 180, L = SIMD3(0, sin(t), cos(t)), N = SIMD3(0, -cos(t), sin(t))
        let c = MacBookModel.lidPoint(0, 0, -D.lidT / 2, angle: angle), den = simd_dot(dir, N)
        guard abs(den) > 1e-9 else { return SIMD2(0, D.lidLen) }
        let hit = o + dir * (simd_dot(c - o, N) / den)
        return SIMD2(min(D.width / 2, max(-D.width / 2, hit.x)), min(D.lidLen, max(0, simd_dot(hit - c, L))))
    }

    /// The arc a point of the lid (x, y in its own frame) draws on screen as the lid goes through all a drag reaches, as
    /// the camera sees it now: what a drag on the lid follows (LidArc).
    func lidArc(x: Double, y: Double, from a0: Double) -> LidArc { LidArc(self, x: x, y: y, from: a0) }

    /// Draws one frame off screen and waits (when the scene is made: SceneKit compiles its shaders and prepares the
    /// room's light on its first frame, so the window's first frame on screen is quick).
    func warm() {
        // (into a texture of the drawing's size and format, nothing read back)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Scene.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        (d.usage, d.storageMode) = (.renderTarget, .private)
        guard let t = device.makeTexture(descriptor: d), let b = renderer.queue.makeCommandBuffer() else { return }
        draw(angle: LidMotion.top, effect: .card, start: 90, look: Look(), into: t, b)
        b.commit()
        b.waitUntilCompleted()
    }

    /// The dashed lid where the effect starts, as the window draws it under the MacBook (it's behind the lid, so the
    /// MacBook covers it where it should): the lid face's outline at `start` degrees, and its top left corner, in points
    /// of the preview from its top left.
    static func guide(start: Double, in size: CGSize = pointSize) -> (outline: [CGPoint], corner: CGPoint) {
        if let g = guideKept, g.start == start, g.size == size { return g.guide }       // (asked for on every redraw of the window)
        let v = view(size), D = MacBookModel.Dim.self
        let o = Outline.rounded(D.width, D.lidLen, a: D.cornerA, e: D.cornerN, corner: 2, straight: 40).shifted(SIMD2(0, D.lidLen / 2)).inset(0.6)
        let pts = o.p.map { v.project(MacBookModel.lidPoint($0.x, $0.y, 0.2, angle: start)) }
        let g = (outline: pts, corner: v.project(MacBookModel.lidPoint(-D.width / 2 + D.cornerA * 0.3, D.lidLen, 0.2, angle: start)))
        guideKept = (start, size, g)
        return g
    }
    /// Where the dashed lid's label goes (its left end, and its middle line), in points of the preview: from the dashed
    /// lid's top left corner, above both its top edge and the real lid's (at `lid` degrees) over the label's width, with
    /// 8 points clear, and never above the card's top.
    static func labelSpot(start: Double, lid: Double, width: Double = 132) -> CGPoint {
        let v = view(pointSize), D = MacBookModel.Dim.self, corner = guide(start: start).corner
        func edge(_ a: Double) -> [CGPoint] {
            [0.2, -D.lidT - 0.3].flatMap { z in [-1.0, 1].map { s in v.project(MacBookModel.lidPoint(s * (D.width / 2 - D.cornerA * 0.3), D.lidLen, z, angle: a)) } }
        }
        // the highest each top edge reaches between the label's ends (each edge a line between its corners)
        func top(_ pts: [CGPoint]) -> Double {
            var best = Double.infinity
            for k in stride(from: 0, to: pts.count, by: 2) {
                let p = pts[k], q = pts[k + 1]
                for x in [Double(corner.x), Double(corner.x) + width] {
                    guard x >= min(p.x, q.x) - 4 && x <= max(p.x, q.x) + 4 else { continue }
                    let t = q.x == p.x ? 0 : (x - p.x) / (q.x - p.x)
                    best = min(best, p.y + (q.y - p.y) * min(1, max(0, t)))
                }
            }
            return best
        }
        let y = min(top(edge(start)), top(edge(lid)), Double(corner.y))
        return CGPoint(x: corner.x, y: max(16, y - 15))
    }
    private static var guideKept: (start: Double, size: CGSize, guide: (outline: [CGPoint], corner: CGPoint))?

    /// A texture a frame can be drawn into and read back from (`size`, `Scene.format`): the poster's.
    func readableTarget() -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Scene.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }

    /// A still of the scene, read back (the checks and critics): `size`, sRGB, premultiplied.
    func image(angle: Double, effect: Effect, start: Double, look: Look = Look()) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Scene.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let b = renderer.queue.makeCommandBuffer() else { return nil }
        draw(angle: angle, effect: effect, start: start, look: look, into: t, b)
        b.commit()
        b.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&px, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(data: &px, width: t.width, height: t.height, bitsPerComponent: 8, bytesPerRow: t.width * 4, space: Paint.srgb, bitmapInfo: info)?.makeImage()
    }
}

/// Colours and shapes for the pictures drawn in code (the preview's wallpaper, the checks' sheets).
enum Paint {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    static func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: srgb, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
    }
    static func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil) }
}

extension simd_float4x4 {
    init(translation t: SIMD3<Float>) { self = matrix_identity_float4x4; columns.3 = SIMD4(t.x, t.y, t.z, 1) }
}

/// A drag on the lid: the point pressed follows the pointer along its arc on screen, as the camera sees it, from any
/// side. The arc is the point's place every half degree from `LidMotion.dragBottom` to `dragTop`; the lid goes to the
/// angle whose place is nearest the pointer. Where the arc turns back on screen (its edge seen end-on, from the front or
/// the back) one place can be two angles: the arc is cut there into stretches that each go one way, the drag keeps to
/// its stretch, and it moves on to the next only through the turn they share (the lid never jumps) when the pointer is
/// clearly nearer that one. A press right at a turn takes the stretch the pointer heads toward (where the lid's edge
/// goes over the next 30°), or, if neither is plainly it, down closes the lid and up opens it.
struct LidArc {
    let angles: [Double], points: [CGPoint]
    /// Each stretch, as a range of `angles`' indices (neighbours share their end).
    let stretches: [ClosedRange<Int>]
    private(set) var stretch: Int?
    private let start: CGPoint, a0: Double
    /// The turn the press is at (an index of `angles`), if it's within 6° of one.
    private let turn: Int?

    init(_ s: Scene, x: Double, y: Double, from a0: Double) {
        let lo = LidMotion.dragBottom, hi = LidMotion.dragTop
        angles = Array(stride(from: lo, through: hi, by: 0.5))
        points = angles.map { s.lidOnScreen(x, y, angle: $0) }
        start = s.lidOnScreen(x, y, angle: a0)
        self.a0 = a0
        // the turns: where the arc's speed on screen dips to a fraction of its usual (its edge end-on) and the way it
        // goes turns back across the dip
        let speed = zip(points, points.dropFirst()).map { hypot(Double($1.x - $0.x), Double($1.y - $0.y)) }
        let usual = speed.sorted()[speed.count / 2]
        var cuts: [Int] = []
        var i = 1
        while i < speed.count - 1 {
            if speed[i] < usual * 0.35, speed[i] <= speed[i - 1], speed[i] <= speed[i + 1] {
                // the way in and out, a few steps either side
                let a = max(0, i - 6), b = min(points.count - 1, i + 7)
                let din = CGVector(dx: points[i].x - points[a].x, dy: points[i].y - points[a].y), dout = CGVector(dx: points[b].x - points[i + 1].x, dy: points[b].y - points[i + 1].y)
                if din.dx * dout.dx + din.dy * dout.dy < 0 { cuts.append(i); i += 6; continue }
            }
            i += 1
        }
        var st: [ClosedRange<Int>] = [], from = 0
        for c in cuts { st.append(from...c); from = c }
        st.append(from...(points.count - 1))
        stretches = st
        // the stretch the press is on, unless it's at a turn (within 6°): the pointer's way then decides
        let k = min(max(Int(((a0 - lo) / 0.5).rounded()), 0), points.count - 1), angles = angles
        turn = cuts.filter { abs(angles[$0] - a0) < 6 }.min { abs(angles[$0] - a0) < abs(angles[$1] - a0) }
        stretch = turn != nil ? nil : st.firstIndex { $0.contains(k) }
    }

    /// The lid's angle for the pointer at `p` (its point's target: where it was pressed, moved as the pointer has).
    mutating func angle(toward target: CGPoint) -> Double {
        if stretch == nil {
            let moved = CGVector(dx: target.x - start.x, dy: target.y - start.y), len = hypot(moved.dx, moved.dy)
            guard len >= 4 else { return a0 }
            // where the lid's edge goes over the next 30° each way from the press, against where the pointer went
            func heading(_ to: Double) -> Double {
                let i = min(points.count - 1, max(0, Int(((to - LidMotion.dragBottom) / 0.5).rounded())))
                let d = CGVector(dx: points[i].x - start.x, dy: points[i].y - start.y), l = hypot(d.dx, d.dy)
                return l < 1 ? -1 : (d.dx * moved.dx + d.dy * moved.dy) / (l * len)
            }
            let closing = heading(a0 - 30), opening = heading(a0 + 30)
            let shut = max(closing, opening) < 0.3 || abs(closing - opening) < 0.08 ? moved.dy > 0 : closing > opening
            // (the stretch on that side of the turn: the one that ends there, or the one that starts there)
            let c = turn ?? 0
            stretch = shut ? (stretches.firstIndex { $0.upperBound == c } ?? 0) : (stretches.firstIndex { $0.lowerBound == c } ?? stretches.count - 1)
        }
        guard var s = stretch else { return a0 }
        var best = nearest(target, in: stretches[s])
        // on to the next stretch through the turn they share, when the pointer is clearly nearer it
        for n in [s - 1, s + 1] where stretches.indices.contains(n) {
            let shared = n < s ? stretches[s].lowerBound : stretches[s].upperBound
            guard abs(best.index - Double(shared)) < 1.01 else { continue }
            let other = nearest(target, in: stretches[n])
            if other.distance < best.distance - 4 { s = n; best = other }
        }
        stretch = s
        return LidMotion.dragBottom + best.index * 0.5
    }

    /// The nearest place to `p` on the stretch `r`: its (fractional) index and how far it is.
    private func nearest(_ p: CGPoint, in r: ClosedRange<Int>) -> (index: Double, distance: Double) {
        var best = (index: Double(r.lowerBound), distance: Double.infinity)
        guard r.count > 1 else { return (Double(r.lowerBound), hypot(Double(p.x - points[r.lowerBound].x), Double(p.y - points[r.lowerBound].y))) }
        for i in r.lowerBound..<r.upperBound {
            let a = points[i], b = points[i + 1]
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y), l2 = dx * dx + dy * dy
            let t = l2 < 1e-9 ? 0 : min(1, max(0, (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / l2))
            let d = hypot(Double(p.x - a.x) - dx * t, Double(p.y - a.y) - dy * t)
            if d < best.distance { best = (Double(i) + t, d) }
        }
        return best
    }
}
