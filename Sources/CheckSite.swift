import AppKit
import Metal

extension Check {
    /// `site <frame.png> <folder>`: the website's moving pictures, in Apple's own MacBook Pro frame (Apple Design
    /// Resources, Product Bezels, "MacBook Pro M5 14-inch Space Black.png"). The frame is Apple's, licensed for mock-ups
    /// of apps for Apple's platforms: it is never part of this repository or of Lidfall, and what this makes goes to the
    /// site alone (tools/site-media.sh says where the frame comes from and the terms it's used on).
    ///
    /// Every effect is drawn by Lidfall's real renderer at the frame's own screen size (its transparent screen, 3024 ×
    /// 1964, the 14-inch display) over the made-up desktop, put under the frame as it comes (never cropped, tilted,
    /// shaded or drawn over), and scaled down once for the page:
    ///   hero.webp, hero.mp4      the frame at half size with the hero loop's first moment on its screen (the still, and
    ///                            all there is under Reduce Motion), and the loop for its screen alone: Fold, Drain and
    ///                            Card as the lid closes from 104° to 44° and opens again, the effect starting at 90°
    ///   tile.webp                the frame at tile size, its screen the plain desktop
    ///   <effect>.mp4, .jpg       each effect's loop for a tile's screen, from your desktop to most of the way and back,
    ///                            and its first frame
    ///   hero-timeline.js         the hero loop's effect and lid angle, frame by frame, for the line beside it
    ///   og.jpg, readme.webp      the page's link picture (the frame on the sky), and the README's loop (the screen alone)
    /// A video carries a margin of the frame's black glass round the screen, so laid over the still it meets black with
    /// black: no seam, however the browser rounds its position. hevc versions beside the H.264 ones are smaller, for
    /// Safari. Needs ffmpeg and cwebp (Homebrew); everything runs under nice.
    static func site(_ args: [String]) throws {
        guard args.count >= 2 else { throw Failure("site <frame.png> <folder>") }
        func tool(_ n: String) -> String? { ["/opt/homebrew/bin/\(n)", "/usr/local/bin/\(n)"].first { FileManager.default.isExecutableFile(atPath: $0) } }
        guard let ffmpeg = tool("ffmpeg"), let cwebp = tool("cwebp"), let img2webp = tool("img2webp") else { return print("SKIP  needs ffmpeg and webp: brew install ffmpeg webp") }
        let dir = args[1]
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func out(_ name: String) -> String { (dir as NSString).appendingPathComponent(name) }
        let frame = try Frame(args[0])
        note("frame \(frame.w) × \(frame.h), screen \(Int(frame.hole.width)) × \(Int(frame.hole.height)) at \(Int(frame.hole.minX)), \(Int(frame.hole.minY)); notch \(frame.notch)")

        // the effects at the frame's screen size, over the made-up desktop
        let W = Int(frame.hole.width), H = Int(frame.hole.height), size = CGSize(width: W, height: H)
        let r = try Renderer()
        guard let pb = Desktop.make(width: W, height: H), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: W, height: H) else { throw Failure("no picture") }
        _ = keep
        let b0 = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b0)
        b0.commit(); b0.waitUntilCompleted()
        let target = try Target(r, W, H)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!, srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func image(_ bytes: [UInt8], opaque: Bool) -> CGImage? {
            let info = CGBitmapInfo.byteOrder32Little.rawValue | (opaque ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
            guard let dp = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: p3, bitmapInfo: CGBitmapInfo(rawValue: info),
                           provider: dp, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let desk = image(pixels(pb), opaque: true) else { throw Failure("no desktop image") }
        /// The tiles' settings (ones anyone can choose): Roll and Hinge at the Strength they show best at; at the default,
        /// Roll's roll was a hairline at a tile's size and Hinge a dimming blur, to critics.
        var tileLooks: [Effect: Look] = [:]
        /// The screen at progress p of a fold from 90°, as the machine shows it once settled there.
        func screen(_ e: Effect, _ p: Double) -> [CGImage] {
            let b = r.queue.makeCommandBuffer()!
            r.encode(e, Uniforms.make(.settled(p, reference: 90), look: tileLooks[e] ?? Look(), size: size, src: size, levels: chain.mipmapLevelCount), src: src, chain: chain, into: target.texture, b)
            b.commit(); b.waitUntilCompleted()
            guard let fx = image(target.bytes, opaque: e.needsDesktop) else { return [desk] }
            return e.needsDesktop ? [fx] : [desk, fx]                    // (Dusk is see-through: drawn over the desktop)
        }

        // the hero: the lid closing from 104° to 44° and opening again, three times, the effect starting at the default 90°
        let fps = 30.0
        func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
        func progress(_ angle: Double) -> Double { min(1, max(0, (90 - angle) / 86)) }
        var hero: [(e: Effect, angle: Double)] = []
        func span(_ e: Effect, _ a: Double, _ b: Double, _ secs: Double) {
            let n = Int((secs * fps).rounded())
            for i in 0..<n { hero.append((e, a + (b - a) * ease(Double(i) / Double(n)))) }
        }
        for e in [Effect.fold, .drain, .card] { span(e, 104, 104, 0.4); span(e, 104, 44, 2.4); span(e, 44, 44, 0.6); span(e, 44, 104, 1.2) }
        // (it starts with Fold under way, so the still and the first moment show an effect, never the plain desktop)
        let first = hero.firstIndex { $0.e == .fold && $0.angle <= 66 } ?? 0
        hero = Array(hero[first...] + hero[..<first])

        let heroL = Layout(frame, scale: 0.5, margin: 6), tileL = Layout(frame, scale: 0.3, margin: 3)
        note("hero: frame \(heroL.cw) × \(heroL.ch) px, its video \(Int(heroL.crop.width)) × \(Int(heroL.crop.height)) at \(Int(heroL.crop.minX)), \(Int(heroL.crop.minY))")
        note("tiles: frame \(tileL.cw) × \(tileL.ch) px, each video \(Int(tileL.crop.width)) × \(Int(tileL.crop.height)) at \(Int(tileL.crop.minX)), \(Int(tileL.crop.minY))")
        try frame.checkMargin(heroL); try frame.checkMargin(tileL)
        // where each video (and each tile's first frame) sits on its frame, for the page
        func place(_ L: Layout) -> String {
            String(format: "left: %.4f%%; top: %.4f%%; width: %.4f%%; height: %.4f%%;", L.crop.minX / Double(L.cw) * 100, L.crop.minY / Double(L.ch) * 100,
                   L.crop.width / Double(L.cw) * 100, L.crop.height / Double(L.ch) * 100)
        }
        try ("/* Written by Lidfall --check site: where a screen's video sits on Apple's frame (\(heroL.cw) × \(heroL.ch) and \(tileL.cw) × \(tileL.ch) px). */\n"
             + ".device-hero .screen { \(place(heroL)) }\n.device-tile .screen, .device-tile .poster { \(place(tileL)) }\n")
            .write(toFile: out("frame.css"), atomically: true, encoding: .utf8)

        // the stills: the frame with a screen in it
        func still(_ L: Layout, _ s: [CGImage], _ name: String) throws {
            let c = L.composite(s, crop: CGRect(x: 0, y: 0, width: L.cw, height: L.ch), alpha: true)
            let png = out(".\(name).png")
            try Desktop.write(c.makeImage()!, to: png)
            try run(cwebp, ["-quiet", "-q", "90", "-alpha_q", "100", "-sharp_yuv", "-m", "6", png, "-o", out("\(name).webp")])
            try? FileManager.default.removeItem(atPath: png)
            say(true, "\(name).webp: \(L.cw) × \(L.ch), \(kb(out("\(name).webp"))) KB")
        }
        let heroFirst = screen(hero[0].e, progress(hero[0].angle))
        try still(heroL, heroFirst, "hero")
        try still(tileL, [desk], "tile")

        // the loops: frames straight to ffmpeg, H.264 and HEVC from one pass
        func encode(_ L: Layout, _ name: String, _ frames: [(Effect, Double)], crf: (Int, Int)) throws {
            let w = Int(L.crop.width), h = Int(L.crop.height)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
            let colour = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1", "-color_range", "tv"]
            p.arguments = ["-n", "10", ffmpeg, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-r", "\(Int(fps))", "-i", "-",
                           "-vf", "scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int", "-an"]
                + ["-c:v", "libx264", "-preset", "slow", "-crf", "\(crf.0)", "-pix_fmt", "yuv420p", "-profile:v", "high", "-g", "60", "-threads", "4"] + colour
                + ["-movflags", "+faststart", out("\(name).mp4")]
                + ["-c:v", "libx265", "-preset", "medium", "-crf", "\(crf.1)", "-pix_fmt", "yuv420p", "-tag:v", "hvc1", "-x265-params", "log-level=error:pools=4:keyint=60"] + colour
                + ["-movflags", "+faststart", out("\(name)-hevc.mp4")]
            let pipe = Pipe()
            p.standardInput = pipe
            try p.run()
            for (e, pr) in frames {
                let c = L.composite(screen(e, pr), crop: L.crop, alpha: false)
                guard let data = c.data else { continue }
                pipe.fileHandleForWriting.write(Data(bytes: data, count: w * h * 4))
            }
            try pipe.fileHandleForWriting.close()
            p.waitUntilExit()
            say(p.terminationStatus == 0, "\(name).mp4: \(frames.count) frames at \(Int(fps)) a second, \(w) × \(h), \(kb(out("\(name).mp4"))) KB (hevc \(kb(out("\(name)-hevc.mp4"))) KB)")
        }
        try encode(heroL, "hero", hero.map { ($0.e, progress($0.angle)) }, crf: (21, 25))

        // the line beside the hero: which effect, and where the lid is, each frame
        let names = [Effect.fold, .drain, .card]
        let js = "window.lidfallHero={fps:\(Int(fps)),names:[\(names.map { "\"\($0.rawValue)\"" }.joined(separator: ","))],"
            + "e:\"\(hero.map { String(names.firstIndex(of: $0.e) ?? 0) }.joined())\",a:[\(hero.map { String(Int($0.angle.rounded())) }.joined(separator: ","))]};\n"
        try js.write(toFile: out("hero-timeline.js"), atomically: true, encoding: .utf8)

        // (the tiles a little less blurred than the default, Blur 45%: at a tile's size the default read as a soft video to
        // critics; Hinge at 15%, so its swell and its arch of light read, not a fade)
        tileLooks = Dictionary(uniqueKeysWithValues: Effect.allCases.map { ($0, Look(strength: 0.5, softness: 0.45, shadow: 0.65)) })
        tileLooks[.roll] = Look(strength: 1, softness: 0.45, shadow: 0.65)
        tileLooks[.card] = Look(strength: 0.5, softness: 0.3, shadow: 0.65)    // (its far edge read as mush mid-tilt)
        tileLooks[.hinge] = Look(strength: 1, softness: 0.15, shadow: 0.65)
        // the tiles: each from your desktop to most of the way and back, starting at its most telling moment: every other
        // one on its way back, so two side by side are never at the same point (in step, both sat on the plain desktop
        // together a third of the time)
        for (i, e) in Effect.allCases.enumerated() {
            // (as far as each goes before it's mostly dark: further, a tile spent a second as a black screen)
            let far: Double = [.card: 0.62, .ghost: 0.6, .hinge: 0.5, .roll: 0.6, .fold: 0.52, .drain: 0.56, .dusk: 0.5][e] ?? 0.55
            let m = min(far - 0.08, Thumbnails.moments[e] ?? 0.45)
            var a: [Double] = []
            func go(_ x: Double, _ y: Double, _ secs: Double) {
                let n = Int((secs * fps).rounded())
                for i in 0..<n { let t = Double(i) / Double(n); a.append(x + (y - x) * t * t * (3 - 2 * t)) }   // (a softer ease than the hero's: less time at either end)
            }
            go(0, 0, 0.2); go(0, far, 2.2); go(far, far, 0.7); go(far, 0, 1.1)
            let peak = a.firstIndex { $0 >= far } ?? 0
            let start = i % 2 == 0 ? (a.firstIndex { $0 >= m } ?? 0) : (a.indices.first { $0 > peak && a[$0] <= m } ?? 0)
            a = Array(a[start...] + a[..<start])
            let name = e.function
            let poster = tileL.composite(screen(e, a[0]), crop: tileL.crop, alpha: false)
            try Desktop.write(poster.makeImage()!, to: out("\(name).jpg"), jpeg: 0.86)
            try encode(tileL, name, a.map { (e, $0) }, crf: (22, 26))
        }
        tileLooks = [:]                                               // (the rest as Lidfall comes)

        // the page's link picture: the frame whole on the site's sky, 1200 × 630
        if let c = CGContext(data: nil, width: 1200, height: 630, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
           let heroImage = heroL.composite(heroFirst, crop: CGRect(x: 0, y: 0, width: heroL.cw, height: heroL.ch), alpha: true).makeImage() {
            func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [r, g, b, a])! }
            let sky = CGGradient(colorsSpace: srgb, colors: [col(0.047, 0.078, 0.25), col(0.1, 0.157, 0.384), col(0.2, 0.28, 0.6)] as CFArray, locations: [0, 0.6, 1])!
            c.drawLinearGradient(sky, start: CGPoint(x: 0, y: 630), end: CGPoint(x: 0, y: 0), options: [])
            c.interpolationQuality = .high
            let hgt = 540.0, wid = hgt * Double(heroL.cw) / Double(heroL.ch)
            c.draw(heroImage, in: CGRect(x: (1200 - wid) / 2, y: (630 - hgt) / 2, width: wid, height: hgt))
            try Desktop.write(c.makeImage()!, to: out("og.jpg"), jpeg: 0.86)
            say(true, "og.jpg: 1200 × 630, \(kb(out("og.jpg"))) KB")
        }

        // the README's loop: the screen alone, rounded at its top corners as the display is, 760 px wide, 15 a second
        let rw = 760, rh = rw * H / W, tmp = out(".readme")
        try? FileManager.default.removeItem(atPath: tmp)
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        var files: [String] = []
        for (i, f) in hero.enumerated() where i % 2 == 0 {
            guard let c = CGContext(data: nil, width: rw, height: rh, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            c.interpolationQuality = .high
            let rad = 12.0, rect = CGRect(x: 0, y: 0, width: rw, height: rh), path = CGMutablePath()
            path.move(to: .zero); path.addLine(to: CGPoint(x: rect.maxX, y: 0))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: 0, y: rect.maxY), radius: rad)
            path.addArc(tangent1End: CGPoint(x: 0, y: rect.maxY), tangent2End: .zero, radius: rad); path.closeSubpath()
            c.addPath(path); c.clip()
            for s in screen(f.e, progress(f.angle)) { c.draw(s, in: rect) }
            let file = (tmp as NSString).appendingPathComponent(String(format: "f%03d.png", i / 2))
            try Desktop.write(c.makeImage()!, to: file)
            files.append(file)
        }
        try run(img2webp, ["-loop", "0", "-lossy", "-q", "62", "-m", "4", "-kmin", "7", "-kmax", "8", "-d", "67"] + files + ["-o", out("readme.webp")])
        try? FileManager.default.removeItem(atPath: tmp)
        say(true, "readme.webp: \(files.count) frames, \(rw) × \(rh), \(kb(out("readme.webp"))) KB")
    }

    private static func kb(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0) / 1000 }
    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        p.arguments = ["-n", "10", tool] + args
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw Failure("\((tool as NSString).lastPathComponent) failed") }
    }

    /// Apple's frame: its picture, where its transparent screen is (found, not assumed), and the device's own bounds.
    /// Rectangles in pixels from its top left.
    struct Frame {
        let image: CGImage, w: Int, h: Int
        let hole: CGRect, bounds: CGRect, notch: String
        private let px: [UInt8]
        init(_ path: String) throws {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
                throw Failure("can't read the frame at \(path)")
            }
            let w = img.width, h = img.height
            (image, self.w, self.h) = (img, w, h)
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure("no context") }
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            self.px = px
            func a(_ x: Int, _ y: Int) -> UInt8 { px[(y * w + x) * 4 + 3] }
            // the screen: the clear rectangle through the middle (the notch is opaque, so its height is read beside it)
            let cx = w / 2, cy = h / 2
            guard a(cx, cy) == 0 else { throw Failure("the frame's middle isn't clear: is this a device frame?") }
            var l = cx, r = cx, t = cy, b = cy
            while l > 0 && a(l - 1, cy) == 0 { l -= 1 }
            while r < w - 1 && a(r + 1, cy) == 0 { r += 1 }
            let side = l + (r - l) / 6
            while t > 0 && a(side, t - 1) == 0 { t -= 1 }
            while b < h - 1 && a(cx, b + 1) == 0 { b += 1 }
            var nl = cx, nr = cx, nb = t
            if a(cx, t) > 0 { while a(nl - 1, t) > 0 { nl -= 1 }; while a(nr + 1, t) > 0 { nr += 1 }; while a(cx, nb) > 0 { nb += 1 } }
            var x0 = w, x1 = 0, y0 = h, y1 = 0
            for y in 0..<h { for x in 0..<w where a(x, y) > 0 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            hole = CGRect(x: l, y: t, width: r - l + 1, height: b - t + 1)
            notch = nl == nr ? "none" : "\(nr - nl + 1) × \(nb - t)"
            bounds = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        }
        /// The margin a video carries round the screen must be the frame's own black glass, opaque, all the way round.
        func checkMargin(_ L: Layout) throws {
            // the video's rectangle in the frame's own pixels, and a pixel more all round
            let k = L.scale
            let x0 = Int((L.crop.minX / k + L.origin.x).rounded(.down)) - 1, x1 = Int((L.crop.maxX / k + L.origin.x).rounded(.up)) + 1
            let y0 = Int((L.crop.minY / k + L.origin.y).rounded(.down)) - 1, y1 = Int((L.crop.maxY / k + L.origin.y).rounded(.up)) + 1
            let m = max(Int(hole.minX) - x0, x1 - Int(hole.maxX), Int(hole.minY) - y0, y1 - Int(hole.maxY))
            var bad = 0
            for y in max(0, y0)..<min(h, y1) { for x in max(0, x0)..<min(w, x1) {
                if hole.contains(CGPoint(x: x, y: y)) { continue }
                let i = (y * w + x) * 4
                if px[i + 3] != 255 || px[i] > 2 || px[i + 1] > 2 || px[i + 2] > 2 { bad += 1 }
            } }
            say(bad == 0, "the \(L.margin) px margin round the screen (\(m) px of the frame) is its black glass, opaque\(bad > 0 ? ": \(bad) pixels aren't" : "")")
        }
    }

    /// The frame at one scale, trimmed to the device (as it comes: nothing of it cut), and the rectangle a video covers
    /// (the screen and a margin of black glass round it, in whole pixels, its sides even for the encoder).
    struct Layout {
        let scale: Double, margin: Int, cw: Int, ch: Int, origin: CGPoint, hole: CGRect, crop: CGRect
        private let bezel: CGImage
        init(_ f: Frame, scale k: Double, margin: Int) {
            (scale, self.margin) = (k, margin)
            // (the screen's top left corner on a whole pixel: at half size the whole screen is, and its edges are as sharp as
            // the frame's own)
            origin = CGPoint(x: f.hole.minX - ((f.hole.minX - f.bounds.minX) * k).rounded(.up) / k, y: f.hole.minY - ((f.hole.minY - f.bounds.minY) * k).rounded(.up) / k)
            cw = Int(((f.bounds.maxX - origin.x) * k).rounded(.up)); ch = Int(((f.bounds.maxY - origin.y) * k).rounded(.up))
            hole = CGRect(x: ((f.hole.minX - origin.x) * k).rounded(), y: ((f.hole.minY - origin.y) * k).rounded(), width: f.hole.width * k, height: f.hole.height * k)
            let x0 = Int(hole.minX) - margin, y0 = Int(hole.minY) - margin
            var x1 = Int((hole.maxX + Double(margin)).rounded(.up)), y1 = Int((hole.maxY + Double(margin)).rounded(.up))
            // (even sides for the encoder: a pixel less of margin when there's room, else one more)
            if (x1 - x0) % 2 == 1 { x1 += Double(x1 - 1) >= hole.maxX + 1 ? -1 : 1 }
            if (y1 - y0) % 2 == 1 { y1 += Double(y1 - 1) >= hole.maxY + 1 ? -1 : 1 }
            crop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            let c = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.interpolationQuality = .high
            c.draw(f.image, in: CGRect(x: -origin.x * k, y: Double(ch) + origin.y * k - Double(f.h) * k, width: Double(f.w) * k, height: Double(f.h) * k))
            bezel = c.makeImage()!
        }
        /// The screen pictures (drawn in order) in the screen, the frame over them, the part `crop` (pixels from the top
        /// left) into a context of its own: sRGB, RGBA, rows packed.
        func composite(_ screen: [CGImage], crop: CGRect, alpha: Bool) -> CGContext {
            let w = Int(crop.width), h = Int(crop.height)
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
            c.interpolationQuality = .high
            func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX - crop.minX, y: crop.maxY - r.maxY, width: r.width, height: r.height) }
            // black under the screen's edge first, so a screen edge that falls part way through a pixel meets black glass,
            // never the clear ground
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(flip(hole.insetBy(dx: -2, dy: -2)))
            for s in screen { c.draw(s, in: flip(hole)) }
            c.draw(bezel, in: flip(CGRect(x: 0, y: 0, width: cw, height: ch)))
            return c
        }
    }
}
