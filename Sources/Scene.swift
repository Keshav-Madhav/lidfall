import AppKit
import Metal
import simd

/// The settings window's MacBook, drawn by the GPU at any lid angle: a 14-inch MacBook Pro in three-quarter view whose
/// screen plays the effect on your wallpaper. The parts that never move (its shadow on the table, the base, the keyboard
/// deck, the hinge) are one picture made once per size; the lid's shell, its screen, its glass and the shadow it casts
/// on the keys are quads put in place by the camera each frame (Preview.metal), so a drag moves the lid by any amount,
/// not in steps. The same code draws the window's live preview and the pictures the checks and critics look at.
final class Scene {
    /// The size drawn, in pixels, and the camera.
    let size: CGSize
    let cam: MacBook.Camera
    private let renderer: Renderer
    private let quad: MTLRenderPipelineState
    private let device: MTLDevice
    private let base: MTLTexture, face: MTLTexture, shell: MTLTexture, back: MTLTexture, edge: MTLTexture, glow: MTLTexture
    /// The effect's own target, and the desktop it bends (with its blur chain).
    private let screen: MTLTexture
    private let deskPixels: CVPixelBuffer, desk: MTLTexture, deskKeep: CVMetalTexture, chain: MTLTexture
    private let viewProj: simd_float4x4
    private var msaa: MTLTexture?
    static let samples = 4
    /// The window's preview, in points.
    static let pointSize = CGSize(width: 520, height: 372)

    /// `desktop`: the picture on its screen (640 × 416 is plenty for the size it's shown at).
    init(renderer: Renderer, size: CGSize, desktop: CVPixelBuffer) throws {
        (self.renderer, self.size, device) = (renderer, size, renderer.device)
        cam = .window(size)
        guard let url = Bundle.main.url(forResource: "Preview", withExtension: "metal") else { throw Failure("Preview.metal is missing") }
        let lib = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "quadVertex")
        d.fragmentFunction = lib.makeFunction(name: "quadFragment")
        d.rasterSampleCount = Scene.samples
        let c = d.colorAttachments[0]!
        c.pixelFormat = Renderer.format
        c.isBlendingEnabled = true                                 // premultiplied "over"
        (c.sourceRGBBlendFactor, c.sourceAlphaBlendFactor) = (.one, .one)
        (c.destinationRGBBlendFactor, c.destinationAlphaBlendFactor) = (.oneMinusSourceAlpha, .oneMinusSourceAlpha)
        quad = try device.makeRenderPipelineState(descriptor: d)
        // the pictures that never change
        let loader = MTKLoader(device: renderer.device)
        func tex(_ img: CGImage, mip: Bool = true) throws -> MTLTexture { try loader.texture(img, mipmapped: mip) }
        base = try tex(MacBook.base(size: size, cam: cam, hinge: true), mip: false)
        face = try tex(MacBook.glass())
        shell = try tex(MacBook.roundedPanel(colors: [MacBook.aluFace, MacBook.aluTop, MacBook.aluLit]))
        back = try tex(MacBook.roundedPanel(colors: [MacBook.aluFace, MacBook.col(0x262c3a), MacBook.col(0x2d3444)]))
        edge = try tex(MacBook.roundedPanel(colors: [MacBook.aluFront, MacBook.aluFront]))
        glow = try tex(MacBook.glowSpot())
        // the effect's target and the desktop under it
        let w = CVPixelBufferGetWidth(desktop), h = CVPixelBufferGetHeight(desktop)
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        guard let s = device.makeTexture(descriptor: sd), let (dt, keep) = renderer.texture(desktop), let ch = renderer.makeChain(width: w, height: h),
              let b = renderer.queue.makeCommandBuffer() else { throw Failure("no textures") }
        renderer.buildChain(from: dt, into: ch, b)
        b.commit()
        (screen, deskPixels, desk, deskKeep, chain) = (s, desktop, dt, keep, ch)
        viewProj = Scene.matrix(cam, size)
    }

    /// The camera as a clip-space matrix: the same projection as MacBook.Camera.p, so CG and the GPU agree exactly.
    static func matrix(_ c: MacBook.Camera, _ size: CGSize) -> simd_float4x4 {
        let W = Double(size.width), H = Double(size.height), s = c.scale
        func row(_ v: MacBook.V3) -> SIMD4<Double> { SIMD4(v.x, v.y, v.z, -MacBook.dot(v, c.eye)) }
        let r = row(c.right), u = row(c.up), f = row(c.fwd)
        let r0 = r * (2 * s / W) + f * (2 * Double(c.center.x) / W - 1)
        let r1 = u * (2 * s / H) + f * (2 * Double(c.center.y) / H - 1)
        let r2 = f * 0.5
        func fl(_ v: SIMD4<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) }
        return simd_float4x4(rows: [fl(r0), fl(r1), fl(r2), fl(f)])
    }

    private struct QuadIn {
        var corners: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var viewProj: simd_float4x4
        var tint: SIMD4<Float>, tint2: SIMD4<Float>, extra: SIMD4<Float>
    }

    private static func v4(_ v: MacBook.V3) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 1) }
    private static func rgba(_ c: CGColor, _ a: CGFloat? = nil) -> SIMD4<Float> {
        let k = c.converted(to: MacBook.space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return SIMD4(Float(k[0]), Float(k[1]), Float(k[2]), Float(a ?? (k.count > 3 ? k[3] : 1)))
    }

    /// One frame: the lid at `angle` degrees, the effect at the progress that angle means from `start`.
    func draw(angle: Double, effect: Effect, start: Double, look: Look, guide showGuide: Bool = true, into target: MTLTexture, _ b: MTLCommandBuffer) {
        // the effect on its screen
        let p = min(1, max(0, (start - angle) / (start - 4)))
        var v = Visual.settled(p, reference: start)
        v.defocus *= 0.6                                          // (a screen this small: less blur reads as the same)
        let sz = CGSize(width: screen.width, height: screen.height)
        renderer.encode(effect, Uniforms.make(v, look: look, size: sz, src: sz, levels: chain.mipmapLevelCount), src: desk, chain: chain, into: screen, b)
        // the scene
        if msaa == nil || msaa!.width != target.width || msaa!.height != target.height {
            let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: target.width, height: target.height, mipmapped: false)
            md.textureType = .type2DMultisample
            md.sampleCount = Scene.samples
            md.usage = .renderTarget
            md.storageMode = .memoryless
            msaa = device.makeTexture(descriptor: md)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        guard let e = b.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(quad)
        func draw(_ c: [MacBook.V3]?, clip: [SIMD4<Float>]? = nil, kind: Float, tex: MTLTexture? = nil, over: MTLTexture? = nil,
                  tint: SIMD4<Float> = .one, tint2: SIMD4<Float> = .one, dash: Float = 0, line: Float = 0, opacity: Float = 1) {
            let k = clip ?? c!.map(Scene.v4)
            var q = QuadIn(corners: (k[0], k[1], k[2], k[3]), viewProj: clip == nil ? viewProj : matrix_identity_float4x4, tint: tint, tint2: tint2,
                           extra: SIMD4(kind, dash, line, opacity))
            e.setVertexBytes(&q, length: MemoryLayout<QuadIn>.stride, index: 0)
            e.setFragmentBytes(&q, length: MemoryLayout<QuadIn>.stride, index: 0)
            e.setFragmentTexture(tex ?? base, index: 0)
            e.setFragmentTexture(over ?? base, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        typealias V = MacBook.V3
        let M = MacBook.self
        let t = angle * .pi / 180
        let L = V(x: 0, y: sin(t), z: cos(t)), N = V(x: 0, y: -cos(t), z: sin(t)), X = V(x: 1, y: 0, z: 0)
        let w = M.width, d = M.depth, back = -d / 2
        let axis = V(x: -w / 2, y: M.baseT + 0.004, z: back + 0.006)
        let hinge = M.add(axis, M.mul(L, 0.012))
        // 1. the base, its deck and its shadow, as made once
        draw(nil, clip: [SIMD4(-1, -1, 0, 1), SIMD4(1, -1, 0, 1), SIMD4(1, 1, 0, 1), SIMD4(-1, 1, 0, 1)], kind: 0, tex: base)
        // 2. the screen's light on the keys, fading as the lid comes down
        let glowA = Float(0.45 * (1 - p)) * 0.5
        let gz = back + 0.03
        draw([V(x: -w / 2 + 0.04, y: M.baseT + 0.0005, z: gz), V(x: w / 2 - 0.04, y: M.baseT + 0.0005, z: gz),
              V(x: w / 2 - 0.04, y: M.baseT + 0.0005, z: gz + 0.5), V(x: -w / 2 + 0.04, y: M.baseT + 0.0005, z: gz + 0.5)],
             kind: 0, tex: glow, tint: Scene.rgba(M.col(0xbfcbff)), opacity: glowA)
        // 3. the lid's shadow on the deck, deeper as it closes
        let under = max(0, min(1, (100 - angle) / 85))
        if under > 0 {
            let reach = min(d - 0.02, M.lidH * max(0.2, cos(t)) + 0.05)
            draw([V(x: -w / 2 + 0.02, y: M.baseT + 0.001, z: back + 0.01), V(x: w / 2 - 0.02, y: M.baseT + 0.001, z: back + 0.01),
                  V(x: w / 2 - 0.02, y: M.baseT + 0.001, z: back + reach), V(x: -w / 2 + 0.02, y: M.baseT + 0.001, z: back + reach)],
                 kind: 1, tint: SIMD4(0, 0, 0, Float(0.8 * under)), tint2: SIMD4(0, 0, 0, 0))
        }
        // where the effect starts: a faint tinted plane with a dashed edge, quieter once the lid is well past it (the
        // window labels it). Behind the lid when the lid is in front of it (below the start angle), over it otherwise.
        let st = start * .pi / 180, SL = V(x: 0, y: sin(st), z: cos(st))
        let past = Float(max(0.45, min(1, 1 - (start - angle - 10) / 40)))
        // (it fades as the lid meets it, so the two never sit on each other; drawn over a lid above the start angle, it's
        // an outline alone, quieter: its tinted fill there read as a misplaced layer to critics)
        // (and it shows only once the lid is well clear of it, with its label: near the lid, the label ran into it, and
        // without it the dashed lid was a stray box, to critics)
        let meet = Float(max(0, min(1, (start - angle - 3) / 4)))
        func guide(over: Bool) {
            func rect2(_ o: V, _ a: V, _ b: V, _ la: Double, _ lb: Double) -> [V] { [o, M.add(o, M.mul(a, la)), M.add(M.add(o, M.mul(a, la)), M.mul(b, lb)), M.add(o, M.mul(b, lb))] }
            let fill = over ? 0 : past * meet * Float(max(0, min(1, (angle - 30) / 40)))   // (its fill fades as the lid comes down: no empty screen)
            if fill > 0 { draw(rect2(hinge, X, SL, w, M.lidH), kind: 1, tint: SIMD4(0.56, 0.64, 1, 0.07 * fill), tint2: SIMD4(0.56, 0.64, 1, 0.03 * fill)) }
            draw(rect2(hinge, X, SL, w, M.lidH), kind: 2, tint: Scene.rgba(M.col(0x8ea2ff), 0.9), dash: 26, line: 0.006, opacity: past * meet * (over ? 0.7 : 1))
        }
        // (always behind the lid: above the start angle only what lies outside the lid shows, never a line across its screen)
        // (below the start angle only: above it the dashed lid hung off the real one as a stray line, to critics)
        if showGuide && angle < start { guide(over: false) }
        // 4. the lid
        let rimO = 0.0025
        func rect(_ o: V, _ a: V, _ b: V, _ la: Double, _ lb: Double) -> [V] { [o, M.add(o, M.mul(a, la)), M.add(M.add(o, M.mul(a, la)), M.mul(b, lb)), M.add(o, M.mul(b, lb))] }
        let shellO = M.add(M.sub(M.sub(hinge, M.mul(N, M.lidT)), M.mul(X, rimO)), M.mul(L, -rimO))
        let faceSeen = M.dot(N, M.sub(cam.eye, M.add(hinge, M.mul(L, M.lidH / 2)))) > 0
        // the lid's thickness: its left side (toward the camera) and its top edge, aluminium, between the glass's plane and
        // the shell's (without them a lid nearly shut reads as a sheet of paper)
        let back5 = M.mul(N, -M.lidT), r = M.corner
        let sideA = M.add(hinge, M.mul(L, r)), sideB = M.add(hinge, M.mul(L, M.lidH - r))
        let topA = M.add(M.add(hinge, M.mul(L, M.lidH)), M.mul(X, r)), topB = M.add(topA, M.mul(X, w - 2 * r))
        func wall(_ a: V, _ b: V, _ lit: Bool) {
            draw([M.add(a, back5), M.add(b, back5), b, a], kind: 1, tint: Scene.rgba(lit ? M.col(0x3a4358) : M.aluFront), tint2: Scene.rgba(lit ? M.col(0x566079) : M.aluFace))
        }
        wall(sideA, sideB, false)
        wall(topA, topB, faceSeen)                                       // (lit only while it faces up: nearly shut, it's the front edge)
        if faceSeen {
            draw(rect(shellO, X, L, w + 2 * rimO, M.lidH + 2 * rimO), kind: 0, tex: shell)
            let face = rect(hinge, X, L, w, M.lidH)
            // the screen inside the glass: 3.5 mm bezels, a deeper chin
            let side = w * 0.0115, chin = M.lidH * 0.05, top = M.lidH * 0.017
            let so = M.add(M.add(hinge, M.mul(X, side)), M.mul(L, chin))
            draw(rect(so, X, L, w - 2 * side, M.lidH - top - chin), kind: 3, tex: screen, over: desk)
            draw(face, kind: 0, tex: self.face)
            // the lid's top edge catching the light
            let e0 = M.add(M.add(M.sub(hinge, M.mul(N, M.lidT * 0.5)), M.mul(L, M.lidH)), M.mul(X, M.corner))
            draw([e0, M.add(e0, M.mul(X, w - 2 * M.corner)), M.add(M.add(e0, M.mul(X, w - 2 * M.corner)), M.mul(N, M.lidT * 0.5)), M.add(e0, M.mul(N, M.lidT * 0.5))],
                 kind: 1, tint: Scene.rgba(M.col(0x6a7590), 0.55), tint2: Scene.rgba(M.col(0x6a7590), 0.55))
        } else {
            draw(rect(hinge, X, L, w, M.lidH), kind: 0, tex: edge)                 // its edge, seen below the back
            // a little of the screen's light escaping at the front, drawn before the back so only the gap shows it
            let a = M.add(M.add(hinge, M.mul(L, M.lidH - 0.004)), M.mul(X, M.corner + 0.03))
            let g = Float(0.3 * 0.45 * (1 - p) + 0.06)
            draw([a, M.add(a, M.mul(X, w - 2 * M.corner - 0.06)), M.add(M.add(a, M.mul(X, w - 2 * M.corner - 0.06)), M.mul(L, 0.003)), M.add(a, M.mul(L, 0.003))],
                 kind: 1, tint: Scene.rgba(M.col(0xbfcbff), CGFloat(g)), tint2: Scene.rgba(M.col(0xbfcbff), CGFloat(g)))
            draw(rect(shellO, X, L, w + 2 * rimO, M.lidH + 2 * rimO), kind: 0, tex: self.back)
            // the back's top edge catching the light
            let b0 = M.add(M.add(M.sub(hinge, M.mul(N, M.lidT + 0.0005)), M.mul(L, M.lidH - 0.002)), M.mul(X, M.corner))
            draw([b0, M.add(b0, M.mul(X, w - 2 * M.corner)), M.add(M.add(b0, M.mul(X, w - 2 * M.corner)), M.mul(L, 0.002)), M.add(b0, M.mul(L, 0.002))],
                 kind: 1, tint: Scene.rgba(M.col(0x7d88a6), 0.5), tint2: Scene.rgba(M.col(0x7d88a6), 0.5))
        }
        e.endEncoding()
    }

    /// Where the dashed lid's top left corner falls in the window's preview, in points from its top left: the label
    /// goes there.
    static func startLabel(start: Double) -> CGPoint {
        let size = CGSize(width: pointSize.width * 2, height: pointSize.height * 2), cam = MacBook.Camera.window(size)
        let M = MacBook.self, st = start * .pi / 180
        let axis = M.V3(x: -M.width / 2, y: M.baseT + 0.004, z: -M.depth / 2 + 0.006)
        let top = M.add(axis, M.mul(M.V3(x: 0, y: sin(st), z: cos(st)), M.lidH + 0.012))       // its top left corner
        let p = cam.p(top)
        return CGPoint(x: p.x / 2, y: (size.height - p.y) / 2)
    }

    /// A still of the scene, read back (the checks and critics).
    func image(angle: Double, effect: Effect, start: Double, look: Look = Look(), guide: Bool = true) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let b = renderer.queue.makeCommandBuffer() else { return nil }
        draw(angle: angle, effect: effect, start: start, look: look, guide: guide, into: t, b)
        b.commit()
        b.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&px, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(data: &px, width: t.width, height: t.height, bitsPerComponent: 8, bytesPerRow: t.width * 4, space: MacBook.space, bitmapInfo: info)?.makeImage()
    }
}

/// CGImage to texture, premultiplied BGRA in Display P3, with mipmaps when it will be drawn smaller.
private struct MTKLoader {
    let device: MTLDevice
    func texture(_ img: CGImage, mipmapped: Bool) throws -> MTLTexture {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: MacBook.space, bitmapInfo: info) else { throw Failure("no context") }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: mipmapped)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { throw Failure("no texture") }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        if mipmapped, let q = device.makeCommandQueue(), let b = q.makeCommandBuffer(), let blit = b.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: t)
            blit.endEncoding()
            b.commit()
            b.waitUntilCompleted()
        }
        return t
    }
}
