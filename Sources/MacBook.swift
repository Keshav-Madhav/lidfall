import AppKit
import CoreImage

/// A MacBook drawn in three-quarter view, its lid at any angle and its screen showing any picture: the panel's preview.
/// A 14-inch MacBook Pro's proportions (312.6 × 221.2 mm; the base about 10 mm thick and the lid 5 mm; 3.5 mm bezels,
/// a 30 × 6 mm notch and a slightly deeper chin), in Midnight aluminium, with a true perspective camera. The flat faces
/// (the screen and the keyboard deck) are drawn as pictures and put on their quads with Core Image's perspective
/// transform, which is exact for a plane.
enum MacBook {
    // in widths: 1 is the MacBook's width
    static let width = 1.0, depth = 0.708, baseT = 0.033, lidT = 0.016, lidH = 0.700
    static let corner = 0.032, hingeIn = 0.022

    struct V3 { var x, y, z: Double }

    struct Camera {
        let eye: V3, right: V3, up: V3, fwd: V3
        let scale: Double, center: CGPoint
        init(eye: V3, target: V3, scale: Double, center: CGPoint) {
            self.eye = eye
            fwd = MacBook.norm(MacBook.sub(target, eye))
            right = MacBook.norm(MacBook.cross(fwd, V3(x: 0, y: 1, z: 0)))
            up = MacBook.cross(right, fwd)
            (self.scale, self.center) = (scale, center)
        }
        func p(_ q: V3) -> CGPoint {
            let d = MacBook.sub(q, eye), z = MacBook.dot(d, fwd)
            return CGPoint(x: center.x + scale * MacBook.dot(d, right) / z, y: center.y + scale * MacBook.dot(d, up) / z)
        }
        /// The panel's view: from the front left, a little above, as you'd look at a MacBook on a table.
        static func panel(_ size: CGSize) -> Camera {
            Camera(eye: V3(x: -2.71, y: 3.93, z: 4.95), target: V3(x: 0.03, y: 0.16, z: -0.05), scale: Double(size.width) * 2.95,
                   center: CGPoint(x: size.width * 0.46, y: size.height * 0.36))
        }
        /// The settings window's view: lower than the panel's, nearer eye level with the screen, so the effect playing on
        /// it reads at any angle, and the MacBook fills more of the picture. (`-cameraEye " x,y,z"` tries another eye: the space keeps a minus from reading as a flag.)
        static func window(_ size: CGSize) -> Camera {
            var eye = V3(x: -2.35, y: 2.55, z: 5.35)
            if let s = UserDefaults.standard.string(forKey: "cameraEye")?.split(separator: ",").compactMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), s.count == 3 { eye = V3(x: s[0], y: s[1], z: s[2]) }
            return Camera(eye: eye, target: V3(x: 0.02, y: 0.2, z: -0.06), scale: Double(size.width) * 3.25,
                          center: CGPoint(x: size.width * 0.5, y: size.height * 0.44))
        }
    }

    static func add(_ a: V3, _ b: V3) -> V3 { V3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func sub(_ a: V3, _ b: V3) -> V3 { V3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    static func mul(_ a: V3, _ s: Double) -> V3 { V3(x: a.x * s, y: a.y * s, z: a.z * s) }
    static func dot(_ a: V3, _ b: V3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    static func cross(_ a: V3, _ b: V3) -> V3 { V3(x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x) }
    static func norm(_ a: V3) -> V3 { mul(a, 1 / dot(a, a).squareRoot()) }

    // Midnight aluminium
    static let space = CGColorSpace(name: CGColorSpace.displayP3)!
    static func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
    }
    static let aluTop = col(0x2a3142), aluFace = col(0x212736), aluFront = col(0x1a1f2c), aluShade = col(0x161a24), aluLit = col(0x4a5570), glass = col(0x050608)

    static func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil) }
    static func lin(_ c: CGContext, _ stops: [(CGFloat, CGColor)], _ a: CGPoint, _ b: CGPoint) {
        let g = CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
        c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    static func image(_ w: Int, _ h: Int, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(c, CGFloat(w), CGFloat(h))
        return c.makeImage()!
    }

    /// The lid's face: black glass to its rounded edge, 3.5 mm bezels, the screen with rounded top corners, the notch.
    static func face(_ screen: CGImage, px: Int = 1200) -> CGImage {
        image(px, Int(Double(px) * lidH)) { c, W, H in
            c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * 0.03)); c.setFillColor(glass); c.fillPath()
            let side = W * 0.0115, top = H * 0.017, chin = H * 0.05
            let s = CGRect(x: side, y: chin, width: W - 2 * side, height: H - top - chin)
            c.saveGState(); c.addPath(rr(s, W * 0.011)); c.clip(); c.interpolationQuality = .high; c.draw(screen, in: s); c.restoreGState()
            let nw = W * 0.1, nh = H * 0.028
            // (a shade lighter than the glass, so it stays when an effect turns the screen black: lost against it, it
            // came and went, to critics)
            c.addPath(rr(CGRect(x: W / 2 - nw / 2, y: s.maxY - nh, width: nw, height: nh + 6), nh * 0.45)); c.setFillColor(col(0x12151d)); c.fillPath()
            c.setFillColor(col(0x232a3a)); c.fillEllipse(in: CGRect(x: W / 2 - nh * 0.17, y: s.maxY - nh * 0.62, width: nh * 0.34, height: nh * 0.34))
            // a faint reflection across the glass
            c.saveGState(); c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * 0.03)); c.clip()
            lin(c, [(0, col(0xffffff, 0)), (0.58, col(0xffffff, 0)), (0.64, col(0xffffff, 0.06)), (0.8, col(0xffffff, 0))], CGPoint(x: 0, y: 0), CGPoint(x: W, y: H))
            c.restoreGState()
        }
    }

    /// The keyboard deck: aluminium, the black keyboard (a full-height function row, as on the 14-inch), speaker grilles
    /// either side, the large trackpad, the thumb scoop at the front edge.
    static let deck: CGImage = image(1200, Int(1200 * depth)) { c, W, H in
        c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * corner)); c.clip()
        lin(c, [(0, col(0x2c3343)), (1, col(0x222837))], CGPoint(x: 0, y: H), CGPoint(x: 0, y: 0))
        let kb = CGRect(x: W * 0.085, y: H * 0.45, width: W * 0.83, height: H * 0.44)
        c.addPath(rr(kb, W * 0.01)); c.setFillColor(col(0x040507)); c.fillPath()
        let gap = kb.width * 0.0055, rows = 6
        let rowH = (kb.height - gap * CGFloat(rows + 1)) / CGFloat(rows)
        let widths: [[CGFloat]] = [
            Array(repeating: 1, count: 14), [1] + Array(repeating: 1, count: 12) + [1.5], [1.5] + Array(repeating: 1, count: 12) + [1],
            [1.8] + Array(repeating: 1, count: 11) + [1.8], [2.3] + Array(repeating: 1, count: 10) + [2.4], [1, 1, 1, 1.25, 5.0, 1.25, 1, 3.1],
        ]
        for (r, row) in widths.enumerated() {
            let unit = (kb.width - gap * CGFloat(row.count + 1)) / row.reduce(0, +)
            var x = kb.minX + gap
            let y = kb.maxY - gap - CGFloat(r + 1) * rowH - CGFloat(r) * gap
            for (i, k) in row.enumerated() {
                let key = CGRect(x: x, y: y, width: unit * k, height: rowH)
                if r == 5 && i == row.count - 1 {                         // the arrows: an inverted T, two half-height keys in the middle
                    let a = (key.width - 2 * gap) / 3
                    for j in 0..<3 { c.addPath(rr(CGRect(x: key.minX + CGFloat(j) * (a + gap), y: key.minY, width: a, height: rowH / 2 - gap / 2), rowH * 0.1)) }
                    c.addPath(rr(CGRect(x: key.minX + a + gap, y: key.minY + rowH / 2 + gap / 2, width: a, height: rowH / 2 - gap / 2), rowH * 0.1))
                } else { c.addPath(rr(key, rowH * 0.14)) }
                c.setFillColor(col(0x0e1016)); c.fillPath()
                if r == 0 && i == row.count - 1 {                         // Touch ID
                    c.setStrokeColor(col(0x3a4255)); c.setLineWidth(1.5); c.strokeEllipse(in: key.insetBy(dx: key.width * 0.22, dy: key.height * 0.18))
                }
                x += unit * k + gap
            }
        }
        for sx in [W * 0.022, kb.maxX + W * 0.016] {
            for i in 0..<30 { for j in 0..<4 {
                c.setFillColor(col(0x191d28)); c.fillEllipse(in: CGRect(x: sx + CGFloat(j) * W * 0.0105, y: kb.minY + CGFloat(i) * kb.height / 30, width: W * 0.0045, height: W * 0.0045))
            } }
        }
        let tp = CGRect(x: W / 2 - W * 0.24, y: H * 0.045, width: W * 0.48, height: H * 0.435)
        c.addPath(rr(tp, W * 0.016)); c.setFillColor(col(0x272d3c)); c.fillPath()
        c.addPath(rr(tp.insetBy(dx: 1, dy: 1), W * 0.016)); c.setStrokeColor(col(0x4c566f, 0.7)); c.setLineWidth(1.6); c.strokePath()
        c.addPath(rr(CGRect(x: W / 2 - W * 0.055, y: -H * 0.012, width: W * 0.11, height: H * 0.04), H * 0.02)); c.setFillColor(col(0x161a24)); c.fillPath()
    }

    static func rounded(_ o: V3, _ a: V3, _ b: V3, la: Double, lb: Double, r: Double) -> [V3] {
        var pts: [V3] = []
        for (cx, cy, start) in [(la - r, lb - r, 0.0), (r, lb - r, 90), (r, r, 180), (la - r, r, 270)] {
            for k in 0...6 {
                let t = (start + Double(k) * 15) * .pi / 180
                pts.append(add(o, add(mul(a, cx + r * cos(t)), mul(b, cy + r * sin(t)))))
            }
        }
        return pts
    }
    static func path(_ pts: [CGPoint]) -> CGPath { let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath(); return p }

    static let ci = CIContext(options: [.workingColorSpace: space])
    static func warp(_ img: CGImage, _ c: CGContext, _ tl: CGPoint, _ tr: CGPoint, _ br: CGPoint, _ bl: CGPoint, _ size: CGSize) {
        guard let f = CIFilter(name: "CIPerspectiveTransform") else { return }
        f.setValue(CIImage(cgImage: img), forKey: kCIInputImageKey)
        f.setValue(CIVector(cgPoint: tl), forKey: "inputTopLeft"); f.setValue(CIVector(cgPoint: tr), forKey: "inputTopRight")
        f.setValue(CIVector(cgPoint: br), forKey: "inputBottomRight"); f.setValue(CIVector(cgPoint: bl), forKey: "inputBottomLeft")
        let e = CGRect(origin: .zero, size: size)
        if let out = f.outputImage, let cg = ci.createCGImage(out.cropped(to: e), from: e) { c.draw(cg, in: e) }
    }

    /// What never changes with the lid's angle: the shadow, the base and its deck (and, for the window's GPU-drawn scene,
    /// the hinge). Make it once per size and pass it to `draw`, so each frame costs one perspective warp (the lid's face).
    static func base(size: CGSize, cam: Camera, hinge: Bool = false) -> CGImage {
        let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        drawBase(c, size: size, cam: cam)
        if hinge { drawHinge(c, size: size, cam: cam) }
        return c.makeImage()!
    }

    /// The hinge: a dark cylinder along the back, between the base and the lid's lower edge.
    static func drawHinge(_ c: CGContext, size: CGSize, cam: Camera) {
        let X = V3(x: 1, y: 0, z: 0), w = width, axis = V3(x: -w / 2, y: baseT + 0.004, z: -depth / 2 + 0.006)
        let h0 = cam.p(add(axis, mul(X, 0.05))), h1 = cam.p(add(axis, mul(X, w - 0.05)))
        c.setStrokeColor(col(0x0b0d13)); c.setLineWidth(max(2, size.width * 0.016)); c.setLineCap(.round)
        c.move(to: h0); c.addLine(to: h1); c.strokePath()
        c.setStrokeColor(col(0x3a4253, 0.8)); c.setLineWidth(max(1, size.width * 0.003))
        c.move(to: CGPoint(x: h0.x, y: h0.y + size.width * 0.004)); c.addLine(to: CGPoint(x: h1.x, y: h1.y + size.width * 0.004)); c.strokePath()
    }

    /// The lid's glass for the GPU scene: black glass to its rounded edge, a see-through screen (the effect is drawn
    /// under it), the notch with its camera, and a faint reflection across it all.
    static func glass(px: Int = 1600) -> CGImage {
        image(px, Int(Double(px) * lidH)) { c, W, H in
            c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * 0.03)); c.setFillColor(glass); c.fillPath()
            let side = W * 0.0115, top = H * 0.017, chin = H * 0.05
            let s = CGRect(x: side, y: chin, width: W - 2 * side, height: H - top - chin)
            c.saveGState(); c.setBlendMode(.clear); c.addPath(rr(s, W * 0.011)); c.fillPath(); c.restoreGState()
            let nw = W * 0.1, nh = H * 0.028
            // (a shade lighter than the glass, so it stays when an effect turns the screen black: lost against it, it
            // came and went, to critics)
            c.addPath(rr(CGRect(x: W / 2 - nw / 2, y: s.maxY - nh, width: nw, height: nh + 6), nh * 0.45)); c.setFillColor(col(0x12151d)); c.fillPath()
            c.setFillColor(col(0x232a3a)); c.fillEllipse(in: CGRect(x: W / 2 - nh * 0.17, y: s.maxY - nh * 0.62, width: nh * 0.34, height: nh * 0.34))
            c.saveGState(); c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * 0.03)); c.clip()
            lin(c, [(0, col(0xffffff, 0)), (0.58, col(0xffffff, 0)), (0.64, col(0xffffff, 0.06)), (0.8, col(0xffffff, 0))], CGPoint(x: 0, y: 0), CGPoint(x: W, y: H))
            c.restoreGState()
        }
    }

    /// A panel of the lid (its aluminium shell, its back, its edge): a rounded rectangle shaded from its bottom edge
    /// (the hinge) to its top, in the lid's proportions.
    static func roundedPanel(colors: [CGColor], px: Int = 800) -> CGImage {
        image(px, Int(Double(px) * lidH)) { c, W, H in
            c.addPath(rr(CGRect(x: 0, y: 0, width: W, height: H), W * corner)); c.clip()
            lin(c, colors.enumerated().map { (CGFloat($0.offset) / CGFloat(max(1, colors.count - 1)), $0.element) }, CGPoint(x: 0, y: 0), CGPoint(x: 0, y: H))
        }
    }

    /// A soft round spot of light (white, fading to nothing), for the screen's glow on the keys.
    static func glowSpot(px: Int = 128) -> CGImage {
        image(px, px) { c, W, H in
            let g = CGGradient(colorsSpace: space, colors: [col(0xffffff, 1), col(0xffffff, 0)] as CFArray, locations: [0, 1])!
            c.drawRadialGradient(g, startCenter: CGPoint(x: W / 2, y: H), startRadius: 0, endCenter: CGPoint(x: W / 2, y: H), endRadius: W * 0.62, options: [])
        }
    }

    static func drawBase(_ c: CGContext, size: CGSize, cam: Camera) {
        let X = V3(x: 1, y: 0, z: 0), w = width, d = depth, back = -d / 2, front = d / 2
        func p(_ v: V3) -> CGPoint { cam.p(v) }
        // its shadow on the table
        let sh = rounded(V3(x: -w / 2 - 0.03, y: 0, z: front + 0.05), X, V3(x: 0, y: 0, z: -1), la: w + 0.06, lb: d + 0.06, r: 0.06).map(p)
        let shadow = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        shadow.addPath(path(sh)); shadow.setFillColor(col(0x000000, 0.75)); shadow.fillPath()
        let e = CGRect(origin: .zero, size: size)
        if let blurred = ci.createCGImage(CIImage(cgImage: shadow.makeImage()!).clampedToExtent().applyingGaussianBlur(sigma: size.width * 0.014).cropped(to: e), from: e) {
            c.draw(blurred, in: e)
        }
        // the base: its sides (rounded at the bottom: lit at the top edge, shaded below), then its top
        let bottom = rounded(V3(x: -w / 2, y: baseT * 0.1, z: front), X, V3(x: 0, y: 0, z: -1), la: w, lb: d, r: corner).map(p)
        let floor = rounded(V3(x: -w / 2 + 0.01, y: 0, z: front - 0.01), X, V3(x: 0, y: 0, z: -1), la: w - 0.02, lb: d - 0.02, r: corner).map(p)
        c.addPath(path(floor)); c.setFillColor(col(0x000000, 0.9)); c.fillPath()
        let top = rounded(V3(x: -w / 2, y: baseT, z: front), X, V3(x: 0, y: 0, z: -1), la: w, lb: d, r: corner).map(p)
        c.addPath(path(bottom)); c.setFillColor(aluFace); c.fillPath()
        // the front wall, a touch darker than the side
        let fw = [V3(x: -w / 2 + corner, y: baseT, z: front), V3(x: w / 2 - corner, y: baseT, z: front), V3(x: w / 2 - corner, y: baseT * 0.1, z: front), V3(x: -w / 2 + corner, y: baseT * 0.1, z: front)].map(p)
        c.saveGState(); c.addPath(path(fw)); c.clip()                     // lighter under the edge, darker into the rounded bottom
        lin(c, [(0, col(0x2a3140)), (1, col(0x12151d))], fw[0], fw[3]); c.restoreGState()
        warp(deck, c, p(V3(x: -w / 2, y: baseT, z: back)), p(V3(x: w / 2, y: baseT, z: back)), p(V3(x: w / 2, y: baseT, z: front)), p(V3(x: -w / 2, y: baseT, z: front)), size)
        // the chamfer along the top's front and left edges, catching the light
        c.saveGState(); c.setLineCap(.round); c.setLineJoin(.round)
        let edge = CGMutablePath(); edge.addLines(between: top.enumerated().filter { $0.offset >= 7 && $0.offset <= 21 }.map(\.element))
        c.addPath(edge); c.setStrokeColor(col(0x6d7894, 0.42)); c.setLineWidth(max(1, size.width * 0.0013)); c.strokePath(); c.restoreGState()
    }

    /// The MacBook, its lid at `angle` degrees (0 shut, 90 upright, 110 or so as you work), into `c`. `glow` (0…1): how
    /// much the screen lights the keys. `startAngle`: where the effect starts, drawn as a dashed lid. `base`: from `base(size:cam:)`.
    static func draw(_ c: CGContext, size: CGSize, cam: Camera, angle: Double, screen: CGImage, glow: Double = 0.4, startAngle: Double? = nil, base: CGImage? = nil) {
        let t = angle * .pi / 180
        let L = V3(x: 0, y: sin(t), z: cos(t)), N = V3(x: 0, y: -cos(t), z: sin(t)), X = V3(x: 1, y: 0, z: 0)
        let w = width, d = depth, back = -d / 2, front = d / 2
        let axis = V3(x: -w / 2, y: baseT + 0.004, z: back + 0.006)          // the hinge axis: at the back of the base
        let hinge = add(axis, mul(L, 0.012))                                  // the lid's lower edge, just clear of the barrel
        func p(_ v: V3) -> CGPoint { cam.p(v) }
        if let base { c.draw(base, in: CGRect(origin: .zero, size: size)) } else { drawBase(c, size: size, cam: cam) }
        let top = rounded(V3(x: -w / 2, y: baseT, z: front), X, V3(x: 0, y: 0, z: -1), la: w, lb: d, r: corner).map(p)
        // the screen's light on the keys
        c.saveGState(); c.addPath(path(top)); c.clip()
        let pool = p(V3(x: 0, y: baseT, z: back + 0.2))
        let g = CGGradient(colorsSpace: space, colors: [col(0xbfcbff, CGFloat(glow) * 0.5), col(0xbfcbff, 0)] as CFArray, locations: [0, 1])!
        c.drawRadialGradient(g, startCenter: pool, startRadius: 0, endCenter: pool, endRadius: size.width * 0.3, options: [])
        c.restoreGState()
        // the hinge: a dark cylinder along the back, between the base and the lid's lower edge
        let h0 = p(add(axis, mul(X, 0.05))), h1 = p(add(axis, mul(X, w - 0.05)))
        c.setStrokeColor(col(0x0b0d13)); c.setLineWidth(max(2, size.width * 0.016)); c.setLineCap(.round)
        c.move(to: h0); c.addLine(to: h1); c.strokePath()
        c.setStrokeColor(col(0x3a4253, 0.8)); c.setLineWidth(max(1, size.width * 0.003))
        c.move(to: CGPoint(x: h0.x, y: h0.y + size.width * 0.004)); c.addLine(to: CGPoint(x: h1.x, y: h1.y + size.width * 0.004)); c.strokePath()
        let under = max(0, min(1, (100 - angle) / 85))                    // the lid's shadow on the deck, deeper as it closes
        if under > 0 {
            let reach = min(d - 0.02, lidH * max(0.2, cos(t)) + 0.05)
            let sh = [V3(x: -w / 2 + 0.02, y: baseT, z: back + 0.01), V3(x: w / 2 - 0.02, y: baseT, z: back + 0.01),
                      V3(x: w / 2 - 0.02, y: baseT, z: back + reach), V3(x: -w / 2 + 0.02, y: baseT, z: back + reach)].map(p)
            c.saveGState(); c.addPath(path(sh)); c.clip()
            lin(c, [(0, col(0x000000, 0.85 * CGFloat(under))), (0.7, col(0x000000, 0.25 * CGFloat(under))), (1, col(0x000000, 0))], sh[0], sh[3])
            c.restoreGState()
        }
        defer {
            if let s = startAngle {                                      // where the effect starts: a dashed lid, over everything
                let st = s * .pi / 180, SL = V3(x: 0, y: sin(st), z: cos(st))
                let q = [hinge, add(hinge, mul(X, w)), add(add(hinge, mul(X, w)), mul(SL, lidH)), add(hinge, mul(SL, lidH))].map(p)
                c.saveGState(); c.addPath(path(q)); c.setStrokeColor(col(0x8ea2ff, 0.85)); c.setLineWidth(max(1, size.width * 0.0035))
                c.setLineDash(phase: 0, lengths: [size.width * 0.012, size.width * 0.009]); c.strokePath(); c.restoreGState()
            }
        }
        // the lid: its aluminium shell, seen round the glass as its edge, lit along the top; or, when the camera is behind
        // the screen's plane (a lid nearly shut, seen from above), its back
        let rimO = 0.0025                                                 // the thin aluminium rim round the glass
        let shell = rounded(add(sub(sub(hinge, mul(N, lidT)), mul(X, rimO)), mul(L, -rimO)), X, L, la: w + 2 * rimO, lb: lidH + 2 * rimO, r: corner + rimO).map(p)
        let faceSeen = dot(N, sub(cam.eye, add(hinge, mul(L, lidH / 2)))) > 0
        if faceSeen {
            c.saveGState(); c.addPath(path(shell)); c.clip()
            lin(c, [(0, aluLit), (0.15, aluTop), (1, aluFace)], p(add(hinge, mul(L, lidH))), p(hinge))
            c.restoreGState()
            warp(face(screen), c, p(add(hinge, mul(L, lidH))), p(add(add(hinge, mul(X, w)), mul(L, lidH))), p(add(hinge, mul(X, w))), p(hinge), size)
        } else {
            let front = rounded(hinge, X, L, la: w, lb: lidH, r: corner).map(p)
            c.addPath(path(front)); c.setFillColor(aluFront); c.fillPath()           // its edge, below the back
            c.saveGState(); c.addPath(path(shell)); c.clip()
            lin(c, [(0, col(0x2d3444)), (0.5, col(0x262c3a)), (1, aluFace)], p(add(hinge, mul(L, lidH))), p(hinge))
            c.restoreGState()
            // a little of the screen's light escapes from the gap
            let a = p(add(add(hinge, mul(L, lidH - 0.004)), mul(X, corner + 0.03))), b = p(add(add(hinge, mul(L, lidH - 0.004)), mul(X, w - corner - 0.03)))
            c.setStrokeColor(col(0xbfcbff, 0.35 * CGFloat(glow) + 0.1)); c.setLineWidth(max(1, size.width * 0.003)); c.move(to: a); c.addLine(to: b); c.strokePath()
            return
        }
        let lt0 = p(add(add(sub(hinge, mul(N, lidT * 0.5)), mul(L, lidH)), mul(X, corner))), lt1 = p(add(add(sub(hinge, mul(N, lidT * 0.5)), mul(X, w - corner)), mul(L, lidH)))
        c.setStrokeColor(col(0x6a7590, 0.55)); c.setLineWidth(max(1, size.width * 0.0018)); c.move(to: lt0); c.addLine(to: lt1); c.strokePath()
    }
}
