import Foundation

/// Lidfall as a Tidewall add-on (Tidewall's docs/ADDONS.md), adapted from Afterglow's. Tidewall draws Lidfall's page
/// from Resources/TidewallAddon.json and changes its settings through these distributed notifications; the agent stays
/// the only one that writes them. Without Tidewall none of this does anything.
///
/// - `app.tidewall.addon.hello` {pid, menuBar: {id: "tidewall" or "both"}}: Tidewall runs; answered with the state.
/// - `app.tidewall.addon.set` {id, key, value}: one setting, checked, applied live and saved.
/// - `app.tidewall.addon.action` {id, action, anchor?}: open (the panel, dropped from `anchor`), try, checkUpdate, quit.
/// - `app.tidewall.addon.state` {id, pid, version, values, menuHidden}: at launch, after every change, per hello.
/// - `app.tidewall.addon.request` {id, request: "openPanel"}: opened again while Tidewall's menu carries it.
/// - `app.tidewall.addon.preview` {id, socket} or {id, stop: true}: Tidewall's page for Lidfall shows its live preview
///   (the manifest's `livePreview`): the agent starts `--embed <socket>` (Embed.swift), or ends it.
///
/// The panel process talks to the agent the same way, on names of its own (`app.lidfall.set`, `.action`, `.state`):
/// it sends a set and reads the state back, so there is one code path for every change. Nothing in any of these notices
/// is personal: only settings.
///
/// While Tidewall's menu carries Lidfall ("tidewall"), its own menu-bar icon, if it shows one, hides. It comes back the
/// moment Tidewall ends (a kernel process watch) or when no hello has come for 150 s.
final class Addon: NSObject {
    /// "lidfall". A test copy is started with another (`-addonID testfall`): it answers only to that, keeps its own
    /// settings and tells nothing to the real Tidewall, so a test never reaches the real Lidfall.
    static let id = UserDefaults.standard.string(forKey: "addonID") ?? "lidfall"
    static var isTestCopy: Bool { id != "lidfall" }
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    /// The actions it takes. The manifest's `actions` may name only these.
    static let actions = ["open", "try", "checkUpdate", "quit"]

    enum Name {
        static let hello = Notification.Name("app.tidewall.addon.hello")
        static let set = Notification.Name("app.tidewall.addon.set")
        static let action = Notification.Name("app.tidewall.addon.action")
        static let state = Notification.Name("app.tidewall.addon.state")
        static let request = Notification.Name("app.tidewall.addon.request")
        static let preview = Notification.Name("app.tidewall.addon.preview")
        // the panel's
        static let panelSet = Notification.Name("app.lidfall.set")
        static let panelAction = Notification.Name("app.lidfall.action")
        static let panelState = Notification.Name("app.lidfall.state")
    }

    /// Tidewall's menu carries the controls (its "tidewall" mode).
    private(set) var governed = false
    /// The Tidewall it follows, and the mode it said: kept across a re-exec (Agent).
    private(set) var tidewall: pid_t = 0
    private(set) var mode: String?
    var onGoverned: (Bool) -> Void = { _ in }
    var onOpen: (CGRect?) -> Void = { _ in }
    var onAction: (String) -> Void = { _ in }
    /// Tidewall's page wants the live preview drawn for it at this socket (nil: no longer).
    var onPreview: (String?) -> Void = { _ in }
    /// The panel's extra state (permission, sensor, Tidewall), merged into its state message.
    var panelExtras: () -> [String: Any] = { [:] }
    /// A panel is open: its state goes out with every change.
    var panelOpen = false

    private let settings: Settings
    private var exitWatch: DispatchSourceProcess?
    private var silence: Timer?
    private var posting = false
    /// How long Tidewall may stay silent before the icon comes back (`-helloTimeout <seconds>` for tests).
    private let patience: TimeInterval = {
        let t = UserDefaults.standard.double(forKey: "helloTimeout")
        return t > 0 ? t : 150
    }()

    init(settings: Settings = .shared) {
        self.settings = settings
        super.init()
    }

    /// Starts listening. `following` is a Tidewall it already followed before a re-exec.
    func start(following: (pid: pid_t, mode: String?)? = nil) {
        let d = DistributedNotificationCenter.default()
        // .deliverImmediately: notices are otherwise held back from an app that isn't active, and Lidfall never is
        for (sel, name) in [(#selector(hello(_:)), Name.hello), (#selector(set(_:)), Name.set), (#selector(action(_:)), Name.action), (#selector(preview(_:)), Name.preview),
                            (#selector(panelSet(_:)), Name.panelSet), (#selector(panelAction(_:)), Name.panelAction)] {
            d.addObserver(self, selector: sel, name: name, object: nil, suspensionBehavior: .deliverImmediately)
        }
        settings.onChange.append { [weak self] _ in self?.changed() }
        if let f = following, f.pid > 0, Addon.alive(f.pid) {
            mode = f.mode
            follow(f.pid)
            listen()
            govern(f.mode == "tidewall", post: false)
        }
        post()
    }

    // MARK: from Tidewall

    @objc private func hello(_ n: Notification) {
        guard let info = n.userInfo, let pid = (info["pid"] as? NSNumber)?.int32Value, pid > 0 else { return }
        let named = (info["menuBar"] as? [String: Any])?[Addon.id] as? String
        // A Tidewall that names no mode for this add-on doesn't know it: from the Tidewall it follows, that means the
        // icon is needed again; from another one (a test copy beside the real one) it isn't addressed to Lidfall at all.
        guard named != nil || pid == tidewall else { return Addon.log("[addon] hello from \(pid), not for \(Addon.id)") }
        Addon.log("[addon] hello from \(pid): \(named ?? "no mode")")
        mode = named
        follow(pid)
        listen()
        govern(named == "tidewall" && Addon.alive(pid), post: false)
        post()
    }

    /// (Re)starts the 150 s wait for the next hello.
    private func listen() {
        silence?.invalidate()
        let t = Timer(timeInterval: patience, repeats: false) { [weak self] _ in
            Addon.log("[addon] no hello for \(Int(self?.patience ?? 0)) s")
            self?.govern(false)
        }
        t.tolerance = min(5, patience / 10)
        RunLoop.main.add(t, forMode: .common)
        silence = t
    }

    @objc private func set(_ n: Notification) {
        guard let info = n.userInfo, info["id"] as? String == Addon.id, let key = info["key"] as? String, let value = info["value"] else { return }
        let ok = settings.apply(key, value)
        Addon.log("[addon] set \(key): \(ok ? "applied" : "ignored")")
        changed()                           // either way the state goes back, so Tidewall shows what was really kept
    }

    @objc private func action(_ n: Notification) {
        guard let info = n.userInfo, info["id"] as? String == Addon.id, let what = info["action"] as? String else { return }
        Addon.log("[addon] action \(what)")
        if what == "open" { return onOpen(Addon.rect(info["anchor"])) }
        if Addon.actions.contains(what) { onAction(what) }
    }

    /// Only a socket of this user's, in a folder of this user's: anything else is no one's preview to draw.
    @objc private func preview(_ n: Notification) {
        guard let info = n.userInfo, info["id"] as? String == Addon.id else { return }
        if info["stop"] as? Bool == true { Addon.log("[addon] preview: stop"); return onPreview(nil) }
        var st = stat()
        guard let path = info["socket"] as? String, path.hasPrefix("/"), path.utf8.count < 104, lstat(path, &st) == 0,
              st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid() else { return Addon.log("[addon] preview: not a socket of ours") }
        Addon.log("[addon] preview at \(path)")
        onPreview(path)
    }

    // MARK: from the panel

    @objc private func panelSet(_ n: Notification) {
        guard let info = n.userInfo, info["id"] as? String == Addon.id, let key = info["key"] as? String, let value = info["value"] else { return }
        let ok = settings.apply(key, value, panelKeys: true)
        Addon.log("[panel] set \(key): \(ok ? "applied" : "ignored")")
        changed()
    }

    @objc private func panelAction(_ n: Notification) {
        guard let info = n.userInfo, info["id"] as? String == Addon.id, let what = info["action"] as? String else { return }
        Addon.log("[panel] action \(what)")
        onAction(what)
    }

    // MARK: Tidewall's process

    /// Watches Tidewall's process, so the icon comes back the moment it ends.
    private func follow(_ pid: pid_t) {
        guard pid != tidewall || exitWatch == nil else { return }
        exitWatch?.cancel()
        tidewall = pid
        let s = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        s.setEventHandler { [weak self] in self?.ended(pid) }
        s.resume()
        exitWatch = s
        if !Addon.alive(pid) { ended(pid) }                 // (it ended before the watch began)
    }

    private func ended(_ pid: pid_t) {
        guard pid == tidewall else { return }
        Addon.log("[addon] Tidewall (\(pid)) ended")
        exitWatch?.cancel()
        exitWatch = nil
        tidewall = 0
        mode = nil
        silence?.invalidate()
        govern(false)
    }

    private func govern(_ on: Bool, post again: Bool = true) {
        guard on != governed else { return }
        governed = on
        onGoverned(on)
        if again { post() }
    }

    /// Asks Tidewall for something only it can give (openPanel: send `open` with your button's anchor).
    func request(_ what: String) {
        Addon.log("[addon] request \(what)")
        DistributedNotificationCenter.default().postNotificationName(Name.request, object: nil, userInfo: ["id": Addon.id, "request": what],
                                                                     deliverImmediately: true)
    }

    static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    // MARK: to Tidewall and the panel

    /// A setting changed: the state goes out once, for a burst of changes (a slider being dragged).
    func changed() {
        guard !posting else { return }
        posting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.posting = false
            self?.post()
        }
    }

    func post() {
        let d = DistributedNotificationCenter.default()
        let info: [String: Any] = ["id": Addon.id, "pid": Int(getpid()), "version": Addon.version, "values": settings.wireValues, "menuHidden": governed]
        d.postNotificationName(Name.state, object: nil, userInfo: info, deliverImmediately: true)
        if panelOpen { postPanel() }
    }

    /// The panel's state: Tidewall's, the panel's own settings, and what only the agent knows.
    func postPanel() {
        var info: [String: Any] = ["id": Addon.id, "pid": Int(getpid()), "version": Addon.version, "values": settings.wireValues,
                                   "governed": governed, "menuBarIcon": settings.menuBarIcon, "governedNoteSeen": settings.bool("governedNoteSeen"),
                                   "closeNoteSeen": settings.bool("closeNoteSeen")]
        info.merge(panelExtras()) { a, _ in a }
        DistributedNotificationCenter.default().postNotificationName(Name.panelState, object: nil, userInfo: info, deliverImmediately: true)
    }

    /// [x, y, w, h] in AppKit screen coordinates; nil for anything else.
    static func rect(_ v: Any?) -> CGRect? {
        guard let a = v as? [NSNumber], a.count == 4 else { return nil }
        let n = a.map(\.doubleValue)
        guard n.allSatisfy({ $0.isFinite && abs($0) < 100_000 }), n[2] >= 0, n[3] >= 0 else { return nil }
        return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    /// What a test copy is doing, for the test that runs it (the real copy says nothing).
    static func log(_ s: String) {
        guard isTestCopy || UserDefaults.standard.bool(forKey: "verbose") else { return }
        print(s)
        fflush(stdout)
        // (a test copy started through LaunchServices has no stdout to read: -logTo <file>)
        if isTestCopy, let path = UserDefaults.standard.string(forKey: "logTo"), let h = FileHandle(forWritingAtPath: path) ?? {
            FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path) }() {
            h.seekToEndOfFile()
            h.write(Data((s + "\n").utf8))
            try? h.close()
        }
    }
}
