// Composes docs/effects.jpg (the README picture) from the site tiles that `Lidfall --check tiles site/img` draws:
// four across, three centred below, a label under each.   swift tools/effects-sheet.swift site/img docs/effects.jpg
// compose docs/effects.jpg from site/img/<effect>.jpg: four across, three centred below, a label under each
let dir = CommandLine.arguments[1], out = CommandLine.arguments[2]
let names = ["Ghost", "Hinge", "Card", "Roll", "Fold", "Drain", "Dusk"]
let W = 4940, H = 1780, gap = 40, tw = (W - 5 * gap) / 4, th = tw * 780 / 1200, lab = 70
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
c.setFillColor(CGColor(red: 0.055, green: 0.063, blue: 0.098, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
c.interpolationQuality = .high
for (i, n) in names.enumerated() {
    let row = i < 4 ? 0 : 1, col = i < 4 ? i : i - 4
    let x0 = row == 0 ? gap : (W - 3 * tw - 2 * gap) / 2
    let x = x0 + col * (tw + gap), y = H - gap / 2 - (row + 1) * (th + lab) - row * gap / 2 + lab
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: "\(dir)/\(n.lowercased()).jpg") as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
    let r = CGRect(x: x, y: y, width: tw, height: th)
    c.saveGState(); c.addPath(CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil)); c.clip(); c.draw(img, in: r); c.restoreGState()
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    NSAttributedString(string: n, attributes: [.font: NSFont.systemFont(ofSize: 40, weight: .medium), .foregroundColor: NSColor(white: 0.92, alpha: 1)]).draw(at: NSPoint(x: x + 4, y: y - 58))
    NSGraphicsContext.restoreGraphicsState()
}
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.jpeg" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
CGImageDestinationFinalize(dest)
