import AppKit
import Metal
import simd

/// The settings window's MacBook, drawn by the GPU at any lid angle: a 14-inch MacBook Pro front on (MacBook) whose
/// screen plays the effect on your wallpaper. Every part is a quad put in place by the camera each frame, and what's on
/// it is worked out per pixel (Preview.metal): no pictures of the MacBook at all, so nothing is ever scaled or blurred,
/// and a drag moves the lid by any amount, not in steps. Drawn at the display's own scale (1x or 2x) with 4x
/// multisampling. The same code draws the window's live preview and the pictures the checks and critics look at.
final class Scene {
    /// The size drawn, in pixels, and the camera.
    let size: CGSize
    let cam: MacBook.Camera
    private let renderer: Renderer
    private let quad: MTLRenderPipelineState
    private let device: MTLDevice
    private let glow: MTLTexture
    /// The effect's own target, and the desktop it bends (with its blur chain).
    private let screen: MTLTexture
    private let deskPixels: CVPixelBuffer, desk: MTLTexture, deskKeep: CVMetalTexture, chain: MTLTexture
    private let viewProj: simd_float4x4
    private var msaa: MTLTexture?
    static let samples = 4
    /// The window's preview, in points.
    static let pointSize = CGSize(width: 520, height: 392)
    /// Room kept clear round the MacBook, in points of a picture `pointSize` big: the readout and its label above it, a
    /// hint below it.
    struct Margins { var top = 48.0, bottom = 46.0, side = 12.0 }

    /// The camera for a picture this size (pixels), the MacBook as large as the margins allow.
    static func camera(_ size: CGSize, _ m: Margins = Margins()) -> MacBook.Camera {
        let k = Double(size.width / pointSize.width)
        return .front(size, top: m.top * k, bottom: m.bottom * k, side: m.side * k)
    }

    /// The screen's size on the picture at its largest, in pixels (its own shape, 3024 × 1964): the desktop and the
    /// effect are drawn this big, so the screen is never magnified.
    static func screenPixels(_ size: CGSize, _ m: Margins = Margins()) -> (Int, Int) {
        let c = camera(size, m), f = MacBook.frame(96), M = MacBook.self
        let a = M.add(M.add(f.hinge, M.mul(f.X, M.screenX)), M.mul(f.L, M.lidH - M.screenY))
        let w = abs(c.p(M.add(a, M.mul(f.X, M.screenW))).x - c.p(a).x) * 1.04
        let W = Int((w / 2).rounded(.up)) * 2
        return (W, Int((Double(W) * 1964 / 3024 / 2).rounded(.up)) * 2)
    }

    /// `desktop`: the picture on its screen (`screenPixels` big is plenty).
    init(renderer: Renderer, size: CGSize, desktop: CVPixelBuffer, margins: Margins = Margins()) throws {
        (self.renderer, self.size, device) = (renderer, size, renderer.device)
        cam = Scene.camera(size, margins)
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
        glow = try MTKLoader(device: renderer.device).texture(MacBook.glowSpot(), mipmapped: false)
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

    /// The camera as a clip-space matrix: the same projection as MacBook.Camera.p, so the CPU and the GPU agree exactly.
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
        var rect: SIMD4<Float>, shape: SIMD4<Float>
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
        typealias V = MacBook.V3
        let M = MacBook.self
        /// A quad: corners bottom left, bottom right, top right, top left; `rect` its own coordinates (top left, bottom
        /// right, y down); `shape` per kind.
        func draw(_ c: [V], kind: Float, tex: MTLTexture? = nil, over: MTLTexture? = nil, tint: SIMD4<Float> = .one, tint2: SIMD4<Float> = .one,
                  rect: SIMD4<Float> = SIMD4(0, 0, 1, 1), shape: SIMD4<Float> = .zero, dash: Float = 0, line: Float = 0, opacity: Float = 1) {
            let k = c.map(Scene.v4)
            var q = QuadIn(corners: (k[0], k[1], k[2], k[3]), viewProj: viewProj, tint: tint, tint2: tint2, extra: SIMD4(kind, dash, line, opacity), rect: rect, shape: shape)
            e.setVertexBytes(&q, length: MemoryLayout<QuadIn>.stride, index: 0)
            e.setFragmentBytes(&q, length: MemoryLayout<QuadIn>.stride, index: 0)
            e.setFragmentTexture(tex ?? glow, index: 0)
            e.setFragmentTexture(over ?? glow, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        let w = M.width, d = M.depth, back = -d / 2, front = d / 2, m = 0.004            // (m: room round a part for its soft edge)
        let f = M.frame(angle), L = f.L, N = f.N, X = f.X, hinge = f.hinge
        /// A rectangle on the lid's plane (at `fr`), its own coordinates from the lid's top left corner, y down, `m` larger all round.
        func lidQuad(_ fr: (hinge: V, L: V, X: V, N: V), out: Double = 0) -> [V] {
            let o = M.sub(fr.hinge, M.mul(fr.N, out))
            return [M.add(o, M.add(M.mul(fr.X, -m), M.mul(fr.L, -m))), M.add(o, M.add(M.mul(fr.X, w + m), M.mul(fr.L, -m))),
                    M.add(o, M.add(M.mul(fr.X, w + m), M.mul(fr.L, M.lidH + m))), M.add(o, M.add(M.mul(fr.X, -m), M.mul(fr.L, M.lidH + m)))]
        }
        /// The lid's aluminium shell, where its back is, a hair larger all round than the glass: what shows of it round the
        /// face is the lid's thickness and rim, an even edge at any angle (the same size, its corners and the face's crossed
        /// and showed as forked tips when the lid was nearly shut, to critics).
        let g = 0.0025
        func shellQuad(_ fr: (hinge: V, L: V, X: V, N: V)) -> [V] {
            let o = M.sub(M.sub(M.sub(fr.hinge, M.mul(fr.N, M.lidT)), M.mul(fr.X, g)), M.mul(fr.L, g))
            return [M.add(o, M.add(M.mul(fr.X, -m), M.mul(fr.L, -m))), M.add(o, M.add(M.mul(fr.X, w + 2 * g + m), M.mul(fr.L, -m))),
                    M.add(o, M.add(M.mul(fr.X, w + 2 * g + m), M.mul(fr.L, M.lidH + 2 * g + m))), M.add(o, M.add(M.mul(fr.X, -m), M.mul(fr.L, M.lidH + 2 * g + m)))]
        }
        let shellRect = SIMD4<Float>(Float(-m), Float(-m), Float(w + 2 * g + m), Float(M.lidH + 2 * g + m))
        let shellShape = SIMD4<Float>(Float(w + 2 * g), Float(M.lidH + 2 * g), Float(M.lidCorner + g), Float(0.008 + g))
        let lidRect = SIMD4<Float>(Float(-m), Float(-m), Float(w + m), Float(M.lidH + m))
        let lidShape = SIMD4<Float>(Float(w), Float(M.lidH), Float(M.lidCorner), 0.008)   // (its corners: round at the top, tight at the hinge)
        // 1. its soft shadow on the table
        let ty = -0.006
        draw([V(x: -w / 2 - 0.06, y: ty, z: front + 0.07), V(x: w / 2 + 0.06, y: ty, z: front + 0.07), V(x: w / 2 + 0.06, y: ty, z: back - 0.03), V(x: -w / 2 - 0.06, y: ty, z: back - 0.03)],
             kind: 8, tint: SIMD4(0, 0, 0, 0.5), rect: SIMD4(-0.06, -0.03, Float(w) + 0.06, Float(d) + 0.07), shape: SIMD4(Float(w), Float(d), 0.04, 0.035))
        // 2. the deck: aluminium, the keyboard, the trackpad
        let dy = M.baseT
        draw([V(x: -w / 2 - m, y: dy, z: front + m), V(x: w / 2 + m, y: dy, z: front + m), V(x: w / 2 + m, y: dy, z: back - m), V(x: -w / 2 - m, y: dy, z: back - m)],
             kind: 7, rect: SIMD4(Float(-m), Float(-m), Float(w + m), Float(d + m)), shape: SIMD4(Float(w), Float(d), Float(M.corner), 0))
        // the screen's light on the keys, fading as the lid comes down
        let gz = back + 0.03
        draw([V(x: -w / 2 + 0.04, y: dy + 0.0005, z: gz + 0.5), V(x: w / 2 - 0.04, y: dy + 0.0005, z: gz + 0.5),
              V(x: w / 2 - 0.04, y: dy + 0.0005, z: gz), V(x: -w / 2 + 0.04, y: dy + 0.0005, z: gz)],
             kind: 0, tex: glow, tint: Scene.rgba(M.col(0xbfcbff)), opacity: Float(0.45 * (1 - p)) * 0.4)
        // the lid's shadow on the deck, deeper as it closes
        let under = max(0, min(1, (100 - angle) / 85))
        if under > 0 {
            let reach = min(d - 0.02, M.lidH * max(0.2, cos(angle * .pi / 180)) + 0.05)
            draw([V(x: -w / 2 + 0.02, y: dy + 0.001, z: back + 0.01), V(x: w / 2 - 0.02, y: dy + 0.001, z: back + 0.01),
                  V(x: w / 2 - 0.02, y: dy + 0.001, z: back + reach), V(x: -w / 2 + 0.02, y: dy + 0.001, z: back + reach)],
                 kind: 1, tint: SIMD4(0, 0, 0, Float(0.8 * under)), tint2: SIMD4(0, 0, 0, 0))
        }
        // the hinge, dark, in the gap between the deck and the lid
        draw([V(x: -w / 2 + 0.04, y: dy, z: back + 0.008), V(x: w / 2 - 0.04, y: dy, z: back + 0.008),
              V(x: w / 2 - 0.04, y: dy + 0.02, z: back + 0.008), V(x: -w / 2 + 0.04, y: dy + 0.02, z: back + 0.008)],
             kind: 1, tint: SIMD4(0.03, 0.03, 0.032, 1), tint2: SIMD4(0.07, 0.07, 0.075, 1))
        // 3. the base's front: its lit top edge, the thumb scoop, the feet under its ends
        let bt = Float(M.baseT)
        draw([V(x: -w / 2 - m, y: -0.008 - m, z: front), V(x: w / 2 + m, y: -0.008 - m, z: front), V(x: w / 2 + m, y: M.baseT + m, z: front), V(x: -w / 2 - m, y: M.baseT + m, z: front)],
             kind: 6, rect: SIMD4(Float(-m), Float(-m), Float(w + m), bt + 0.008 + Float(m)), shape: SIMD4(Float(w), bt, 0, 0))
        // where the effect starts: a dashed lid behind the real one, once the lid is well below it (the window labels it)
        if showGuide && angle < start {
            let past = Float(max(0.45, min(1, 1 - (start - angle - 10) / 40))), meet = Float(max(0, min(1, (start - angle - 3) / 4)))
            draw(lidQuad(M.frame(start)), kind: 2, tint: Scene.rgba(M.col(0x8ea2ff), 0.9), rect: lidRect, shape: lidShape, dash: 22, line: 0.0045, opacity: past * meet)
        }
        // 4. the lid: its face (with its top edge's thickness when that faces you) or, nearly shut, its back
        let faceSeen = M.dot(N, M.sub(cam.eye, M.add(hinge, M.mul(L, M.lidH / 2)))) > 0
        if faceSeen {
            draw(shellQuad(f), kind: 5, tint: SIMD4(0.27, 0.266, 0.275, 1), tint2: SIMD4(0.36, 0.355, 0.365, 1), rect: shellRect, shape: shellShape)
            draw(lidQuad(f), kind: 4, tex: screen, over: desk, rect: lidRect, shape: lidShape)
        } else {
            // nearly shut: its front edge (the top edge, open), lit, under its back; then the back, plain aluminium
            let a0 = M.add(M.add(hinge, M.mul(L, M.lidH)), M.mul(X, M.lidCorner * 0.5)), a1 = M.add(a0, M.mul(X, w - M.lidCorner))
            draw([M.sub(a0, M.mul(N, M.lidT)), M.sub(a1, M.mul(N, M.lidT)), a1, a0], kind: 1, tint: SIMD4(0.2, 0.198, 0.205, 1), tint2: SIMD4(0.38, 0.375, 0.385, 1))
            draw(shellQuad(f), kind: 5, tint: SIMD4(0.2, 0.198, 0.205, 1), tint2: SIMD4(0.26, 0.256, 0.265, 1), rect: shellRect, shape: shellShape)
            // a little of the screen's light escaping at its front edge
            let a = M.add(M.add(hinge, M.mul(L, M.lidH - 0.004)), M.mul(X, M.lidCorner + 0.03))
            let g = Float(0.3 * 0.45 * (1 - p) + 0.06)
            draw([a, M.add(a, M.mul(X, w - 2 * M.lidCorner - 0.06)), M.add(M.add(a, M.mul(X, w - 2 * M.lidCorner - 0.06)), M.mul(L, 0.003)), M.add(a, M.mul(L, 0.003))],
                 kind: 1, tint: Scene.rgba(M.col(0xbfcbff), CGFloat(g)), tint2: Scene.rgba(M.col(0xbfcbff), CGFloat(g)))
        }
        e.endEncoding()
    }

    /// Where the dashed lid's top left corner falls in the window's preview, in points from its top left: its label goes there.
    static func startLabel(start: Double) -> CGPoint {
        let size = CGSize(width: pointSize.width * 2, height: pointSize.height * 2), cam = camera(size)
        let f = MacBook.frame(start)
        let p = cam.p(MacBook.add(f.hinge, MacBook.mul(f.L, MacBook.lidH)))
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
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { throw Failure("no texture") }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        return t
    }
}
