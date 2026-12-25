import AppKit
import SwiftUI

extension Check {
    /// Draws its controls as the window's own key window does, without taking the keyboard from anyone.
    private final class ShotWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    /// The window's sidebar as macOS draws its material over a plain desktop (a visual effect view drawn off screen
    /// comes out a flat mid grey): a soft solid, light or dark, under the SwiftUI page.
    private final class Backing: NSView {
        var dark = false
        override func draw(_ r: NSRect) {
            (dark ? NSColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1) : NSColor(srgbRed: 0.905, green: 0.906, blue: 0.918, alpha: 1)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
    }
    private final class ShotApp: NSApplication {
        override var isActive: Bool { true }
    }

    struct Shot { let name, note: String; var angle = 104.0; let set: (PanelModel) -> Void }
    static let windowShots: [Shot] = [
        Shot(name: "effect", note: "Effect page: Card (the default), the preview lid at 70°, plays below 90°, no Tidewall", angle: 70) { _ in },
        Shot(name: "folding", note: "Fold chosen, the preview following your lid at 52°", angle: 52) { $0.effect = .fold; $0.shotFollowing = true; $0.angle = 52 },
        Shot(name: "hover", note: "The pointer over Drain's tile while Card is chosen: the preview and the card show Drain", angle: 64) { $0.effect = .card; $0.hover = .drain },
        Shot(name: "permission", note: "Before Screen Recording is allowed: Dusk plays meanwhile", angle: 70) { $0.permitted = false },
        Shot(name: "off", note: "Switched off", angle: 78) { $0.enabled = false },
        Shot(name: "nosensor", note: "A Mac without a lid sensor", angle: 60) { $0.sensor = false; $0.angle = nil },
        Shot(name: "tidewall", note: "Opened from Tidewall's menu the first time: the one-time note", angle: 84) { $0.tidewall = "tidewall"; $0.governed = true; $0.governedNoteSeen = false },
        Shot(name: "dusk", note: "Dusk chosen, with Reduce Motion on", angle: 40) { $0.effect = .dusk; $0.reduceMotion = true },
        Shot(name: "settings", note: "Settings page, alone (no Tidewall): menu bar icon and login rows") { $0.page = .settings; $0.login = true },
        Shot(name: "settings-still", note: "Settings with Still frame, Clear when still off, 60 Hz") { $0.page = .settings; $0.login = false; $0.capture = .still; $0.clearWhenStill = false; $0.smoothness = "60" },
        Shot(name: "about", note: "About, with an update waiting") { $0.page = .about; $0.update = ["state": "ready", "text": "Lidfall 1.1.0 is ready."] },
    ]

    /// The window, drawn off screen in each state (a window far outside every display, never ordered in), light and
    /// dark, to PNGs and an index.html. `-shotsOnly name,name` draws just those.
    static func shots(_ dir: String) throws {
        let app = ShotApp.shared
        app.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let thumbs = Thumbnails.make(width: 248, height: 162, progress: 0.42)
        let r = try Renderer()
        guard let desk = Wallpaper.desktop(640, 416) else { throw Failure("no desktop") }
        let scene = try Scene(renderer: r, size: CGSize(width: Scene.pointSize.width * 2, height: Scene.pointSize.height * 2), desktop: desk)
        let only = UserDefaults.standard.string(forKey: "shotsOnly")?.split(separator: ",").map(String.init)
        var html = "<!doctype html><meta charset=utf-8><title>Lidfall settings window</title><style>body{font:13px -apple-system;margin:24px;background:#d6d9e3}"
            + "h1{font-size:18px}section{margin:0 0 30px}p{margin:4px 0 8px;color:#333}.pair{display:flex;gap:18px;flex-wrap:wrap}"
            + "img{width:1040px;display:block;border-radius:10px;box-shadow:0 10px 40px rgba(0,0,0,.25)}</style>"
            + "<h1>Lidfall’s settings window, drawn off screen</h1><p>Drawn by <code>Lidfall --check shots</code> in a window outside every display, never "
            + "ordered in. Off screen AppKit draws switches in their inactive look, and the sidebar's material as a solid.</p>"
        for shot in windowShots where only == nil || only!.contains(shot.name) {
            html += "<section><b>\(shot.name)</b><p>\(shot.note)</p><div class=pair>"
            for dark in [false, true] {
                let m = PanelModel()
                m.pretend = true
                m.angle = 112
                m.connected = true
                m.login = nil
                m.thumbnails = thumbs
                shot.set(m)
                UserDefaults.standard.set(shot.angle, forKey: "shotAngle")
                m.still = scene.image(angle: shot.angle, effect: m.shown, start: m.startAngle, look: Look(strength: m.strength, softness: m.softness, shadow: m.shadow))
                let size = PanelHost.size
                let host = NSHostingView(rootView: SettingsView(m: m).environment(\.controlActiveState, .key))
                let back = Backing(frame: NSRect(origin: .zero, size: size))
                back.dark = dark
                host.frame = back.bounds
                back.addSubview(host)
                let w = ShotWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                w.isOpaque = false
                w.backgroundColor = .clear
                w.contentView = back
                back.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.35))
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { back.cacheDisplay(in: back.bounds, to: rep) }
                // the window's own traffic lights, drawn as macOS draws them, so the picture reads as the window
                if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    for (i, c) in [NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1), NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                                   NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1)].enumerated() {
                        c.setFill()
                        NSBezierPath(ovalIn: NSRect(x: 20 + CGFloat(i) * 20, y: size.height - 30, width: 12, height: 12)).fill()
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
                w.close()
                let file = "\(shot.name)-\(dark ? "dark" : "light").png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
                html += "<img src=\"\(file)\" alt=\"\(shot.note), \(dark ? "dark" : "light")\">"
                // a picture with something in it: not blank, not one flat colour
                var seen = Set<UInt32>()
                if let data = rep.bitmapData {
                    for i in stride(from: 0, to: rep.bytesPerRow * rep.pixelsHigh, by: 4 * 97) { seen.insert(UInt32(data[i]) << 16 | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2])) }
                }
                say(seen.count > 60, "\(file): \(Int(size.width))×\(Int(size.height)) pt, \(seen.count) colours sampled")
            }
            html += "</div></section>"
        }
        UserDefaults.standard.removeObject(forKey: "shotAngle")
        try html.write(toFile: (dir as NSString).appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// The picture Tidewall's catalogue shows before Lidfall is installed (Resources/Preview.jpg): Ghost part way
    /// through a fold over the made-up desktop, Lidfall's glyph in its menu bar. `-previewScale 2`: twice the size.
    static func preview(_ args: [String]) throws {
        guard let out = args.first else { throw Failure("preview <out.jpg>") }
        _ = NSApplication.shared
        let scale = max(1, min(2, UserDefaults.standard.integer(forKey: "previewScale")))
        let effect = Effect(rawValue: UserDefaults.standard.string(forKey: "previewEffect") ?? "") ?? .card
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
