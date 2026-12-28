import CoreText
import CoreVideo
import Foundation
import ImageIO

/// A made-up desktop for the checks, the panel's effect tiles, the catalogue preview and the site: a blue-hour wallpaper,
/// a menu bar, two windows of text and a Dock. Drawn into an IOSurface-backed pixel buffer, as a captured frame is, so
/// what draws it goes through the same zero-copy path as the real thing. Nothing in it is anyone's real desktop.
enum Desktop {
    static func pixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        return pb
    }

    /// The made-up desktop at this size.
    static func make(width: Int, height: Int) -> CVPixelBuffer? {
        guard let pb = pixelBuffer(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        draw(c, CGSize(width: width, height: height))
        return pb
    }

    /// Noise in every pixel (opaque), to prove a copy is exact: any filtering at all would change it.
    static func noise(width: Int, height: Int, seed: UInt64 = 7) -> CVPixelBuffer? {
        guard let pb = pixelBuffer(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let row = CVPixelBufferGetBytesPerRow(pb), base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        var x = seed
        for y in 0..<height {
            let line = base + y * row
            for i in 0..<width {
                x ^= x << 13; x ^= x >> 7; x ^= x << 17
                line[i * 4] = UInt8(truncatingIfNeeded: x); line[i * 4 + 1] = UInt8(truncatingIfNeeded: x >> 8)
                line[i * 4 + 2] = UInt8(truncatingIfNeeded: x >> 16); line[i * 4 + 3] = 255
            }
        }
        return pb
    }

    static func draw(_ c: CGContext, _ size: CGSize) {
        let w = size.width, h = size.height, s = h / 982            // points to pixels, a 14-inch display at 2x
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        func col(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
        // the wallpaper: blue hour over a far ridge
        let sky = CGGradient(colorsSpace: space, colors: [col(0.05, 0.08, 0.25), col(0.14, 0.21, 0.5), col(0.37, 0.47, 0.84), col(0.79, 0.84, 1.0)] as CFArray,
                             locations: [0, 0.45, 0.8, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.28), options: [.drawsAfterEndLocation])
        c.setFillColor(col(0.93, 0.95, 1.0, 0.95))
        c.fillEllipse(in: CGRect(x: w * 0.74, y: h * 0.72, width: 46 * s, height: 46 * s))
        c.setFillColor(col(0.06, 0.08, 0.2))
        let ridge = CGMutablePath()
        ridge.move(to: CGPoint(x: 0, y: h * 0.3))
        var x = 0.0
        func ridgeY(_ x: Double) -> Double { h * (0.26 + 0.05 * sin(x / w * 7.3) + 0.025 * sin(x / w * 23)) }
        while x < w { ridge.addLine(to: CGPoint(x: x, y: ridgeY(x))); x += w / 80 }
        // (to the very edge: the steps add up to a hair under the width, which left a sliver of sky down the right side)
        ridge.addLine(to: CGPoint(x: w, y: ridgeY(w)))
        ridge.addLine(to: CGPoint(x: w, y: 0)); ridge.addLine(to: CGPoint(x: 0, y: 0)); ridge.closeSubpath()
        c.addPath(ridge); c.fillPath()
        for i in 0..<60 {                                           // a few stars
            let fx = Double((i * 7919) % 997) / 997, fy = Double((i * 104729) % 991) / 991
            c.setFillColor(col(0.9, 0.93, 1, 0.35 + 0.5 * fx))
            c.fillEllipse(in: CGRect(x: fx * w, y: h * (0.6 + 0.38 * fy), width: 2.2 * s * (0.5 + fy), height: 2.2 * s * (0.5 + fy)))
        }
        // the menu bar, as tall as a 14-inch display's (33 points: the notch is 32), with Lidfall's icon among the status
        // items, as it sits there while Lidfall runs
        let bar = 33 * s, mid = h - bar / 2
        c.setFillColor(col(0.05, 0.07, 0.18, 0.55))
        c.fill(CGRect(x: 0, y: h - bar, width: w, height: bar))
        text(c, "File   Edit   View   Window", at: CGPoint(x: 42 * s, y: mid - 4.5 * s), size: 13 * s, color: col(1, 1, 1, 0.92), bold: false)
        text(c, "Fri 9:41", at: CGPoint(x: w - 80 * s, y: mid - 4.5 * s), size: 13 * s, color: col(1, 1, 1, 0.92), bold: false)
        glyph(c, CGPoint(x: w - 118 * s, y: mid + 9 * s), s: s, color: col(1, 1, 1, 0.92))
        // a light window of writing
        window(c, CGRect(x: 120 * s, y: h * 0.36, width: 620 * s, height: 430 * s), dark: false, s: s, col: col)
        let lines = ["The tide comes in at seven.", "Bring the lantern and the long rope,", "and leave the gate on the latch.",
                     "We walk the shore until the light goes,", "then sit on the wall and watch the boats", "come home one by one."]
        for (i, l) in lines.enumerated() {
            text(c, l, at: CGPoint(x: 152 * s, y: h * 0.36 + 430 * s - 78 * s - Double(i) * 34 * s), size: 19 * s, color: col(0.12, 0.13, 0.18), bold: i == 0)
        }
        // a dark window with a list
        window(c, CGRect(x: 820 * s, y: h * 0.2, width: 560 * s, height: 360 * s), dark: true, s: s, col: col)
        for i in 0..<7 {
            let y = h * 0.2 + 360 * s - 70 * s - Double(i) * 38 * s
            c.setFillColor([col(0.42, 0.55, 1), col(0.39, 0.82, 0.73), col(0.98, 0.66, 0.38)][i % 3])
            c.fillEllipse(in: CGRect(x: 850 * s, y: y - 4 * s, width: 12 * s, height: 12 * s))
            text(c, ["harbour.swift", "lantern.metal", "tides.json", "rope.txt", "gate.md", "shore.png", "boats.csv"][i], at: CGPoint(x: 876 * s, y: y - 2 * s),
                 size: 16 * s, color: col(0.86, 0.88, 0.95), bold: false)
            c.setFillColor(col(1, 1, 1, 0.08))
            c.fill(CGRect(x: 1150 * s, y: y - 1 * s, width: (120 + Double((i * 37) % 90)) * s, height: 8 * s))
        }
        // the Dock
        let dock = CGRect(x: w / 2 - 260 * s, y: 8 * s, width: 520 * s, height: 64 * s)
        c.setFillColor(col(0.85, 0.88, 1, 0.22))
        c.addPath(CGPath(roundedRect: dock, cornerWidth: 18 * s, cornerHeight: 18 * s, transform: nil)); c.fillPath()
        let tints = [(0.35, 0.55, 1.0), (0.99, 0.62, 0.3), (0.36, 0.82, 0.55), (0.93, 0.36, 0.42), (0.62, 0.46, 0.98), (0.98, 0.84, 0.3), (0.3, 0.75, 0.9)]
        for (i, t) in tints.enumerated() {
            let r = CGRect(x: dock.minX + 18 * s + Double(i) * 70 * s, y: dock.minY + 8 * s, width: 48 * s, height: 48 * s)
            c.setFillColor(col(t.0, t.1, t.2))
            c.addPath(CGPath(roundedRect: r, cornerWidth: 11 * s, cornerHeight: 11 * s, transform: nil)); c.fillPath()
        }
    }

    private static func window(_ c: CGContext, _ r: CGRect, dark: Bool, s: Double, col: (Double, Double, Double, Double) -> CGColor) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 40 * s, color: col(0, 0, 0.05, 0.45))
        c.setFillColor(dark ? col(0.11, 0.12, 0.17, 1) : col(0.97, 0.97, 0.99, 1))
        c.addPath(CGPath(roundedRect: r, cornerWidth: 12 * s, cornerHeight: 12 * s, transform: nil)); c.fillPath()
        c.restoreGState()
        c.setFillColor(dark ? col(0.17, 0.18, 0.25, 1) : col(0.88, 0.89, 0.93, 1))
        c.fill(CGRect(x: r.minX, y: r.maxY - 36 * s, width: r.width, height: 24 * s))
        c.addPath(CGPath(roundedRect: CGRect(x: r.minX, y: r.maxY - 36 * s, width: r.width, height: 36 * s), cornerWidth: 12 * s, cornerHeight: 12 * s, transform: nil))
        c.fillPath()
        for (i, t) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.78, 0.25)].enumerated() {
            c.setFillColor(col(t.0, t.1, t.2, 1))
            c.fillEllipse(in: CGRect(x: r.minX + (14 + Double(i) * 20) * s, y: r.maxY - 24 * s, width: 12 * s, height: 12 * s))
        }
    }

    /// Lidfall's menu-bar icon (Glyph's drawing, 18 points square) with its top left corner at `p`.
    private static func glyph(_ c: CGContext, _ p: CGPoint, s: Double, color: CGColor) {
        func q(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: p.x + x * s, y: p.y - y * s) }
        c.saveGState()
        c.setStrokeColor(color); c.setFillColor(color)
        c.setLineWidth(1.5 * s); c.setLineJoin(.round); c.setLineCap(.round)
        c.addLines(between: [q(7.6, 3.6), q(3.4, 3.6), q(4.6, 11.4), q(13.4, 11.4), q(14.6, 3.6), q(10.4, 3.6)]); c.strokePath()
        c.addLines(between: [q(1.9, 14.2), q(16.1, 14.2)]); c.strokePath()
        c.addPath(CGPath(roundedRect: CGRect(x: p.x + 7.6 * s, y: p.y - 5.15 * s, width: 2.8 * s, height: 2.3 * s), cornerWidth: 0.9 * s, cornerHeight: 0.9 * s, transform: nil))
        c.fillPath()
        c.restoreGState()
    }

    private static func text(_ c: CGContext, _ s: String, at p: CGPoint, size: Double, color: CGColor, bold: Bool) {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        c.textPosition = p
        CTLineDraw(line, c)
    }

    /// BGRA bytes (premultiplied, Display P3) as a PNG or JPEG file.
    static func write(_ bytes: [UInt8], width: Int, height: Int, to path: String, jpeg: Double? = nil, opaque: Bool = true) throws {
        var px = bytes
        let info = CGBitmapInfo.byteOrder32Little.rawValue | (opaque ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
        guard let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info), let image = ctx.makeImage() else { throw Failure("can't make \(path)") }
        try write(image, to: path, jpeg: jpeg)
    }

    static func write(_ image: CGImage, to path: String, jpeg: Double? = nil) throws {
        let type = (jpeg != nil ? "public.jpeg" : "public.png") as CFString
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type, 1, nil) else { throw Failure("can't write \(path)") }
        CGImageDestinationAddImage(d, image, jpeg.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
        guard CGImageDestinationFinalize(d) else { throw Failure("can't write \(path)") }
    }
}
