// Draws Lidfall's icon in code: direction A, "Blue hour". The lid tipping toward you, a dusk sky in its screen, a
// crescent moon, and the last light along the hinge. No image model, no files in: every shape is here.
//
//   swift tools/icon.swift <out-folder>
//
// Writes AppIcon.iconset (16 to 1024, @1x and @2x), Icon-1024.png, Icon-256.png (Tidewall's catalogue), the menu-bar
// glyph as template PNGs, and icon-sheet.png (every size, and beside Tidewall and Afterglow if their icons are found).
// tools/make-icon.sh turns the iconset into Resources/AppIcon.icns. At 16 and 32 px it draws a simpler picture (no stars
// or clouds, a thicker lid and horizon), so the laptop and its light still read.
import AppKit
import CoreImage

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-out"
try? FileManager.default.createDirectory(atPath: out + "/AppIcon.iconset", withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.displayP3)!

func hex(_ s: String, _ a: CGFloat = 1) -> CGColor {
    let v = UInt32(s.dropFirst(), radix: 16)!
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255, a])!
}

/// A tiny SVG path reader: M, L, Q, C, Z, absolute.
func path(_ d: String) -> CGPath {
    let p = CGMutablePath()
    var nums: [CGFloat] = [], cmd: Character = "M"
    func flush() {
        switch cmd {
        case "M": p.move(to: CGPoint(x: nums[0], y: nums[1])); for i in stride(from: 2, to: nums.count, by: 2) { p.addLine(to: CGPoint(x: nums[i], y: nums[i + 1])) }
        case "L": for i in stride(from: 0, to: nums.count, by: 2) { p.addLine(to: CGPoint(x: nums[i], y: nums[i + 1])) }
        case "Q": for i in stride(from: 0, to: nums.count, by: 4) { p.addQuadCurve(to: CGPoint(x: nums[i + 2], y: nums[i + 3]), control: CGPoint(x: nums[i], y: nums[i + 1])) }
        case "C": for i in stride(from: 0, to: nums.count, by: 6) {
            p.addCurve(to: CGPoint(x: nums[i + 4], y: nums[i + 5]), control1: CGPoint(x: nums[i], y: nums[i + 1]), control2: CGPoint(x: nums[i + 2], y: nums[i + 3])) }
        case "Z": p.closeSubpath()
        default: break
        }
        nums = []
    }
    var token = ""
    for ch in d + " " {
        if "MLQCZ".contains(ch) { if !token.isEmpty { nums.append(CGFloat(Double(token)!)); token = "" }; if !nums.isEmpty || cmd == "Z" { flush() }; cmd = ch; if ch == "Z" { flush() } }
        else if ch == "," || ch == " " { if !token.isEmpty { nums.append(CGFloat(Double(token)!)); token = "" } }
        else { token.append(ch) }
    }
    if !nums.isEmpty { flush() }
    return p
}

let squircle = path("M383.41,100L640.59,100C722.19,100 763,103.98 799.79,112.14C854,129.79 894.21,170 911.86,224.21C920.02,261 924,301.81 924,383.41L924,640.59C924,722.19 920.02,763 911.86,799.79C894.21,854 854,894.21 799.79,911.86C763,920.02 722.19,924 640.59,924L383.41,924C301.81,924 261,920.02 224.21,911.86C170,894.21 129.79,854 112.14,799.79C103.98,763 100,722.19 100,640.59L100,383.41C100,301.81 103.98,261 112.14,224.21C129.79,170 170,129.79 224.21,112.14C261,103.98 301.81,100 383.41,100Z")
let deck = path("M250,690 L774,690 L872,804 Q878,824 856,824 L168,824 Q146,824 152,804 Z")
let lid = path("M250,690 L774,690 L830,288 Q832,266 810,266 L214,266 Q192,266 194,288 Z")
let screen = path("M274,672 L750,672 L804,300 L220,300 Z")

func linear(_ c: CGContext, _ stops: [(CGFloat, CGColor)], y0: CGFloat, y1: CGFloat) {
    let g = CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// Something drawn on its own layer and blurred (SVG's feGaussianBlur), then laid over.
func blurred(_ c: CGContext, sigma: CGFloat, _ draw: (CGContext) -> Void) {
    let l = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    l.translateBy(x: 0, y: 1024); l.scaleBy(x: 1, y: -1)
    draw(l)
    let ci = CIImage(cgImage: l.makeImage()!).clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let img = CIContext(options: [.workingColorSpace: space]).createCGImage(ci, from: CGRect(x: 0, y: 0, width: 1024, height: 1024))!
    c.saveGState()
    c.translateBy(x: 0, y: 1024); c.scaleBy(x: 1, y: -1)               // (back to CG's own orientation for the image)
    c.draw(img, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    c.restoreGState()
}

/// The icon on a 1024 canvas (SVG coordinates: y down). `small`: the 16 and 32 px drawing.
func icon(small: Bool) -> CGImage {
    let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: 1024); c.scaleBy(x: 1, y: -1)
    // the shape and its shadow
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: hex("#000000", 0.32))
    c.addPath(squircle); c.setFillColor(hex("#05070f")); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(squircle); c.clip()
    linear(c, [(0, hex("#0d1333")), (0.55, hex("#131c48")), (1, hex("#070a1a"))], y0: 100, y1: 924)
    let haze = CGGradient(colorsSpace: space, colors: [hex("#6f88e6", 0.42), hex("#6f88e6", 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(haze, startCenter: CGPoint(x: 512, y: 690), startRadius: 0, endCenter: CGPoint(x: 512, y: 690), endRadius: 430, options: [])
    // the deck, with the screen's light spilling on it
    c.saveGState(); c.addPath(deck); c.clip()
    linear(c, [(0, hex("#36417a")), (1, hex("#121836"))], y0: 700, y1: 830)
    linear(c, [(0, hex("#9fb2ff", 0.55)), (0.5, hex("#9fb2ff", 0.08)), (1, hex("#9fb2ff", 0))], y0: 690, y1: 824)
    c.restoreGState()
    c.setStrokeColor(hex("#c4cfff", 0.7)); c.setLineWidth(small ? 14 : 3)
    c.move(to: CGPoint(x: 250, y: 690)); c.addLine(to: CGPoint(x: 774, y: 690)); c.strokePath()
    // the lid, tipping toward you, and its screen at blue hour
    c.addPath(lid); c.setFillColor(hex("#0a0f28")); c.fillPath()
    c.addPath(lid); c.setStrokeColor(hex(small ? "#5d6cb8" : "#3d4a8a")); c.setLineWidth(small ? 14 : 3); c.strokePath()
    c.saveGState(); c.addPath(screen); c.clip()
    linear(c, [(0, hex("#0c1440")), (0.45, hex("#22347c")), (0.78, hex("#5c77d6")), (0.93, hex("#c8d5ff")), (1, hex("#f4f7ff"))], y0: 300, y1: 672)
    c.restoreGState()
    if !small {
        blurred(c, sigma: 6) { l in                                       // two low bands of cloud
            l.setLineCap(.round)
            l.setStrokeColor(hex("#1c2a6a", 0.55)); l.setLineWidth(10)
            l.addPath(path("M262,560 C360,548 430,566 520,556 C600,548 690,560 780,552")); l.strokePath()
            l.setStrokeColor(hex("#2a3d8a", 0.45)); l.setLineWidth(7)
            l.addPath(path("M300,602 C380,594 470,610 560,600 C640,592 700,602 760,598")); l.strokePath()
        }
    }
    // the crescent moon and its glow
    let (mx, my, mr): (CGFloat, CGFloat, CGFloat) = small ? (628, 410, 82) : (648, 398, 50)
    blurred(c, sigma: 18) { l in l.setFillColor(hex("#cdd7ff", 0.16)); l.fillEllipse(in: CGRect(x: mx - mr * 1.6, y: my - mr * 1.6, width: mr * 3.2, height: mr * 3.2)) }
    c.saveGState()                                                        // the moon less the shadow circle over it
    let disc = CGRect(x: mx - mr, y: my - mr, width: mr * 2, height: mr * 2)
    c.addEllipse(in: disc); c.clip()
    let moon = CGMutablePath()
    moon.addRect(disc)
    moon.addEllipse(in: CGRect(x: mx + mr * 0.46 - mr * 0.9, y: my - mr * 0.34 - mr * 0.9, width: mr * 1.8, height: mr * 1.8))
    c.addPath(moon); c.setFillColor(hex("#eef2ff")); c.fillPath(using: .evenOdd)
    c.restoreGState()
    if !small {
        for (x, y, r, a) in [(372.0, 390.0, 5.0, 1.0), (452, 452, 3.2, 0.8), (540, 360, 3, 0.7), (318, 476, 2.6, 0.6), (720, 490, 2.6, 0.55)] {
            c.setFillColor(hex("#dfe6ff", a)); c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
    }
    // the last light along the hinge
    blurred(c, sigma: 18) { l in
        l.setFillColor(hex("#ffffff", 0.9)); l.fillEllipse(in: CGRect(x: 232, y: 644, width: 560, height: 52))
        l.setFillColor(hex("#b9c6ff", 0.55)); l.fillEllipse(in: CGRect(x: 282, y: 682, width: 460, height: 36))
    }
    c.setFillColor(hex("#ffffff"))
    c.addPath(CGPath(roundedRect: small ? CGRect(x: 282, y: 656, width: 460, height: 26) : CGRect(x: 282, y: 666, width: 460, height: 7),
                     cornerWidth: small ? 13 : 3.5, cornerHeight: small ? 13 : 3.5, transform: nil)); c.fillPath()
    if !small { linear(c, [(0, hex("#ffffff", 0.22)), (0.3, hex("#ffffff", 0.04)), (1, hex("#9fb2ff", 0.12))], y0: 100, y1: 924) }
    c.restoreGState()
    if !small { c.addPath(squircle); c.setStrokeColor(hex("#ffffff", 0.10)); c.setLineWidth(2); c.strokePath() }
    return c.makeImage()!
}

func scaled(_ img: CGImage, _ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    return c.makeImage()!
}

func save(_ img: CGImage, _ file: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/" + file) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
}

let big = icon(small: false), little = icon(small: true)
save(big, "Icon-1024.png")
save(scaled(big, 256), "Icon-256.png")
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * scale
    save(scaled(px <= 32 ? little : big, px), "AppIcon.iconset/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png")
}

// the menu-bar glyph (Sources/Glyph.swift draws the same in the app), as template PNGs
for scale in [1, 2] {
    let n = 18 * scale
    let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    c.setLineWidth(1.5); c.setLineJoin(.round); c.setLineCap(.round)
    c.setStrokeColor(CGColor(gray: 0, alpha: 1))
    c.addPath(path("M5.2,12.2 L12.8,12.2 L14.4,4.6 L3.6,4.6 Z")); c.strokePath()
    c.move(to: CGPoint(x: 2, y: 14.6)); c.addLine(to: CGPoint(x: 16, y: 14.6)); c.strokePath()
    c.setStrokeColor(CGColor(gray: 0, alpha: 0.55))
    c.move(to: CGPoint(x: 6.4, y: 10.6)); c.addLine(to: CGPoint(x: 11.6, y: 10.6)); c.strokePath()
    save(c.makeImage()!, "MenuBarTemplate\(scale == 2 ? "@2x" : "").png")
}

// the sheet: every size, on light and dark, and beside the family
let W = 1240, H = 560
let s = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
s.setFillColor(hex("#e9e9ec")); s.fill(CGRect(x: 0, y: H / 2, width: W, height: H / 2))
s.setFillColor(hex("#1e1e21")); s.fill(CGRect(x: 0, y: 0, width: W, height: H / 2))
for (row, y) in [(0, H / 2 + 24), (1, 24)] {
    var x = 24
    for px in [256, 128, 64, 32, 16] {
        s.interpolationQuality = .high
        s.draw(scaled(px <= 32 ? little : big, px), in: CGRect(x: x, y: y, width: px, height: px))
        x += px + 28
    }
    let fam = ["Downloads/lid-addon/img/tidewall-256.png", "Downloads/lid-addon/img/afterglow-256.png"].compactMap {
        NSImage(contentsOfFile: NSHomeDirectory() + "/" + $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    x += 40
    for img in fam + [big] { s.draw(img, in: CGRect(x: x, y: y + 64, width: 128, height: 128)); x += 144 }
    // the glyph, as macOS draws a template (black on light, white on dark)
    let g = NSImage(contentsOfFile: out + "/MenuBarTemplate@2x.png")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    s.saveGState()
    s.clip(to: CGRect(x: x + 10, y: y + 110, width: 36, height: 36), mask: g)
    s.setFillColor(row == 0 ? hex("#000000") : hex("#ffffff")); s.fill(CGRect(x: x + 10, y: y + 110, width: 36, height: 36))
    s.restoreGState()
}
save(s.makeImage()!, "icon-sheet.png")
print("wrote \(out): AppIcon.iconset, Icon-1024.png, Icon-256.png, MenuBarTemplate(@2x).png, icon-sheet.png")
