import AppKit
import Metal

extension Check {
    /// The hero's eye: the window's own, from the front left (face on, the lid only got shorter as it closed, and a still
    /// read as a switched-off screen, to critics).
    static let heroEye = "-2.35,2.55,5.35"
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
        let fps = 20.0, ms = Int((1000 / fps).rounded())
        func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
        /// Down over `down` seconds, a pause shut-ish, back up over `up`, a pause open: 0…1 for each frame. The effects start
        /// half way down, so a page shows each mid-fold before (and if) it plays, not seven copies of the desktop.
        func timeline(down: Double, hold: Double, up: Double, rest: Double, from: Double = 0.55) -> [Double] {
            let n = Int(((down + hold + up + rest) * fps).rounded()), first = Int((from * down * fps).rounded())
            return (0..<n).map { (($0 + first) % n) }.map { i in
                let t = Double(i) / fps
                if t < down { return ease(t / down) }
                if t < down + hold { return 1 }
                if t < down + hold + up { return 1 - ease((t - down - hold) / up) }
                return 0
            }
        }
        func encode(_ frames: [CGImage], _ name: String, quality: Int, alpha: Bool, keyEvery: Int = 1) throws {
            let tmp = (dir as NSString).appendingPathComponent(".frames-\(name)")
            try? FileManager.default.removeItem(atPath: tmp)
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            // (the effects: every frame a key frame, as a lossy frame laid over the last as a patch left blocks in the sky; the
            // hero, on a clear ground, a key frame every few, or it weighed 5 MB)
            var args = ["-loop", "0", "-kmin", "\(keyEvery - 1)", "-kmax", "\(keyEvery)", "-lossy", "-q", "\(quality)", "-m", "4", "-d", "\(ms)"]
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
            say(p.terminationStatus == 0 && kb > 0, "\(name).webp: \(frames.count) frames at \(Int(fps)) a second, \(kb) KB\(alpha ? ", clear ground" : "")")
        }

        // the hero: the window's MacBook seen nearly face on, its screen the subject, lid from 112° down to 30° and back,
        // Card on its screen (from the window's three-quarter view the screen was a sliver, to critics); and the same on
        // the site's sky, for the README (a clear ground vanished on GitHub's dark page)
        guard let desk = Wallpaper.desktop(640, 416) else { throw Failure("no desktop") }
        UserDefaults.standard.register(defaults: ["cameraEye": Check.heroEye])   // (in memory only: never the app's own settings)
        let hw = 1000.0, size = CGSize(width: hw, height: (hw * Scene.pointSize.height / Scene.pointSize.width).rounded())
        let scene = try Scene(renderer: r, size: size, desktop: desk)
        var heroFrames: [CGImage] = [], skyFrames: [CGImage] = []
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [r, g, b, a])! }
        let sky = CGGradient(colorsSpace: srgb, colors: [col(0.047, 0.078, 0.25), col(0.1, 0.157, 0.384), col(0.36, 0.45, 0.85)] as CFArray, locations: [0, 0.62, 1])!
        // its lid closes three times, with Fold, Card and Drain: down to 60° and a long look there, on down to 30°, back up
        // open, where the next takes over unseen (open, each is your desktop exactly). It opens on Fold at 60°, so a still
        // of the page shows an effect, not a laptop.
        func heroFrames3() -> [(Double, Effect)] {
            var a: [(Double, Effect)] = []
            func span(_ e: Effect, _ from: Double, _ to: Double, _ secs: Double) {
                let n = Int((secs * fps).rounded()); for i in 0..<n { a.append((from + (to - from) * ease(Double(i) / Double(n)), e)) }
            }
            for (k, e) in [Effect.fold, .card, .drain].enumerated() {
                if k > 0 { span(e, 112, 60, 1.0) }                          // (each comes down from open on its own effect)
                span(e, 60, 60, 1.0); span(e, 60, 30, 0.8); span(e, 30, 30, 0.2); span(e, 30, 112, 1.1); span(e, 112, 112, 0.6)   // (a beat on the open desktop)
            }
            span(.fold, 112, 60, 1.0)                                       // (and back to where it began)
            return a
        }
        for (angle, e) in heroFrames3() {
            guard let img = scene.image(angle: angle, effect: e, start: 90, guide: false) else { continue }
            heroFrames.append(img)
            let w = img.width, h = img.height
            if let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                c.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
                c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let f = c.makeImage() { skyFrames.append(f) }
            }
        }
        try encode(heroFrames, "hero", quality: 62, alpha: true, keyEvery: 6)
        try encode(skyFrames, "hero-sky", quality: 62, alpha: false, keyEvery: 6)

        // the effects: 600 × 390 over the made-up desktop, to 85% closed and back
        let w = 600, h = 390, tsize = CGSize(width: w, height: h)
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
        let phase: [Effect: Double] = [.card: 0.62, .ghost: 0.9, .hinge: 0.45, .roll: 0.78, .fold: 0.55, .drain: 0.7, .dusk: 0.5]
        for e in Effect.allCases {
            var frames: [CGImage] = []
            for x in timeline(down: 2.2, hold: 0.4, up: 1.4, rest: 0.8, from: phase[e] ?? 0.55) {
                var v = Visual.settled(0.6 * x, reference: 90)            // (to 60%: past it, the loops spent a third of their time near black)
                v.defocus *= 0.7                                            // (a picture this size: less blur reads as the same)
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
