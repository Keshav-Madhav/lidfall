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
    let size: CGSize
    let rate: Int
    private let renderer: Renderer
    private let window: NSPanel
    private let layer: CAMetalLayer
    private var link: CADisplayLink?
    private(set) var picture: Picture?
    private var chain: MTLTexture?
    private var chainFor = 0
    private var shownFirst = false
    private var inFlight = 0
    /// The fold at a moment (Fold.visual), and the look.
    var visual: (Double) -> Visual = { _ in Visual() }
    var look = Look.current
    /// After each frame, with what it drew (the agent picks the capture's size from it).
    var drew: (Visual, Uniforms) -> Void = { _, _ in }
    var onFirstFrame: () -> Void = {}

    struct Stats { var frames = 0, pictures = 0, gpu: [Double] = [], firstFrameAt: Double? }
    private(set) var stats = Stats()
    let began = CACurrentMediaTime()

    init?(effect: Effect, renderer: Renderer, screen: NSScreen, native: CGSize, colorSpace: CGColorSpace?, rate: Int) {
        (self.effect, self.renderer, self.rate) = (effect, renderer, rate)
        // Dusk draws a smooth gradient over the desktop: half the pixels look the same and cost a quarter
        size = effect.needsDesktop ? native : CGSize(width: native.width / 2, height: native.height / 2)
        let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        l.maximumDrawableCount = 2
        l.displaySyncEnabled = true
        l.presentsWithTransaction = false
        l.isOpaque = effect.needsDesktop
        l.drawableSize = size
        l.contentsScale = screen.backingScaleFactor
        // the picture's own colour space, so WindowServer shows it exactly as the desktop it came from
        l.colorspace = colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)
        let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.wantsLayer = true
        v.layer = l
        w.contentView = v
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

    /// A new picture of the desktop.
    func setPicture(_ p: Picture) {
        picture = p
        stats.pictures += 1
        wake()
    }

    func wake() { link?.isPaused = false }

    func close() {
        link?.invalidate()
        link = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        (picture, chain) = (nil, nil)
    }

    @objc private func tick(_ dl: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard !effect.needsDesktop || picture != nil else { return }
        // the first frame is the desktop exactly (progress 0), so the window's arrival can't be seen
        var v = shownFirst ? visual(now) : Visual(rest: visual(now).rest)
        if !shownFirst { v.coverage = 1; v.moving = true }
        guard inFlight < 2, let drawable = layer.nextDrawable(), let b = renderer.queue.makeCommandBuffer() else { return }
        let src = picture?.texture
        let u = Uniforms.make(v, look: look, size: size, src: picture?.size, levels: chain?.mipmapLevelCount ?? 1)
        // the blur chain: built on the GPU from each new picture, once something isn't exact (never on the CPU)
        if let src, u.exact == 0, chainFor != picture?.serial {
            if chain == nil || chain!.width != max(1, src.width / 2) || chain!.height != max(1, src.height / 2) {
                chain = renderer.makeChain(width: src.width, height: src.height)
            }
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
                    self.stats.firstFrameAt = CACurrentMediaTime()
                    self.onFirstFrame()
                }
            }
        }
        b.present(drawable)
        inFlight += 1
        b.addCompletedHandler { [weak self] cb in
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight -= 1
                if self.stats.gpu.count < 4000 { self.stats.gpu.append(ms) }
            }
        }
        b.commit()
        stats.frames += 1
        if shownFirst && stats.firstFrameAt != nil { window.alphaValue = v.coverage }
        shownFirst = true
        drew(v, u2)
        if !v.moving { dl.isPaused = true }           // nothing left to change: no more frames until something does
    }
}
