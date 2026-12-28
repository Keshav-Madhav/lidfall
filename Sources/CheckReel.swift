import AppKit
import Metal

extension Check {
    /// `reel <folder> [Label=function ...] [-extra file.metal] [-time] [-nofilm] [-at p]`: the effects side by side, for looking at and for blind
    /// critics: a sheet (a row per effect, the desktop and seven moments of a fold), a strip per effect, and a short
    /// film of all of them closing together (needs ffmpeg; skipped without it). Rows are labelled with what's given
    /// (letters, for a blind round), in that order; by default every effect by name. `-extra` adds a file of candidate
    /// fragment functions to the shader source, written like Shaders.metal's (its ARGS, EXACT, OUT and desk).
    /// Drawn off screen at the built-in display's size with the made-up desktop; a moment of a fold is what the machine
    /// shows once the lid has settled there, from the default start angle (90°).
    static func reel(_ args: [String]) throws {
        let dir = args.first ?? "reel"
        var extra: String?, rows: [(label: String, function: String)] = []
        var i = 1
        while i < args.count {
            if args[i] == "-extra", i + 1 < args.count { extra = args[i + 1]; i += 2; continue }
            if args[i] == "-time" || args[i] == "-nofilm" { i += 1; continue }
            if args[i] == "-at", i + 1 < args.count { i += 2; continue }
            let kv = args[i].split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { rows.append((kv[0], kv[1])) }
            i += 1
        }
        if rows.isEmpty { rows = Effect.allCases.map { ($0.rawValue, $0.function) } }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var source = try Renderer.shaderSource()
        if let extra { source += "\n" + (try String(contentsOfFile: extra, encoding: .utf8)) }
        let r = try Renderer(source: source)
        for row in rows where r.pipeline(row.function) == nil { throw Failure("no fragment function \(row.function)") }
        let native = nativeSize, W = Int(native.width), H = Int(native.height)
        let space = CGColorSpace(name: CGColorSpace.displayP3)!

        // the desktop, its chain, and targets at the display's size and at half (the film)
        func picture(_ w: Int, _ h: Int) throws -> (CVPixelBuffer, MTLTexture, MTLTexture, Any) {
            guard let pb = Desktop.make(width: w, height: h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { throw Failure("no picture") }
            let b = r.queue.makeCommandBuffer()!
            r.buildChain(from: src, into: chain, b)
            b.commit(); b.waitUntilCompleted()
            return (pb, src, chain, keep)
        }
        let full = try picture(W, H), fullTarget = try Target(r, W, H)
        // `-time`: each row's GPU cost per frame at the display's size, timed as --check effects times the effects (the
        // GPU warmed, frames back to back, each point the fastest of 7 batches), so a candidate meets the 1 ms budget
        if args.contains("-time") {
            let size = CGSize(width: W, height: H)
            warmGPU(r, full.1, full.2, fullTarget, size: size)
            for row in rows {
                var per: [Double] = []
                for i in 1...9 {
                    let u = Uniforms.make(.settled(Double(i) / 10, reference: 90), look: Look(), size: size, src: size, levels: full.2.mipmapLevelCount)
                    per.append((0..<7).map { _ in
                        let b = r.queue.makeCommandBuffer()!
                        for _ in 0..<6 { r.encode(function: row.function, u, src: full.1, chain: full.2, into: fullTarget.texture, b) }
                        b.commit(); b.waitUntilCompleted()
                        return (b.gpuEndTime - b.gpuStartTime) * 1000 / 6
                    }.min() ?? .infinity)
                }
                say((per.max() ?? 0) <= 1.0, String(format: "%@ (%@): %.3f ms GPU per frame median, worst %.3f, at %d × %d",
                                                    row.label as NSString, row.function as NSString, median(per), per.max() ?? 0, W, H))
            }
        }
        let hw = W / 2, hh = H / 2
        let half = try picture(hw, hh), halfTarget = try Target(r, hw, hh)

        func image(_ bytes: [UInt8], _ w: Int, _ h: Int, opaque: Bool) -> CGImage? {
            var px = bytes
            let info = CGBitmapInfo.byteOrder32Little.rawValue | (opaque ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
            return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)?.makeImage()
        }
        let deskFull = image(pixels(full.0), W, H, opaque: true), deskHalf = image(pixels(half.0), hw, hh, opaque: true)
        /// A moment of one function, as an image (Dusk-like see-through output over the desktop).
        func frame(_ function: String, _ p: Double, small: Bool) -> CGImage? {
            let (src, chain, t, w, h) = small ? (half.1, half.2, halfTarget, hw, hh) : (full.1, full.2, fullTarget, W, H)
            let size = CGSize(width: w, height: h)
            var v = Visual.settled(p, reference: 90)
            v.coverage = 1
            let b = r.queue.makeCommandBuffer()!
            r.encode(function: function, Uniforms.make(v, look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src: src, chain: chain, into: t.texture, b)
            b.commit(); b.waitUntilCompleted()
            guard let img = image(t.bytes, w, h, opaque: false), let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            if let d = small ? deskHalf : deskFull { c.draw(d, in: CGRect(x: 0, y: 0, width: w, height: h)) }
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return c.makeImage()
        }
        func label(_ c: CGContext, _ s: String, _ x: Double, _ y: Double, size: Double = 22) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor(white: 0.9, alpha: 1)]).draw(at: NSPoint(x: x, y: y))
            NSGraphicsContext.restoreGraphicsState()
        }
        func canvas(_ w: Int, _ h: Int) -> CGContext {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.interpolationQuality = .high
            return c
        }

        // `-at p`: each row at that moment at the display's full size, for looking closely
        if let k = args.firstIndex(of: "-at"), k + 1 < args.count, let p = Double(args[k + 1]) {
            for row in rows { if let f = frame(row.function, p, small: false) { try Desktop.write(f, to: (dir as NSString).appendingPathComponent("\(row.label)-\(Int(p * 100)).png")) } }
        }
        // the sheet and the strips
        let moments = [0.06, 0.2, 0.35, 0.5, 0.65, 0.8, 0.93]
        let tw = 420, th = tw * H / W, gap = 10, left = 60
        let sheet = canvas(left + (moments.count + 1) * (tw + gap) + gap, rows.count * (th + gap) + gap + 34)
        for (m, title) in (["desktop"] + moments.map { String(format: "%.0f%%", $0 * 100) }).enumerated() {
            label(sheet, title, Double(left + gap + m * (tw + gap) + tw / 2 - 30), Double(sheet.height - 30), size: 18)
        }
        for (ri, row) in rows.enumerated() {
            let y = sheet.height - 34 - (ri + 1) * (th + gap)
            label(sheet, row.label, 14, Double(y + th / 2 - 12), size: 26)
            if let d = deskFull { sheet.draw(d, in: CGRect(x: left + gap, y: y, width: tw, height: th)) }
            let sw = 640, sh = sw * H / W
            let strip = canvas(4 * sw + 5 * gap, 2 * sh + 3 * gap + 40)
            label(strip, row.label, 12, Double(strip.height - 34), size: 26)
            for (mi, p) in moments.enumerated() {
                guard let f = frame(row.function, p, small: false) else { continue }
                sheet.draw(f, in: CGRect(x: left + gap + (mi + 1) * (tw + gap), y: y, width: tw, height: th))
                let k = mi + 1, x = gap + (k % 4) * (sw + gap), sy = strip.height - 40 - (k / 4 + 1) * (sh + gap)
                strip.draw(f, in: CGRect(x: x, y: sy, width: sw, height: sh))
                label(strip, String(format: "%.0f%%", p * 100), Double(x + 8), Double(sy + 8), size: 16)
            }
            if let d = deskFull { strip.draw(d, in: CGRect(x: gap, y: strip.height - 40 - sh - gap, width: sw, height: sh)) }
            label(strip, "start", Double(gap + 8), Double(strip.height - 40 - sh - gap + 8), size: 16)
            try Desktop.write(strip.makeImage()!, to: (dir as NSString).appendingPathComponent("strip-\(row.label).png"))
        }
        try Desktop.write(sheet.makeImage()!, to: (dir as NSString).appendingPathComponent("sheet.png"))
        note("sheet and \(rows.count) strips in \(dir)")

        // the film: every row closing together, a tile each, about two seconds
        if args.contains("-nofilm") { return }
        guard let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return note("no ffmpeg: no film")
        }
        let frames = (dir as NSString).appendingPathComponent(".frames")
        try? FileManager.default.removeItem(atPath: frames)
        try FileManager.default.createDirectory(atPath: frames, withIntermediateDirectories: true)
        let cols = rows.count > 4 ? 4 : rows.count, gridRows = (rows.count + cols - 1) / cols
        let fw = 640, fh = fw * H / W
        let steps = 66
        for s in 0..<steps {
            let x = min(1, Double(s) / 54)
            let p = x * x * (3 - 2 * x)                       // down over 1.8 s, then a moment shut
            let c = canvas(cols * fw + (cols + 1) * gap, gridRows * (fh + gap) + gap + 6 + gridRows * 30)
            for (ri, row) in rows.enumerated() {
                let gx = gap + (ri % cols) * (fw + gap), gy = c.height - (ri / cols + 1) * (fh + gap + 30)
                if let f = frame(row.function, p, small: true) { c.draw(f, in: CGRect(x: gx, y: gy, width: fw, height: fh)) }
                label(c, row.label, Double(gx), Double(gy + fh + 4), size: 20)
            }
            try Desktop.write(c.makeImage()!, to: (frames as NSString).appendingPathComponent(String(format: "f%03d.png", s)))
        }
        let film = (dir as NSString).appendingPathComponent("film.mp4")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-y", "-loglevel", "error", "-framerate", "30", "-i", (frames as NSString).appendingPathComponent("f%03d.png"),
                       "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-crf", "18", film]
        try p.run()
        p.waitUntilExit()
        try? FileManager.default.removeItem(atPath: frames)
        note(p.terminationStatus == 0 ? "film: \(film)" : "ffmpeg failed")
    }
}
