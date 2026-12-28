import AppKit

/// The settings window's MacBook, front on: a 14-inch MacBook Pro in Space Black seen from in front and a little above,
/// as you'd see it on a table in front of you, with its lid at any angle. Its proportions are the real ones (312.6 ×
/// 221.2 mm; the base about 10 mm thick and the lid 5 mm; the screen 3024 × 1964 behind 5 mm of black glass, its top
/// corners rounded; the notch 37 × 6.4 mm). Scene draws it on the GPU, every edge worked out per pixel (Preview.metal),
/// so it is as sharp at 1x as at 2x and at any angle. Lengths here are in widths: 1 is the MacBook's width.
enum MacBook {
    static let width = 1.0, depth = 0.708, baseT = 0.033, lidT = 0.016, lidH = 0.700
    static let corner = 0.032                         // the base's corners, seen from above
    // the lid's face, from its top left corner, y down
    static let lidCorner = 0.03                       // its outer corners
    static let rim = 0.0032                           // the aluminium edge round the glass
    static let screenX = 0.0169, screenY = 0.0179, screenW = 0.9662, screenH = 0.6275, screenCorner = 0.016
    static let notchW = 0.119, notchH = 0.0204
    static let chinY = 0.6565                         // below it, the hinge's cover: dark aluminium, not glass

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
        /// A point on the picture, in pixels from its bottom left.
        func p(_ q: V3) -> CGPoint {
            let d = MacBook.sub(q, eye), z = MacBook.dot(d, fwd)
            return CGPoint(x: center.x + scale * MacBook.dot(d, right) / z, y: center.y + scale * MacBook.dot(d, up) / z)
        }
        /// Centred, about 1.15 m away, looking down at about 17°, as you'd see a MacBook on a table in front of you: the lid's
        /// angle reads (it shortens as it closes) and so does the keyboard. (At eye level the lid hardly changed between 90°
        /// and 50°, and with no keyboard showing it read as a monitor tipping forward, to critics.)
        static let eye = V3(x: 0, y: 1.22, z: 3.45), target = V3(x: 0, y: 0.2, z: -0.05)
        /// The window's view: front on, the MacBook as large as `size` allows with its lid anywhere from shut to 140°
        /// (the furthest the start angle goes), clear of `top` and `bottom` (pixels: the readout above it) and `side`.
        static func front(_ size: CGSize, top: Double, bottom: Double, side: Double) -> Camera {
            let unit = Camera(eye: eye, target: target, scale: 1, center: .zero)
            var lo = CGPoint(x: Double.infinity, y: Double.infinity), hi = CGPoint(x: -Double.infinity, y: -Double.infinity)
            for q in MacBook.extent() { let s = unit.p(q); lo = CGPoint(x: min(lo.x, s.x), y: min(lo.y, s.y)); hi = CGPoint(x: max(hi.x, s.x), y: max(hi.y, s.y)) }
            let k = min((Double(size.width) - 2 * side) / (hi.x - lo.x), (Double(size.height) - top - bottom) / (hi.y - lo.y))
            return Camera(eye: eye, target: target, scale: k, center: CGPoint(x: Double(size.width) / 2 - k * (lo.x + hi.x) / 2, y: bottom - k * lo.y))
        }
    }

    /// Every point the MacBook can reach: its base and feet, and its lid (and its top edge's thickness) from shut to 140°.
    static func extent() -> [V3] {
        var pts: [V3] = []
        for x in [-width / 2, width / 2] { for z in [-depth / 2, depth / 2] { pts.append(V3(x: x, y: -0.006, z: z)); pts.append(V3(x: x, y: baseT, z: z)) } }
        for a in stride(from: 0.0, through: 140, by: 2) {
            let f = frame(a)
            for x in [0.0, width] { for t in [0.0, lidT] {
                pts.append(add(add(f.hinge, mul(f.X, x)), mul(f.N, -t)))
                pts.append(add(add(add(f.hinge, mul(f.X, x)), mul(f.L, lidH)), mul(f.N, -t)))
            } }
        }
        return pts
    }

    /// The lid at `angle` degrees (0 shut, 90 upright): the bottom left corner of its face (`hinge`), the way up its
    /// face (L), across it (X), and out of it (N, toward you when it stands up).
    static func frame(_ angle: Double) -> (hinge: V3, L: V3, X: V3, N: V3) {
        let t = angle * .pi / 180
        let L = V3(x: 0, y: sin(t), z: cos(t)), N = V3(x: 0, y: -cos(t), z: sin(t)), X = V3(x: 1, y: 0, z: 0)
        let axis = V3(x: -width / 2, y: baseT + 0.004, z: -depth / 2 + 0.006)        // the hinge: at the back of the base
        return (add(axis, mul(L, 0.012)), L, X, N)
    }

    static func add(_ a: V3, _ b: V3) -> V3 { V3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func sub(_ a: V3, _ b: V3) -> V3 { V3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    static func mul(_ a: V3, _ s: Double) -> V3 { V3(x: a.x * s, y: a.y * s, z: a.z * s) }
    static func dot(_ a: V3, _ b: V3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    static func cross(_ a: V3, _ b: V3) -> V3 { V3(x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x) }
    static func norm(_ a: V3) -> V3 { mul(a, 1 / dot(a, a).squareRoot()) }

    static let space = CGColorSpace(name: CGColorSpace.displayP3)!
    static func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
    }
    static func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil) }

    /// A soft round spot of light (white, fading to nothing), for the screen's glow on the keys.
    static func glowSpot(px: Int = 128) -> CGImage {
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let g = CGGradient(colorsSpace: space, colors: [col(0xffffff, 1), col(0xffffff, 0)] as CFArray, locations: [0, 1])!
        let W = CGFloat(px)
        c.drawRadialGradient(g, startCenter: CGPoint(x: W / 2, y: W), startRadius: 0, endCenter: CGPoint(x: W / 2, y: W), endRadius: W * 0.62, options: [])
        return c.makeImage()!
    }
}
