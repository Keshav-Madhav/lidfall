import CoreVideo
import Metal

/// Shaders.metal's Uniforms, field for field.
struct Uniforms {
    var size = SIMD2<Float>(1, 1), srcSize = SIMD2<Float>(1, 1)
    var progress: Float = 0, blur: Float = 0, strength: Float = 0.5, shadow: Float = 0.65
    var angle: Float = 90, rest: Float = 90, travel: Float = 0, exact: Float = 0, levels: Float = 1
    var pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
}

/// The look settings that reach the shaders.
struct Look {
    var strength = 0.5, softness = 0.65, shadow = 0.65
    static var current: Look { let s = Settings.shared; return Look(strength: s.strength, softness: s.softness, shadow: s.shadow) }
}

extension Uniforms {
    /// The widest blur, in pixels of a 1964-pixel-tall display, at full defocus and full softness.
    static let maxBlur = 40.0

    /// What the shaders get for a moment of a fold. `exact` (copy the picture's texels) only when nothing has moved, no
    /// blur shows and the picture is the target's own size: the one case that must match the desktop bit for bit.
    static func make(_ v: Visual, look: Look, size: CGSize, src: CGSize?, levels: Int) -> Uniforms {
        var u = Uniforms()
        u.size = SIMD2(Float(size.width), Float(size.height))
        u.srcSize = src.map { SIMD2(Float($0.width), Float($0.height)) } ?? u.size
        u.progress = Float(v.progress)
        let blur = v.defocus * look.softness * maxBlur * Double(size.height) / 1964
        u.blur = blur < 0.05 ? 0 : Float(blur)
        u.strength = Float(look.strength)
        u.shadow = Float(look.shadow)
        u.angle = Float(v.angle)
        u.rest = Float(v.rest)
        u.travel = Float(v.travel)
        u.exact = v.progress == 0 && u.blur == 0 && src == size ? 1 : 0
        u.levels = Float(max(1, levels))
        return u
    }
}

/// Lidfall's Metal: one pipeline per effect, compiled from the Shaders.metal source in the bundle (the system keeps
/// the compiled result, so after the first time on a Mac it takes a few milliseconds), the blur chain, and the
/// zero-copy import of a captured frame.
final class Renderer {
    static let format: MTLPixelFormat = .bgra8Unorm
    static let chainLevels = 8
    let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipelines: [Effect: MTLRenderPipelineState] = [:]
    private let halve: MTLRenderPipelineState
    private let blank: MTLTexture
    private var cache: CVMetalTextureCache?

    init(device given: MTLDevice? = nil, source: String? = nil) throws {
        guard let device = given ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Failure("no Metal device") }
        (self.device, self.queue) = (device, queue)
        let library = try device.makeLibrary(source: try source ?? Renderer.shaderSource(), options: nil)
        func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fullscreen")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = Renderer.format
            return try device.makeRenderPipelineState(descriptor: d)
        }
        for e in Effect.allCases { pipelines[e] = try pipeline(e.function) }
        halve = try pipeline("halve")
        let b = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: 1, height: 1, mipmapped: false)
        b.usage = .shaderRead
        guard let blank = device.makeTexture(descriptor: b) else { throw Failure("no texture") }
        self.blank = blank
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    static func shaderSource() throws -> String {
        guard let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal") else { throw Failure("Shaders.metal is missing.") }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The IOSurface behind a captured frame, as a texture, without copying a pixel. Keep the CVMetalTexture (and the
    /// frame) for as long as the texture is used.
    func texture(_ pixels: CVPixelBuffer) -> (MTLTexture, CVMetalTexture)? {
        guard let cache else { return nil }
        var made: CVMetalTexture?
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, Renderer.format, w, h, 0, &made) == kCVReturnSuccess,
              let made, let t = CVMetalTextureGetTexture(made) else { return nil }
        return (t, made)
    }

    /// Lets the texture cache drop what nothing holds any more. Until it does, every captured frame it ever wrapped stays
    /// "in use", so ScreenCaptureKit can't hand that buffer out again and makes a new one: memory grew by a full-size
    /// frame every few frames (762 MB in the live session). Called each time a picture is let go.
    func flush() {
        if let cache { CVMetalTextureCacheFlush(cache, 0) }
    }

    /// A blur chain for pictures of this size: half size, eight levels, on the GPU only.
    func makeChain(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: max(1, width / 2), height: max(1, height / 2), mipmapped: true)
        d.mipmapLevelCount = min(d.mipmapLevelCount, Renderer.chainLevels)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Fills the chain from a picture: its first level at half size, then each level half the last. All on the GPU,
    /// once per new picture (a still: once per fold).
    func buildChain(from src: MTLTexture, into chain: MTLTexture, _ b: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = chain
        pass.colorAttachments[0].level = 0
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = b.makeRenderCommandEncoder(descriptor: pass) else { return }
        var size = SIMD2<Float>(Float(chain.width), Float(chain.height))
        e.setRenderPipelineState(halve)
        e.setFragmentTexture(src, index: 0)
        e.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        if chain.mipmapLevelCount > 1, let blit = b.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: chain)
            blit.endEncoding()
        }
    }

    /// One frame of an effect into `target`.
    func encode(_ effect: Effect, _ u: Uniforms, src: MTLTexture?, chain: MTLTexture?, into target: MTLTexture, _ b: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = b.makeRenderCommandEncoder(descriptor: pass), let p = pipelines[effect] else { return }
        var u = u
        e.setRenderPipelineState(p)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentTexture(src ?? blank, index: 0)
        e.setFragmentTexture(chain ?? blank, index: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}
