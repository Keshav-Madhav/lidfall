import AppKit
import Metal
import QuartzCore
import SwiftUI

/// The picture on the preview MacBook's screen: your own wallpaper (the desktop picture's file, read as an image: no
/// permission needed) with a menu bar and a Dock over it; Lidfall's made-up desktop if there's none.
enum Wallpaper {
    static func desktop(_ w: Int, _ h: Int) -> CVPixelBuffer? {
        let screen = NSScreen.screens.first { s in ((s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value).map { CGDisplayIsBuiltin($0) != 0 } ?? false } ?? NSScreen.main
        guard !UserDefaults.standard.bool(forKey: "offscreen"), !CommandLine.arguments.contains("--check"), let url = screen.flatMap({ NSWorkspace.shared.desktopImageURL(for: $0) }),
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

    func angle(at t: Double) -> Double {
        switch mode {
        case .loop: return reduced ? LidMotion.stillAngle : LidMotion.loopAngle(t - loopFrom)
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
        switch mode {
        case .hold where t >= holdUntil: goBack(t)
        case .back where t - backFrom.time >= 0.8: (mode, loopFrom) = (.loop, t)
        case .follow where t - lidMoved > 2.5: goBack(t)
        default: break
        }
    }

    private func goBack(_ t: Double) { backFrom = (angle(at: t), t); mode = .back }

    func dragBegan(_ t: Double) { dragFrom = angle(at: t); dragAngle = dragFrom; mode = .drag }
    /// `dy`: points dragged down since the drag began; down closes the lid (about 200 points from open to shut).
    func dragged(_ dy: Double) { dragAngle = min(LidMotion.top + 8, max(2, dragFrom - dy * (LidMotion.top - LidMotion.bottom) / 200)) }
    func dragEnded(_ t: Double) { mode = .hold; holdUntil = t + 1.4 }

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

/// Draws the preview MacBook into a CAMetalLayer on display ticks, only while the window can be seen and something
/// changed (the lid moved, or the effect or its settings). The Scene is made off the main thread when the window opens,
/// and its first frame drawn there too; until it's ready the card is simply empty and then fades in (no spinner).
final class PreviewDriver: ObservableObject {
    let motion = LidMotion()
    /// What the readout shows (whole degrees: it changes a few times a second, not 60).
    @Published private(set) var shownAngle = Int(LidMotion.top)
    @Published private(set) var ready = false
    var effect = Effect.card { didSet { dirty = true } }
    var start = 90.0 { didSet { dirty = true } }
    var look = Look() { didSet { dirty = true } }
    private(set) var scene: Scene?
    private var renderer: Renderer?
    private var dirty = true
    private var lastDrawn: (Double, Effect, Double)?
    weak var view: PreviewView?
    private let queue = DispatchQueue(label: "app.lidfall.scene", qos: .userInitiated)
    private var making = false
    /// (the checks) each frame's command buffer, before it's committed
    var onFrame: ((MTLCommandBuffer) -> Void)?

    /// The display's scale (1 or 2): the scene is drawn at it, so its edges are a pixel wide on either.
    private(set) var scale: CGFloat = 2

    /// Makes the scene, off the main thread, at `scale` (and again when the window moves to a display of another scale).
    func make(scale: CGFloat? = nil) {
        if let scale, scale != self.scale { self.scale = scale; if scene != nil { scene = nil; ready = false } }
        guard scene == nil, !making else { return }
        making = true
        let k = self.scale
        queue.async { [weak self] in
            let size = CGSize(width: Scene.pointSize.width * k, height: Scene.pointSize.height * k)
            let r = try? Renderer()
            let (dw, dh) = Scene.screenPixels(size)
            let s = r.flatMap { r in Wallpaper.desktop(dw, dh).flatMap { try? Scene(renderer: r, size: size, desktop: $0) } }
            s?.warm()
            DispatchQueue.main.async {
                guard let self else { return }
                Addon.log(s != nil ? "[preview] scene ready" : "[preview] the scene couldn't be made (renderer \(r != nil ? "made" : "missing"))")
                self.making = false
                if k != self.scale { return self.make() }                // (the window changed displays meanwhile)
                (self.renderer, self.scene) = (r, s)
                self.ready = s != nil
                self.dirty = true
                self.view?.sceneReady()
            }
        }
    }

    /// One tick: draws if the lid or anything else changed.
    func tick(_ layer: CAMetalLayer, now t: Double) {
        motion.step(t)
        let a = motion.angle(at: t)
        if Int(a.rounded()) != shownAngle { shownAngle = Int(a.rounded()) }
        guard let scene, let r = renderer else { return }
        if !dirty, let l = lastDrawn, abs(l.0 - a) < 0.02, l.1 == effect, l.2 == start { return }
        guard let d = layer.nextDrawable(), let b = r.queue.makeCommandBuffer() else { return }
        scene.draw(angle: a, effect: effect, start: start, look: look, into: d.texture, b)
        onFrame?(b)
        b.present(d)
        b.commit()
        lastDrawn = (a, effect, start)
        dirty = false
    }

    func stop() { (scene, renderer) = (nil, nil) }
}

/// The view the preview draws into: a CAMetalLayer, with a display link that runs only while the window is on screen
/// and not hidden behind others.
final class PreviewView: NSView {
    let driver: PreviewDriver
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var dragY: CGFloat?

    init(driver: PreviewDriver) {
        self.driver = driver
        super.init(frame: NSRect(origin: .zero, size: Scene.pointSize))
        metal.pixelFormat = Scene.format
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 2
        metal.colorspace = Paint.srgb
        metal.contentsScale = driver.scale
        metal.opacity = 0
        layer = metal
        wantsLayer = true
        driver.view = self
        if driver.ready { sceneReady() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func sceneReady() {
        guard let s = driver.scene else { return }
        metal.device = MTLCreateSystemDefaultDevice()
        metal.contentsScale = driver.scale
        metal.drawableSize = s.size
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (0, 1, 0.3)
        metal.add(fade, forKey: "in")
        metal.opacity = 1
        driver.tick(metal, now: CACurrentMediaTime())          // (one frame now, seen or not: never an empty stage)
        startLink()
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
        link?.isPaused = !(window?.occlusionState.contains(.visible) ?? false) || (window?.isMiniaturized ?? true)
    }

    @objc private func tick(_ l: CADisplayLink) {
        if metal.drawableSize.width < 1, let s = driver.scene { metal.drawableSize = s.size }
        driver.tick(metal, now: CACurrentMediaTime())
    }

    // the lid follows a drag: down closes it, up opens it, by any amount
    override func mouseDown(with e: NSEvent) {
        dragY = convert(e.locationInWindow, from: nil).y
        driver.motion.dragBegan(CACurrentMediaTime())
        NSCursor.closedHand.push()
    }
    override func mouseDragged(with e: NSEvent) {
        guard let y0 = dragY else { return }
        driver.motion.dragged(Double(convert(e.locationInWindow, from: nil).y - y0))
    }
    override func mouseUp(with e: NSEvent) {
        dragY = nil
        driver.motion.dragEnded(CACurrentMediaTime())
        NSCursor.pop()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
