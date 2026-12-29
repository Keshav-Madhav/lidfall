import AppKit
import Metal

extension Check {
    /// `site <folder>`: the website's moving pictures, every pixel drawn here: Lidfall's own 3D MacBook Pro 14
    /// (MacBookModel, through Scene) from the front left, its lid closing and opening, and Lidfall's real renderer playing
    /// each effect on its screen over the made-up desktop, drawn offline at full Retina size with 8x multisampling:
    ///   hero-alpha.webm, .mov    the first screen's loop, 1920 × 1280, drawn on nothing (VP9 and HEVC with alpha), so
    ///   hero.mp4, hero.webp      the page's sky shows round it at any size: Card, Drain and Ghost in turn as the lid
    ///                            closes from 112° to 48° and opens again, each effect starting at 110°; H.264 on the
    ///                            hero's sky as it lies behind the picture on a 1440 × 900 window, for browsers without
    ///                            either; its first frame as the still (all there is under Reduce Motion)
    ///   hero-timeline.js         the hero loop's effect and lid angle, frame by frame, for the line under it
    ///   <effect>.mp4, .jpg       each effect's tile, 1140 × 760 (570 points at 2x), on a dusk card of its own, seen from
    ///                            nearer the front: the lid from 104° down to where that effect is most of the way and
    ///                            back, the effect starting at 130°; and its first frame
    ///   og.jpg, readme.webp      the page's link picture, and the README's loop
    /// hevc versions beside the H.264 ones are smaller, for Safari. Needs ffmpeg and webp (Homebrew); runs under nice.
    static func site(_ args: [String]) throws {
        guard let dir = args.first else { throw Failure("site <folder>") }
        func tool(_ n: String) -> String? { ["/opt/homebrew/bin/\(n)", "/usr/local/bin/\(n)"].first { FileManager.default.isExecutableFile(atPath: $0) } }
        guard let ffmpeg = tool("ffmpeg"), let cwebp = tool("cwebp"), let img2webp = tool("img2webp") else { return print("SKIP  needs ffmpeg and webp: brew install ffmpeg webp") }
        _ = NSApplication.shared
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func out(_ name: String) -> String { (dir as NSString).appendingPathComponent(name) }
        let r = try Renderer()
        let fps = 30.0
        let d = UserDefaults.standard
        let only = d.string(forKey: "siteOnly")?.split(separator: ",").map(String.init)     // (-siteOnly hero,card,…: just those)
        func wanted(_ n: String) -> Bool { only == nil || only!.contains(n) }

        /// A scene for pictures `size` big, the camera fitted to the lid's reach, on `background`.
        func scene(_ size: CGSize, reach: Double, margin: Double, marginY: Double, background: CGImage?, azimuth: Double = 34, elevation: Double = 22,
                   focus: SIMD3<Double>? = nil, zoom: Double = 1) throws -> Scene {
            let v = MacBookModel.view(size: size, azimuth: azimuth, elevation: elevation, margin: margin, marginY: marginY, maxAngle: reach, focus: focus, zoom: zoom)
            let (dw, dh) = Scene.screenPixels(v, reach: reach, scale: 1.25)
            guard let desk = Desktop.make(width: dw, height: dh) else { throw Failure("no desktop") }
            return try Scene(renderer: r, size: size, desktop: desk, detail: 1, view: v, background: background, samples: 8)
        }
        func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }

        // the loops: frames straight to ffmpeg, H.264 and HEVC from one pass
        /// (`half`: the scene is drawn at twice the size and each frame scaled down, for sharper edges and screen)
        func encode(_ s: Scene, _ name: String, _ frames: [(e: Effect, angle: Double)], start: Double, look: (Effect) -> Look, crf: (Int, Int),
                    half: Bool = false, keep: ((Int, CGImage) -> Void)? = nil) throws {
            let w = Int(s.size.width) / (half ? 2 : 1), h = Int(s.size.height) / (half ? 2 : 1)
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
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            for (i, f) in frames.enumerated() {
                guard let drawn = s.image(angle: f.angle, effect: f.e, start: start, look: look(f.e)) else { continue }
                let img = half ? downscale(drawn, w, h) : drawn
                keep?(i, img)
                buf.withUnsafeMutableBytes { raw in
                    let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                pipe.fileHandleForWriting.write(Data(buf))
            }
            try pipe.fileHandleForWriting.close()
            p.waitUntilExit()
            say(p.terminationStatus == 0, "\(name).mp4: \(frames.count) frames at \(Int(fps)) a second, \(w) × \(h), \(kb(out("\(name).mp4"))) KB (hevc \(kb(out("\(name)-hevc.mp4"))) KB)")
        }
        /// The hero's loop three ways from one pass: hero-alpha.webm and hero-alpha.mov (straight alpha), hero.mp4 on `sky`.
        func encodeAlpha(_ s: Scene, _ frames: [(e: Effect, angle: Double)], size: CGSize, start: Double, sky: CGImage, crf: (Int, Int), keep: (Int, CGImage) -> Void) throws {
            let w = Int(size.width), h = Int(size.height)
            let colour = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1", "-color_range", "tv"]
            func launch(_ args: [String]) throws -> (Process, Pipe) {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
                p.arguments = ["-n", "10", ffmpeg, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-r", "\(Int(fps))", "-i", "-", "-an"] + args
                p.standardInput = pipe
                try p.run()
                return (p, pipe)
            }
            let (pa, alpha) = try launch(["-c:v", "libvpx-vp9", "-pix_fmt", "yuva420p", "-b:v", "0", "-crf", "\(crf.1)", "-deadline", "good", "-cpu-used", "2", "-row-mt", "1",
                                         "-auto-alt-ref", "0", "-g", "60"] + colour + [out("hero-alpha.webm")]
                                       + ["-c:v", "hevc_videotoolbox", "-alpha_quality", "0.9", "-q:v", "68", "-tag:v", "hvc1", "-pix_fmt", "bgra", "-g", "60"] + colour
                                       + ["-movflags", "+faststart", out("hero-alpha.mov")])
            let (pb, baked) = try launch(["-vf", "scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int",
                                         "-c:v", "libx264", "-preset", "slow", "-crf", "\(crf.0)", "-pix_fmt", "yuv420p", "-profile:v", "high", "-g", "60", "-threads", "4"]
                                       + colour + ["-movflags", "+faststart", out("hero.mp4")])
            var straight = [UInt8](repeating: 0, count: w * h * 4), flat = [UInt8](repeating: 0, count: w * h * 4)
            for (i, f) in frames.enumerated() {
                guard let drawn = s.image(angle: f.angle, effect: f.e, start: start, look: Look()) else { continue }
                let img = drawn.width == w ? drawn : downscale(drawn, w, h)
                keep(i, img)
                straight.withUnsafeMutableBytes { raw in
                    let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    c.clear(CGRect(x: 0, y: 0, width: w, height: h))
                    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                // (the encoders take straight alpha)
                for k in stride(from: 0, to: straight.count, by: 4) {
                    let a = Int(straight[k + 3])
                    if a == 0 { straight[k] = 0; straight[k + 1] = 0; straight[k + 2] = 0; continue }
                    if a < 255 { for q in 0..<3 { straight[k + q] = UInt8(min(255, (Int(straight[k + q]) * 255 + a / 2) / a)) } }
                }
                alpha.fileHandleForWriting.write(Data(straight))
                flat.withUnsafeMutableBytes { raw in
                    let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    c.draw(sky, in: CGRect(x: 0, y: 0, width: w, height: h))
                    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                baked.fileHandleForWriting.write(Data(flat))
            }
            try alpha.fileHandleForWriting.close(); try baked.fileHandleForWriting.close()
            pa.waitUntilExit(); pb.waitUntilExit()
            say(pa.terminationStatus == 0 && pb.terminationStatus == 0, "hero: \(frames.count) frames at \(Int(fps)) a second, \(w) × \(h): alpha webm \(kb(out("hero-alpha.webm"))) KB, "
                + "alpha mov \(kb(out("hero-alpha.mov"))) KB, mp4 on the sky \(kb(out("hero.mp4"))) KB")
        }
        func webp(_ img: CGImage, _ name: String, quality: Int = 88) throws {
            let png = out(".\(name).png")
            try Desktop.write(img, to: png)
            try run(cwebp, ["-quiet", "-q", "\(quality)", "-alpha_q", "100", "-sharp_yuv", "-m", "6", png, "-o", out("\(name).webp")])
            try? FileManager.default.removeItem(atPath: png)
            say(true, "\(name).webp: \(img.width) × \(img.height), \(kb(out("\(name).webp"))) KB")
        }

        // the hero: the lid closing from 112° to 48° and opening again, three times, each effect starting at 110° (under way
        // while the screen still faces you; lower, the screen was black for much of the loop, to critics)
        let heroStart = 110.0
        var hero: [(e: Effect, angle: Double)] = []
        func span(_ e: Effect, _ a: Double, _ b: Double, _ secs: Double) {
            let n = Int((secs * fps).rounded())
            for i in 0..<n { hero.append((e, a + (b - a) * ease(Double(i) / Double(n)))) }
        }
        // (three that look least alike: Card, the default, Drain and Ghost)
        let heroEffects = [Effect.card, .drain, .ghost]
        for e in heroEffects { span(e, 112, 112, 0.4); span(e, 112, 48, 2.6); span(e, 48, 48, 0.5); span(e, 48, 112, 1.6) }
        // (it starts with Drain's water line part way down, so the still and the first moment show an effect, never the plain
        // desktop; Card's first moment was mostly a black screen, to critics)
        let first = hero.firstIndex { $0.e == .drain && $0.angle <= 84 } ?? 0
        hero = Array(hero[first...] + hero[..<first])
        let heroSize = CGSize(width: 1920, height: 1280)
        if wanted("hero") {
            // drawn on nothing, so the page's own sky shows round it at any window size: VP9 with alpha (Chrome, Firefox) and
            // HEVC with alpha (Safari); H.264 on the sky as it lies behind it on a 1440 x 900 window, for anything else
            // (drawn at twice the size and scaled down: at its own size the screen's text read soft, to critics)
            let s = try scene(CGSize(width: heroSize.width * 2, height: heroSize.height * 2), reach: 113, margin: 0.03, marginY: 0.05, background: nil)
            let sky = heroSky(Int(heroSize.width), Int(heroSize.height))
            var readme: [CGImage] = []
            try encodeAlpha(s, hero, size: heroSize, start: heroStart, sky: sky, crf: (19, 30)) { i, img in
                if i == 0 { try? webp(img, "hero") }
                if i % 2 == 0, let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                    c.draw(sky, in: CGRect(x: 0, y: 0, width: img.width, height: img.height)); c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                    readme.append(downscale(c.makeImage()!, 760, 507))
                }
            }
            // the line under the hero: which effect, and where the lid is, each frame
            let names = heroEffects
            let js = "window.lidfallHero={fps:\(Int(fps)),start:\(Int(heroStart)),names:[\(names.map { "\"\($0.rawValue)\"" }.joined(separator: ","))],"
                + "e:\"\(hero.map { String(names.firstIndex(of: $0.e) ?? 0) }.joined())\",a:[\(hero.map { String(Int($0.angle.rounded())) }.joined(separator: ","))]};\n"
            try js.write(toFile: out("hero-timeline.js"), atomically: true, encoding: .utf8)
            // the README's loop: the hero at 760 px, 15 a second, its corners rounded
            let tmp = out(".readme")
            try? FileManager.default.removeItem(atPath: tmp)
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            var files: [String] = []
            for (i, f) in readme.enumerated() {
                guard let c = CGContext(data: nil, width: f.width, height: f.height, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                c.addPath(Paint.rr(CGRect(x: 0, y: 0, width: f.width, height: f.height), 14)); c.clip()
                c.draw(f, in: CGRect(x: 0, y: 0, width: f.width, height: f.height))
                let file = (tmp as NSString).appendingPathComponent(String(format: "f%03d.png", i))
                try Desktop.write(c.makeImage()!, to: file)
                files.append(file)
            }
            try run(img2webp, ["-loop", "0", "-lossy", "-q", "70", "-m", "4", "-kmin", "7", "-kmax", "8", "-d", "67"] + files + ["-o", out("readme.webp")])
            try? FileManager.default.removeItem(atPath: tmp)
            say(true, "readme.webp: \(files.count) frames, 760 × 507, \(kb(out("readme.webp"))) KB")
        }

        // the page's link picture: the MacBook on the sky, 1200 × 630, drawn at twice the size and scaled down
        if wanted("og") {
            let s = try scene(CGSize(width: 2400, height: 1260), reach: 96, margin: 0.2, marginY: 0.08, background: heroSky(2400, 1260, whole: true))
            if let img = s.image(angle: 96, effect: .fold, start: 140, look: Look()) {
                try Desktop.write(downscale(img, 1200, 630), to: out("og.jpg"), jpeg: 0.86)
                say(true, "og.jpg: 1200 × 630, \(kb(out("og.jpg"))) KB")
            }
        }

        // the tiles: each from your desktop to most of the way and back, starting at its most telling moment: every other
        // one on its way back, so two side by side are never at the same point
        // (from nearer the front and lower than the hero, so the screen faces you more; the effect starting at 130° and the
        // lid opening only to 104°, so each loop is the effect from start to end and its screen never small and dark: at
        // the hero's angle and 115°, Card, Fold and Roll looked alike, to critics)
        let tileSize = CGSize(width: 1140, height: 760), tileStart = 130.0, open = 104.0
        /// The tiles' settings (ones anyone can choose): Roll and Hinge at the Strength they show best at, a little less
        /// blur than the default (at a tile's size the default read as a soft video, to critics).
        func tileLook(_ e: Effect) -> Look {
            switch e {
            case .roll: return Look(strength: 1, softness: 0.45, shadow: 0.65)
            case .card: return Look(strength: 0.5, softness: 0.3, shadow: 0.65)
            case .hinge: return Look(strength: 1, softness: 0.15, shadow: 0.65)
            default: return Look(strength: 0.5, softness: 0.45, shadow: 0.65)
            }
        }
        if Effect.allCases.contains(where: { wanted($0.function) }) {
            let f = d.string(forKey: "tileFocus")?.split(separator: ",").compactMap { Double($0) } ?? [0, 84, -40]
            // (drawn at twice the size and scaled down: at their own size the tiles' screens read soft, to critics)
            let big = CGSize(width: tileSize.width * 2, height: tileSize.height * 2)
            let s = try scene(big, reach: open, margin: 0.04, marginY: 0.055, background: tileCard(Int(big.width), Int(big.height)), azimuth: 24, elevation: 16,
                              focus: SIMD3(f[0], f[1], f[2]), zoom: d.object(forKey: "tileZoom") == nil ? 1.62 : d.double(forKey: "tileZoom"))
            for (i, e) in Effect.allCases.enumerated() where wanted(e.function) {
                // (as far as each goes before it's mostly dark, in progress; the lid's angle follows from the start angle)
                let far: Double = [.card: 0.64, .ghost: 0.62, .hinge: 0.56, .roll: 0.62, .fold: 0.58, .drain: 0.6, .dusk: 0.56][e] ?? 0.58
                let farAngle = tileStart - far * (tileStart - 4)
                let m = min(far - 0.08, Thumbnails.moments[e] ?? 0.45), mAngle = tileStart - m * (tileStart - 4)
                var a: [Double] = []
                func go(_ x: Double, _ y: Double, _ secs: Double) {
                    let n = Int((secs * fps).rounded())
                    for i in 0..<n { let t = Double(i) / Double(n); a.append(x + (y - x) * t * t * (3 - 2 * t)) }   // (a softer ease than the hero's)
                }
                go(open, open, 0.15); go(open, farAngle, 2.0); go(farAngle, farAngle, 0.6); go(farAngle, open, 1.2)
                let low = a.firstIndex { $0 <= farAngle + 0.01 } ?? 0
                let begin = i % 2 == 0 ? (a.firstIndex { $0 <= mAngle } ?? 0) : (a.indices.first { $0 > low && a[$0] >= mAngle } ?? 0)
                a = Array(a[begin...] + a[..<begin])
                try encode(s, e.function, a.map { (e, $0) }, start: tileStart, look: tileLook, crf: (17, 22), half: true) { k, img in
                    if k == 0 { try? Desktop.write(img, to: out("\(e.function).jpg"), jpeg: 0.86) }
                }
            }
        }
    }

    /// The hero's sky (style.css's .sky: its linear gradient and the glow low in the middle) as it lies behind the
    /// picture on a 1440 × 900 window (the picture 827 × 551 at 561, 152 in the 1420 × 880 hero), `w` × `h` pixels.
    /// `whole`: the whole sky instead, for the link picture.
    static func heroSky(_ w: Int, _ h: Int, whole: Bool = false) -> CGImage {
        let d = UserDefaults.standard
        let box = whole ? [0, 0, 1, 1] : (d.string(forKey: "heroBox")?.split(separator: ",").compactMap { Double($0) } ?? [561 / 1420.0, 152 / 880.0, 827 / 1420.0, 551 / 880.0])
        let stops: [(Double, UInt32)] = [(0, 0x0c1440), (0.44, 0x1a2862), (0.68, 0x2a3f8e), (0.80, 0x3a4ea2), (0.86, 0x34478f), (0.91, 0x253371), (0.95, 0x172051), (0.984, 0x0e1430), (1, 0x0a0e1c)]
        func rgb(_ c: UInt32) -> SIMD3<Double> { SIMD3(Double(c >> 16 & 255), Double(c >> 8 & 255), Double(c & 255)) / 255 }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let fy = box[1] + (Double(y) + 0.5) / Double(h) * box[3]
            // (browsers mix gradients in sRGB values)
            var c = rgb(stops.last!.1)
            for k in 1..<stops.count where fy <= stops[k].0 {
                let t = (fy - stops[k - 1].0) / (stops[k].0 - stops[k - 1].0)
                c = rgb(stops[k - 1].1) * (1 - t) + rgb(stops[k].1) * t
                break
            }
            for x in 0..<w {
                let fx = box[0] + (Double(x) + 0.5) / Double(w) * box[2]
                // radial-gradient(60% 40% at 50% 87%, rgb(111 136 230 / .28), transparent 70%)
                let rr = (pow((fx - 0.5) / 0.6, 2) + pow((fy - 0.87) / 0.4, 2)).squareRoot()
                let a = rr >= 0.7 ? 0 : 0.28 * (1 - rr / 0.7)
                let v = c * (1 - a) + SIMD3(111, 136, 230) / 255 * a
                let i = (y * w + x) * 4
                // (a touch of noise against banding in the video)
                let n = (Double((x &* 73856093 ^ y &* 19349663) & 1023) / 1023 - 0.5) / 255
                px[i] = UInt8(max(0, min(255, ((v.x + n) * 255).rounded())))
                px[i + 1] = UInt8(max(0, min(255, ((v.y + n) * 255).rounded())))
                px[i + 2] = UInt8(max(0, min(255, ((v.z + n) * 255).rounded())))
            }
        }
        let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return c.makeImage()!
    }

    /// A tile's card: dusk, the page's navy deepening downward, a soft blue glow behind the MacBook.
    static func tileCard(_ w: Int, _ h: Int) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let g = CGGradient(colorsSpace: Paint.srgb, colors: [Paint.col(0x1a2142), Paint.col(0x0f1328)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: .zero, options: [])
        let glow = CGGradient(colorsSpace: Paint.srgb, colors: [Paint.col(0x4c64d8, 0.24), Paint.col(0x4c64d8, 0)] as CFArray, locations: [0, 1])!
        let ctr = CGPoint(x: Double(w) * 0.5, y: Double(h) * 0.56)
        c.drawRadialGradient(glow, startCenter: ctr, startRadius: 0, endCenter: ctr, endRadius: CGFloat(w) * 0.5, options: [])
        // (a touch of noise: smooth dark gradients banded in the video, to critics)
        if let d = c.data?.assumingMemoryBound(to: UInt8.self) {
            let row = c.bytesPerRow
            for y in 0..<h { for x in 0..<w {
                let n = Int((UInt32(truncatingIfNeeded: x &* 73856093 ^ y &* 19349663 ^ (x &* y) &* 83492791) >> 7) % 3) - 1
                for q in 0..<3 { let i = y * row + x * 4 + q; d[i] = UInt8(max(0, min(255, Int(d[i]) + n))) }
            } }
        }
        return c.makeImage()!
    }

    private static func kb(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0) / 1000 }
    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        p.arguments = ["-n", "10", tool] + args
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw Failure("\((tool as NSString).lastPathComponent) failed") }
    }
}
