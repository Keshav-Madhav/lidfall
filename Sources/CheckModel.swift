import AppKit
import Metal
import SceneKit
import Accelerate

extension Check {
    /// `model <folder> [what]`: the 3D MacBook (MacBookModel) rendered for review, with Lidfall's real Card effect on its
    /// screen, drawn off screen by the same Renderer as a fold (the made-up desktop at the 14-inch display's 3024 × 1964,
    /// its mipmaps built each frame so the screen stays sharp as it tilts away). Nothing shows on screen.
    ///   stills       the three-quarter view at 120, 90, 60, 30 and 8 degrees, 2400 × 1600 (1200 × 800 at 2x)
    ///   closeups     the hinge, the notch, the front lip with its scoop, the keyboard; a side view of the hinge
    ///   video        the window's loop (open 112 degrees, down to 14 and back over 6 s), 60 fps, 1920 × 1280
    ///   window       the window's preview, 520 × 392 points, at 1x and 2x: stills (dark, light) and the loop (dark)
    ///   bench        what a frame costs at the window's 2x size (GPU and CPU), for the live estimate
    /// `what` picks one; all of them without it. Needs ffmpeg (Homebrew) for the videos; everything under nice.
    static func model(_ args: [String]) throws {
        let dir = args.first ?? "model"
        let what = args.count > 1 ? args[1] : "all"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func out(_ n: String) -> String { (dir as NSString).appendingPathComponent(n) }

        let r = try Renderer()
        let W = 3024, H = 1964, size = CGSize(width: W, height: H)
        guard let pb = Desktop.make(width: W, height: H), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: W, height: H) else { throw Failure("no picture") }
        _ = keep
        let b0 = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b0)
        b0.commit(); b0.waitUntilCompleted()
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: W, height: H, mipmapped: true)
        td.usage = [.renderTarget, .shaderRead, .pixelFormatView]
        td.storageMode = .private
        guard let target = r.device.makeTexture(descriptor: td), let view = target.makeTextureView(pixelFormat: .bgra8Unorm_srgb) else { throw Failure("no target") }

        /// The screen as the effect shows it with the lid at `angle`, the effect starting at 90 degrees (the default).
        func screen(_ e: Effect, _ angle: Double, window: Bool = false) {
            let p = min(1, max(0, (90 - angle) / 86))
            var v = Visual.settled(p, reference: 90)
            if window { v.defocus *= 0.6 }                              // (as the window's preview does)
            let b = r.queue.makeCommandBuffer()!
            r.encode(e, Uniforms.make(v, look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src: src, chain: chain, into: target, b)
            let bl = b.makeBlitCommandEncoder()!
            bl.generateMipmaps(for: target)
            bl.endEncoding()
            b.commit(); b.waitUntilCompleted()
        }

        let dusk = siteBackground(2400, 1600)
        let model = MacBookModel(background: dusk)
        model.screen.diffuse.contents = view
        let sr = SCNRenderer(device: r.device, options: nil)
        sr.scene = model.scene
        sr.pointOfView = model.cameraNode
        /// A frame `w` x `h`: drawn at twice the size with 4x multisampling and each 2 x 2 block averaged (a box filter: no
        /// ringing at edges), so thin lines stay whole at 1x and edges get 16 samples a pixel.
        /// (The big stills and the loop are drawn at their own size with 8x multisampling instead: drawn twice as big, the
        /// grille's holes reach the GPU's texture filter half resolved and beat into stripes once the picture is halved.)
        func shot(_ w: Int, _ h: Int, supersample: Bool = false) -> CGImage {
            guard supersample else {
                return sr.snapshot(atTime: 0, with: CGSize(width: w, height: h), antialiasingMode: .multisampling8X).cgImage(forProposedRect: nil, context: nil, hints: nil)!
            }
            let big = sr.snapshot(atTime: 0, with: CGSize(width: w * 2, height: h * 2), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)!
            return halve(big)
        }
        func png(_ img: CGImage, _ name: String) throws { try Desktop.write(img, to: out(name)) }

        if what == "all" || what == "stills" {
            model.scene.background.contents = dusk
            model.frame(size: CGSize(width: 2400, height: 1600))
            for a in [120.0, 90, 60, 30, 8] {
                model.angle = a
                screen(.card, a)
                try png(shot(2400, 1600), "still-\(Int(a)).png")
                say(true, "still-\(Int(a)).png")
            }
        }

        if what == "all" || what == "closeups" {
            model.scene.background.contents = dusk
            model.angle = 110
            screen(.card, 110)
            let D = MacBookModel.Dim.self
            let notch = model.lidPoint(0, D.lidLen - D.bezelTop - D.notchH / 2)
            let views: [(String, SIMD3<Double>, Double, Double, Double)] = [
                ("hinge", SIMD3(-128, 14, -106), 6.5, 34, 22),
                ("hinge-side", SIMD3(-150, 16, -104), 6, 78, 10),
                ("notch", notch, 9, 34, 22),
                ("lip", SIMD3(4, 9, 108), 7, 22, 16),
                ("keyboard", SIMD3(-50, 12, -45), 3.2, 34, 30),
                ("arrows-top", SIMD3(105, 12, -2), 10, 0, 89),          // (from straight above: the arrows' legends as they are)
                ("ports", SIMD3(-150, 7, -60), 6, 78, 10),
            ]
            for (name, f, zoom, az, el) in views {
                model.frame(size: CGSize(width: 2400, height: 1600), azimuth: az, elevation: el, distance: 1150, focus: f, zoom: zoom)
                try png(shot(2400, 1600), "close-\(name).png")
                say(true, "close-\(name).png")
            }
        }

        func ffmpeg() -> String? { ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) } }
        /// The loop, frames straight to ffmpeg (H.264), each frame `frame(i)` drawn `w` × `h`.
        func video(_ name: String, _ w: Int, _ h: Int, fps: Int, frames: Int, crf: Int, frame: (Int) -> CGImage) throws {
            guard let ff = ffmpeg() else { return print("SKIP  \(name): needs ffmpeg") }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
            p.arguments = ["-n", "10", ff, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-r", "\(fps)", "-i", "-",
                           "-vf", "scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int", "-an",
                           "-c:v", "libx264", "-preset", "slow", "-crf", "\(crf)", "-pix_fmt", "yuv420p", "-profile:v", "high", "-threads", "4",
                           "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1", "-color_range", "tv",
                           "-movflags", "+faststart", out(name)]
            let pipe = Pipe()
            p.standardInput = pipe
            try p.run()
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            for i in 0..<frames {
                let img = frame(i)
                buf.withUnsafeMutableBytes { raw in
                    let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    c.interpolationQuality = .high
                    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                pipe.fileHandleForWriting.write(Data(buf))
            }
            try pipe.fileHandleForWriting.close()
            p.waitUntilExit()
            say(p.terminationStatus == 0, "\(name): \(w) × \(h), \(frames) frames at \(fps) fps")
        }

        if what == "all" || what == "video" {
            let w = 1920, h = 1280
            model.scene.background.contents = siteBackground(w, h)
            model.frame(size: CGSize(width: w, height: h))
            let fps = 60, n = Int(LidMotion.cycle) * fps
            try video("loop.mp4", w, h, fps: fps, frames: n, crf: 17) { i in
                let a = LidMotion.loopAngle(Double(i) / Double(fps))
                model.angle = a
                screen(.card, a)
                return shot(w, h)
            }
        }

        if what == "all" || what == "window" || what == "windowvideo" {
            // the window's stage: 520 × 392 points, the readout above the MacBook (48) and the hint below it (46)
            let pt = CGSize(width: 520, height: 392)
            model.scene.background.contents = NSColor.clear
            model.floorGlow.isHidden = true            // (the window's own card is the table)
            defer { model.floorGlow.isHidden = false }
            for k in [1, 2] {
                let w = Int(pt.width) * k, h = Int(pt.height) * k
                model.frame(size: CGSize(width: w, height: h), margin: 12.0 / 520, marginY: 48.0 / 392, maxAngle: 125)   // (the preview's lid never passes 125)
                for (mode, a) in [("dark", 58.0), ("light", 58.0), ("dark", 104.0), ("light", 104.0), ("dark", 14.0)] where what != "windowvideo" {
                    model.angle = a
                    screen(.card, a, window: true)
                    let img = stage(shot(w, h, supersample: true), dark: mode == "dark")
                    try png(img, "window-\(k)x-\(mode)-\(Int(a)).png")
                }
                if what == "window" { continue }
                let fps = 60, n = Int(LidMotion.cycle) * fps
                try video("window-\(k)x.mp4", w, h, fps: fps, frames: n, crf: 16) { i in
                    let a = LidMotion.loopAngle(Double(i) / Double(fps))
                    model.angle = a
                    screen(.card, a, window: true)
                    return stage(shot(w, h, supersample: true), dark: true)
                }
            }
        }

        if what == "all" || what == "bench" || what == "benchlite" {
            if what == "benchlite" {        // (a lighter live set-up: forward shadows, 8 samples, 2048 map; no area light)
                model.keyLight.light?.shadowMode = .forward
                model.keyLight.light?.shadowSampleCount = 8
                model.keyLight.light?.shadowMapSize = CGSize(width: 2048, height: 2048)
                model.boxLight.isHidden = true
            }
            // the window's 2x size: a frame into a texture as the window would draw it (no read back), GPU time from the
            // command buffer; the effect's own frame on top of that is Lidfall's existing cost
            let w = 1040, h = 784
            model.scene.background.contents = NSColor.clear
            model.frame(size: CGSize(width: w, height: h), margin: 12.0 / 520, marginY: 48.0 / 392, maxAngle: 125)   // (the preview's lid never passes 125)
            let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
            cd.usage = [.renderTarget, .shaderRead]; cd.storageMode = .private
            let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
            dd.usage = .renderTarget; dd.storageMode = .private
            let color = r.device.makeTexture(descriptor: cd)!, depth = r.device.makeTexture(descriptor: dd)!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .dontCare
            var gpu: [Double] = [], cpu: [Double] = []
            for i in 0..<240 {
                let a = LidMotion.loopAngle(Double(i) / 60)
                let t0 = CACurrentMediaTime()
                model.angle = a
                let b = r.queue.makeCommandBuffer()!
                sr.render(atTime: Double(i) / 60, viewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: b, passDescriptor: pass)
                b.commit()
                let t1 = CACurrentMediaTime()
                b.waitUntilCompleted()
                if i >= 20 { gpu.append((b.gpuEndTime - b.gpuStartTime) * 1000); cpu.append((t1 - t0) * 1000) }
            }
            func med(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
            func p90(_ v: [Double]) -> Double { v.sorted()[v.count * 9 / 10] }
            note(String(format: "window 2x frame (no MSAA): GPU median %.2f ms, p90 %.2f ms; CPU to encode median %.2f ms, p90 %.2f ms", med(gpu), p90(gpu), med(cpu), p90(cpu)))
            let mb = Double(r.device.currentAllocatedSize) / 1_048_576
            note(String(format: "Metal memory allocated by this process: %.0f MB", mb))
        }
    }

    /// `img` at half its size, each output pixel the average of a 2 x 2 block (in sRGB values, as the GPU would blend).
    static func halve(_ img: CGImage) -> CGImage {
        let W = img.width, H = img.height, w = W / 2, h = H / 2
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var src = [UInt8](repeating: 0, count: W * H * 4)
        src.withUnsafeMutableBytes { raw in
            let c = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        var dst = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for k in 0..<4 {
            let a = Int(src[((2 * y) * W + 2 * x) * 4 + k]) + Int(src[((2 * y) * W + 2 * x + 1) * 4 + k]) + Int(src[((2 * y + 1) * W + 2 * x) * 4 + k]) + Int(src[((2 * y + 1) * W + 2 * x + 1) * 4 + k])
            dst[(y * w + x) * 4 + k] = UInt8((a + 2) / 4)
        } } }
        let ctx = CGContext(data: &dst, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// `img` scaled to `w` x `h` with vImage's high-quality (Lanczos) filter.
    static func downscale(_ img: CGImage, _ w: Int, _ h: Int) -> CGImage {
        var fmt = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(CGColorSpace(name: CGColorSpace.sRGB)!),
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), version: 0, decode: nil, renderingIntent: .defaultIntent)
        var src = vImage_Buffer(), dst = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&src, &fmt, nil, img, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return img }
        defer { free(src.data) }
        guard vImageBuffer_Init(&dst, vImagePixelCount(h), vImagePixelCount(w), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return img }
        defer { free(dst.data) }
        vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling))
        var err = kvImageNoError
        let out = vImageCreateCGImageFromBuffer(&dst, &fmt, nil, nil, vImage_Flags(kvImageNoFlags), &err)
        return out?.takeRetainedValue() ?? img
    }

    /// The site's dusk: its page colour (#0a0e1c) with its blue glow (rgb 76 100 216) behind the middle.
    static func siteBackground(_ w: Int, _ h: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 10 / 255, green: 14 / 255, blue: 28 / 255, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 76 / 255, green: 100 / 255, blue: 216 / 255, alpha: 0.26), CGColor(srgbRed: 76 / 255, green: 100 / 255, blue: 216 / 255, alpha: 0)] as CFArray, locations: [0, 1])!
        let ctr = CGPoint(x: Double(w) / 2, y: Double(h) * 0.45)
        c.drawRadialGradient(g, startCenter: ctr, startRadius: 0, endCenter: ctr, endRadius: CGFloat(w) * 0.55, options: [])
        return c.makeImage()!
    }

    /// The window's preview stage behind a picture with a clear background: its gradient, card to stage, dark or light.
    static func stage(_ img: CGImage, dark: Bool) -> CGImage {
        let w = img.width, h = img.height
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let top = dark ? CGColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let bottom = dark ? CGColor(srgbRed: 0.125, green: 0.129, blue: 0.145, alpha: 1) : CGColor(srgbRed: 0.918, green: 0.925, blue: 0.945, alpha: 1)
        let g = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }
}
