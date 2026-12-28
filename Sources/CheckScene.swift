import AppKit

extension Check {
    /// `scene <folder>`: the settings window's MacBook (Scene), drawn off screen: the lid at several angles for each
    /// effect, a strip of a fold's frames, and the camera's framing, for looking at (and for the critics).
    static func scene(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = try Renderer()
        let pt = Scene.pointSize, size = CGSize(width: pt.width * 2, height: pt.height * 2)
        guard let desk = Wallpaper.desktop(640, 416) else { throw Failure("no desktop") }
        let t0 = CACurrentMediaTime()
        let s = try Scene(renderer: r, size: size, desktop: desk)
        note(String(format: "scene made in %.0f ms at %d × %d px", (CACurrentMediaTime() - t0) * 1000, Int(size.width), Int(size.height)))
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
        // one effect's fold as a strip of frames
        let strip = Effect(rawValue: UserDefaults.standard.string(forKey: "stripEffect") ?? "") ?? .ghost
        let frames = stride(from: 112.0, through: 8, by: -13).compactMap { s.image(angle: $0, effect: strip, start: 90) }
        let fw = Int(size.width) / 2, fh = Int(size.height) / 2
        if let c = CGContext(data: nil, width: fw * 3, height: fh * ((frames.count + 2) / 3), bitsPerComponent: 8, bytesPerRow: 0, space: MacBook.space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.94, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
            for (i, f) in frames.enumerated() { c.draw(f, in: CGRect(x: (i % 3) * fw, y: c.height - (i / 3 + 1) * fh, width: fw, height: fh)) }
            if let img = c.makeImage() { try Desktop.write(img, to: (dir as NSString).appendingPathComponent("strip-\(strip.function).png")) }
        }
        print("drew \(dir)")
    }
}
