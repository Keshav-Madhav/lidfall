import AppKit
import CryptoKit
import Metal

/// Lidfall's offline checks: `Lidfall --check <name>`. None of them shows anything on your screen, moves your lid or
/// needs a permission. tools/test.sh runs them on a release build and a development build.
///
/// - `motion`: a pretend lid drives the state machine through folds, nudges, jitter, stillness, opening back, gaps and
///   rebasing, and the sensor's push-or-heartbeat verdict.
/// - `effects [sheet.png]`: every effect drawn off screen at the built-in display's size, GPU time per frame against
///   the 1 ms gate, the blur chain's cost, and (with a path) a contact sheet to look at.
/// - `passthrough`: at progress 0 every effect is the picture bit for bit (a made-up desktop and pure noise), at 1 it
///   is black; Dusk is see-through at 0 and black at 1.
/// - `manifest`: Resources/TidewallAddon.json against Settings: keys, kinds, ranges, defaults, words.
/// - `addon`: a pretend Tidewall talks to a test copy (`-addonID testfall`, its own settings, no icon, never drawing).
/// - `shots <folder>`: the panel drawn off screen (a window far outside every display, never ordered in) in its states,
///   light and dark, to PNGs and an index.html.
/// - `update [folder]`: update signatures; with LIDFALL_UPDATE_FEED and _TESTKEY (tools/update-test.sh, a development
///   build) it also fetches, checks and stages a test release, refuses tampered ones, and runs the install helper's
///   swap and roll-back on copies. It never installs or opens anything.
/// - `resident`: starts a test copy that only listens (it reads the real lid sensor, passively, and never draws) and
///   measures its memory and CPU while armed, against the 8 MB and 0.05% gates; then the same after a pretend fold.
/// - `panel`: opens and closes the panel process 20 times from a test copy (off screen) and checks it quits each time
///   and the agent's memory is unchanged.
/// - `sensor`: decodes reports, and reads the real sensor once (passively; SKIP on a Mac without one).
/// - `preview <out.jpg>`: draws the catalogue picture (Resources/Preview.jpg).
/// - `scene <folder>`: the window's 3D MacBook drawn off screen: never clipped, its cost, pictures.
/// - `previewcost`: the window's live preview driven as the window drives it (demo, drag, Reduce Motion): frames, GPU,
///   CPU and memory.
/// - `panelmem [1|2] [n]`: the window's preview's memory: made, opening, drawing, still (Reduce Motion), hidden (the
///   scene let go) and shown again, at 2x or 1x, against gates; with `n`, hidden and shown `n` times more.
/// - `scenediff <out> [<ref>]`: the window's MacBook drawn every way it can be seen; with <ref>, compared with an
///   earlier build's pictures value by value (the proof a change draws the same).
/// - `embed [folder]`: Tidewall's live preview of Lidfall, from a pretend Tidewall: hello, the poster at once, the demo,
///   the lid dragged and the MacBook turned, hidden and shown again without a jump, the page's appearance, the end.
/// - `liddrag [folder]`: dragging the lid from every side and height the MacBook turns to: the point pressed follows the
///   pointer along the lid's arc as the camera sees it; with a folder, pictures of each drag.
/// - `opening <folder> new|old <ready ms> [angle]`: the window's first 1.8 s as it opens, now and as 1.0.0 opened, a
///   frame each 60 ms, drawn off screen (for critics: the MacBook there at once, or late and somewhere else).
/// A check fails with a FAIL line and a non-zero exit; SKIP says it couldn't run here and isn't a failure; WARN is a
/// timing, CPU or GPU gate missed where it isn't one (a release run, a loaded Mac, Low Power Mode: `soft`).
enum Check {
    static var fails = 0
    static func say(_ ok: Bool, _ what: String) { print(ok ? "PASS " : "FAIL ", what); fflush(stdout); if !ok { fails += 1 } }

    /// A timing, CPU or GPU gate: what a loaded Mac, or one saving its battery, can miss with nothing wrong. It fails
    /// only on a quiet Mac in a development run; in a release run (tools/test.sh --release-gate sets
    /// LIDFALL_CHECK_RELEASE=1), with the 1-minute load over half the cores, or in Low Power Mode, a miss is a WARN line
    /// with the value measured and the load, and never fails. Correctness (pictures, memory, the add-on contract,
    /// signatures, settings) always goes through `say`.
    static func soft(_ ok: Bool, _ what: String) {
        guard !ok, let why = relaxed else { return say(ok, what) }
        print("WARN ", what, "(not a gate here: \(why), load \(load))"); fflush(stdout)
    }
    /// Why timing gates only warn now, or nil when they're hard: see `soft`.
    static var relaxed: String? {
        if ProcessInfo.processInfo.environment["LIDFALL_CHECK_RELEASE"] == "1" { return "a release run" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3)
        if l[0] > Double(ProcessInfo.processInfo.activeProcessorCount) / 2 { return "a loaded Mac" }
        return nil
    }
    /// How much longer a wait for an answer may take when timing gates only warn (a loaded Mac answers late, not wrong):
    /// Copy.wait and Ear.state stretch their windows by it.
    static var slack: Double { relaxed == nil ? 1 : 4 }
    static func note(_ s: String) { print("     ", s); fflush(stdout) }

    /// What draws needs a Metal device. Every Apple-silicon Mac has one; a CI runner's virtual machine may not.
    private static let drawing: Set<String> = ["effects", "passthrough", "shots", "preview", "folds", "scene", "verify", "reel", "foldprobe", "tiles", "site", "model", "previewcost", "panelmem", "scenediff", "embed", "liddrag", "opening"]

    static func run(_ args: [String]) -> Int32 {
        if let d = Settings.scratch { UserDefaults.standard.removePersistentDomain(forName: d) }   // each check starts from the defaults
        let name = args.dropFirst().first ?? ""
        if drawing.contains(name), MTLCreateSystemDefaultDevice() == nil {
            print("SKIP  no Metal device: \(name) has nothing to draw with here")
            return 0
        }
        let rest = Array(args.dropFirst(2))
        do {
            switch name {
            case "motion": motion()
            case "effects": try effects(rest)
            case "passthrough": try passthrough()
            case "manifest": try manifest()
            case "addon": try addon()
            case "shots": try shots(rest.first ?? "shots")
            case "update": try update(rest.first)
            case "resident": try resident()
            case "panel": try panelCycles()
            case "sensor": sensor()
            case "preview": try preview(rest)
            case "lidlog", "stills", "stream": try live(name, Double(rest.first ?? "") ?? 0)
            case "tiles": try tiles(rest.first ?? "tiles")
            case "site": try site(rest)
            case "folds": try folds(rest)
            case "foldprobe": try foldprobe(rest)
            case "scktime": try scktime()
            case "reel": try reel(rest)
            case "scene": try scene(rest.first ?? "scene")
            case "verify": try verify()
            case "previewcost": try previewCost()
            case "panelmem": try panelMem(rest)
            case "scenediff": try sceneDiff(rest)
            case "embed": try embed(rest)
            case "opening": try opening(rest)
            case "liddrag": try lidDrag(rest)
            case "model": try model(rest)
            default: print("motion | effects | passthrough | manifest | addon | shots | update | resident | panel | sensor | preview | lidlog | stills | stream"); return 2
            }
        } catch { print("FAIL  \(error)"); return 1 }
        return fails == 0 ? 0 : 1
    }

    // MARK: drawing

    /// The built-in display's size in pixels (3024 × 1964 on a 14-inch MacBook Pro), or that if there's none.
    static var nativeSize: CGSize {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        if let id = ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }), let mode = CGDisplayCopyDisplayMode(id) {
            return CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        }
        return CGSize(width: 3024, height: 1964)
    }

    /// A target to draw into and read back.
    final class Target {
        let texture: MTLTexture
        let w: Int, h: Int
        init(_ r: Renderer, _ w: Int, _ h: Int) throws {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            guard let t = r.device.makeTexture(descriptor: d) else { throw Failure("no target") }
            (texture, self.w, self.h) = (t, w, h)
        }
        var bytes: [UInt8] {
            var px = [UInt8](repeating: 0, count: w * h * 4)
            texture.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return px
        }
    }

    /// Frames back to back in one command buffer: GPU ms per frame. (One frame at a time, the GPU idles between them at
    /// a low clock and each looks three times slower than it is at its working clock.)
    static func batch(_ r: Renderer, _ e: Effect, _ u: Uniforms, _ src: MTLTexture?, _ chain: MTLTexture?, _ t: Target, frames: Int = 6) -> Double {
        let b = r.queue.makeCommandBuffer()!
        for _ in 0..<frames { r.encode(e, u, src: src, chain: chain, into: t.texture, b) }
        b.commit()
        b.waitUntilCompleted()
        return (b.gpuEndTime - b.gpuStartTime) * 1000 / Double(frames)
    }

    /// Keeps the GPU busy for a moment, so it's at its working clock before anything is timed.
    static func warmGPU(_ r: Renderer, _ src: MTLTexture, _ chain: MTLTexture, _ t: Target, size: CGSize) {
        let end = CACurrentMediaTime() + 0.6
        while CACurrentMediaTime() < end { _ = batch(r, .drain, Uniforms.make(.settled(0.5), look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src, chain, t, frames: 20) }
    }

    /// One frame; its GPU time in ms.
    @discardableResult
    static func draw(_ r: Renderer, _ e: Effect, _ u: Uniforms, _ src: MTLTexture?, _ chain: MTLTexture?, _ t: Target) -> Double {
        let b = r.queue.makeCommandBuffer()!
        r.encode(e, u, src: src, chain: chain, into: t.texture, b)
        b.commit()
        b.waitUntilCompleted()
        return (b.gpuEndTime - b.gpuStartTime) * 1000
    }

    static func pixels(_ pb: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { memcpy(&out[y * w * 4], base + y * row, w * 4) }
        return out
    }

    static func median(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
    /// The GPU is shared with every other app on this Mac, whose work lands in the middle of ours now and then: the
    /// 25th percentile of several runs is the effect's own cost, without theirs.
    static func ownCost(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 4] }
    static var load: String { var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); return String(format: "%.0f", l[0]) }

    // MARK: effects

    private static func effects(_ args: [String]) throws {
        let size = nativeSize, w = Int(size.width), h = Int(size.height)
        let r = try Renderer()
        guard let pb = Desktop.make(width: w, height: h), let (src, keep) = r.texture(pb), let chain = r.makeChain(width: w, height: h) else { throw Failure("no picture") }
        _ = keep
        let target = try Target(r, w, h)
        warmGPU(r, src, chain, target, size: size)
        print("at \(w) × \(h), BGRA8, \(Renderer.chainLevels)-level half-size blur chain (load average \(load); GPU warmed, frames back to back, each point its fastest of 7 batches)")
        // the chain: once per still, once per new frame when live
        var chainTimes: [Double] = []
        for _ in 0..<12 {
            let b = r.queue.makeCommandBuffer()!
            for _ in 0..<4 { r.buildChain(from: src, into: chain, b) }
            b.commit(); b.waitUntilCompleted()
            chainTimes.append((b.gpuEndTime - b.gpuStartTime) * 1000 / 4)
        }
        let chainMs = ownCost(Array(chainTimes.dropFirst(2)))
        note(String(format: "blur chain: %.3f ms GPU, %.1f MB", chainMs, Double(chain.allocatedSize) / 1_048_576))
        var worstAll = 0.0
        var tiles: [(Effect, Double, [UInt8])] = []
        let sheetPath = args.first
        for e in Effect.allCases {
            // other apps' GPU work can only add time: each point keeps its fastest batch, and an effect over budget is
            // timed again (up to three tries), keeping each point's best
            var per = [Double](repeating: .infinity, count: 9), tries = 0
            repeat {
                tries += 1
                for i in 1...9 {
                    let u = Uniforms.make(.settled(Double(i) / 10), look: Look(), size: size, src: size, levels: chain.mipmapLevelCount)
                    per[i - 1] = min(per[i - 1], (0..<7).map { _ in batch(r, e, u, src, chain, target) }.min() ?? .infinity)
                }
            } while (per.max() ?? 0) > 1.0 && tries < 3
            let med = median(per), worst = per.max() ?? 0
            worstAll = max(worstAll, worst)
            soft(worst <= 1.0, String(format: "%-6@ %.3f ms GPU per frame (median over progress 0.1 to 0.9, worst %.3f); live, with the chain rebuilt: %.3f ms%@",
                                     e.rawValue as NSString, med, worst, worst + (e.needsDesktop ? chainMs : 0), tries > 1 ? " (\(tries) tries: the GPU was busy)" as NSString : ""))
            if sheetPath != nil {
                for p in [0.2, 0.45, 0.7] {
                    draw(r, e, Uniforms.make(.settled(p), look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src, chain, target)
                    tiles.append((e, p, target.bytes))
                }
            }
        }
        soft(worstAll <= 1.0, String(format: "every effect within 1 ms per frame at native size (worst %.3f ms)", worstAll))
        if let sheetPath { try sheet(tiles, w, h, desktop: pixels(pb), to: sheetPath) }
    }

    /// The effects at three moments each, beside the desktop they bend, for looking at.
    static func sheet(_ tiles: [(Effect, Double, [UInt8])], _ w: Int, _ h: Int, desktop: [UInt8], to path: String) throws {
        let tw = 480, th = tw * h / w, gap = 12, cols = 3, rows = Effect.allCases.count
        let W = cols * tw + (cols + 1) * gap + 90, H = (rows + 1) * (th + gap) + gap
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("no sheet") }
        c.setFillColor(CGColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.interpolationQuality = .high
        func image(_ b: [UInt8], opaque: Bool) -> CGImage? {
            var px = b
            let info = CGBitmapInfo.byteOrder32Little.rawValue | (opaque ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
            return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)?.makeImage()
        }
        let deskImage = image(desktop, opaque: true)
        func label(_ s: String, _ x: Int, _ y: Int) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor(white: 0.85, alpha: 1)])
                .draw(at: NSPoint(x: x, y: y))
            NSGraphicsContext.restoreGraphicsState()
        }
        if let deskImage { c.draw(deskImage, in: CGRect(x: 90 + gap, y: H - gap - th, width: tw, height: th)) }
        label("Desktop", 12, H - gap - th / 2 - 8)
        for (i, t) in tiles.enumerated() {
            let row = i / cols + 1, col = i % cols
            let rect = CGRect(x: 90 + gap + col * (tw + gap), y: H - gap - (row + 1) * th - row * gap, width: tw, height: th)
            if t.0 == .dusk, let deskImage { c.draw(deskImage, in: rect) }           // (Dusk is drawn over the desktop)
            if let img = image(t.2, opaque: t.0 != .dusk) { c.draw(img, in: rect) }
            if col == 0 { label(t.0.rawValue, 12, Int(rect.midY) - 8) }
        }
        try Desktop.write(c.makeImage()!, to: path)
        note("contact sheet: \(path)")
    }

    // MARK: passthrough

    private static func passthrough() throws {
        let size = nativeSize, w = Int(size.width), h = Int(size.height)
        let r = try Renderer()
        let target = try Target(r, w, h)
        guard let chain = r.makeChain(width: w, height: h) else { throw Failure("no chain") }
        for (name, made) in [("a made-up desktop", Desktop.make(width: w, height: h)), ("noise", Desktop.noise(width: w, height: h))] {
            guard let pb = made, let (src, keep) = r.texture(pb) else { throw Failure("no picture") }
            _ = keep
            let want = pixels(pb)
            let b = r.queue.makeCommandBuffer()!
            r.buildChain(from: src, into: chain, b)
            b.commit(); b.waitUntilCompleted()
            let open = Uniforms.make(Visual(), look: Look(), size: size, src: size, levels: chain.mipmapLevelCount)
            let shut = Uniforms.make(.settled(1), look: Look(), size: size, src: size, levels: chain.mipmapLevelCount)
            for e in Effect.allCases {
                draw(r, e, open, src, chain, target)
                let got = target.bytes
                if e.needsDesktop {
                    var diff = 0
                    for i in 0..<got.count where got[i] != want[i] { diff += 1 }
                    say(diff == 0, "\(e.rawValue), \(name): at progress 0 the picture, bit for bit (\(diff) bytes differ of \(got.count))")
                } else {
                    say(!got.contains { $0 != 0 }, "\(e.rawValue), \(name): at progress 0 fully see-through, so the desktop shows as it is")
                }
                draw(r, e, shut, src, chain, target)
                let black = target.bytes
                var off = 0
                for i in stride(from: 0, to: black.count, by: 4) where black[i] != 0 || black[i + 1] != 0 || black[i + 2] != 0 || black[i + 3] != 255 { off += 1 }
                say(off == 0, "\(e.rawValue), \(name): at progress 1 black and opaque (\(off) pixels aren't)")
            }
            // the first moving frame barely differs: the overlay's arrival never jumps
            if name == "a made-up desktop" {
                for e in Effect.allCases where e.needsDesktop {
                    var v = Visual.settled(0.002, reference: 100)
                    v.defocus = 0
                    draw(r, e, Uniforms.make(v, look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src, chain, target)
                    let got = target.bytes
                    var sum = 0.0
                    for i in stride(from: 0, to: got.count, by: 4) { sum += Double(abs(Int(got[i + 1]) - Int(want[i + 1]))) }
                    let mean = sum / Double(got.count / 4)
                    say(mean < 2, String(format: "%@: the first moving frame is within %.2f levels of the desktop on average", e.rawValue, mean))
                }
            }
        }
        // exact only when it must be
        let v = Visual.settled(0.01)
        say(Uniforms.make(Visual(), look: Look(), size: size, src: size, levels: 8).exact == 1
            && Uniforms.make(v, look: Look(), size: size, src: size, levels: 8).exact == 0
            && Uniforms.make(Visual(), look: Look(), size: size, src: CGSize(width: w / 2, height: h / 2), levels: 8).exact == 0,
            "texels are copied only at progress 0, unblurred, from a picture at the display's own size")
    }
}
