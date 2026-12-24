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

/// Pictures of the built-in display. Two ways, as the Desktop setting says:
/// - Live (the default): a ScreenCaptureKit stream, only while folding and for about a second after the lid rests. It
///   asks only for the size the effect needs (full size while it must match the desktop exactly, half once it's soft),
///   BGRA, no cursor, the least queue ScreenCaptureKit allows, at the overlay's frame rate, and leaves Lidfall's own
///   overlay out. Frames come as IOSurfaces and go to Metal without a copy.
/// - Still frame (lighter): one picture as the fold starts, taken before the overlay exists, so nothing has to be left
///   out and no stream runs at all.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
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
        c.captureResolution = .best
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

    /// Full size or half: what the effect needs now. A change goes to the running stream.
    func resize(_ scale: Double, fps: Int) {
        guard running, scale != self.scale, let s = stream else { return }
        self.scale = scale
        s.updateConfiguration(configuration(scale: scale, fps: fps)) { _ in }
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
