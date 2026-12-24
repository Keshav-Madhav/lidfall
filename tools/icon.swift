// Draws Lidfall's icon in code (no image model, no files in): a MacBook from the front, its lid leaning toward you as it
// starts to close, black glass with the notch in a light aluminium rim, the screen's blue-hour glow, the deck below.
// Chosen by the owner after four rounds of blind critics. At 32 and 16 px it has its own straight drawing (a bright
// rim, a deck wider than the lid), so it stays a MacBook in a Finder list.
//
//   swift tools/icon.swift <out-folder>        (tools/make-icon.sh runs it and makes Resources/AppIcon.icns)
//
// Writes AppIcon.iconset (16 to 1024, @1x and @2x), Icon-1024.png, Icon-256.png (Tidewall's catalogue), the menu-bar
// glyph as template PNGs (Sources/Glyph.swift draws the same in the app) and icon-sheet.png.
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-out"
try? FileManager.default.createDirectory(atPath: out + "/AppIcon.iconset", withIntermediateDirectories: true)
let p3 = CGColorSpace(name: CGColorSpace.displayP3)!, srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func hex(_ s: String, _ a: CGFloat = 1) -> CGColor {
    let v = UInt32(s.dropFirst(), radix: 16)!
    return CGColor(colorSpace: srgb, components: [CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255, a])!
}
typealias P = (CGFloat, CGFloat)
func lin(_ c: CGContext, _ stops: [(CGFloat, CGColor)], _ a: CGPoint, _ b: CGPoint) {
    let g = CGGradient(colorsSpace: p3, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
    c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ c: CGContext, _ col: CGColor, _ p: CGPoint, _ r: CGFloat) {
    let g = CGGradient(colorsSpace: p3, colors: [col, col.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}
func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func poly(_ pts: [P]) -> CGPath { let p = CGMutablePath(); p.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath(); return p }
func fill(_ c: CGContext, _ p: CGPath, _ col: CGColor) { c.addPath(p); c.setFillColor(col); c.fillPath() }
func fillGrad(_ c: CGContext, _ p: CGPath, _ stops: [(CGFloat, CGColor)], _ a: CGPoint, _ b: CGPoint) { c.saveGState(); c.addPath(p); c.clip(); lin(c, stops, a, b); c.restoreGState() }

/// A quad pulled in by k on every side (near enough for a gentle keystone).
func inset(_ q: [P], _ k: CGFloat) -> [P] {
    let cx = q.map(\.0).reduce(0, +) / 4, cy = q.map(\.1).reduce(0, +) / 4
    return q.map { p in let dx = p.0 - cx, dy = p.1 - cy, l = max(1, (dx * dx + dy * dy).squareRoot()); return (p.0 - dx / l * k * 1.25, p.1 - dy / l * k) }
}

let squircle = rr(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
let aluLight = hex("#c3ccec"), aluMid = hex("#8c98c4"), glassC = hex("#090c18")

/// The icon on a 1024 canvas (y down). `small`: 0 the full drawing, 32 or 16 the small ones.
func icon(_ small: Int) -> CGImage {
    let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 16, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: 1024); c.scaleBy(x: 1, y: -1)
    // the tile: its shadow below, a smooth ramp from blue hour into ink navy
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: hex("#000000", 0.3)); fill(c, squircle, hex("#05070f")); c.restoreGState()
    c.saveGState(); c.addPath(squircle); c.clip()
    lin(c, [(0, hex("#3e50aa")), (0.42, hex("#273584")), (1, hex("#0d1338"))], CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 924))
    func screen(_ q: [P]) {
        let box = CGRect(x: q.map(\.0).min()!, y: q.map(\.1).min()!, width: q.map(\.0).max()! - q.map(\.0).min()!, height: q.map(\.1).max()! - q.map(\.1).min()!)
        c.saveGState(); c.addPath(poly(q)); c.clip()
        if small == 16 { lin(c, [(0, hex("#4a63c8")), (0.7, hex("#8ea4f2")), (1, hex("#e8edff"))], CGPoint(x: 0, y: box.minY), CGPoint(x: 0, y: box.maxY)) }
        else { lin(c, [(0, hex("#0e1748")), (0.5, hex("#2b3f96")), (0.82, hex("#7f97ee")), (1, hex("#e4eaff"))], CGPoint(x: 0, y: box.minY), CGPoint(x: 0, y: box.maxY)) }
        radial(c, hex("#ffffff", 0.9), CGPoint(x: box.midX, y: box.maxY), box.width * 0.42)
        c.restoreGState()
    }
    func hinge(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat) {
        c.setStrokeColor(hex("#070a16")); c.setLineWidth(small == 0 ? 9 : 26); c.setLineCap(.round)
        c.move(to: CGPoint(x: x0 + 24, y: y + (small == 0 ? 4 : 12))); c.addLine(to: CGPoint(x: x1 - 24, y: y + (small == 0 ? 4 : 12))); c.strokePath()
    }
    if small == 0 {
        // the deck: one plane, its back edge wider than the lid's foot, and its front edge
        fill(c, poly([(254, 640), (770, 640), (828, 724), (196, 724)]), hex("#5f6b98"))
        fill(c, poly([(196, 724), (828, 724), (822, 744), (202, 744)]), hex("#4b5683"))
        // the lid, leaning toward you: the aluminium rim, the black glass, the screen, the notch in the glass
        let lid: [P] = [(206, 300), (818, 300), (770, 640), (254, 640)], glass = inset(lid, 22), scr = inset(lid, 34)
        fillGrad(c, poly(lid), [(0, aluLight), (1, aluMid)], CGPoint(x: 0, y: 300), CGPoint(x: 0, y: 640))
        fill(c, poly(glass), glassC)
        screen(scr)
        let nh = (scr.map(\.1).max()! - scr.map(\.1).min()!) * 0.085, nw: CGFloat = (818 - 206) * 0.15
        fill(c, rr(CGRect(x: 512 - nw / 2, y: glass[0].1, width: nw, height: scr[0].1 - glass[0].1 + nh), nh * 0.45), glassC)
        hinge(254, 770, 640)
        lin(c, [(0, hex("#ffffff", 0.14)), (0.35, hex("#ffffff", 0)), (1, hex("#9fb2ff", 0.06))], CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 924))
    } else {
        // the small drawing: straight, a bright rim, a deck wider than the lid by a full pixel each side
        let over: CGFloat = 72
        fill(c, poly([(222 - over / 2, 652), (802 + over / 2, 652), (802 + over, 724), (222 - over, 724)]), hex("#aeb9e2"))
        fill(c, poly([(222 - over, 724), (802 + over, 724), (802 + over - 6, 762), (222 - over + 6, 762)]), aluMid)
        let lid: [P] = [(222, 262), (802, 262), (802, 652), (222, 652)]
        fill(c, poly(lid), hex("#d4dbf6"))
        if small == 32 { fill(c, poly(inset(lid, 44)), glassC); screen(inset(lid, 54)) } else { screen(inset(lid, 44)) }
        let nw: CGFloat = small == 16 ? 128 : 116, nh: CGFloat = small == 16 ? 62 : 52
        fill(c, rr(CGRect(x: 512 - nw / 2, y: small == 16 ? 266 : 306, width: nw, height: nh), 16), glassC)
        hinge(222, 802, 652)
    }
    c.restoreGState()
    if small == 0 { c.addPath(squircle); c.setStrokeColor(hex("#ffffff", 0.08)); c.setLineWidth(2); c.strokePath() }
    return c.makeImage()!
}

func scaled(_ img: CGImage, _ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    return c.makeImage()!
}
func save(_ img: CGImage, _ file: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/" + file) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
}

let big = icon(0), at32 = icon(32), at16 = icon(16)
save(scaled(big, 1024), "Icon-1024.png")
save(scaled(big, 256), "Icon-256.png")
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * scale
    save(scaled(px <= 16 ? at16 : px <= 32 ? at32 : big, px), "AppIcon.iconset/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png")
}

/// The menu-bar glyph, from the icon: the lid leaning toward you with the notch in its top edge, the deck below it,
/// wider. An 18-point template (macOS colours it); Sources/Glyph.swift draws the same.
func glyph(_ c: CGContext) {
    c.setLineWidth(1.5); c.setLineJoin(.round); c.setLineCap(.round)
    c.setStrokeColor(CGColor(gray: 0, alpha: 1)); c.setFillColor(CGColor(gray: 0, alpha: 1))
    let lid = CGMutablePath()
    lid.move(to: CGPoint(x: 7.6, y: 3.6)); lid.addLine(to: CGPoint(x: 3.4, y: 3.6)); lid.addLine(to: CGPoint(x: 4.6, y: 11.4))
    lid.addLine(to: CGPoint(x: 13.4, y: 11.4)); lid.addLine(to: CGPoint(x: 14.6, y: 3.6)); lid.addLine(to: CGPoint(x: 10.4, y: 3.6))
    c.addPath(lid); c.strokePath()
    c.addPath(rr(CGRect(x: 7.6, y: 2.85, width: 2.8, height: 2.3), 0.9)); c.fillPath()          // the notch
    c.move(to: CGPoint(x: 1.9, y: 14.2)); c.addLine(to: CGPoint(x: 16.1, y: 14.2)); c.strokePath()   // the deck
}
for scale in [1, 2] {
    let n = 18 * scale
    let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    glyph(c)
    save(c.makeImage()!, "MenuBarTemplate\(scale == 2 ? "@2x" : "").png")
}

// the sheet: every size on light and dark, beside the family, and the glyph as macOS draws a template
let W = 1240, H = 560
let s = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
s.setFillColor(hex("#e9e9ec")); s.fill(CGRect(x: 0, y: H / 2, width: W, height: H / 2))
s.setFillColor(hex("#1e1e21")); s.fill(CGRect(x: 0, y: 0, width: W, height: H / 2))
s.interpolationQuality = .high
let fam = ["Downloads/lid-addon/img/tidewall-256.png", "Downloads/lid-addon/img/afterglow-256.png"].compactMap {
    NSImage(contentsOfFile: NSHomeDirectory() + "/" + $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
}
for (row, y) in [(0, H / 2 + 24), (1, 24)] {
    var x = 24
    for px in [256, 128, 64, 32, 16] {
        s.draw(scaled(px <= 16 ? at16 : px <= 32 ? at32 : big, px), in: CGRect(x: x, y: y, width: px, height: px))
        x += px + 28
    }
    x += 40
    for img in fam + [scaled(big, 256)] { s.draw(img, in: CGRect(x: x, y: y + 64, width: 128, height: 128)); x += 144 }
    let g = NSImage(contentsOfFile: out + "/MenuBarTemplate@2x.png")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    s.saveGState()
    s.clip(to: CGRect(x: x + 10, y: y + 110, width: 36, height: 36), mask: g)
    s.setFillColor(row == 0 ? hex("#000000") : hex("#ffffff")); s.fill(CGRect(x: x + 10, y: y + 110, width: 36, height: 36))
    s.restoreGState()
}
save(s.makeImage()!, "icon-sheet.png")
print("wrote \(out): AppIcon.iconset, Icon-1024.png, Icon-256.png, MenuBarTemplate(@2x).png, icon-sheet.png")
