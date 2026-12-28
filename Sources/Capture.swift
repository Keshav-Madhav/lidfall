import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// The built-in display: only it has a lid, and only while it's on and shows its own picture.
enum BuiltIn {
    /// Its display id while it's active and not mirroring or mirrored; nil otherwise (lid shut with an external display,
    /// mirroring, an iMac).
    static var displayID: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return nil }
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsInMirrorSet($0) == 0 && CGDisplayIsAsleep($0) == 0 }
    }

    /// Screen Recording is granted (asks nothing).
    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    /// The display's own size in pixels.
    static func pixels(_ id: CGDirectDisplayID) -> CGSize {
        guard let m = CGDisplayCopyDisplayMode(id) else { return CGSize(width: CGDisplayPixelsWide(id), height: CGDisplayPixelsHigh(id)) }
        return CGSize(width: m.pixelWidth, height: m.pixelHeight)
    }
}

/// One captured picture, kept alive for as long as Metal reads it: the sample buffer owns the IOSurface, the
/// CVMetalTexture owns the texture made over it (no pixel is copied).
final class Picture {
    let sample: CMSampleBuffer
    let texture: MTLTexture
    let keep: CVMetalTexture
    let colorSpace: CGColorSpace?
    var size: CGSize { CGSize(width: texture.width, height: texture.height) }
    let serial: Int
    private static var made = 0

    init?(_ sample: CMSampleBuffer, renderer: Renderer) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample), let (t, keep) = renderer.texture(pixels) else { return nil }
        (self.sample, texture, self.keep) = (sample, t, keep)
        colorSpace = CVImageBufferGetColorSpace(pixels)?.takeUnretainedValue()
        Picture.made += 1
        serial = Picture.made
    }
}

/// Where a fold's pictures come from: ScreenCaptureKit (Capture), or, for a test copy that draws off screen
/// (`-testPictures synthetic`), a pretend stream that hands out frames from a pixel-buffer pool the way
/// ScreenCaptureKit does, so the checks see the same memory behaviour without Screen Recording.
protocol PictureSource: AnyObject {
    var onFrame: (CMSampleBuffer) -> Void { get set }
    var onStop: (Error?) -> Void { get set }
    var running: Bool { get }
    var excludesApp: Bool { get }
    func stop()
}

/// Pictures of the built-in display. Two ways, as the Desktop setting says:
/// - Still frame (lighter): one picture as the fold starts, at the display's own size, taken before the overlay exists,
///   so nothing has to be left out and no stream runs at all.
/// - Live (the default): the same still first (the overlay's first frame is the desktop exactly), then a
///   ScreenCaptureKit stream at half size, only while folding and for a moment after the lid rests: BGRA, no cursor, the
///   least queue ScreenCaptureKit allows, at most 30 frames a second (liveRate), leaving Lidfall out. Its frames are
///   drawn once the picture is soft enough that half size looks the same. Frames come as IOSurfaces and go to Metal
///   without a copy.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, PictureSource {
    /// Each new frame, on the main thread.
    var onFrame: (CMSampleBuffer) -> Void = { _ in }
    var onStop: (Error?) -> Void = { _ in }
    private(set) var running = false
    /// It leaves out Lidfall as an app (not just one window), so a new overlay is left out too and it can be reused.
    private(set) var excludesApp = false
    private(set) var scale = 1.0
    private var stream: SCStream?
    private let display: SCDisplay
    private let native: CGSize
    private let queue = DispatchQueue(label: "app.lidfall.capture", qos: .userInteractive)
    private(set) var frames = 0
    /// The live stream's most frames a second. Its frames are only drawn once the picture is soft, and a video plays at
    /// 24 to 30 anyway; each frame costs WindowServer a composite of the desktop under the overlay, replayd a copy and the
    /// agent a new blur chain (most of a frame's GPU time). At 60 (until 2026-12-28) a busy desktop made every other
    /// frame at 120 Hz a chain frame: 1.5 ms median off screen under load, against 0.2 ms for the rest.
    static let liveRate = 30

    init(display: SCDisplay, native: CGSize) {
        (self.display, self.native) = (display, native)
    }

    /// The shareable content (only ever asked with Screen Recording granted: asking without it prompts).
    static func display(_ id: CGDirectDisplayID, done: @escaping (SCDisplay?, SCShareableContent?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            let d = content?.displays.first { $0.displayID == id }
            DispatchQueue.main.async { done(d, content) }
        }
    }

    private func configuration(scale: Double, fps: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = Int(native.width * scale) & ~1
        c.height = Int(native.height * scale) & ~1
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.displayP3
        c.showsCursor = false
        c.queueDepth = 3
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        // half size is the display's point size (a Retina display's pixels are two to a point): WindowServer composites
        // at that size directly, rather than at full size and then scaling the result down (.best), a quarter of the work
        c.captureResolution = scale <= 0.5 ? .nominal : .best
        return c
    }

    /// Starts the stream, leaving out these windows (or, better, Lidfall itself).
    func start(excluding app: SCRunningApplication?, windows: [SCWindow], scale: Double, fps: Int, done: @escaping (Error?) -> Void) {
        self.scale = scale
        excludesApp = app != nil
        let filter = app.map { SCContentFilter(display: display, excludingApplications: [$0], exceptingWindows: []) }
            ?? SCContentFilter(display: display, excludingWindows: windows)
        let s = SCStream(filter: filter, configuration: configuration(scale: scale, fps: fps), delegate: self)
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) } catch { return done(error) }
        stream = s
        s.startCapture { [weak self] error in
            DispatchQueue.main.async {
                self?.running = error == nil
                done(error)
            }
        }
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        running = false
        s.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, Capture.complete(sample) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running else { return }
            self.frames += 1
            self.onFrame(sample)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.running = false
            self?.onStop(error)
        }
    }

    /// A frame with new pixels (ScreenCaptureKit also sends "idle" ones, with none).
    static func complete(_ sample: CMSampleBuffer) -> Bool {
        guard let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = all.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    /// One picture, now: the Still frame mode. Taken before Lidfall's overlay exists, so nothing is left out.
    static func still(display: SCDisplay, native: CGSize, done: @escaping (CMSampleBuffer?) -> Void) {
        let c = SCStreamConfiguration()
        c.width = Int(native.width)
        c.height = Int(native.height)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.displayP3
        c.showsCursor = false
        c.captureResolution = .best
        SCScreenshotManager.captureSampleBuffer(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: c) { sample, _ in
            DispatchQueue.main.async { done(sample) }
        }
    }
}

/// A pretend stream for the checks: frames at `fps` from a CVPixelBufferPool of IOSurface-backed BGRA buffers at the
/// asked size, as ScreenCaptureKit's are. A buffer still in use (wrapped in a Metal texture, held by a picture) can't
/// be handed out again, so a leak of pictures or textures grows the pool exactly as it would grow ScreenCaptureKit's.
final class PretendCapture: PictureSource {
    var onFrame: (CMSampleBuffer) -> Void = { _ in }
    var onStop: (Error?) -> Void = { _ in }
    private(set) var running = false
    let excludesApp = true
    private let native: CGSize
    private var pool: CVPixelBufferPool?
    private var timer: DispatchSourceTimer?
    private var scale = 1.0
    private var format: CMVideoFormatDescription?
    /// Buffers the pool has made (its size, in effect): what a leak would grow.
    private(set) var made = Set<UnsafeMutableRawPointer>()

    init(native: CGSize) { self.native = native }

    func start(scale: Double, fps: Int) {
        running = true
        build(scale)
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.03, repeating: 1.0 / Double(max(1, fps)), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func build(_ s: Double, buffers: Int = 3) {
        scale = s
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferWidthKey as String: Int(native.width * s) & ~1, kCVPixelBufferHeightKey as String: Int(native.height * s) & ~1,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        pool = nil
        format = nil
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: buffers] as CFDictionary, attrs as CFDictionary, &pool)
    }

    private func tick() {
        guard running, let pool else { return }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return }
        if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() { made.insert(Unmanaged.passUnretained(s).toOpaque()) }
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        if format == nil { CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample { onFrame(sample) }
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
        pool = nil
    }

    /// One pretend still, from a pool of its own.
    static func still(native: CGSize) -> CMSampleBuffer? {
        let c = PretendCapture(native: native)
        var out: CMSampleBuffer?
        c.onFrame = { out = $0 }
        c.running = true
        c.build(1, buffers: 1)
        c.tick()
        c.stop()
        return out
    }
}
