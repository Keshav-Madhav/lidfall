import AppKit
import Metal
import QuartzCore
import SwiftUI

/// The picture on the preview MacBook's screen: your own wallpaper (the desktop picture's file, read as an image: no
/// permission needed) with a menu bar and a Dock over it; Lidfall's made-up desktop if there's none.
enum Wallpaper {
    /// The built-in display's desktop picture (the one the preview shows), or nil for the made-up desktop (none, or the
    /// checks and other windows drawn off screen).
    static func url() -> URL? {
        let screen = NSScreen.screens.first { s in ((s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value).map { CGDisplayIsBuiltin($0) != 0 } ?? false } ?? NSScreen.main
        guard !UserDefaults.standard.bool(forKey: "offscreen"), !CommandLine.arguments.contains("--check") else { return nil }
        return screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }
    /// Which picture that is (its file, and when it last changed): the poster is kept for one.
    static func identity() -> String {
        guard let u = url() else { return "made-up" }
        let a = try? FileManager.default.attributesOfItem(atPath: u.path)
        return "\(u.path)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a?[.size] as? Int ?? 0)"
    }
    static func desktop(_ w: Int, _ h: Int) -> CVPixelBuffer? {
        guard let url = url(),
              let s = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
              let pb = Desktop.pixelBuffer(width: w, height: h) else { return Desktop.make(width: w, height: h) }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: Paint.srgb, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        c.interpolationQuality = .high
        // fill the screen as the desktop does (cropped to its shape, never stretched)
        let k = max(Double(w) / Double(img.width), Double(h) / Double(img.height))
        let dw = Double(img.width) * k, dh = Double(img.height) * k
        c.draw(img, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
        let u = Double(h) / 982
        c.setFillColor(Paint.col(0xdfe5ff, 0.2))
        c.fill(CGRect(x: 0, y: Double(h) - 24 * u, width: Double(w), height: 24 * u))
        // menu items left of the notch, status icons right of it (light marks, as on a real menu bar)
        c.setFillColor(Paint.col(0xffffff, 0.7))
        for (i, wd) in [14.0, 26, 22, 30, 26].enumerated() { c.addPath(Paint.rr(CGRect(x: (24 + Double(i) * 44) * u, y: Double(h) - 16 * u, width: wd * u, height: 7 * u), 3 * u)); c.fillPath() }
        for i in 0..<4 { c.addPath(Paint.rr(CGRect(x: Double(w) - (40 + Double(i) * 30) * u, y: Double(h) - 17 * u, width: 16 * u, height: 9 * u), 3 * u)); c.fillPath() }
        let dock = CGRect(x: Double(w) / 2 - 220 * u, y: 8 * u, width: 440 * u, height: 58 * u)
        c.addPath(Paint.rr(dock, 16 * u)); c.setFillColor(Paint.col(0xe8ecff, 0.22)); c.fillPath()
        for (i, t) in [0x5a8cff, 0xff9e4d, 0x5cd18c, 0xef5d6b, 0x9e76fa, 0xf9d64c].enumerated() {
            c.addPath(Paint.rr(CGRect(x: dock.minX + 16 * u + Double(i) * 70 * u, y: dock.minY + 7 * u, width: 44 * u, height: 44 * u), 10 * u))
            c.setFillColor(Paint.col(UInt32(t))); c.fillPath()
        }
        return pb
    }
}

/// What the preview MacBook's lid does, moment to moment: it loops a fold on its own; a drag moves it, by any amount,
/// and it holds there a moment when you let go before easing back into the loop; and while your real lid moves it
/// follows your lid. Kept apart from drawing so the checks can drive it with a pretend clock.
final class LidMotion {
    enum Mode: Equatable { case loop, drag, hold, back, follow }
    private(set) var mode = Mode.loop
    static let top = 112.0, bottom = 14.0
    /// Reduce Motion: no loop, the lid held part way down so the effect shows (a drag or your own lid still moves it).
    var reduced = false
    static let stillAngle = 58.0
    /// The loop: open a moment, down over 2.2 s, a moment there, back up over 2.2 s.
    static let cycle = 6.0
    private var loopFrom = 0.0
    private var dragFrom = 0.0, holdUntil = 0.0, backFrom = (angle: 0.0, time: 0.0)
    private var dragAngle = 0.0
    private var track = LidTrack()
    private var lastLid: Double?, lidRest: Double?, lidMoved = -100.0
    private(set) var real: Double?

    static func loopAngle(_ t: Double) -> Double {
        let x = t.truncatingRemainder(dividingBy: cycle) / cycle, span = top - bottom
        func ease(_ v: Double) -> Double { v < 0.5 ? 4 * v * v * v : 1 - pow(-2 * v + 2, 3) / 2 }
        if x < 0.13 { return top }
        if x < 0.5 { return top - span * ease((x - 0.13) / 0.37) }
        if x < 0.63 { return bottom }
        return bottom + span * ease((x - 0.63) / 0.37)
    }

    func angle(at now: Double) -> Double {
        let t = mode == .follow ? now : pausedAt ?? now
        switch mode {
        case .loop: return reduced ? LidMotion.stillAngle : begun ? LidMotion.loopAngle(t - loopFrom) : LidMotion.top
        case .drag, .hold: return dragAngle
        case .back:
            if reduced { return LidMotion.stillAngle }
            let x = min(1, (t - backFrom.time) / 0.8), e = x * x * (3 - 2 * x)
            return backFrom.angle + (LidMotion.top - backFrom.angle) * e
        case .follow: return min(125, max(2, track.angle(at: t)))
        }
    }

    /// Moves on: holds end, the way back ends, following stops once your lid has rested 2.5 s.
    func step(_ t: Double) {
        if pausedAt != nil { return }
        switch mode {
        case .hold where t >= holdUntil: goBack(t)
        case .back where t - backFrom.time >= 0.8: (mode, loopFrom, begun) = (.loop, t, true)
        case .follow where t - lidMoved > 2.5: goBack(t)
        default: break
        }
    }

    private func goBack(_ t: Double) { backFrom = (angle(at: t), t); mode = .back }

    func dragBegan(_ t: Double) { dragFrom = angle(at: t); dragAngle = dragFrom; mode = .drag }
    /// The angle a drag reached (the window works it out from where the pointer is: Scene.lidAngle), kept in reach.
    func drag(to a: Double) { dragAngle = min(LidMotion.dragTop, max(LidMotion.dragBottom, a)) }
    /// (the checks) `dy` points dragged down since the drag began, read as about 200 points from open to shut.
    func dragged(_ dy: Double) { drag(to: dragFrom - dy * (LidMotion.top - LidMotion.bottom) / 200) }
    func dragEnded(_ t: Double) { mode = .hold; holdUntil = t + 1.4 }
    /// How far a drag takes the lid.
    static let dragTop = top + 8, dragBottom = 2.0

    /// The demo starts from its beginning (open, a moment there, then down): the window's first frame is the lid open at
    /// `top`, the picture it showed while the scene was being made.
    func begin(_ t: Double) { begun = true; if mode == .loop { loopFrom = t } }
    /// (until the scene draws, the demo waits at its first angle: the poster's)
    private var begun = false

    /// Its clock stops while the window can't be seen and goes on from there when it can again: the first frame drawn
    /// then (the scene made again, perhaps) is the frame the window last showed, never a jump to wherever the demo got to.
    func pause(_ t: Double) { if pausedAt == nil { pausedAt = t } }
    func resume(_ t: Double) {
        guard let p = pausedAt else { return }
        pausedAt = nil
        let d = max(0, t - p)
        loopFrom += d; holdUntil += d; backFrom.time += d
    }
    private var pausedAt: Double?
    /// Paused: the angle stays where it stopped (a real lid followed still moves it).
    var paused: Bool { pausedAt != nil }

    /// A reading of your real lid. Moving 2° from where it rested takes the preview over until it rests again.
    func lid(_ r: Reading) {
        real = r.angle
        if lastLid == nil { track = LidTrack(r.angle, at: r.time) } else { track.add(r) }
        lastLid = r.angle
        if lidRest == nil { lidRest = r.angle }
        if abs(r.angle - (lidRest ?? r.angle)) >= 2 {
            lidRest = r.angle
            lidMoved = r.time
            if mode != .drag && mode != .follow { mode = .follow }
        }
    }

    var following: Bool { mode == .follow }
    var holding: Bool { mode == .drag || mode == .hold }
}

/// Where the preview's camera is, round the MacBook: a drag away from the lid, a two-finger scroll or a pinch turns it
/// (and lets it coast to a stop when a drag is let go with speed), a double-click springs it back to the three-quarter
/// view. Kept apart from drawing, like LidMotion. Under Reduce Motion nothing coasts and the way back is instant.
final class Orbit {
    static let home = (azimuth: 34.0, elevation: 22.0)
    /// Never under the table, never so high that the MacBook turns into a plan; round to either side and a little past,
    /// never round the back (three rounds of critics found the lid's back and the hinge plainer than the front: turning
    /// stops where the model is honest).
    static let azimuths = -110.0...110.0, elevations = 5.0...50.0, zooms = 0.85...1.6
    private(set) var azimuth = home.azimuth, elevation = home.elevation, zoom = 1.0
    var reduced = false
    private var dragging = false, lastMove = 0.0, last = 0.0
    private var velocity = (azimuth: 0.0, elevation: 0.0)
    private var back: (from: (Double, Double, Double), start: Double)?

    /// Degrees a point of drag turns it.
    static let perPoint = 0.45

    func dragBegan(_ t: Double) { dragging = true; back = nil; velocity = (0, 0); lastMove = t }
    /// `dx`, `dy`: points moved since the last call (right turns it to the right, down tips its top toward you).
    func dragged(_ dx: Double, _ dy: Double, _ t: Double) {
        let da = dx * Orbit.perPoint, de = dy * Orbit.perPoint * 0.7
        turn(da, de)
        let dt = max(1.0 / 240, t - lastMove)
        velocity = (0.5 * velocity.azimuth + 0.5 * da / dt, 0.5 * velocity.elevation + 0.5 * de / dt)
        lastMove = t
    }
    func dragEnded(_ t: Double) {
        dragging = false
        last = t
        if reduced || t - lastMove > 0.06 { velocity = (0, 0) }             // (held still before letting go: no coast)
    }
    /// A two-finger scroll (the trackpad carries on with its own momentum) or a mouse wheel.
    func scrolled(_ dx: Double, _ dy: Double) { back = nil; velocity = (0, 0); turn(dx * Orbit.perPoint * 0.6, dy * Orbit.perPoint * 0.45) }
    func magnified(_ m: Double) { back = nil; zoom = min(Orbit.zooms.upperBound, max(Orbit.zooms.lowerBound, zoom * (1 + m))) }
    func reset(_ t: Double) {
        velocity = (0, 0)
        if reduced { (azimuth, elevation, zoom, back) = (Orbit.home.azimuth, Orbit.home.elevation, 1, nil) } else { back = ((azimuth, elevation, zoom), t) }
    }

    private func turn(_ da: Double, _ de: Double) {
        let a = azimuth + da
        azimuth = min(Orbit.azimuths.upperBound, max(Orbit.azimuths.lowerBound, a))
        if a != azimuth { velocity.azimuth = 0 }
        let e = elevation + de
        elevation = min(Orbit.elevations.upperBound, max(Orbit.elevations.lowerBound, e))
        if e != elevation { velocity.elevation = 0 }
    }

    /// Moves on: a coast slows to a stop (half its speed every 0.18 s: a quick flick runs on 30° or 40°), the way back
    /// eases home over 0.6 s.
    func step(_ t: Double) {
        let dt = min(0.05, max(0, t - last))
        last = t
        if let b = back {
            let x = min(1, (t - b.start) / 0.6), e = 1 - pow(1 - x, 3)
            azimuth = b.from.0 + (Orbit.home.azimuth - b.from.0) * e
            elevation = b.from.1 + (Orbit.home.elevation - b.from.1) * e
            zoom = b.from.2 + (1 - b.from.2) * e
            if x >= 1 { back = nil; (azimuth, elevation, zoom) = (Orbit.home.azimuth, Orbit.home.elevation, 1) }
            return
        }
        guard !dragging, velocity.azimuth != 0 || velocity.elevation != 0 else { return }
        turn(velocity.azimuth * dt, velocity.elevation * dt)
        let k = pow(0.5, dt / 0.18)
        velocity = (velocity.azimuth * k, velocity.elevation * k)
        if abs(velocity.azimuth) < 3 && abs(velocity.elevation) < 3 { velocity = (0, 0) }
    }

    /// At the three-quarter view, unzoomed.
    var atHome: Bool {
        abs(azimuth - Orbit.home.azimuth) < 0.5 && abs(elevation - Orbit.home.elevation) < 0.5 && abs(zoom - 1) < 0.005
    }
}
/// The window's first frame, kept from the last opening (Caches): the MacBook at the three-quarter view with its lid open
/// at the demo's first angle, exactly as the live scene draws it. The window shows it from its first frame on, so the
/// MacBook is there the moment the window is, at the angle and camera it stays at; the live scene's first frame, the same
/// picture, takes over without a seam (a picture made for other settings, a new wallpaper or a real lid that moved: a
/// short cross-fade instead). Made again whenever what it shows changes: the build, the display's scale, the wallpaper,
/// the first angle, and the effect and its settings when they show at that angle (an effect starting above it).
struct Poster {
    let image: CGImage
    /// What it was drawn from: build, scale, wallpaper and angle (`key`), and the effect when it shows (`settings`).
    let key: String, settings: String, angle: Double

    static func url(scale: CGFloat) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("app.lidfall", isDirectory: true)
        return dir.appendingPathComponent("\(Addon.id)-first-\(Int(scale))x.bgra")
    }

    /// The key for a first frame at `angle`, at `scale`, on this wallpaper.
    static func key(scale: CGFloat, angle: Double) -> String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(Addon.version)-\(build)|\(Int(scale))x|\(Wallpaper.identity())|\(String(format: "%.2f", angle))"
    }
    /// What of the effect shows at `angle`: nothing while the lid is at or above where it starts (the picture is the
    /// desktop as it is), else the effect and its settings.
    static func settings(effect: Effect, start: Double, look: Look, angle: Double) -> String {
        angle >= start ? "open" : "\(effect.rawValue)|\(start)|\(look.strength)|\(look.softness)|\(look.shadow)"
    }

    /// The one kept for `scale`, if it's for this build, wallpaper and `angle` (read straight from the file: no decoding).
    static func load(scale: CGFloat, angle: Double) -> Poster? {
        guard let data = try? Data(contentsOf: url(scale: scale), options: .alwaysMapped), data.count > 4096,
              let head = try? JSONSerialization.jsonObject(with: data.prefix(4096).prefix { $0 != 0 }) as? [String: Any],
              let key = head["key"] as? String, key == Poster.key(scale: scale, angle: angle),
              let w = head["w"] as? Int, let h = head["h"] as? Int, w > 0, h > 0, data.count == 4096 + w * h * 4,
              let provider = CGDataProvider(data: data.subdata(in: 4096..<data.count) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: Paint.srgb,
                                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return Poster(image: img, key: key, settings: head["settings"] as? String ?? "", angle: angle)
    }

    /// Keeps a frame (`w`×`h` BGRA, premultiplied sRGB) for the next opening: written whole or not at all.
    static func save(_ px: [UInt8], w: Int, h: Int, key: String, settings: String, scale: CGFloat) {
        var head = (try? JSONSerialization.data(withJSONObject: ["key": key, "settings": settings, "w": w, "h": h])) ?? Data()
        guard head.count < 4096, px.count == w * h * 4 else { return }
        head.append(Data(count: 4096 - head.count))
        let url = url(scale: scale)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (head + Data(px)).write(to: url, options: .atomic)
    }
}

/// `--warm`, once a version (the agent starts it the first time a version runs): the effects' pipelines made once, and the
/// window's first frame drawn and kept as its poster, SceneKit's shaders compiled on the way (the system keeps them), so
/// the first opening of the window after an update is as quick as any other. (Only when the effect doesn't show at the
/// demo's first angle, as it doesn't unless it starts above it: otherwise the window keeps one the first time it opens.)
enum Warm {
    static func run() -> Int32 {
        guard let r = try? Renderer() else { return 1 }
        r.prepareAll()
        _ = NSApplication.shared
        let s = Settings.shared, reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let angle = reduced ? LidMotion.stillAngle : LidMotion.top, look = Look(strength: s.strength, softness: s.softness, shadow: s.shadow)
        guard s.startAngle <= angle else { return 0 }
        let screen = NSScreen.screens.first { ((($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value).map { CGDisplayIsBuiltin($0) != 0 }) ?? false } ?? NSScreen.main
        let k = screen?.backingScaleFactor ?? 2, size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k)
        let (dw, dh) = Scene.screenPixels(Scene.view(size), scale: 1.4)
        guard let desk = Wallpaper.desktop(dw, dh), let scene = try? Scene(renderer: r, size: size, desktop: desk),
              let img = scene.image(angle: angle, effect: s.effect, start: s.startAngle, look: look),
              let data = img.dataProvider?.data as Data?, img.bytesPerRow == img.width * 4 else { return 0 }
        Poster.save([UInt8](data), w: img.width, h: img.height, key: Poster.key(scale: k, angle: angle),
                    settings: Poster.settings(effect: s.effect, start: s.startAngle, look: look, angle: angle), scale: k)
        return 0
    }
}

/// Draws the preview MacBook into a CAMetalLayer on display ticks, only while the window can be seen and something
/// changed (the lid moved, or the effect or its settings). The window opens on the Poster (the first frame as the last
/// opening drew it) while the Scene is made off the main thread; the demo then starts from its beginning, so the first
/// live frame is that same picture and nothing jumps. When the window can't be seen for 2 s (behind other windows,
/// minimised, on another Space, the app hidden) the scene and its renderer are let go, and with them nearly all of the
/// window's memory; they're made again the moment it can be seen, the layer showing its last frame meanwhile, and the
/// demo's clock stopped from the moment it was hidden until the scene draws again, so that frame is where it goes on from.
/// The pointer's work (lid or turning) is here too, so the window and Tidewall's live preview (Embed) handle it alike.
final class PreviewDriver: ObservableObject {
    let motion = LidMotion()
    let orbit = Orbit()
    /// The camera is at the three-quarter view (the window shows where the effect starts only from there).
    @Published private(set) var atHome = true
    /// What the readout shows (whole degrees: it changes a few times a second, not 60).
    @Published private(set) var shownAngle = Int(LidMotion.top)
    @Published private(set) var ready = false
    /// What's under the pointer: the lid, the rest (which turns it), or nothing (it's not over the preview).
    enum Over: Equatable { case none, lid, around }
    @Published private(set) var over = Over.none
    var effect = Effect.card { didSet { dirty = true } }
    var start = 90.0 { didSet { dirty = true } }
    var look = Look() { didSet { dirty = true } }
    private(set) var scene: Scene?
    private var renderer: Renderer?
    private var dirty = true
    private var lastDrawn: (Double, Effect, Double)?
    private var lastView: (Double, Double, Double)?
    weak var view: PreviewView?
    /// (each block in a pool of its own: making the scene leaves a lot autoreleased, which a queue's thread otherwise keeps)
    private let queue = DispatchQueue(label: "app.lidfall.scene", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var making = false
    /// The window can't be seen, and the scene is let go (or will be, `letGo` pending).
    private var hiddenNow = false, letGo: DispatchWorkItem?, released = false
    /// The demo's clock waits for the scene made again to draw (see the class's note).
    private var resumeOnReady = false
    /// (the checks) each frame's command buffer, before it's committed
    var onFrame: ((MTLCommandBuffer) -> Void)?
    /// The first live frame is on screen (the window then lets the poster go). `matches`: it's the poster's picture.
    var onFirstFrame: ((_ matches: Bool) -> Void)?
    private var firstFrameDue = false

    /// The display's scale (1 or 2): the scene is drawn at it, so its edges are a pixel wide on either.
    private(set) var scale: CGFloat = 2
    /// The first frame as the last opening drew it, until the live scene draws (nil: none kept for this build, scale and
    /// wallpaper, or the live scene has taken over).
    private(set) var poster: Poster?
    /// The angle the demo starts at: open (`LidMotion.top`), or held part way under Reduce Motion.
    var firstAngle: Double { motion.reduced ? LidMotion.stillAngle : LidMotion.top }

    /// Makes the scene, off the main thread, at `scale` (and again when the window moves to a display of another scale).
    /// The first time, the poster for that scale is read first (a file mapped, no decoding: a millisecond or two).
    func make(scale: CGFloat? = nil) {
        if let scale, scale != self.scale { self.scale = scale; poster = nil; if scene != nil { scene = nil; ready = false } }
        if !ready, scene == nil, poster == nil, !UserDefaults.standard.bool(forKey: "noPoster") {
            poster = Poster.load(scale: self.scale, angle: firstAngle)
            Opening.mark(poster != nil ? "poster read" : "no poster for this build, scale and wallpaper")
        }
        guard scene == nil, !making else { return }
        making = true
        let k = self.scale
        queue.async { [weak self] in
            let t0 = CACurrentMediaTime()
            let size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k)
            let r = try? Renderer()
            let t1 = CACurrentMediaTime()
            let (dw, dh) = Scene.screenPixels(Scene.view(size), scale: 1.4)    // (room to zoom in a little and stay sharp)
            let desk = Wallpaper.desktop(dw, dh)
            let t2 = CACurrentMediaTime()
            let s = r.flatMap { r in desk.flatMap { try? Scene(renderer: r, size: size, desktop: $0) } }
            let t3 = CACurrentMediaTime()
            s?.warm()
            let t4 = CACurrentMediaTime()
            Opening.mark(String(format: "scene made: renderer %.0f, wallpaper %.0f, model %.0f, first frame %.0f ms", (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000, (t4 - t3) * 1000))
            DispatchQueue.main.async {
                guard let self else { return }
                Addon.log(s != nil ? "[preview] scene ready" : "[preview] the scene couldn't be made (renderer \(r != nil ? "made" : "missing"))")
                self.making = false
                if k != self.scale { return self.make() }                // (the window changed displays meanwhile)
                (self.renderer, self.scene) = (r, s)
                self.lastView = nil
                let again = self.ready && s != nil                       // (made again after being let go: no fade)
                self.ready = s != nil
                self.dirty = true
                let now = CACurrentMediaTime()
                if again {
                    if self.resumeOnReady { self.resumeOnReady = false; self.motion.resume(now) }
                } else if s != nil {
                    self.motion.begin(now)                               // (the demo from its beginning: the poster's frame)
                    self.firstFrameDue = true
                }
                self.view?.sceneReady(again: again)
                malloc_zone_pressure_relief(nil, 0)                      // (the pages making it used and freed, given back)
                if self.hiddenNow { self.hidden(true) }                  // (hidden again while it was being made)
            }
        }
    }

    /// The window can (`false`) or can't (`true`) be seen. Hidden, the demo's clock stops at once and the scene and its
    /// renderer are let go after 2 s; seen again, they're made again, and the clock goes on once they draw.
    func hidden(_ h: Bool) {
        let now = CACurrentMediaTime()
        hiddenNow = h
        if h {
            motion.pause(now)
            guard letGo == nil, scene != nil else { return }
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.hiddenNow, self.scene != nil else { return }
                (self.scene, self.renderer, self.letGo, self.released) = (nil, nil, nil, true)
                malloc_zone_pressure_relief(nil, 0)                      // (and the pages it used given back)
                Addon.log("[preview] hidden: the scene let go")
            }
            letGo = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
        } else {
            letGo?.cancel()
            letGo = nil
            if released { released = false; resumeOnReady = true; make() }
            else if scene != nil || !ready { motion.resume(now) }
            else { resumeOnReady = true }                                 // (being made again: the clock waits for it)
        }
    }

    /// One tick: draws if the lid or anything else changed.
    func tick(_ layer: CAMetalLayer, now t: Double) {
        guard let (a, scene, r) = prepare(t), let d = layer.nextDrawable(), let b = r.queue.makeCommandBuffer() else { return }
        let first = render(a, scene, into: d.texture, b)
        if let first { d.addPresentedHandler { d in let t = d.presentedTime; DispatchQueue.main.async { first(t > 0 ? t : CACurrentMediaTime()) } } }
        b.present(d)
        b.commit()
    }

    /// Moves the lid and the camera on to `t`; what to draw (the lid's angle, the scene, its renderer) if the MacBook
    /// needs drawing, else nil.
    func prepare(_ t: Double) -> (Double, Scene, Renderer)? {
        motion.step(t)
        orbit.step(t)
        let a = motion.angle(at: t)
        if Int(a.rounded()) != shownAngle { shownAngle = Int(a.rounded()) }
        if orbit.atHome != atHome { atHome = orbit.atHome }
        guard let scene, let r = renderer else { return nil }
        let o = (orbit.azimuth, orbit.elevation, orbit.zoom)
        let turned = lastView.map { $0.0 != o.0 || $0.1 != o.1 || $0.2 != o.2 } ?? true
        if turned { scene.look(azimuth: o.0, elevation: o.1, zoom: o.2); lastView = o }
        if !dirty, !turned, let l = lastDrawn, abs(l.0 - a) < 0.02, l.1 == effect, l.2 == start { return nil }
        return (a, scene, r)
    }

    /// Draws the MacBook (as `prepare` said) into `target` with `b`. For the first live frame, what to call once it's on
    /// screen (with the time it got there): the poster then goes.
    func render(_ a: Double, _ scene: Scene, into target: MTLTexture, _ b: MTLCommandBuffer) -> ((Double) -> Void)? {
        scene.draw(angle: a, effect: effect, start: start, look: look, into: target, b)
        onFrame?(b)
        lastDrawn = (a, effect, start)
        dirty = false
        guard firstFrameDue else { return nil }
        firstFrameDue = false
        first(angle: a, scene, b)
        let view = (orbit.azimuth, orbit.elevation, orbit.zoom), matches = posterMatches(angle: a)
        return { [weak self] t in
            Opening.mark(String(format: "first live frame on screen: lid %.1f°, camera %.0f° %.0f° ×%.2f, %@", a, view.0, view.1, view.2,
                                matches ? "the poster's picture" : "not the poster's picture"), at: t)
            self?.poster = nil
            self?.onFirstFrame?(matches)
        }
    }
    /// The renderer's command queue, while the scene is made (Embed lays its stage out with it, after the MacBook).
    var commandQueue: MTLCommandQueue? { renderer?.queue }

    /// Whether the first live frame (at `angle`) is the poster's picture.
    private func posterMatches(angle a: Double) -> Bool {
        guard let p = poster else { return false }
        return orbit.atHome && abs(a - p.angle) < 0.01 && p.key == Poster.key(scale: scale, angle: a)
            && p.settings == Poster.settings(effect: effect, start: start, look: look, angle: a)
    }

    /// The first live frame: when it isn't the poster kept, drawn once more into a texture that can be read and kept as
    /// the next opening's (in the same command buffer, off the main thread once the GPU is done).
    private func first(angle a: Double, _ scene: Scene, _ b: MTLCommandBuffer) {
        guard orbit.atHome, abs(a - firstAngle) < 0.01, !posterMatches(angle: a), !UserDefaults.standard.bool(forKey: "noPoster"),
              let t = scene.readableTarget() else { return }
        scene.draw(angle: a, effect: effect, start: start, look: look, into: t, b)
        let key = Poster.key(scale: scale, angle: a), settings = Poster.settings(effect: effect, start: start, look: look, angle: a), k = scale
        b.addCompletedHandler { _ in
            var px = [UInt8](repeating: 0, count: t.width * t.height * 4)
            t.getBytes(&px, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
            DispatchQueue.global(qos: .utility).async {
                Poster.save(px, w: t.width, h: t.height, key: key, settings: settings, scale: k)
                Addon.log("[preview] the first frame kept for the next opening")
            }
        }
    }

    func stop() { letGo?.cancel(); (scene, renderer, letGo) = (nil, nil, nil) }

    // MARK: the pointer (points of the preview, from its top left)

    private enum Grab { case lid(arc: LidArc, from: CGPoint, start: CGPoint), oldLid(start: CGPoint), turn(last: CGPoint) }
    private var grab: Grab?

    /// What's at `p` now: the lid (a drag moves it) or the rest (a drag turns the MacBook).
    func over(_ p: CGPoint, at t: Double = CACurrentMediaTime()) -> Over {
        guard let s = scene else { return .lid }
        return s.onLid(p, angle: motion.angle(at: t)) ? .lid : .around
    }
    /// The pointer moved over the preview (nil: it left).
    func hover(_ p: CGPoint?) {
        guard grab == nil else { return }
        let o = p.map { over($0) } ?? .none
        if o != over { over = o }
    }

    /// A press: on the lid, the point pressed (or one up the lid from it, near the hinge) follows the pointer from here
    /// on; anywhere else it turns the MacBook; a double-click turns it back. True if it's a lid drag.
    @discardableResult
    func pointerDown(_ p: CGPoint, clicks: Int, at t: Double) -> Bool {
        if clicks == 2 { orbit.reset(t); grab = nil; return false }
        let a = motion.angle(at: t)
        guard let s = scene else { grab = .oldLid(start: p); motion.dragBegan(t); return true }    // (no scene yet: down closes)
        if !s.onLid(p, angle: a) { grab = .turn(last: p); orbit.dragBegan(t); over = .around; return false }
        // (a point near the hinge barely moves as the lid turns: the drag holds one at least half way up instead)
        let spot = s.lidSpot(p, angle: a), y = max(spot.y, MacBookModel.Dim.lidLen * 0.55)
        grab = .lid(arc: s.lidArc(x: spot.x, y: y, from: a), from: s.lidOnScreen(spot.x, y, angle: a), start: p)
        motion.dragBegan(t)
        over = .lid
        return true
    }
    func pointerDragged(_ p: CGPoint, at t: Double) {
        switch grab {
        case let .turn(last)?:
            orbit.dragged(Double(p.x - last.x), Double(p.y - last.y), t)
            grab = .turn(last: p)
        case .lid(var arc, let from, let start)?:
            motion.drag(to: arc.angle(toward: CGPoint(x: from.x + p.x - start.x, y: from.y + p.y - start.y)))
            grab = .lid(arc: arc, from: from, start: start)
        case let .oldLid(start)?: motion.dragged(Double(p.y - start.y))
        case nil: break
        }
    }
    func pointerUp(at t: Double) {
        switch grab {
        case .turn?: orbit.dragEnded(t)
        case .lid?, .oldLid?: motion.dragEnded(t)
        case nil: break
        }
        grab = nil
    }
    var dragging: Bool { grab != nil }
    var draggingLid: Bool { if case .turn? = grab { return false }; return grab != nil }
}

/// The view the preview draws into: a CAMetalLayer, with the poster over it until the live scene's first frame, and a
/// display link that runs only while the window is on screen and not hidden behind others.
final class PreviewView: NSView {
    let driver: PreviewDriver
    private let metal = CAMetalLayer()
    private let posterLayer = CALayer()
    private var link: CADisplayLink?

    init(driver: PreviewDriver) {
        self.driver = driver
        super.init(frame: NSRect(origin: .zero, size: Scene.pointSize))
        let host = CALayer()
        metal.pixelFormat = Scene.format
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 2
        metal.colorspace = Paint.srgb
        metal.contentsScale = driver.scale
        metal.opacity = 0
        for l in [metal, posterLayer] { l.frame = bounds; l.actions = ["contents": NSNull(), "opacity": NSNull(), "bounds": NSNull(), "position": NSNull()]; host.addSublayer(l) }
        posterLayer.contentsGravity = .resize
        if let p = driver.poster {
            posterLayer.contents = p.image
            posterLayer.contentsScale = driver.scale
            metal.opacity = 1                                    // (the live frames come in under it: no fade)
        }
        layer = host
        wantsLayer = true
        driver.view = self
        driver.onFirstFrame = { [weak self] matches in self?.firstFrame(matches) }
        if driver.ready { sceneReady() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// `again`: made again after it was let go (the layer still shows its last frame: no fade).
    func sceneReady(again: Bool = false) {
        guard let s = driver.scene else { return }
        metal.device = MTLCreateSystemDefaultDevice()
        metal.contentsScale = driver.scale
        metal.drawableSize = s.size
        if !again && posterLayer.contents == nil {
            // (no poster: the first opening of a build, or a new wallpaper; the MacBook fades in once)
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.toValue, fade.duration) = (0, 1, 0.3)
            metal.add(fade, forKey: "in")
        }
        metal.opacity = 1
        driver.tick(metal, now: CACurrentMediaTime())          // (one frame now, seen or not: never an empty stage)
        startLink()
    }

    /// The live scene's first frame is on screen: the poster goes (at once when it was the same picture, else in a short
    /// cross-fade).
    private func firstFrame(_ matches: Bool) {
        guard posterLayer.contents != nil else { return }
        if !matches {
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.toValue, fade.duration) = (1, 0, 0.25)
            posterLayer.add(fade, forKey: "out")
        }
        posterLayer.opacity = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.posterLayer.contents = nil }
    }

    /// On a display of another scale the scene is made again at that scale (drawn at 2x and shown at 1x, its edges blurred).
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let k = window?.backingScaleFactor, k != driver.scale else { return }
        link?.invalidate(); link = nil
        driver.make(scale: k)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let w = window else { link?.invalidate(); link = nil; return }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusion), name: NSWindow.didChangeOcclusionStateNotification, object: w)
        startLink()
    }

    private func startLink() {
        guard link == nil, window != nil, driver.ready else { return }
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
        occlusion()
    }

    @objc private func occlusion() {
        let hidden = !(window?.occlusionState.contains(.visible) ?? false) || (window?.isMiniaturized ?? true)
        link?.isPaused = hidden
        driver.hidden(hidden)
    }

    @objc private func tick(_ l: CADisplayLink) {
        if metal.drawableSize.width < 1, let s = driver.scene { metal.drawableSize = s.size }
        driver.tick(metal, now: CACurrentMediaTime())
    }

    // a drag on the lid moves it (the point pressed follows the pointer along the lid's arc, from wherever it's seen);
    // anywhere else it turns the MacBook round; a double-click turns it back. The pointer says which: an open hand over
    // the lid, a turning cursor elsewhere.
    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func mouseDown(with e: NSEvent) {
        let lid = driver.pointerDown(point(e), clicks: e.clickCount, at: CACurrentMediaTime())
        if e.clickCount < 2 { (lid ? NSCursor.closedHand : Cursors.turn).set() }
    }
    override func mouseDragged(with e: NSEvent) { driver.pointerDragged(point(e), at: CACurrentMediaTime()) }
    override func mouseUp(with e: NSEvent) {
        driver.pointerUp(at: CACurrentMediaTime())
        hoverAt(point(e))
    }
    override func mouseMoved(with e: NSEvent) { hoverAt(point(e)) }
    override func mouseEntered(with e: NSEvent) { hoverAt(point(e)) }
    override func mouseExited(with e: NSEvent) { driver.hover(nil); NSCursor.arrow.set() }
    private func hoverAt(_ p: CGPoint) {
        driver.hover(p)
        (driver.over == .lid ? NSCursor.openHand : Cursors.turn).set()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func scrollWheel(with e: NSEvent) {
        if driver.orbit.reduced && !e.momentumPhase.isEmpty { return }        // (Reduce Motion: no coasting)
        // (as a drag would: the MacBook goes the way the fingers go, whichever way scrolling is set)
        let k: Double = e.isDirectionInvertedFromDevice ? 1 : -1
        if e.hasPreciseScrollingDeltas { driver.orbit.scrolled(Double(e.scrollingDeltaX) * k, Double(e.scrollingDeltaY) * k) }
        else { driver.orbit.scrolled(Double(e.scrollingDeltaY) * 8 * k, 0) }
    }
    override func magnify(with e: NSEvent) { driver.orbit.magnified(Double(e.magnification)) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The pointer over the preview away from the lid: turning arrows (a drag there turns the MacBook round).
enum Cursors {
    static let turn: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        let img = NSImage(size: size, flipped: false) { r in
            guard let sym = NSImage(systemSymbolName: "rotate.3d", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)) else { return false }
            let s = sym.size, at = NSRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height)
            // a white mark with a dark rim, as the system's own cursors are drawn
            func tinted(_ c: NSColor) -> NSImage { NSImage(size: s, flipped: false) { b in sym.draw(in: b); c.set(); b.fill(using: .sourceAtop); return true } }
            let rim = tinted(.black), body = tinted(.white)
            for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1), (-0.7, -0.7), (0.7, 0.7), (-0.7, 0.7), (0.7, -0.7)] { rim.draw(in: at.offsetBy(dx: dx, dy: dy)) }
            body.draw(in: at)
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 12, y: 12))
    }()
}

/// The preview in SwiftUI. In the checks' shots (`still`), a picture of the scene at one angle instead of the live view.
struct MacBookView: NSViewRepresentable {
    let driver: PreviewDriver
    var still: CGImage? = nil

    func makeNSView(context: Context) -> NSView {
        if let still {
            let v = StillView(frame: NSRect(origin: .zero, size: Scene.pointSize))
            v.image = still
            return v
        }
        return PreviewView(driver: driver)
    }
    func updateNSView(_ v: NSView, context: Context) {}

    /// (shots) draws its picture in draw(_:), which cacheDisplay captures.
    final class StillView: NSView {
        var image: CGImage?
        override func draw(_ r: NSRect) {
            guard let image, let c = NSGraphicsContext.current?.cgContext else { return }
            c.interpolationQuality = .high
            c.draw(image, in: bounds)
        }
    }
}
