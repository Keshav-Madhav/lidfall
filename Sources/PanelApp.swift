import AppKit
import Combine
import SwiftUI

/// The `--panel` process: Lidfall's settings, opened by the agent (from Finder or Spotlight, its icon, or Tidewall's
/// "Open Lidfall") and gone the moment it closes, so nothing of the UI ever stays in memory. It drops from an anchor
/// (the icon, or Tidewall's menu-bar button) or the top right of the main screen, and closes on a click outside, Esc,
/// or when it loses the keyboard. It reads the lid itself, for the live angle, and talks to the agent for the rest.
enum PanelApp {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let host = PanelHost()
        app.delegate = host
        app.run()
        exit(0)
    }
}

final class PanelHost: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = PanelModel()
    private var window: KeyPanel!
    private var sensor: LidSensor?
    private var monitors: [Any] = []
    private var size = CGSize(width: Panel.width, height: 440)
    private var anchor: CGRect?
    private var parentWatch: DispatchSourceProcess?
    private var bag = Set<AnyCancellable>()
    /// For the checks: a window far outside every display, never ordered in, and no sensor.
    private let offscreen = UserDefaults.standard.bool(forKey: "offscreen")

    func applicationDidFinishLaunching(_ n: Notification) {
        model.thumbnails = Thumbnails.make()
        // the preview's frames follow the start angle (drawn again a moment after it stops moving)
        model.$startAngle.removeDuplicates().debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] s in guard let self else { return }; self.model.frames.setStart(s, keep: [self.model.effect] + (self.model.hover.map { [$0] } ?? [])) }
            .store(in: &bag)
        model.tidewallInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.tidewall") != nil
        model.onClose = { [weak self] in self?.close() }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(state(_:)), name: Addon.Name.panelState, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        if offscreen {                                            // (--check panel closes it as a click outside would)
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(asked(_:)), name: Addon.Name.panelAction, object: nil,
                                                                suspensionBehavior: .deliverImmediately)
        }
        model.act("hello")
        if !offscreen, LidSensor.present() {
            let s = LidSensor()
            s.onReading = { [weak self] r in self?.model.angle = r.angle }
            if s.open() { sensor = s; model.angle = s.readNow().map(Double.init) ?? model.angle }
        }
        // the agent ends: so does its panel
        let parent = getppid()
        let w = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        w.setEventHandler { exit(0) }
        w.resume()
        parentWatch = w
        anchor = UserDefaults.standard.string(forKey: "anchor").flatMap { s -> CGRect? in
            let n = s.split(separator: ",").compactMap { Double($0) }
            return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
        }
        buildWindow()
        if offscreen {
            Addon.log("[panel] up, off screen")
            return
        }
        place()
        window.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; window.animator().alphaValue = 1 }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.close() }].compactMap { $0 }
    }

    @objc private func asked(_ n: Notification) {
        if n.userInfo?["id"] as? String == Addon.id, n.userInfo?["action"] as? String == "closePanel" { close() }
    }

    @objc private func state(_ n: Notification) {
        guard let info = n.userInfo as? [String: Any], info["id"] as? String == Addon.id else { return }
        model.take(info)
    }

    private func buildWindow() {
        let w = KeyPanel(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .popUpMenu
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.animationBehavior = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        w.title = "Lidfall"
        w.delegate = self
        w.onCancel = { [weak self] in self?.close() }
        w.onQuit = { [weak self] in self?.model.act("quit"); self?.close() }
        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 14
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        let host = NSHostingView(rootView: Panel(m: model).fixedSize().onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] s in
            guard let self, s.width > 10, s != self.size else { return }
            self.size = s
            if !self.offscreen { self.place() }               // content grew or shrank: the top edge stays put
        })
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
        host.frame = back.bounds
        w.contentView = back
        size = NSHostingController(rootView: Panel(m: model).fixedSize()).sizeThatFits(in: CGSize(width: 2000, height: 3000))
        window = w
    }

    private func place() {
        let a = anchor ?? {
            let f = (NSScreen.screens.first ?? NSScreen.main)?.frame ?? .zero
            return CGRect(x: f.maxX - 2, y: f.maxY - 2, width: 1, height: 1)
        }()
        let screen = NSScreen.screens.first { NSMouseInRect(NSPoint(x: a.midX, y: a.midY), $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        window.setFrame(PanelHost.frame(size: size, under: a, in: screen.visibleFrame), display: true)
        window.invalidateShadow()
    }

    /// Centred under what it hangs from, just below the menu bar, and always fully on screen.
    static func frame(size: CGSize, under anchor: CGRect, in area: CGRect) -> CGRect {
        let gap: CGFloat = 6
        let height = min(size.height, area.height - gap * 2)
        let x = min(max(anchor.midX - size.width / 2, area.minX + gap), area.maxX - size.width - gap)
        return CGRect(x: x.rounded(), y: (area.maxY - gap - height).rounded(), width: size.width, height: height)
    }

    func windowDidResignKey(_ n: Notification) { close() }

    private func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        sensor?.close()
        guard !offscreen, window.isVisible else { exit(0) }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; window.animator().alphaValue = 0 }) { exit(0) }
    }

    final class KeyPanel: NSPanel {
        var onCancel: () -> Void = {}
        var onQuit: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "q" { onQuit(); return true }
            if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "w" { onCancel(); return true }
            return super.performKeyEquivalent(with: e)
        }
    }
}

/// The effect tiles: each effect drawn by the real renderer over the made-up desktop, part way through a fold.
enum Thumbnails {
    static func make(width: Int = 240, height: Int = 156, progress: Double = 0.45) -> [Effect: NSImage] {
        guard let r = try? Renderer(), let pb = Desktop.make(width: width, height: height), let (src, keep) = r.texture(pb),
              let chain = r.makeChain(width: width, height: height) else { return [:] }
        _ = keep
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let target = r.device.makeTexture(descriptor: d) else { return [:] }
        let size = CGSize(width: width, height: height), space = CGColorSpace(name: CGColorSpace.displayP3)!
        let b0 = r.queue.makeCommandBuffer()!
        r.buildChain(from: src, into: chain, b0)
        b0.commit()
        b0.waitUntilCompleted()
        let desk = Check.pixels(pb)
        var out: [Effect: NSImage] = [:]
        for e in Effect.allCases {
            var v = Visual.settled(progress)
            v.defocus *= 0.5                                         // (a tile is small: less blur reads as the same)
            let b = r.queue.makeCommandBuffer()!
            r.encode(e, Uniforms.make(v, look: Look(), size: size, src: size, levels: chain.mipmapLevelCount), src: src, chain: chain, into: target, b)
            b.commit()
            b.waitUntilCompleted()
            var px = [UInt8](repeating: 0, count: width * height * 4)
            target.getBytes(&px, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            if !e.needsDesktop {                                     // Dusk is drawn over the desktop: composite it here
                for i in stride(from: 0, to: px.count, by: 4) {
                    let a = Double(px[i + 3]) / 255
                    for k in 0..<3 { px[i + k] = UInt8(min(255, Double(px[i + k]) + Double(desk[i + k]) * (1 - a))) }
                    px[i + 3] = 255
                }
            }
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info),
                  let img = ctx.makeImage() else { continue }
            out[e] = NSImage(cgImage: img, size: NSSize(width: width / 2, height: height / 2))
        }
        return out
    }
}
