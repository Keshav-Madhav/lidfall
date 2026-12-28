import Foundation

/// The effects. Six bend a picture of the desktop and need Screen Recording; Dusk draws over the real desktop through
/// a transparent window and needs nothing.
enum Effect: String, CaseIterable, Identifiable {
    case card = "Card", ghost = "Ghost", hinge = "Hinge", roll = "Roll", fold = "Fold", drain = "Drain", dusk = "Dusk"   // (Card, the default, first)
    var id: String { rawValue }
    /// Its fragment function in Shaders.metal.
    var function: String { rawValue.lowercased() }
    var needsDesktop: Bool { self != .dusk }
    /// One line, for the panel.
    var about: String {
        switch self {
        case .ghost: return "Your desktop shrinks away, pale and see-through."
        case .hinge: return "Your desktop swells toward you from the hinge as the dark closes in."
        case .card: return "Your desktop tips back from the hinge like a card."
        case .roll: return "Your desktop rolls up like a poster, from the top down, leaving the dark behind it."
        case .fold: return "Your desktop creases into panels, like a map."
        case .drain: return "Your desktop drains away from the top down, like water."
        case .dusk: return "Night falls from the top, with a soft light along the bottom."
        }
    }
}

/// How the desktop is pictured during a fold.
enum CaptureMode: String, CaseIterable, Identifiable {
    case live = "Live", still = "Still"
    var id: String { rawValue }
    var label: String { self == .live ? "Live" : "Still frame" }
}

/// Lidfall's settings. The agent is the only process that writes them (the panel and Tidewall send `set` and read the
/// state back), so this class holds plain values and calls back on a change: the agent never loads SwiftUI or Combine.
/// A change made from outside (`defaults write app.lidfall effect Dusk`) reaches it too: it observes every key, which
/// also has the preferences daemon send it others' writes at once (without an observer a running copy could go on
/// reading its cached value: in the live session one such change never took).
final class Settings: NSObject {
    static let shared = Settings()

    /// Where a test keeps its settings instead of yours: a test copy (`-addonID` other than lidfall) and the offline
    /// checks have a domain of their own, so no test can change the real ones. nil: the app's own.
    static let scratch: String? = {
        if Addon.isTestCopy { return "app.lidfall.test-" + Addon.id }
        return CommandLine.arguments.contains("--check") ? "app.lidfall.check" : nil
    }()
    let store = Settings.scratch.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    static let defaults: [String: Any] = [
        "enabled": true, "effect": Effect.card.rawValue, "strength": 0.5, "startAngle": 90.0, "clearWhenStill": true,
        "stillDelay": 2.0, "softness": 0.65, "shadow": 0.65, "capture": CaptureMode.live.rawValue, "smoothness": "Display",
        "autoUpdate": true,
        // the panel's own, never a Tidewall field
        "menuBarIcon": false, "governedNoteSeen": false, "closeNoteSeen": false,
    ]

    /// Called with the key after every change, wherever it came from.
    var onChange: [(String) -> Void] = []

    private override init() {
        super.init()
        store.register(defaults: Settings.defaults)
    }

    private var writing = false
    private var watching = false

    /// From now on a change made by another process calls `onChange` too (the agent; nobody else needs it).
    func watchOthers() {
        guard !watching else { return }
        watching = true
        for k in Settings.defaults.keys { store.addObserver(self, forKeyPath: k, options: [.new], context: nil) }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let k = keyPath, !(Thread.isMainThread && writing) else { return }   // (our own writes call back directly)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Addon.log("[settings] \(k) changed elsewhere")
            self.onChange.forEach { $0(k) }
        }
    }

    func bool(_ k: String) -> Bool { store.bool(forKey: k) }
    func number(_ k: String) -> Double { Settings.clamp(k, store.double(forKey: k)) }
    func word(_ k: String) -> String { store.string(forKey: k) ?? (Settings.defaults[k] as? String ?? "") }

    var enabled: Bool { bool("enabled") }
    var effect: Effect { Effect(rawValue: word("effect")) ?? .card }
    var capture: CaptureMode { CaptureMode(rawValue: word("capture")) ?? .live }
    var startAngle: Double { number("startAngle") }
    var clearWhenStill: Bool { bool("clearWhenStill") }
    var stillDelay: Double { number("stillDelay") }
    var strength: Double { number("strength") }
    var softness: Double { number("softness") }
    var shadow: Double { number("shadow") }
    var matchDisplay: Bool { word("smoothness") != "60" }
    var autoUpdate: Bool { bool("autoUpdate") }
    var menuBarIcon: Bool { bool("menuBarIcon") }

    func set(_ key: String, _ value: Any) {
        writing = true
        store.set(value, forKey: key)
        writing = false
        onChange.forEach { $0(key) }
    }

    /// Stores a value nobody needs to hear about now (the panel reads it when it next opens).
    func note(_ key: String, _ value: Any) {
        writing = true
        store.set(value, forKey: key)
        writing = false
    }
}

/// One setting as the panel shows it and Tidewall names it. Resources/TidewallAddon.json describes the same settings
/// for Tidewall's Add-ons page; `--check manifest` makes sure the two agree (keys, kinds, ranges, defaults, words).
struct Field {
    enum Kind: Equatable { case toggle, choice([String]), slider(ClosedRange<Double>) }
    let key: String, label: String, kind: Kind
    var help: String? = nil
    /// A choice's words, when they aren't its stored values.
    var words: [String]? = nil
}

extension Settings {
    /// Every setting Tidewall can see and change, in the panel's order. (enabled is the main switch.)
    static let fields: [Field] = [
        Field(key: "enabled", label: "Lidfall", kind: .toggle, help: "Off: nothing runs and nothing is captured."),
        // the Effect page's card
        Field(key: "effect", label: "Effect", kind: .choice(Effect.allCases.map(\.rawValue)),
              help: "How your desktop moves as the lid closes. All but Dusk need Screen Recording."),
        Field(key: "strength", label: "Strength", kind: .slider(0...1), help: "How far the effect goes at each angle."),
        Field(key: "softness", label: "Blur", kind: .slider(0...1), help: "How soft your desktop goes as the lid comes down."),
        Field(key: "shadow", label: "Shadow", kind: .slider(0...1), help: "How dark the edges of your desktop get."),
        // Settings: when it plays
        Field(key: "startAngle", label: "Effect starts at", kind: .slider(40...140), help: "The lid angle where the effect begins."),
        Field(key: "clearWhenStill", label: "Clear when the lid stops", kind: .toggle,
              help: "Hold the lid still at any angle and your desktop comes back."),
        Field(key: "stillDelay", label: "Clear after", kind: .slider(1...5), help: "How long the lid has to stay still first."),
        // while the lid closes
        Field(key: "capture", label: "Desktop", kind: .choice(CaptureMode.allCases.map(\.rawValue)),
              help: "Live: windows and videos keep moving as the lid closes. Still frame: one picture, taken as the lid starts to close, which uses less power.",
              words: CaptureMode.allCases.map(\.label)),
        Field(key: "smoothness", label: "Smoothness", kind: .choice(["Display", "60"]),
              help: "Automatic: as smooth as your display when plugged in, 60 Hz on battery.", words: ["Automatic", "60 Hz"]),
        Field(key: "autoUpdate", label: "Check for updates automatically", kind: .toggle,
              help: "Checks every 6 hours and installs updates while you’re away."),
    ]
    static func field(_ key: String) -> Field? { fields.first { $0.key == key } }
    static func range(_ key: String) -> ClosedRange<Double> {
        if case .slider(let r)? = field(key)?.kind { return r }
        return 0...1
    }
    static func clamp(_ key: String, _ v: Double) -> Double {
        let r = range(key)
        return v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : (defaults[key] as? Double ?? r.lowerBound)
    }

    /// A setting as Tidewall's messages carry it: a Bool, a number, or a choice's stored word.
    func wire(_ key: String) -> Any? {
        guard let f = Settings.field(key) else { return nil }
        switch f.kind {
        case .toggle: return bool(key)
        case .slider: return number(key)
        case .choice(let options): return options.contains(word(key)) ? word(key) : Settings.defaults[key]
        }
    }

    /// All of them, by key.
    var wireValues: [String: Any] {
        Dictionary(uniqueKeysWithValues: Settings.fields.compactMap { f in wire(f.key).map { (f.key, $0) } })
    }

    /// Changes one setting from a message, live (and saved, as every change is). A value of the wrong kind or an
    /// unknown key is ignored (false); a number out of range is brought into it. `panelKeys` also lets the panel's own
    /// settings through (Tidewall never sends them).
    @discardableResult
    func apply(_ key: String, _ value: Any, panelKeys: Bool = false) -> Bool {
        let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        if panelKeys, ["menuBarIcon", "governedNoteSeen", "closeNoteSeen"].contains(key) {
            guard isBool, let b = value as? Bool else { return false }
            set(key, b)
            return true
        }
        guard let f = Settings.field(key) else { return false }
        switch f.kind {
        case .toggle:
            guard isBool, let b = value as? Bool else { return false }
            set(key, b)
        case .slider:
            guard !isBool, let n = (value as? NSNumber)?.doubleValue, n.isFinite else { return false }
            set(key, Settings.clamp(key, n))
        case .choice(let options):
            guard let w = value as? String, options.contains(w) else { return false }
            set(key, w)
        }
        return true
    }
}
