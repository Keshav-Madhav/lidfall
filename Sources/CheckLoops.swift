import AppKit
import Metal

extension Check {
    /// The hero's eye: from the front left like the window's, nearer and lower, so the screen is the subject (face on, the
    /// lid only got shorter as it closed; from the window's view the screen was small, to critics).
    static let heroEye = "-1.5,2.0,5.0"
    /// `loops <folder>`: the site's moving pictures, as looping animated WebP (needs img2webp; Homebrew's webp). The
    /// window's MacBook closing its lid three times, with Fold, Card and Drain (`hero.webp`, on a clear ground), and
    /// each effect over the made-up desktop, closing to most of the way and back (`<effect>.webp`). A still of each stays
    /// beside it for Reduce Motion. Drawn off screen by the code that draws the effects and the window.
    static func loops(_ dir: String) throws {
        guard let tool = ["/opt/homebrew/bin/img2webp", "/usr/local/bin/img2webp"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return print("SKIP  no img2webp: brew install webp")
        }
        _ = NSApplication.shared
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = try Renderer()
        let fps = 20.0
        func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
        func write(_ img: CGImage, _ path: String, _ type: String) throws {
            guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil) else { throw Failure("couldn't write \(path)") }
            CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw Failure("couldn't write \(path)") }
        }
        func encode(_ frames: [CGImage], _ name: String, quality: Int, alpha: Bool, keyEvery: Int = 1, rate: Double = fps) throws {
            let tmp = (dir as NSString).appendingPathComponent(".frames-\(name)")
            try? FileManager.default.removeItem(atPath: tmp)
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            // (the effects: every frame a key frame, as a lossy frame laid over the last as a patch left blocks in the sky; the
            // hero, on a clear ground, a key frame every few, or it weighed 5 MB)
            var args = ["-loop", "0", "-kmin", "\(keyEvery - 1)", "-kmax", "\(keyEvery)", "-lossy", "-q", "\(quality)", "-m", "4", "-d", "\(Int((1000 / rate).rounded()))"]
            for (i, f) in frames.enumerated() {
                let p = (tmp as NSString).appendingPathComponent(String(format: "f%03d.png", i))
                try Desktop.write(f, to: p)
                args.append(p)
            }
            let out = (dir as NSString).appendingPathComponent("\(name).webp")
            args += ["-o", out]
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            try? FileManager.default.removeItem(atPath: tmp)
            let kb = ((try? FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0) / 1000
            say(p.terminationStatus == 0 && kb > 0, "\(name).webp: \(frames.count) frames at \(Int(rate)) a second, \(kb) KB\(alpha ? ", clear ground" : "")")
        }

        // the hero: the window's MacBook, a little nearer the front than the window's view, its lid closing three times with
        // Card, Fold and Drain. Its effect starts at 105° (a setting anyone can choose), so each is under way while the
        // screen still faces the page. Cropped close round the MacBook (the page lights it from behind,
        // to lift it off the night). The same on the site's sky for the README (a clear ground vanished on GitHub's dark page).
        guard let desk = Wallpaper.desktop(640, 416) else { throw Failure("no desktop") }
        UserDefaults.standard.register(defaults: ["cameraEye": Check.heroEye])   // (in memory only: never the app's own settings)
        let hw = 1170.0, size = CGSize(width: hw, height: (hw * Scene.pointSize.height / Scene.pointSize.width).rounded())
        let scene = try Scene(renderer: r, size: size, desktop: desk)
        let crop = CGRect(x: (size.width * 0.12).rounded(), y: (size.height * 0.03).rounded(), width: (size.width * 0.77).rounded(), height: (size.height * 0.89).rounded())
        var heroFrames: [CGImage] = [], skyFrames: [CGImage] = []
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [r, g, b, a])! }
        let sky = CGGradient(colorsSpace: srgb, colors: [col(0.047, 0.078, 0.25), col(0.1, 0.157, 0.384), col(0.36, 0.45, 0.85)] as CFArray, locations: [0, 0.62, 1])!
        let glow = CGGradient(colorsSpace: srgb, colors: [col(0.55, 0.62, 1, 0.26), col(0.55, 0.62, 1, 0.1), col(0.55, 0.62, 1, 0)] as CFArray, locations: [0, 0.5, 1])!
        /// One hero frame: cropped, on a clear ground with the light behind, or on the sky.
        func framed(_ img: CGImage, onSky: Bool) -> CGImage? {
            let w = Int(crop.width), h = Int(crop.height)
            guard let cut = img.cropping(to: crop),
                  let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                    bitmapInfo: (onSky ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue) else { return nil }
            if onSky { c.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: []) }
            if onSky {                                                      // (on a clear ground the page draws the light: in the frames it cost 5 MB)
                let centre = CGPoint(x: CGFloat(w) * 0.5, y: CGFloat(h) * 0.56)
                c.drawRadialGradient(glow, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: CGFloat(w) * 0.52, options: [])
            }
            c.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
            return c.makeImage()
        }
        let heroFps = 15.0                                                  // (15 a second: at 20, with the lid always moving, it weighed 4.5 MB)
        func heroFrames3() -> [(Double, Effect)] {
            var a: [(Double, Effect)] = []
            func span(_ e: Effect, _ from: Double, _ to: Double, _ secs: Double, eased: Bool = true) {
                let n = Int((secs * heroFps).rounded())
                for i in 0..<n { let x = Double(i) / Double(n); a.append((from + (to - from) * (eased ? ease(x) : x), e)) }
            }
            // each: down from open, a slow stretch from 96° to 68° where the lid and the effect go down together, on to
            // 40°, back open, where the next takes over unseen (open, each is your desktop exactly)
            for e in [Effect.fold, .drain, .card] {
                span(e, 135, 96, 0.9); span(e, 96, 66, 2.2, eased: false); span(e, 66, 52, 0.4); span(e, 52, 135, 1.1); span(e, 135, 135, 0.4)
            }
            // (it opens part way into Fold's slow stretch, so a still of the page shows the effect under way; little time
            // near black, where a still read as a dead screen)
            let first = a.firstIndex { $0.1 == .fold && $0.0 <= 80 } ?? 0
            return Array(a[first...] + a[..<first])
        }
        for (angle, e) in heroFrames3() {
            guard let img = scene.image(angle: angle, effect: e, start: 105, guide: false) else { continue }
            if let f = framed(img, onSky: false) { heroFrames.append(f) }
            if let f = framed(img, onSky: true) { skyFrames.append(f) }
        }
        try encode(heroFrames, "hero", quality: 60, alpha: true, keyEvery: 8, rate: heroFps)
        try encode(skyFrames, "hero-sky", quality: 56, alpha: false, keyEvery: 6, rate: heroFps)
        // the still under Reduce Motion: Fold, well under way
        if let img = scene.image(angle: 74, effect: .fold, start: 105, guide: false), let f = framed(img, onSky: false) {
            try write(f, (dir as NSString).appendingPathComponent("macbook.png"), "public.png")
        }

        let tw = 880, th = 572
        // the effects: 760 × 494 over the made-up desktop (two across on the page, so larger than before), most of each loop
        // spent at the effect's most telling moment (the one its tile in the window shows)
        let w = tw, h = th, tsize = CGSize(width: w, height: h)
        guard let pb = Desktop.make(width: w, height: h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { throw Failure("no picture") }
        _ = keep
        let target = try Target(r, w, h)
        let b0 = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b0)
        b0.commit(); b0.waitUntilCompleted()
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let deskImage: CGImage? = {
            var px = pixels(pb)
            return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                             bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)?.makeImage()
        }()
        // each starts at its own point of the loop, so the seven never go dark together
        let offset: [Effect: Double] = [.card: 0.4, .ghost: 2.0, .hinge: 1.2, .roll: 3.0, .fold: 0.0, .drain: 2.5, .dusk: 0.8]
        /// Up to the telling moment, a long look, a little further, back to the desktop, a breath: progress for each frame,
        /// starting part way into the long look (each tile at its own point, so the page opens on every effect at its best).
        func tileLoop(_ e: Effect) -> [Double] {
            let m = (Thumbnails.moments[e] ?? 0.42) + (e == .hinge ? 0.12 : 0.05), far = min(0.7, m + 0.14), low = 0.1   // (never the plain desktop, never long near black)
            var a: [Double] = []
            func span(_ from: Double, _ to: Double, _ secs: Double) { let n = Int((secs * fps).rounded()); for i in 0..<n { a.append(from + (to - from) * ease(Double(i) / Double(n))) } }
            span(low, m, 0.8); let hold = a.count; span(m, m, 2.8); span(m, far, 0.5); span(far, low, 0.8)
            let first = hold + Int(((offset[e] ?? 0) * fps).rounded())
            return (0..<a.count).map { a[($0 + first) % a.count] }
        }
        for e in Effect.allCases {
            var frames: [CGImage] = []
            for x in tileLoop(e) {
                var v = Visual.settled(x, reference: 90)
                v.defocus *= e == .hinge ? 0.3 : 0.5                        // (a picture this size: less blur, so a shape reads, not a failed screenshot)
                let b = r.queue.makeCommandBuffer()!
                r.encode(e, Uniforms.make(v, look: Look(), size: tsize, src: tsize, levels: chain.mipmapLevelCount), src: src, chain: chain, into: target.texture, b)
                b.commit(); b.waitUntilCompleted()
                var px = target.bytes
                guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                      let img = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | (e.needsDesktop ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue)?.makeImage()
                else { continue }
                if !e.needsDesktop, let deskImage { c.draw(deskImage, in: CGRect(x: 0, y: 0, width: w, height: h)) }   // (Dusk is drawn over the desktop)
                c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let f = c.makeImage() { frames.append(f) }
            }
            try encode(frames, e.rawValue.lowercased(), quality: 70, alpha: false)
        }
    }
}
