import AppKit

extension Check {
    /// `scene <folder>`: the settings window's MacBook (Scene), drawn off screen at 2x and 1x: that it never leaves its
    /// stage or reaches into the readout above it at any lid angle (or with the dashed lid at any start angle), a frame's
    /// GPU cost, and pictures to look at (each effect at four angles, a fold's frames, both scales).
    static func scene(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = try Renderer()
        func make(_ k: CGFloat) throws -> Scene {
            let size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k), (dw, dh) = Scene.screenPixels(size)
            guard let desk = Wallpaper.desktop(dw, dh) else { throw Failure("no desktop") }
            return try Scene(renderer: r, size: size, desktop: desk)
        }
        let t0 = CACurrentMediaTime()
        let s = try make(2), s1 = try make(1)
        let size = s.size
        note(String(format: "scenes made in %.0f ms (%d × %d px and half that)", (CACurrentMediaTime() - t0) * 1000, Int(size.width), Int(size.height)))

        // nothing clipped: clear all round its edge (2 px), in the readout's band (the top 44 points) and the hint's (the bottom
        // 38), at every angle
        func alphaRows(_ img: CGImage) -> (border: Int, band: Int) {
            guard let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return (255, 255) }
            let w = img.width, h = img.height, row = img.bytesPerRow, k = Int(Double(w) / Scene.pointSize.width)
            var border = 0, band = 0
            for y in 0..<h { for x in 0..<w {
                let a = Int(p[y * row + x * 4 + 3])
                if a == 0 { continue }
                if x < 2 || x >= w - 2 || y < 2 || y >= h - 2 { border = max(border, a) }
                if y < 44 * k || (y >= h - 38 * k && a >= 48) { band = max(band, a) }   // (below: the MacBook itself, not its faint shadow)
            } }
            return (border, band)
        }
        for (scene, label) in [(s, "2x"), (s1, "1x")] {
            var worst = (border: 0, band: 0, at: 0.0)
            for a in stride(from: 0.0, through: 140, by: 4) {
                guard let img = scene.image(angle: a, effect: .card, start: 90, guide: false) else { continue }
                let m = alphaRows(img)
                if m.border > worst.border || m.band > worst.band { worst = (max(worst.border, m.border), max(worst.band, m.band), a) }
            }
            for start in [60.0, 90, 120, 140] {
                guard let img = scene.image(angle: 20, effect: .card, start: start, guide: true) else { continue }
                let m = alphaRows(img)
                if m.border > worst.border || m.band > worst.band { worst = (max(worst.border, m.border), max(worst.band, m.band), start) }
            }
            say(worst.border == 0 && worst.band == 0, "\(label): the MacBook stays inside its stage, below the readout and above the hint, at every lid angle (0° to 140°) and start angle"
                + (worst.border + worst.band > 0 ? ": reaches the edge (\(worst.border)) or the readout (\(worst.band)) at \(Int(worst.at))°" : ""))
        }

        // a frame's cost
        var times: [Double] = []
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let target = r.device.makeTexture(descriptor: d)!
        for i in 0..<40 {
            let b = r.queue.makeCommandBuffer()!
            s.draw(angle: 112 - Double(i) * 2.4, effect: .ghost, start: 90, look: Look(), into: target, b)
            b.commit(); b.waitUntilCompleted()
            times.append((b.gpuEndTime - b.gpuStartTime) * 1000)
        }
        say(median(times) < 2, String(format: "a frame of the window's MacBook: %.2f ms GPU (median of 40)", median(times)))
        for e in Effect.allCases {
            for a in [112.0, 80, 56, 34] {
                guard let img = s.image(angle: a, effect: e, start: 90) else { continue }
                try Desktop.write(img, to: (dir as NSString).appendingPathComponent("\(e.function)-\(Int(a)).png"))
            }
        }
        for a in [112.0, 70, 30] {
            if let img = s1.image(angle: a, effect: .card, start: 90) { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("card-\(Int(a))-1x.png")) }
        }
        // one effect's fold as a strip of frames
        let strip = Effect(rawValue: UserDefaults.standard.string(forKey: "stripEffect") ?? "") ?? .ghost
        let frames = stride(from: 112.0, through: 8, by: -13).compactMap { s.image(angle: $0, effect: strip, start: 90) }
        let fw = Int(size.width) / 2, fh = Int(size.height) / 2
        if let c = CGContext(data: nil, width: fw * 3, height: fh * ((frames.count + 2) / 3), bitsPerComponent: 8, bytesPerRow: 0, space: MacBook.space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.94, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
            c.interpolationQuality = .high
            for (i, f) in frames.enumerated() { c.draw(f, in: CGRect(x: (i % 3) * fw, y: c.height - (i / 3 + 1) * fh, width: fw, height: fh)) }
            if let img = c.makeImage() { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("strip-\(strip.function).png")) }
        }
        print("drew \(dir)")
    }
}
