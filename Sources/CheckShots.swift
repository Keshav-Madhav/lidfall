import AppKit
import SwiftUI
import ImageIO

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

    struct Shot { let name, note: String; var angle = 104.0; var height: CGFloat? = nil; let set: (PanelModel) -> Void }
    static let windowShots: [Shot] = [
        Shot(name: "effect", note: "Effect page: Card (the default), the preview lid at 58°, plays below 90°, no Tidewall", angle: 58) { _ in },
        Shot(name: "folding", note: "Fold chosen, the preview following your lid at 52°", angle: 52) { $0.effect = .fold; $0.shotFollowing = true; $0.angle = 52 },
        Shot(name: "hover", note: "The pointer over Drain's tile while Card is chosen: the preview and the card show Drain", angle: 64) { $0.effect = .card; $0.hover = .drain },
        Shot(name: "permission", note: "First run: Card, the default, before Screen Recording is allowed (Dusk plays meanwhile)", angle: 56) { $0.permitted = false },
        Shot(name: "duskonly", note: "Dusk chosen before Screen Recording is allowed: it needs none", angle: 46) { $0.permitted = false; $0.effect = .dusk },
        Shot(name: "off", note: "Switched off", angle: 78) { $0.enabled = false },
        Shot(name: "nosensor", note: "A Mac without a lid sensor", angle: 60) { $0.sensor = false; $0.angle = nil },
        Shot(name: "tidewall", note: "Opened from Tidewall's menu the first time: the one-time note", angle: 84) { $0.tidewall = "tidewall"; $0.governed = true; $0.governedNoteSeen = false },
        Shot(name: "reducemotion", note: "Card chosen with Reduce Motion on: Dusk plays instead", angle: 58) { $0.reduceMotion = true },
        Shot(name: "lidhigh", note: "The demo's lid at its highest, 112°: no dashed lid (it's above where the effect starts)", angle: 112) { _ in },
        Shot(name: "startlate", note: "The effect set to start at 130°, the lid at 100°: the dashed lid behind it, leaning back", angle: 100) { $0.startAngle = 130 },
        Shot(name: "startearly", note: "The effect set to start at 50°, the lid at 30°", angle: 30) { $0.startAngle = 50 },
        Shot(name: "settings", note: "Settings page, alone (no Tidewall): menu bar icon and login rows (the page scrolls: pictured whole)", height: 1100) { $0.page = .settings; $0.login = true },
        Shot(name: "settings-still", note: "Settings with Still frame, Clear when the lid stops off, 60 Hz (pictured whole)", height: 1100) { $0.page = .settings; $0.login = false; $0.capture = .still; $0.clearWhenStill = false; $0.smoothness = "60" },
        Shot(name: "settings-tidewall", note: "Settings when Tidewall starts Lidfall (its controls in Tidewall's menu; pictured whole)", height: 1100) { $0.page = .settings; $0.tidewall = "tidewall"; $0.governed = true },
        Shot(name: "about", note: "About, with an update waiting") { $0.page = .about; $0.update = ["state": "ready", "text": "Version 1.1.0 is ready. Restart Lidfall to install it now, or it installs itself while you’re away."] },
    ]

    /// The window, drawn off screen in each state (a window far outside every display, never ordered in), light and
    /// dark, to PNGs and an index.html. `-shotsOnly name,name` draws just those.
    static func shots(_ dir: String) throws {
        let app = ShotApp.shared
        app.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let thumbs = Thumbnails.make(width: 248, height: 162, progress: 0.42)
        let r = try Renderer()
        // (-shotScale 1: the window as a 1x display shows it, its MacBook drawn at 1x)
        let px: CGFloat = UserDefaults.standard.integer(forKey: "shotScale") == 1 ? 1 : 2
        let shotSize = CGSize(width: Scene.pointSize.width * px, height: Scene.pointSize.height * px), (dw, dh) = Scene.screenPixels(shotSize)
        guard let desk = Wallpaper.desktop(dw, dh) else { throw Failure("no desktop") }
        let scene = try Scene(renderer: r, size: shotSize, desktop: desk)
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
                let size = CGSize(width: PanelHost.size.width, height: shot.height ?? PanelHost.size.height)
                let host = NSHostingView(rootView: SettingsView(m: m, height: size.height).environment(\.controlActiveState, .key))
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
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * px), pixelsHigh: Int(size.height * px), bitsPerSample: 8,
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
        if only == nil {
            try menubarShots(dir)
            html += "<section><b>menu bar</b><p>The menu-bar icon among the system's, light and dark, and dimmed while Lidfall is off; the app icon at 16 to 256 pt</p><div class=pair>"
                + ["menubar-light", "menubar-light-off", "menubar-dark", "menubar-dark-off", "icon-sizes-light", "icon-sizes-dark"].map { "<img src=\"\($0).png\" style=\"width:auto;max-width:1040px\" alt=\"\($0)\">" }.joined() + "</div></section>"
        }
        try html.write(toFile: (dir as NSString).appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// The picture Tidewall's catalogue shows before Lidfall is installed (Resources/Preview.jpg): the 3D MacBook from
    /// the front left, its lid part way down and Card playing on its screen over the made-up desktop, at blue hour. Drawn
    /// at twice the size and scaled down. `-previewScale 2`: twice the size; `-previewEffect`, `-previewAngle`,
    /// `-previewStart`: another moment.
    static func preview(_ args: [String]) throws {
        guard let out = args.first else { throw Failure("preview <out.jpg>") }
        _ = NSApplication.shared
        let d = UserDefaults.standard
        let scale = CGFloat(max(1, min(2, d.integer(forKey: "previewScale"))))
        let effect = Effect(rawValue: d.string(forKey: "previewEffect") ?? "") ?? .card
        let angle = d.object(forKey: "previewAngle") == nil ? 72 : d.double(forKey: "previewAngle")
        let start = d.object(forKey: "previewStart") == nil ? 122 : d.double(forKey: "previewStart")
        let size = CGSize(width: 1200 * scale, height: 750 * scale), big = CGSize(width: size.width * 2, height: size.height * 2)
        let r = try Renderer()
        // the whole MacBook at this angle, as large as the picture allows with room round it
        let v = MacBookModel.view(size: big, margin: 0.07, marginY: 0.09, maxAngle: angle)
        let (dw, dh) = Scene.screenPixels(v, reach: angle)
        guard let desk = Desktop.make(width: dw, height: dh) else { throw Failure("no desktop") }
        let scene = try Scene(renderer: r, size: big, desktop: desk, detail: 1, view: v)
        guard let drawn = scene.image(angle: angle, effect: effect, start: start) else { throw Failure("nothing drawn") }
        let mac = downscale(drawn, Int(size.width), Int(size.height))
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("no context") }
        // blue hour: the site's sky, deep at the top, a glow low behind the MacBook
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
        let sky = CGGradient(colorsSpace: space, colors: [col(0.035, 0.05, 0.12), col(0.07, 0.1, 0.24), col(0.2, 0.27, 0.55)] as CFArray, locations: [0, 0.6, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: 0), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [col(0.55, 0.64, 1, 0.35), col(0.55, 0.64, 1, 0)] as CFArray, locations: [0, 1])!
        c.drawRadialGradient(glow, startCenter: CGPoint(x: size.width / 2, y: size.height * 0.22), startRadius: 0,
                             endCenter: CGPoint(x: size.width / 2, y: size.height * 0.22), endRadius: size.width * 0.55, options: [])
        c.draw(mac, in: CGRect(origin: .zero, size: size))
        guard let image = c.makeImage() else { throw Failure("nothing drawn") }
        var quality = 0.86, bytes = 0
        repeat {
            try Desktop.write(image, to: out, jpeg: quality)
            bytes = (try? FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0
            quality -= 0.06
        } while bytes >= 290_000 * Int(scale * scale) && quality > 0.4
        print("drew \(out): \(Int(size.width))×\(Int(size.height)), \(bytes / 1000) KB, \(effect.rawValue) at \(Int(angle))°, starting at \(Int(start))°")
    }
}

extension Check {
    /// The README's effect pictures (tools/effects-sheet.swift): each effect part way through a fold over the made-up desktop, 1200 × 780 JPEGs, and the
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
            var v = Visual.settled(Thumbnails.moments[e] ?? 0.42, reference: 105)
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

extension Check {
    /// The menu-bar icon as it sits among the system's (light, dark, and dimmed while Lidfall is off), and the app icon at
    /// the sizes macOS shows it: for the critics. Written beside the window shots.
    static func menubarShots(_ dir: String) throws {
        let w: CGFloat = 420, h: CGFloat = 24, k: CGFloat = 2
        func strip(dark: Bool, off: Bool) throws {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * k), pixelsHigh: Int(h * k), bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: w, height: h)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            (dark ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.16, alpha: 1) : NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1)).setFill()
            NSRect(x: 0, y: 0, width: w, height: h).fill()
            let ink = dark ? NSColor.white : NSColor.black
            func template(_ img: NSImage, _ r: NSRect, alpha: CGFloat = 1) {
                NSImage(size: r.size, flipped: false) { rr in
                    img.draw(in: rr)
                    ink.set()
                    rr.fill(using: .sourceAtop)
                    return true
                }.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha)   // (dimmed as macOS dims a disabled status item)
            }
            var x: CGFloat = 14
            let symbols = ["magnifyingglass", "switch.2", "wifi", "battery.75percent"]
            // Lidfall's, then the system's, as macOS orders a third-party item to the left of its own
            template(Glyph.image, NSRect(x: x, y: 3, width: 18, height: 18), alpha: off ? 0.38 : 1)
            x += 34
            for s in symbols {
                guard let img = NSImage(systemSymbolName: s, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13.5, weight: .regular)) else { continue }
                let sz = img.size
                template(img, NSRect(x: x, y: (h - sz.height) / 2, width: sz.width, height: sz.height))
                x += sz.width + 18
            }
            NSAttributedString(string: "Sun 28 Dec  9:41", attributes: [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: ink]).draw(at: NSPoint(x: x + 2, y: 4))
            NSGraphicsContext.restoreGraphicsState()
            let file = "menubar-\(dark ? "dark" : "light")\(off ? "-off" : "").png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
            say(true, "\(file): the menu-bar icon among the system's")
        }
        for dark in [false, true] { for off in [false, true] { try strip(dark: dark, off: off) } }
        // the app icon at the sizes it's seen: Finder list (16), Finder icons and Spotlight (32, 64), the Dock (128), Get Info (512)
        if let icon = NSApp.applicationIconImage ?? NSImage(contentsOf: Bundle.main.url(forResource: "AppIcon", withExtension: "icns") ?? URL(fileURLWithPath: "/")) {
            let sizes: [CGFloat] = [16, 32, 64, 128, 256], W = sizes.reduce(0, +) + CGFloat(sizes.count + 1) * 24
            for dark in [false, true] {
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int((256 + 48) * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = NSSize(width: W, height: 256 + 48)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSGraphicsContext.current?.imageInterpolation = .high
                (dark ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1) : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.95, alpha: 1)).setFill()
                NSRect(x: 0, y: 0, width: W, height: 256 + 48).fill()
                var x: CGFloat = 24
                for s in sizes { icon.draw(in: NSRect(x: x, y: 24, width: s, height: s)); x += s + 24 }
                NSGraphicsContext.restoreGraphicsState()
                let file = "icon-sizes-\(dark ? "dark" : "light").png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
                say(true, "\(file): the app icon at 16 to 256 pt")
            }
        }
    }
}

extension Check {
    /// `opening <folder> new|old <ready ms> [first angle]`: the window's first 1.8 s as it opens, a frame each 60 ms from
    /// the moment it's ordered in, drawn off screen from the real window and scene: `new`, as it opens now (the poster from
    /// the first frame, the live scene from `ready` on, the demo starting from its beginning); `old`, as 1.0.0 opened (an
    /// empty stage until `ready`, then the MacBook fading in over 0.3 s at wherever the demo's clock had got to, `first
    /// angle`). The times are what the window measured (`[open]` in its log, -verbose).
    static func opening(_ args: [String]) throws {
        guard args.count >= 3, let ready = Double(args[2]) else { throw Failure("usage: --check opening <folder> new|old|at <ready ms or angle> [first angle]") }
        let dir = URL(fileURLWithPath: args[0], isDirectory: true), old = args[1] == "old", first = Double(args.count > 3 ? args[3] : "") ?? 68
        // (`at <angle>`: one frame, the window with its lid at that angle, for comparing with Tidewall's live preview; the
        // settings from -shotStart, -shotStrength, -shotShadow when given)
        let single = args[1] == "at" ? ready : nil
        let d = UserDefaults.standard
        let start = d.double(forKey: "shotStart") > 0 ? d.double(forKey: "shotStart") : 90
        let look = Look(strength: d.object(forKey: "shotStrength") != nil ? d.double(forKey: "shotStrength") : 0.5, softness: 0.65,
                        shadow: d.object(forKey: "shotShadow") != nil ? d.double(forKey: "shotShadow") : 0.65)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = ShotApp.shared
        app.setActivationPolicy(.accessory)
        let thumbs = Thumbnails.make(width: 248, height: 162, progress: 0.42)
        let r = try Renderer(), px: CGFloat = 2
        let size = CGSize(width: Scene.pointSize.width * px, height: Scene.pointSize.height * px), (dw, dh) = Scene.screenPixels(size)
        guard let desk = Wallpaper.desktop(dw, dh) else { throw Failure("no desktop") }
        let scene = try Scene(renderer: r, size: size, desktop: desk)
        // the old demo's clock: whatever it had got to when the scene was ready, here the phase that put the lid at `first`
        let phase = stride(from: 0.0, to: LidMotion.cycle, by: 0.001).first { abs(LidMotion.loopAngle($0) - first) < 0.3 && LidMotion.loopAngle($0 + 0.01) < LidMotion.loopAngle($0) } ?? 0
        func faded(_ img: CGImage?, _ a: Double) -> CGImage? {
            guard let img, a < 1 else { return img }
            let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb,
                              bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
            c.setAlpha(max(0, a)); c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return c.makeImage()
        }
        let blank = faded(scene.image(angle: LidMotion.top, effect: .card, start: start, look: look), 0)
        for (i, ms) in (single != nil ? [0.0] : Array(stride(from: 0.0, through: 1800, by: 60))).enumerated() {
            let t = ms / 1000, live = ms >= ready
            var angle = LidMotion.top, still: CGImage?
            if let single {
                angle = single
                still = scene.image(angle: angle, effect: .card, start: start, look: look)
            } else if old {
                if live { angle = LidMotion.loopAngle(phase + t - ready / 1000); still = faded(scene.image(angle: angle, effect: .card, start: start, look: look), (t - ready / 1000) / 0.3) }
                else { still = blank }
            } else {
                angle = live ? LidMotion.loopAngle(t - ready / 1000) : LidMotion.top
                still = scene.image(angle: angle, effect: .card, start: start, look: look)
            }
            let m = PanelModel()
            m.pretend = true
            m.angle = 112
            m.connected = true
            m.login = nil
            m.thumbnails = thumbs
            (m.startAngle, m.strength, m.shadow) = (start, look.strength, look.shadow)
            UserDefaults.standard.set(old && !live ? LidMotion.top : angle, forKey: "shotAngle")
            m.still = still
            let wsize = PanelHost.size
            let host = NSHostingView(rootView: SettingsView(m: m, height: wsize.height).environment(\.controlActiveState, .key))
            let back = Backing(frame: NSRect(origin: .zero, size: wsize))
            back.dark = true
            host.frame = back.bounds
            back.addSubview(host)
            let w = ShotWindow(contentRect: NSRect(x: -20000, y: -20000, width: wsize.width, height: wsize.height), styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = back
            back.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wsize.width * px), pixelsHigh: Int(wsize.height * px), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = wsize
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { back.cacheDisplay(in: back.bounds, to: rep) }
            w.close()
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(single != nil ? String(format: "at-%03.0f.png", angle) : String(format: "f%02d-%04.0fms.png", i, ms)))
        }
        UserDefaults.standard.removeObject(forKey: "shotAngle")
        say(true, "opening (\(old ? "1.0.0" : "now")): 31 frames in \(dir.path)")
    }
}
