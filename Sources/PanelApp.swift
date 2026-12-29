import AppKit
import Combine
import SwiftUI

/// The `--panel` process: Lidfall's settings window, opened by the agent (from Finder or Spotlight, its menu-bar icon,
/// or Tidewall's "Open Lidfall") and gone the moment its window closes, so nothing of the UI ever stays in memory. A
/// proper window in the Tidewall family's style: it stays open while you work in other apps, has its own Dock icon and
/// menu while it's open, and remembers where you put it. It reads the lid itself, for the live angle, and talks to the
/// agent for the rest.
enum PanelApp {
    static func run() -> Never {
        let app = NSApplication.shared
        let host = PanelHost()
        app.delegate = host
        app.setActivationPolicy(host.offscreen ? .prohibited : .regular)
        // (measuring the opening: `-holdStart <s>` waits here, registered but with nothing made yet, so a recorder can
        // attach before the window exists; the times then count from the end of the wait)
        let hold = UserDefaults.standard.double(forKey: "holdStart")
        if hold > 0 { Thread.sleep(forTimeInterval: hold); Opening.start = CACurrentMediaTime() }
        app.run()
        exit(0)
    }
}

/// How long the window takes to open, for `-verbose` and the checks: each step's time since the process started (the
/// kernel's start time, so it counts from the moment it was asked for), in the log as `[open] +123 ms …`.
enum Opening {
    static var start: Double = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return CACurrentMediaTime() }
        let tv = info.kp_proc.p_un.__p_starttime
        return CACurrentMediaTime() - (Date().timeIntervalSince1970 - (Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6))
    }()
    static func ms(_ t: Double = CACurrentMediaTime()) -> Int { Int(((t - start) * 1000).rounded()) }
    static func mark(_ what: String, at t: Double = CACurrentMediaTime()) { Addon.log("[open] +\(ms(t)) ms \(what)") }
}

final class PanelHost: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = PanelModel()
    private var window: NSWindow!
    private var sensor: LidSensor?
    private var parentWatch: DispatchSourceProcess?
    /// For the checks: a window far outside every display, never ordered in, and no sensor.
    let offscreen = UserDefaults.standard.bool(forKey: "offscreen")
    static let size = CGSize(width: 1040, height: 700)

    func applicationDidFinishLaunching(_ n: Notification) {
        Opening.mark("launched")
        model.tidewallInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.tidewall") != nil
        model.onClose = { [weak self] in self?.window.performClose(nil) }
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(self, selector: #selector(state(_:)), name: Addon.Name.panelState, object: nil, suspensionBehavior: .deliverImmediately)
        dn.addObserver(self, selector: #selector(asked(_:)), name: Addon.Name.panelAction, object: nil, suspensionBehavior: .deliverImmediately)
        model.act("hello")
        // back from System Settings (Screen Recording allowed, say): ask the agent for its state again
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.model.act("hello")
        }
        if !offscreen, LidSensor.present() {
            let s = LidSensor(passive: true)                                  // (the agent sets its pace: fast while this is open)
            s.onReading = { [weak self] r in self?.model.lid(r) }
            if s.open() { sensor = s; if let a = s.readNow() { model.lid(Reading(time: ProcessInfo.processInfo.systemUptime, angle: Double(a))) } }
        }
        // the agent ends: so does its window
        let parent = getppid()
        let w = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        w.setEventHandler { exit(0) }
        w.resume()
        parentWatch = w
        model.warm()
        buildWindow()
        buildMenu()
        if offscreen {
            Addon.log("[panel] up, off screen")
            return
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        Opening.mark("window ordered in")
    }

    @objc private func asked(_ n: Notification) {
        guard n.userInfo?["id"] as? String == Addon.id, let a = n.userInfo?["action"] as? String else { return }
        switch a {
        case "closePanel": window.performClose(nil)
        case "front":                                                        // opened again while open
            guard !offscreen else { return }
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        default: break
        }
    }

    @objc private func state(_ n: Notification) {
        guard let info = n.userInfo as? [String: Any], info["id"] as? String == Addon.id else { return }
        model.take(info)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !offscreen { window.makeKeyAndOrderFront(nil) }
        return false
    }

    private func buildWindow() {
        let frame = offscreen ? NSRect(origin: NSPoint(x: -20000, y: -20000), size: PanelHost.size) : NSRect(origin: .zero, size: PanelHost.size)
        let w = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Lidfall"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.toolbar = NSToolbar(identifier: "lidfall")
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.tabbingMode = .disallowed
        w.collectionBehavior = [.fullScreenNone]
        // the sidebar shows what's behind the window, as Tidewall's does; the page draws its own background
        let back = NSVisualEffectView()
        back.material = .sidebar
        back.blendingMode = .behindWindow
        back.state = .followsWindowActiveState
        w.contentView = back
        let host = NSHostingView(rootView: SettingsView(m: model))
        host.frame = back.bounds
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
        if !offscreen {
            w.center()
            w.setFrameAutosaveName("LidfallSettings")
        }
        window = w
    }

    private func buildMenu() {
        let main = NSMenu()
        func item(_ title: String, _ key: String, _ action: Selector) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self
            return i
        }
        let app = NSMenu(title: "Lidfall")
        app.addItem(item("About Lidfall", "", #selector(showAbout)))
        app.addItem(.separator())
        app.addItem(item("Settings…", ",", #selector(showSettings)))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Lidfall", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(item("Quit Lidfall", "q", #selector(quitLidfall)))
        let appItem = NSMenuItem()
        appItem.submenu = app
        main.addItem(appItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let winItem = NSMenuItem()
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }

    @objc private func showAbout() { model.go(.about) }
    @objc private func showSettings() { model.go(.settings) }
    @objc private func quitLidfall() {
        model.act("quit")
        window.performClose(nil)
    }

    func windowWillClose(_ n: Notification) {
        sensor?.close()
        model.stop()
        DispatchQueue.main.async { exit(0) }
    }
}

/// The effect tiles: each effect drawn by the real renderer over the made-up desktop, part way through a fold.
enum Thumbnails {
    /// Each effect at the moment that shows its idea best and least like the others (critics found Card, Hinge and Drain
    /// alike as tiles, Roll and Fold too, and Dusk a black square at 0.62): the window's tiles and the site's pictures.
    static let moments: [Effect: Double] = [.ghost: 0.5, .hinge: 0.4, .card: 0.5, .roll: 0.45, .fold: 0.42, .drain: 0.44, .dusk: 0.46]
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
        let at = moments
        for e in Effect.allCases {
            var v = Visual.settled(at[e] ?? progress)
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
