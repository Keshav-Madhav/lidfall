import AppKit
import SwiftUI

extension Check {
    /// Draws its controls as the panel's own key window does, without taking the keyboard from anyone.
    private final class ShotWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    /// The panel's material as macOS draws it with Reduce Transparency: its window background, solid. (A visual effect
    /// view drawn off screen comes out a flat mid grey.)
    private final class Backing: NSView {
        override func draw(_ r: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        }
    }
    private final class ShotApp: NSApplication {
        override var isActive: Bool { true }
    }

    /// The panel, drawn off screen in each state (a window far outside every display, never ordered in), light and dark.
    static func shots(_ dir: String) throws {
        let app = ShotApp.shared
        app.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let thumbs = Thumbnails.make()
        let frames = PreviewFrames(start: 90)
        Effect.allCases.forEach(frames.makeNow)
        struct Shot { let name, note: String; let set: (PanelModel) -> Void }
        let shots = [
            Shot(name: "default", note: "First look: Ghost, the lid at 112°, plays below 90°, no Tidewall") { _ in },
            Shot(name: "permission", note: "Before Screen Recording is allowed: Dusk plays meanwhile") { $0.permitted = false },
            Shot(name: "folding", note: "The preview mid-fold (54°), Fold chosen") { $0.effect = .fold },
            Shot(name: "start", note: "The start angle at 120°; Card chosen") { $0.startAngle = 120; $0.effect = .card },
            Shot(name: "still", note: "Clear when still unfolded") { $0.unfolded = .still; $0.effect = .roll },
            Shot(name: "more", note: "More unfolded, alone (no Tidewall): menu bar icon and login rows") { $0.unfolded = .more; $0.login = true },
            Shot(name: "about", note: "About, with the credits") { $0.unfolded = .about; $0.effect = .drain },
            Shot(name: "tidewall", note: "Opened from Tidewall's menu the first time: the one-time note") { $0.tidewall = "tidewall"; $0.governed = true; $0.governedNoteSeen = false },
            Shot(name: "update", note: "An update downloaded and waiting") { $0.update = ["state": "ready", "text": "Lidfall 1.1.0 is ready."]; $0.effect = .dusk },
            Shot(name: "off", note: "Switched off") { $0.enabled = false },
            Shot(name: "nosensor", note: "A Mac without a lid sensor") { $0.sensor = false; $0.angle = nil },
        ]
        var html = "<!doctype html><meta charset=utf-8><title>Lidfall panel</title><style>body{font:13px -apple-system;margin:24px;background:#d6d9e3}"
            + "h1{font-size:18px}section{display:inline-block;vertical-align:top;margin:0 18px 26px 0}p{max-width:300px;margin:4px 0 8px;color:#333}"
            + ".pair{display:flex;gap:14px}.light{background:linear-gradient(135deg,#a9b8de,#e2e6f2);padding:14px;border-radius:10px}"
            + ".dark{background:linear-gradient(135deg,#141a33,#2a3266);padding:14px;border-radius:10px}img{width:300px;display:block}</style>"
            + "<h1>Lidfall’s panel, drawn off screen</h1><p style='max-width:760px'>Drawn by <code>Lidfall --check shots</code> in a window outside every "
            + "display, never ordered in. Off screen AppKit draws switches in their inactive look; the material is drawn as with Reduce Transparency.</p>"
        for shot in shots {
            html += "<section><b>\(shot.name)</b><p>\(shot.note)</p><div class=pair>"
            for dark in [false, true] {
                let m = PanelModel()
                m.pretend = true
                m.angle = 112
                m.connected = true
                m.login = nil
                m.thumbnails = thumbs
                m.frames = frames
                shot.set(m)
                if shot.name == "folding" { m.previewAngle = 54 } else if shot.name == "default" { m.previewAngle = 104 }
                let host = NSHostingView(rootView: Panel(m: m).fixedSize().environment(\.controlActiveState, .key))
                let size = host.fittingSize
                let back = Backing(frame: NSRect(origin: .zero, size: size))
                host.frame = back.bounds
                back.addSubview(host)
                let w = ShotWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                w.isOpaque = false
                w.backgroundColor = .clear
                w.contentView = back
                back.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { back.cacheDisplay(in: back.bounds, to: rep) }
                w.close()
                let file = "\(shot.name)-\(dark ? "dark" : "light").png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
                html += "<div class=\(dark ? "dark" : "light")><img src=\"\(file)\" alt=\"\(shot.note), \(dark ? "dark" : "light")\"></div>"
                // a picture with something in it: not blank, not one flat colour
                var seen = Set<UInt32>()
                if let data = rep.bitmapData {
                    for i in stride(from: 0, to: rep.bytesPerRow * rep.pixelsHigh, by: 4 * 97) { seen.insert(UInt32(data[i]) << 16 | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2])) }
                }
                say(size.width == Panel.width && size.height > 300 && seen.count > 40, "\(file): \(Int(size.width))×\(Int(size.height)) pt, \(seen.count) colours sampled")
            }
            html += "</div></section>"
        }
        try html.write(toFile: (dir as NSString).appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// The picture Tidewall's catalogue shows before Lidfall is installed (Resources/Preview.jpg): Ghost part way
    /// through a fold over the made-up desktop, Lidfall's glyph in its menu bar. `-previewScale 2`: twice the size.
    static func preview(_ args: [String]) throws {
        guard let out = args.first else { throw Failure("preview <out.jpg>") }
        _ = NSApplication.shared
        let scale = max(1, min(2, UserDefaults.standard.integer(forKey: "previewScale")))
        let effect = Effect(rawValue: UserDefaults.standard.string(forKey: "previewEffect") ?? "") ?? .ghost
        let w = 2400, h = 1500, r = try Renderer()
        guard let pb = Desktop.make(width: w, height: h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { throw Failure("no picture") }
        _ = keep
        let target = try Target(r, w, h)
        let b = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b)
        b.commit(); b.waitUntilCompleted()
        var v = Visual.settled(UserDefaults.standard.object(forKey: "previewAt") == nil ? 0.32 : UserDefaults.standard.double(forKey: "previewAt"), reference: 108)
        v.defocus *= 0.45
        draw(r, effect, Uniforms.make(v, look: Look(), size: CGSize(width: w, height: h), src: CGSize(width: w, height: h), levels: chain.mipmapLevelCount), src, chain, target)
        var px = target.bytes
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        guard let frame = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)?.makeImage() else { throw Failure("nothing drawn") }
        let size = CGSize(width: 1200, height: 750), k = CGFloat(scale)
        guard let c = CGContext(data: nil, width: Int(size.width * k), height: Int(size.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("no context") }
        c.scaleBy(x: k, y: k)
        c.interpolationQuality = .high
        c.draw(frame, in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let g = NSRect(x: size.width - 168, y: size.height - 21, width: 18, height: 18)
        NSImage(size: g.size, flipped: false) { rr in
            Glyph.image.draw(in: rr)
            NSColor.white.set()
            rr.fill(using: .sourceAtop)
            return true
        }.draw(in: g)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = c.makeImage() else { throw Failure("nothing drawn") }
        var quality = 0.86, bytes = 0
        repeat {
            try Desktop.write(image, to: out, jpeg: quality)
            bytes = (try? FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0
            quality -= 0.06
        } while bytes >= 290_000 * scale * scale && quality > 0.4
        print("drew \(out): \(Int(size.width * k))×\(Int(size.height * k)), \(bytes / 1000) KB, \(effect.rawValue)")
    }
}

extension Check {
    /// The website's pictures: each effect part way through a fold over the made-up desktop, 1200 × 780 JPEGs, and the
    /// desktop itself. `tiles <folder>`.
    static func tiles(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let w = 2400, h = 1560, size = CGSize(width: w, height: h), r = try Renderer()
        guard let pb = Desktop.make(width: w, height: h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { throw Failure("no picture") }
        _ = keep
        let target = try Target(r, w, h)
        let b = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b)
        b.commit(); b.waitUntilCompleted()
        let desk = pixels(pb)
        func save(_ px: [UInt8], _ name: String) throws {
            var px = px
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let img = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info)?.makeImage(),
                  let c = CGContext(data: nil, width: 1200, height: 780, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("no image") }
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: 0, y: 0, width: 1200, height: 780))
            try Desktop.write(c.makeImage()!, to: (dir as NSString).appendingPathComponent(name + ".jpg"), jpeg: 0.82)
        }
        try save(desk, "desktop")
        for e in Effect.allCases {
            var v = Visual.settled(e == .dusk ? 0.62 : 0.42, reference: 105)
            v.defocus *= 0.5
            draw(r, e, Uniforms.make(v, look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src, chain, target)
            var px = target.bytes
            if !e.needsDesktop {
                for i in stride(from: 0, to: px.count, by: 4) {
                    let a = Double(px[i + 3]) / 255
                    for k in 0..<3 { px[i + k] = UInt8(min(255, Double(px[i + k]) + Double(desk[i + k]) * (1 - a))) }
                }
            }
            try save(px, e.function)
            print("drew \(e.function).jpg")
        }
    }
}
