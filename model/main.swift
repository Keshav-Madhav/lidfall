import AppKit
import SceneKit

// Development harness for MacBookModel: stills with a stand-in desktop on the screen (the real effect renders come
// from `Lidfall --check model`). Usage: modeldev <out folder> [width height] [angles...]
let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "out"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let W = args.count > 3 ? Double(args[2])! : 2400, H = args.count > 3 ? Double(args[3])! : 1600
let rest = args.count > 4 ? Array(args[4...]) : []
let angles = rest.isEmpty ? [120, 90, 60, 30, 8] : rest.filter { !$0.contains(",") }.compactMap(Double.init)
// close-ups: "x,y,z,zoom[,azimuth,elevation]" after the angles
let focuses: [[Double]] = rest.filter { $0.contains(",") }.map { $0.split(separator: ",").compactMap { Double($0) } }

func standIn(_ w: Int, _ h: Int) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0.05, green: 0.07, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.25, green: 0.32, blue: 0.7, alpha: 1)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
    c.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: 1))
    c.fill(CGRect(x: w / 8, y: h / 3, width: w / 3, height: h / 3))
    c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.25)); c.fill(CGRect(x: 0, y: h - h / 40, width: w, height: h / 40))
    for i in 0..<6 { c.setFillColor(CGColor(srgbRed: [0.35,1,0.36,0.94,0.62,0.98][i], green: [0.55,0.62,0.82,0.36,0.46,0.84][i], blue: [1,0.3,0.55,0.42,0.98,0.3][i], alpha: 1)); c.fill(CGRect(x: w / 2 - 3 * h / 16 + i * h / 16, y: h / 60, width: h / 20, height: h / 20)) }
    return c.makeImage()!
}

func dusk(_ w: Int, _ h: Int) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 10/255, green: 14/255, blue: 28/255, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 76/255, green: 100/255, blue: 216/255, alpha: 0.26), CGColor(srgbRed: 76/255, green: 100/255, blue: 216/255, alpha: 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(g, startCenter: CGPoint(x: w / 2, y: h * 45 / 100), startRadius: 0, endCenter: CGPoint(x: w / 2, y: h * 45 / 100), endRadius: CGFloat(w) * 0.55, options: [])
    return c.makeImage()!
}

func save(_ img: NSImage, _ path: String) {
    let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    try! NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let t0 = Date()
let model = MacBookModel(background: ProcessInfo.processInfo.environment["MODEL_BG"] == "grey" ? NSColor(white: 0.6, alpha: 1) : dusk(Int(W), Int(H)))
print("built in", Date().timeIntervalSince(t0))
model.screen.diffuse.contents = standIn(2048, 1330)
let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
r.scene = model.scene
model.frame(size: CGSize(width: W, height: H))
r.pointOfView = model.cameraNode
for f in focuses {
    model.angle = angles.first ?? 110
    model.frame(size: CGSize(width: W, height: H), azimuth: f.count > 4 ? f[4] : 34, elevation: f.count > 5 ? f[5] : 22, distance: 1150, focus: SIMD3(f[0], f[1], f[2]), zoom: f[3])
    let img = r.snapshot(atTime: 0, with: CGSize(width: W, height: H), antialiasingMode: .multisampling4X)
    save(img, "\(out)/f-\(f.map { String(Int($0)) }.joined(separator: "_")).png")
}
if !focuses.isEmpty { exit(0) }
for a in angles {
    model.angle = a
    let t = Date()
    let img = r.snapshot(atTime: 0, with: CGSize(width: W, height: H), antialiasingMode: .multisampling4X)
    save(img, "\(out)/a\(Int(a)).png")
    print("angle", a, "in", Date().timeIntervalSince(t))
}
