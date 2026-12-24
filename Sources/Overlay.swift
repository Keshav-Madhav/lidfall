import AppKit
import IOKit.ps
import Metal
import QuartzCore

/// The frame rate of a fold, decided when it begins (no polling): the display's own on power, 60 on battery or in Low
/// Power Mode, 30 when the Mac runs hot. "60 Hz" in Smoothness caps it at 60.
enum Pace {
    static var onPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return type == kIOPMACPowerKey
    }

    static func rate(_ screen: NSScreen, matchDisplay: Bool) -> Int {
        let top = max(60, screen.maximumFramesPerSecond)
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return 30
        default: break
        }
        if !matchDisplay || !onPower || ProcessInfo.processInfo.isLowPowerModeEnabled { return min(60, top) }
        return top
    }
}

/// One fold on screen: a borderless panel over the whole built-in display (above the menu bar, on every Space, never
/// taking the mouse or a key), a bare CAMetalLayer with two drawables, a display link, and the picture with its blur
/// chain. Made when a fold begins and released, all of it, when it ends. The display link pauses whenever nothing would
/// visibly change (a quarter of a pixel) and a reading or a new frame wakes it.
final class Show: NSObject {
    let effect: Effect
    let rate: Int
    /// The display's size in pixels, and what's drawn now: the display's size while the picture must match the desktop
    /// exactly, half once it's soft enough that half looks the same (a quarter of the pixels to draw, 12 MB of drawables
    /// instead of 47). Dusk, a smooth gradient, is always half.
    let native: CGSize
    private(set) var size: CGSize
    private let renderer: Renderer
    private let window: NSPanel
    private let layer: CAMetalLayer
    private var link: CADisplayLink?
    /// The fold's still (the display's own size, exact) and, live, the stream's newest frame (half size).
    private var still: Picture?
    private var live: Picture?
    /// Whether the live frame is drawn: once the picture is soft enough that half size looks the same.
    private var usingLive = false
    private var chain: MTLTexture?
    private var chainFor = 0
    private var shownFirst = false
    /// Frames the GPU hasn't finished, and their GPU times: written on Metal's completion thread, read on the main one
    /// (a lock, not a hop to the main queue: that was a second main-thread wake-up every frame).
    private let gpuLock = NSLock()
    private var inFlight = 0
    private var gpuTimes: [Double] = []
    /// The fold at a moment (Fold.visual), and the look.
    var visual: (Double) -> Visual = { _ in Visual() }
    var look = Look.current
    var onFirstFrame: () -> Void = {}

    struct Stats {
        var frames = 0, pictures = 0, firstFrameAt: Double?
        var gpu: [Double] = []
        /// (test copies) the process's peak footprint during the fold, and how much of it was graphics memory, MB
        var peak = 0.0, peakGraphics = 0.0, drawables = Set<IOSurfaceID>(), widths = Set<Int>()
    }
    private var _stats = Stats()
    var stats: Stats {
        gpuLock.lock()
        defer { gpuLock.unlock() }
        var s = _stats
        s.gpu = gpuTimes
        return s
    }
    let began = CACurrentMediaTime()

    init?(effect: Effect, renderer: Renderer, screen: NSScreen, native: CGSize, colorSpace: CGColorSpace?, rate: Int) {
        (self.effect, self.renderer, self.rate, self.native) = (effect, renderer, rate, native)
        size = effect.needsDesktop ? native : CGSize(width: native.width / 2, height: native.height / 2)
        // (a test copy's overlay, --check folds: the same window, far outside every display, never visible)
        let frame = Agent.testDraw ? NSRect(origin: NSPoint(x: -40000, y: -40000), size: screen.frame.size) : screen.frame
        let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.isOpaque = effect.needsDesktop
        w.backgroundColor = effect.needsDesktop ? .black : .clear
        w.sharingType = .none
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.alphaValue = 0
        let l = CAMetalLayer()
        l.device = renderer.device
        l.pixelFormat = Renderer.format
        l.framebufferOnly = true
        l.displaySyncEnabled = true
        l.presentsWithTransaction = false
        l.isOpaque = effect.needsDesktop
        l.contentsScale = screen.backingScaleFactor
        l.contentsGravity = .resize                   // (a half-size drawable fills the screen)
        l.magnificationFilter = .linear
        // the picture's own colour space, so WindowServer shows it exactly as the desktop it came from
        l.colorspace = colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)
        let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.layer = l                                   // (layer first: a layer-hosting view, which AppKit leaves alone)
        v.wantsLayer = true
        w.contentView = v
        // (after the layer is in its view: attaching it sets the drawable size from its bounds, which undid Dusk's half)
        l.drawableSize = size
        l.maximumDrawableCount = 2
        (window, layer) = (w, l)
        super.init()
        let dl = screen.displayLink(target: self, selector: #selector(tick(_:)))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(rate, 60)), maximum: Float(rate), preferred: Float(rate))
        dl.isPaused = true
        dl.add(to: .main, forMode: .common)
        link = dl
    }

    /// The window goes in front, still invisible: ScreenCaptureKit can then name it (to leave it out of a live
    /// capture), and the first frame makes it visible.
    func orderIn() { window.orderFrontRegardless() }

    /// The fold's still: the desktop as the fold began, at the display's own size.
    func setStill(_ p: Picture) {
        still = p
        _stats.pictures += 1
        wake()
    }

    /// The live stream's newest frame (the last one goes once the GPU is done with it, and the texture cache lets its
    /// buffer go back to the stream).
    func setLive(_ p: Picture) {
        live = p
        renderer.flush()
        _stats.pictures += 1
        if usingLive || still == nil { wake() }
    }

    func wake() { link?.isPaused = false }

    func close() {
        link?.invalidate()
        link = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        (still, live, chain) = (nil, nil, nil)
        renderer.flush()
    }

    @objc private func tick(_ dl: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard !effect.needsDesktop || still != nil || live != nil else { return }
        // the first frame is the desktop exactly (progress 0), so the window's arrival can't be seen
        var v = shownFirst ? visual(now) : Visual(rest: visual(now).rest)
        if !shownFirst { v.coverage = 1; v.moving = true }
        gpuLock.lock()
        let busy = inFlight > 0
        gpuLock.unlock()
        guard !busy else { return }                   // (one frame at a time: with one on the glass, two drawables are all it needs)
        if effect.needsDesktop {
            // how soft the picture is, in the display's own pixels, picks what to draw from and at what size
            let blur = Double(Uniforms.make(v, look: look, size: native, src: nil, levels: 1).blur)
            if live != nil {
                if !usingLive && (blur >= 1.5 || v.progress >= 0.1) { usingLive = true }
                else if usingLive && blur < 0.8 && v.progress < 0.05 && still != nil { usingLive = false }
            }
            let half = size.width < native.width
            let wantHalf = half ? !(blur < 1 && v.progress < 0.05) : (blur >= 3 || v.progress >= 0.15)
            if wantHalf != half { size = wantHalf ? CGSize(width: native.width / 2, height: native.height / 2) : native }
            if wantHalf && usingLive { still = nil }  // (live, and soft: the full-size still has nothing left to give)
        }
        // (AppKit sets the layer's drawable size from its bounds when the window comes in: say it again)
        if layer.drawableSize != size { layer.drawableSize = size }
        guard let drawable = layer.nextDrawable(), let b = renderer.queue.makeCommandBuffer() else { return }
        let picture = usingLive || still == nil ? live : still
        let src = picture?.texture
        let u = Uniforms.make(v, look: look, size: size, src: picture?.size, levels: chain?.mipmapLevelCount ?? 1)
        // the blur chain: built on the GPU from each new picture, once something isn't exact (never on the CPU); made
        // once per fold at half the display's size, whatever size the picture is
        if let src, u.exact == 0, chainFor != picture?.serial {
            if chain == nil { chain = renderer.makeChain(width: Int(native.width), height: Int(native.height)) }
            if let chain { renderer.buildChain(from: src, into: chain, b) }
            chainFor = picture?.serial ?? 0
        }
        var u2 = u
        u2.levels = Float(chain?.mipmapLevelCount ?? 1)
        renderer.encode(effect, u2, src: src, chain: chain, into: drawable.texture, b)
        if !shownFirst {
            // visible only once the exact frame is on the glass, so nothing (not even black) shows before it
            drawable.addPresentedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.window.alphaValue = 1
                    self._stats.firstFrameAt = CACurrentMediaTime()
                    self.onFirstFrame()
                }
            }
        }
        b.present(drawable)
        gpuLock.lock()
        inFlight += 1
        gpuLock.unlock()
        b.addCompletedHandler { [weak self] cb in
            guard let self else { return }
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            self.gpuLock.lock()
            self.inFlight -= 1
            if self.gpuTimes.count < 4000 { self.gpuTimes.append(ms) }
            self.gpuLock.unlock()
        }
        b.commit()
        _stats.frames += 1
        if Addon.isTestCopy { measure(drawable) }
        if shownFirst && _stats.firstFrameAt != nil { window.alphaValue = v.coverage }
        shownFirst = true
        if !v.moving { dl.isPaused = true }           // nothing left to change: no more frames until something does
    }

    /// (test copies) the process's own footprint and graphics memory, for --check folds.
    private func measure(_ d: CAMetalDrawable) {
        if let s = d.texture.iosurface { _stats.drawables.insert(IOSurfaceGetID(s)) }
        _stats.widths.insert(d.texture.width)
        var vm = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        guard kr == KERN_SUCCESS else { return }
        let mb = Double(vm.phys_footprint) / 1_048_576
        if mb > _stats.peak { (_stats.peak, _stats.peakGraphics) = (mb, Double(vm.ledger_tag_graphics_footprint) / 1_048_576) }
    }
}
