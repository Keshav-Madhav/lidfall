import AppKit
import Metal

extension Check {
    /// `liddrag [folder]`: the window's lid dragged from every side and height the MacBook turns to (±110°, 0°, 45°, the
    /// three-quarter view; low, middle and high), from the lid open, half way and nearly shut, toward where a point near
    /// its top edge goes as it closes and as it opens. Driven exactly as the window drives it (PreviewDriver: the point
    /// pressed, held at least half way up the lid; Scene.lidAngle), it must follow the pointer: the dragged point within a
    /// couple of points of it all the way, and the lid where that point's arc meets the pointer. What the old drag (down
    /// closes, 200 points from open to shut, whichever way the MacBook faced) would have done is said beside it. With a
    /// folder, a picture of each drag: the lid where it started, the pointer's path, the lid where it ended.
    static func lidDrag(_ args: [String]) throws {
        _ = NSApplication.shared
        let dir = args.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let r = try Renderer()
        guard let desk = Desktop.make(width: 1200, height: 780) else { throw Failure("no desktop") }
        let s = try Scene(renderer: r, size: CGSize(width: Scene.pointSize.width * 2, height: Scene.pointSize.height * 2), desktop: desk)
        let D = MacBookModel.Dim.self
        var worst = 0.0, cases = 0, oldWrong = 0, sheets: [(String, CGImage)] = []
        for (az, el) in [(34.0, 22.0), (0, 22), (45, 22), (110, 22), (-110, 22), (-45, 22), (0, 5), (110, 50), (-110, 5), (45, 50)] {
            s.look(azimuth: az, elevation: el, zoom: 1)
            for a0 in [112.0, 70, 25] {
                for dir_ in [-1.0, 1.0] {                        // closing, then opening
                    let to = a0 + dir_ * 30
                    guard to >= LidMotion.dragBottom + 2, to <= LidMotion.dragTop else { continue }
                    // a point near the top edge, a quarter of the way in from the left (as you'd grab it)
                    let gx = -D.width * 0.25, gy = D.lidLen * 0.85
                    let p0 = s.lidOnScreen(gx, gy, angle: a0), p1 = s.lidOnScreen(gx, gy, angle: to)
                    guard s.onLid(p0, angle: a0) else { note("az \(az) el \(el) lid \(a0): the grab point isn't on the lid's outline here"); continue }
                    // what the driver does: the point pressed (on the lid's middle plane), held half way up at least
                    let spot = s.lidSpot(p0, angle: a0), hy = max(spot.y, D.lidLen * 0.55)
                    let from = s.lidOnScreen(spot.x, hy, angle: a0)
                    func drag(_ path: (Double) -> CGPoint) -> (end: Double, mean: Double, most: Double) {
                        var a = a0, errs: [Double] = [], arc = s.lidArc(x: spot.x, y: hy, from: a0)
                        for i in 1...30 {
                            let p = path(Double(i) / 30), target = CGPoint(x: from.x + p.x - p0.x, y: from.y + p.y - p0.y)
                            a = arc.angle(toward: target)
                            let q = s.lidOnScreen(spot.x, hy, angle: a)
                            errs.append(hypot(Double(q.x - target.x), Double(q.y - target.y)))
                        }
                        return (a, errs.reduce(0, +) / Double(errs.count), errs.max() ?? 0)
                    }
                    // the pointer along the point's own arc (as a hand on the lid would go), and straight to where it ends
                    let arc = drag { k in s.lidOnScreen(gx, gy, angle: a0 + (to - a0) * k) }
                    let line = drag { k in CGPoint(x: p0.x + (p1.x - p0.x) * k, y: p0.y + (p1.y - p0.y) * k) }
                    // (an arc that turns back on screen on the way, its edge seen end-on there: the point can't be taken past
                    // the turn; it stops there and comes back with the pointer)
                    let dirs = stride(from: a0, through: to, by: (to - a0) / 30).map { a -> CGVector in
                        let u = s.lidOnScreen(gx, gy, angle: a + 0.3), v = s.lidOnScreen(gx, gy, angle: a - 0.3); return CGVector(dx: u.x - v.x, dy: u.y - v.y) }
                    let folds = zip(dirs, dirs.dropFirst()).contains { $0.dx * $1.dx + $0.dy * $1.dy < 0 }
                    let old = min(LidMotion.dragTop, max(LidMotion.dragBottom, a0 - Double(p1.y - p0.y) * (LidMotion.top - LidMotion.bottom) / 200))
                    let oldOK = (old - a0) * (to - a0) > 0 && abs(old - to) < 10
                    if !oldOK { oldWrong += 1 }
                    cases += 1
                    let a = arc.end
                    if !folds { worst = max(worst, abs(a - to), abs(line.end - to)) }
                    let what = String(format: "turned %.0f° up %.0f°, lid %.0f° %@ to %.0f°: along its arc %.1f° (its point off the pointer by %.2f pt mean, %.2f most), straight %.1f°%@; the old drag: %.0f°%@",
                                      az, el, a0, dir_ < 0 ? "closing" : "opening", to, a, arc.mean, arc.most, line.end, folds ? " (its arc turns back on the way)" : "", old, oldOK ? "" : " (wrong)")
                    say(folds ? arc.mean < 1.5 : abs(a - to) < 0.5 && abs(line.end - to) < 1 && arc.most < 1, what)
                    if dir != nil, (dir_ < 0 && a0 == 112) || (dir_ > 0 && a0 == 25), let img = sheet(s, from: a0, to: a, p0: p0, p1: p1) {
                        sheets.append((String(format: "az%+04.0f-el%02.0f-%@", az, el, dir_ < 0 ? "close" : "open"), img))
                    }
                }
            }
        }
        note(String(format: "%d drags: the lid within %.1f° of where the pointer took its point in every one; the old drag went the wrong way or far off in %d", cases, worst, oldWrong))
        // (critics) a straight drag from a point near the top edge toward where it is with the lid at 60°, from several
        // sides: the lid at five moments of it with the pointer at each, by the drag now and by the old one
        if let dir, UserDefaults.standard.bool(forKey: "strobe") {
            for (az, el) in [(34.0, 22.0), (110, 22), (-110, 22), (0, 22), (45, 50), (-45, 22)] {
                s.look(azimuth: az, elevation: el, zoom: 1)
                let a0 = 112.0, gx = -D.width * 0.25, gy = D.lidLen * 0.85
                let p0 = s.lidOnScreen(gx, gy, angle: a0), p1 = s.lidOnScreen(gx, gy, angle: 60)
                let spot = s.lidSpot(p0, angle: a0), hy = max(spot.y, D.lidLen * 0.55), from = s.lidOnScreen(spot.x, hy, angle: a0)
                var arc = s.lidArc(x: spot.x, y: hy, from: a0)
                var now: [Double] = [], was: [Double] = [], pts: [CGPoint] = []
                for i in 0...24 {
                    let k = Double(i) / 24, p = CGPoint(x: p0.x + (p1.x - p0.x) * k, y: p0.y + (p1.y - p0.y) * k)
                    let a = i == 0 ? a0 : arc.angle(toward: CGPoint(x: from.x + p.x - p0.x, y: from.y + p.y - p0.y))
                    if i % 6 == 0 {
                        pts.append(p); now.append(a)
                        was.append(min(LidMotion.dragTop, max(LidMotion.dragBottom, a0 - Double(p.y - p0.y) * (LidMotion.top - LidMotion.bottom) / 200)))
                    }
                }
                for (tag, angles) in [("now", now), ("old", was)] {
                    guard let img = strobe(s, angles, pts), let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent(String(format: "strobe-az%+04.0f-el%02.0f-%@.png", az, el, tag)) as CFURL, "public.png" as CFString, 1, nil) else { continue }
                    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
                }
                note(String(format: "strobe turned %.0f° up %.0f°: now %@; old %@", az, el, now.map { String(format: "%.0f", $0) }.joined(separator: " "), was.map { String(format: "%.0f", $0) }.joined(separator: " ")))
            }
        }
        if let dir {
            for (name, img) in sheets {
                guard let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name + ".png") as CFURL, "public.png" as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
            }
        }
    }

    /// The lid where a drag started (faint) and where it ended, the pointer's path from its start (a ring) to its end (an
    /// arrow), on the window's card colour.
    private static func sheet(_ s: Scene, from a0: Double, to a1: Double, p0: CGPoint, p1: CGPoint) -> CGImage? {
        guard let start = s.image(angle: a0, effect: .card, start: 90), let end = s.image(angle: a1, effect: .card, start: 90) else { return nil }
        let w = start.width, h = start.height, k = Double(w) / Double(Scene.pointSize.width)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.setFillColor(Paint.col(0x23262e)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setAlpha(0.35); c.draw(start, in: CGRect(x: 0, y: 0, width: w, height: h))
        c.setAlpha(1); c.draw(end, in: CGRect(x: 0, y: 0, width: w, height: h))
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: Double(p.x) * k, y: Double(h) - Double(p.y) * k) }
        let a = at(p0), b = at(p1)
        c.setStrokeColor(Paint.col(0xffd23f)); c.setLineWidth(3); c.setLineDash(phase: 0, lengths: [8, 6])
        c.move(to: a); c.addLine(to: b); c.strokePath()
        c.setLineDash(phase: 0, lengths: [])
        c.strokeEllipse(in: CGRect(x: a.x - 9, y: a.y - 9, width: 18, height: 18))
        let ang = atan2(Double(b.y - a.y), Double(b.x - a.x))
        c.setFillColor(Paint.col(0xffd23f))
        c.move(to: b)
        c.addLine(to: CGPoint(x: Double(b.x) - 18 * cos(ang - 0.4), y: Double(b.y) - 18 * sin(ang - 0.4)))
        c.addLine(to: CGPoint(x: Double(b.x) - 18 * cos(ang + 0.4), y: Double(b.y) - 18 * sin(ang + 0.4)))
        c.fillPath()
        return c.makeImage()
    }

    /// The lid at each of a drag's moments (faint to solid, first to last), the pointer at each (rings, numbered by the
    /// lid's own shade: the last is solid), and the pointer's path.
    private static func strobe(_ s: Scene, _ angles: [Double], _ pts: [CGPoint]) -> CGImage? {
        let imgs = angles.compactMap { s.image(angle: $0, effect: .card, start: 90) }
        guard let first = imgs.first, imgs.count == angles.count else { return nil }
        let w = first.width, h = first.height, k = Double(w) / Double(Scene.pointSize.width)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Paint.srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.setFillColor(Paint.col(0x23262e)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, img) in imgs.enumerated() { c.setAlpha(i == imgs.count - 1 ? 1 : 0.18 + 0.12 * Double(i)); c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        c.setAlpha(1)
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: Double(p.x) * k, y: Double(h) - Double(p.y) * k) }
        c.setStrokeColor(Paint.col(0xffd23f, 0.8)); c.setLineWidth(2); c.setLineDash(phase: 0, lengths: [6, 6])
        c.move(to: at(pts[0])); c.addLine(to: at(pts[pts.count - 1])); c.strokePath()
        c.setLineDash(phase: 0, lengths: [])
        for (i, p) in pts.enumerated() {
            let q = at(p), r = 11.0
            c.setStrokeColor(Paint.col(0xffd23f)); c.setLineWidth(3)
            if i == pts.count - 1 { c.setFillColor(Paint.col(0xffd23f)); c.fillEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
            else { c.strokeEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
        }
        return c.makeImage()
    }
}
