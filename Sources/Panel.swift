import AppKit
import Combine
import SwiftUI

/// The window's view of Lidfall: what the agent last said (its state message), and the live lid angle, which the window
/// reads itself. Every change goes to the agent as a `set`; the agent saves it and answers with its state.
final class PanelModel: ObservableObject {
    enum Page: String, CaseIterable { case effect = "Effect", settings = "Settings", about = "About" }
    @Published var page = Page.effect
    @Published var enabled = true
    @Published var effect = Effect.ghost
    @Published var strength = 0.5
    @Published var startAngle = 90.0
    @Published var stillDelay = 2.0
    @Published var softness = 0.65
    @Published var shadow = 0.65
    @Published var clearWhenStill = true
    @Published var autoUpdate = true
    @Published var menuBarIcon = false
    @Published var capture = CaptureMode.live
    @Published var smoothness = "Display"
    @Published var angle: Double?
    @Published var permitted = true
    @Published var sensor = true
    @Published var governed = false
    @Published var governedNoteSeen = true
    @Published var reduceMotion = false
    @Published var tidewall = "none"                    // none, tidewall, both (what Tidewall's menu does for Lidfall)
    @Published var tidewallInstalled = false
    @Published var login: Bool?                         // nil: not for a test copy
    @Published var update: [String: String] = [:]
    @Published var version = Addon.version
    @Published var connected = false
    /// The effect under the pointer in the row of tiles: the preview plays it while it's there.
    @Published var hover: Effect?
    @Published var thumbnails: [Effect: NSImage] = [:]
    /// The preview MacBook.
    let preview = PreviewDriver()
    /// Shots: no messages, no sensor; the preview is a picture at this angle.
    var pretend = false
    /// (shots) the preview drawn as following your lid
    var shotFollowing = false
    var still: CGImage?
    var onClose: () -> Void = {}
    private var bag = Set<AnyCancellable>()

    init() {
        $effect.combineLatest($hover).sink { [weak self] e, h in self?.preview.effect = h ?? e }.store(in: &bag)
        $startAngle.sink { [weak self] s in self?.preview.start = s }.store(in: &bag)
        $strength.combineLatest($softness, $shadow).sink { [weak self] a, b, c in self?.preview.look = Look(strength: a, softness: b, shadow: c) }.store(in: &bag)
    }

    /// The window opened: its tiles and its MacBook are made off the main thread.
    func warm() {
        preview.make()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = Thumbnails.make(width: 248, height: 162, progress: 0.42)
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { self?.thumbnails = t } }
        }
    }

    func stop() { preview.stop() }

    func go(_ p: Page) { withAnimation(.easeInOut(duration: 0.18)) { page = p } }

    /// A reading of the real lid.
    func lid(_ r: Reading) {
        if angle.map({ Int($0.rounded()) }) != Int(r.angle.rounded()) { angle = r.angle }
        preview.motion.lid(r)
    }

    func take(_ info: [String: Any]) {
        connected = true
        if let v = info["values"] as? [String: Any] {
            enabled = v["enabled"] as? Bool ?? enabled
            effect = (v["effect"] as? String).flatMap(Effect.init) ?? effect
            capture = (v["capture"] as? String).flatMap(CaptureMode.init) ?? capture
            smoothness = v["smoothness"] as? String ?? smoothness
            for (k, p) in [("strength", \PanelModel.strength), ("startAngle", \.startAngle), ("stillDelay", \.stillDelay), ("softness", \.softness), ("shadow", \.shadow)] as [(String, ReferenceWritableKeyPath<PanelModel, Double>)] {
                if let n = v[k] as? Double, abs(self[keyPath: p] - n) > 1e-9 { self[keyPath: p] = n }
            }
            clearWhenStill = v["clearWhenStill"] as? Bool ?? clearWhenStill
            autoUpdate = v["autoUpdate"] as? Bool ?? autoUpdate
        }
        menuBarIcon = info["menuBarIcon"] as? Bool ?? menuBarIcon
        governed = info["governed"] as? Bool ?? governed
        governedNoteSeen = info["governedNoteSeen"] as? Bool ?? governedNoteSeen
        permitted = info["permitted"] as? Bool ?? permitted
        sensor = info["sensor"] as? Bool ?? sensor
        tidewall = info["tidewall"] as? String ?? tidewall
        login = info["login"] as? Bool
        update = info["update"] as? [String: String] ?? update
        version = info["version"] as? String ?? version
        reduceMotion = info["reduceMotion"] as? Bool ?? reduceMotion
        if angle == nil, let a = info["angle"] as? Double { angle = a }
    }

    func set(_ key: String, _ value: Any) {
        guard !pretend else { return }
        DistributedNotificationCenter.default().postNotificationName(Addon.Name.panelSet, object: nil, userInfo: ["id": Addon.id, "key": key, "value": value],
                                                                     deliverImmediately: true)
    }

    func act(_ a: String) {
        guard !pretend else { return }
        DistributedNotificationCenter.default().postNotificationName(Addon.Name.panelAction, object: nil, userInfo: ["id": Addon.id, "action": a],
                                                                     deliverImmediately: true)
    }

    func bind<T>(_ p: ReferenceWritableKeyPath<PanelModel, T>, _ key: String, wire: @escaping (T) -> Any = { $0 }) -> Binding<T> {
        Binding(get: { self[keyPath: p] }, set: { self[keyPath: p] = $0; self.set(key, wire($0)) })
    }

    /// The effect the preview and the card show: the one under the pointer, or the chosen one.
    var shown: Effect { hover ?? effect }
}

// MARK: the family's look (Tidewall's window, in Lidfall's blue hour)

enum Look2 {
    static let accent = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.557, green: 0.635, blue: 1.0, alpha: 1) : NSColor(srgbRed: 0.373, green: 0.459, blue: 0.886, alpha: 1)
    })
    /// Filled buttons, switches and sliders: deep enough for white text in both modes.
    static let accentFill = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.329, green: 0.392, blue: 0.851, alpha: 1) : NSColor(srgbRed: 0.290, green: 0.361, blue: 0.808, alpha: 1)
    })
    static let accentSoft = accent.opacity(0.14)
    static let main = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.110, green: 0.110, blue: 0.118, alpha: 1) : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.953, alpha: 1)
    })
    static let card = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1) : .white
    })
    static let stage = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.125, green: 0.129, blue: 0.145, alpha: 1) : NSColor(srgbRed: 0.918, green: 0.925, blue: 0.945, alpha: 1)
    })
    static let line = Color.primary.opacity(0.09)
}

private struct CardBack: ViewModifier {
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Look2.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 4)
    }
}
extension View { fileprivate func card(_ r: CGFloat = 12) -> some View { modifier(CardBack(radius: r)) } }

// MARK: the window

struct SettingsView: View {
    @ObservedObject var m: PanelModel

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(m: m).frame(width: 220)
            ZStack(alignment: .topLeading) {
                Look2.main
                Group {
                    switch m.page {
                    case .effect: EffectPage(m: m)
                    case .settings: SettingsPage(m: m)
                    case .about: AboutPage(m: m)
                    }
                }
                .transition(.opacity)
                .id(m.page)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: PanelHost.size.width, height: PanelHost.size.height)
        .ignoresSafeArea()                                      // (the page lays out its own title-bar room)
        .tint(Look2.accentFill)
    }
}

private struct Sidebar: View {
    @ObservedObject var m: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 54)
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().interpolation(.high).frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lidfall").font(.system(size: 17, weight: .semibold))
                    Text("Lid-angle effects").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 22)
            VStack(spacing: 2) {
                NavRow(m: m, page: .effect, icon: "macbook")
                NavRow(m: m, page: .settings, icon: "slider.horizontal.3")
                NavRow(m: m, page: .about, icon: "info.circle")
            }
            .padding(.horizontal, 10)
            Spacer()
            StatusCard(m: m).padding(10)
        }
    }
}

private struct NavRow: View {
    @ObservedObject var m: PanelModel
    let page: PanelModel.Page
    let icon: String
    @State private var hover = false
    var body: some View {
        Button { m.go(page) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14, weight: .regular)).frame(width: 20).foregroundStyle(m.page == page ? Look2.accent : .secondary)
                Text(page.rawValue).font(.system(size: 13.5))
                Spacer()
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(m.page == page ? Color.primary.opacity(0.08) : hover ? Color.primary.opacity(0.04) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(m.page == page ? .isSelected : [])
    }
}

/// The sidebar's foot, as Tidewall's "now showing" card: is Lidfall on, what it waits for, the lid live, and the switch.
private struct StatusCard: View {
    @ObservedObject var m: PanelModel
    private var state: (dot: Color, title: String, detail: String) {
        if !m.sensor { return (.secondary, "No lid sensor", "This Mac has no lid angle sensor.") }
        if !m.enabled { return (Color.secondary.opacity(0.6), "Off", "Your desktop won’t move when you close the lid.") }
        if m.shownNeedsPermission { return (.orange, "Playing Dusk for now", "Until Screen Recording is allowed.") }
        return (.green, "On · \(m.effect.rawValue)", "Plays below \(Int(m.startAngle.rounded()))°")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle().fill(state.dot).frame(width: 8, height: 8)
                Text(state.title).font(.system(size: 12.5, weight: .semibold))
            }
            Text(state.detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if m.sensor {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("Lid at").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Text(m.angle.map { "\(Int($0.rounded()))°" } ?? "–").font(.system(size: 22, weight: .medium)).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
            if m.sensor {
                Button { m.enabled.toggle(); m.set("enabled", m.enabled) } label: {
                    Text(m.enabled ? "Turn Off" : "Turn On").font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(SoftButton())
                .help(Settings.field("enabled")?.help ?? "")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

private struct SoftButton: ButtonStyle {
    @Environment(\.isEnabled) private var on
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look2.card.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.06), radius: 1, y: 0.5)
            .opacity(on ? 1 : 0.5)
    }
}

extension PanelModel {
    /// The chosen effect needs Screen Recording, which isn't granted yet (Dusk plays meanwhile).
    var shownNeedsPermission: Bool { effect.needsDesktop && !permitted }
}

// MARK: Effect

private struct PageTitle: View {
    let title: String, sub: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(sub).font(.system(size: 13.5)).foregroundStyle(.secondary)
        }
    }
}

private struct EffectPage: View {
    @ObservedObject var m: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // a note, when there is one, takes the subtitle's place: nothing under it moves
            if let note = Banner.note(m) {
                Text("Effect").font(.system(size: 26, weight: .bold))
                BannerCard(note: note).padding(.top, 8)
            } else {
                PageTitle(title: "Effect", sub: "Start to close the lid and your desktop goes with it.")
            }
            HStack(alignment: .top, spacing: 16) {
                Stage(m: m)
                EffectCard(m: m)
            }
            .frame(height: Scene.pointSize.height)                   // (the card as tall as the preview, never taller)
            .padding(.top, 18)
            Text("All effects").font(.system(size: 15, weight: .semibold)).padding(.top, 24)
            Tiles(m: m).padding(.top, 10)
        }
        .padding(.horizontal, 32).padding(.top, 54).padding(.bottom, 24)
    }
}

/// One note at a time, the most useful first: no sensor, off, the permission, Tidewall now carrying the controls,
/// Reduce Motion.
private enum Banner {
    struct Note { let icon, text: String; var button: String? = nil; var prominent = true; var action: () -> Void = {} }
    static func note(_ m: PanelModel) -> Note? {
        if !m.sensor { return Note(icon: "exclamationmark.triangle", text: "This Mac has no lid angle sensor, so there’s nothing for Lidfall to follow. The preview still shows each effect.") }
        if !m.enabled { return Note(icon: "power", text: "Lidfall is off. Your desktop stays put when you close the lid.") }   // (Turn On is in the sidebar: one button for it)
        if m.shownNeedsPermission {
            return Note(icon: "rectangle.dashed.badge.record",
                        text: "\(m.effect.rawValue) needs Screen Recording. Until you allow it, Dusk plays.")
        }
        if m.governed && !m.governedNoteSeen {
            return Note(icon: "menubar.rectangle", text: "Lidfall’s controls are in Tidewall’s menu now. You can still change everything here.",
                        button: "OK", prominent: false) { m.governedNoteSeen = true; m.set("governedNoteSeen", true) }
        }
        if m.reduceMotion && m.effect != .dusk { return Note(icon: "figure.walk.motion", text: "Reduce Motion is on, so Lidfall plays Dusk whichever effect you pick.") }
        return nil
    }

    static func allowScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }
}

private struct BannerCard: View {
    let note: Banner.Note
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: note.icon).font(.system(size: 15)).foregroundStyle(Look2.accent).frame(width: 22)
            Text(note.text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let b = note.button {
                if note.prominent { Button(b, action: note.action).buttonStyle(.borderedProminent).controlSize(.regular) }
                else { Button(b, action: note.action).buttonStyle(.bordered).controlSize(.regular) }   // (a dismissal isn't the page's main action)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look2.accentSoft))
    }
}

/// The preview: a MacBook whose lid closes as its screen plays the effect.
private struct Stage: View {
    @ObservedObject var m: PanelModel
    @ObservedObject var driver: PreviewDriver
    init(m: PanelModel) { self.m = m; driver = m.preview }
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Look2.card, Look2.stage], startPoint: .top, endPoint: .bottom)
            MacBookView(driver: driver, still: m.still).frame(width: Scene.pointSize.width, height: Scene.pointSize.height)
                .accessibilityLabel("Preview of \(m.shown.rawValue): a MacBook closing its lid. Drag it up or down to move the lid.")
            // the dashed lid's label, at its top corner, as the camera puts it
            let at = Scene.startLabel(start: m.startAngle)
            Text("Plays below \(Int(m.startAngle.rounded()))°").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look2.accent)
                .fixedSize().frame(width: 140, alignment: .trailing)
                .position(x: at.x - 76, y: at.y - 2)
            VStack(alignment: .leading) {
                HStack(alignment: .top) {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(m.pretend ? Int(m.stillAngle) : driver.shownAngle)°").font(.system(size: 20, weight: .regular)).monospacedDigit()
                        Text(following ? "your lid" : "preview").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack {
                    Spacer()
                    Label(hint, systemImage: following ? "laptopcomputer" : "hand.draw").font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(.thinMaterial))
                    Spacer()
                }
            }
            .padding(16)
            .allowsHitTesting(false)
        }
        .frame(width: Scene.pointSize.width, height: Scene.pointSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
    private var following: Bool { m.pretend ? m.shotFollowing : driver.motion.following }
    private var hint: String {
        if following { return "Following your lid" }
        if m.pretend { return "Drag the lid up or down" }
        return driver.motion.holding ? "Let go and it plays on its own again" : "Drag the lid up or down"
    }
}

extension PanelModel { var stillAngle: Double { UserDefaults.standard.double(forKey: "shotAngle") > 0 ? UserDefaults.standard.double(forKey: "shotAngle") : 104 } }

private struct Chip: View {
    let text: String
    var tint = false
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(tint ? Look2.accent : .primary)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(.regularMaterial))
    }
}

private struct EffectCard: View {
    @ObservedObject var m: PanelModel
    /// While the pointer is over another effect's tile the whole page shows that one: the preview plays it and the card
    /// describes it (a card about the chosen effect beside a preview of another read as a contradiction to three critics).
    private var previewing: Bool { m.hover != nil && m.hover != m.effect }
    /// What the card says about the shown effect, in one short line. Nothing the banner or the sidebar already says.
    private var state: (dot: Color, text: String)? {
        let e = m.effect
        if previewing { return (Look2.accent, "Click its tile to use it") }
        if !m.sensor || !m.enabled { return nil }
        if e.needsDesktop && !m.permitted { return (.orange, "Needs Screen Recording") }
        if m.reduceMotion && e != .dusk { return (.orange, "Dusk plays instead (Reduce Motion)") }
        return (.green, "In use")
    }
    private var waiting: Bool { !previewing && m.effect.needsDesktop && !m.permitted && m.sensor && m.enabled }
    private var caption: String? {
        if previewing || !m.sensor || !m.enabled { return nil }
        if waiting { return "The picture never leaves this Mac." }
        return "Plays once on your screen. Press Esc to stop it."
    }
    var body: some View {
        let e = m.shown
        VStack(alignment: .leading, spacing: 0) {
            Text(e.rawValue).font(.system(size: 22, weight: .bold))
            Text(e.about).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if let state {
                StateChip(dot: state.dot, text: state.text).padding(.top, 14)
            }
            if !waiting && m.sensor {
                Label(e.needsDesktop ? "Uses Screen Recording" : "Needs no permission", systemImage: e.needsDesktop ? "rectangle.dashed.badge.record" : "checkmark.shield")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 8)
            }
            Spacer(minLength: 16)
            if waiting {
                Button { allow() } label: {
                    Text("Allow Screen Recording…").font(.system(size: 13.5, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                Button { m.act("try") } label: { Text("Try Dusk").frame(maxWidth: .infinity).frame(height: 24) }
                    .buttonStyle(.bordered)
                    .padding(.top, 8)
            } else if m.enabled && m.sensor && !previewing {
                Button { m.act("try") } label: {
                    Text("Try It").font(.system(size: 13.5, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
            }
            if let caption { Text(caption).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 7) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)   // (the preview's height, its button at the foot)
        .card()
    }
    private func allow() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }
}

private struct StateChip: View {
    let dot: Color, text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(dot).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

private struct Tiles: View {
    /// Fixed, whatever note the page shows: (the page's width less its margins, less six gaps) / 7.
    static let width = ((PanelHost.size.width - 220 - 64 - 60) / 7).rounded(.down)
    @ObservedObject var m: PanelModel
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Effect.allCases) { e in Tile(m: m, e: e).frame(width: Tiles.width) }
        }
    }
}

private struct Tile: View {
    @ObservedObject var m: PanelModel
    let e: Effect
    var body: some View {
        let on = m.effect == e, hover = m.hover == e
        Button { m.effect = e; m.set("effect", e.rawValue) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06))
                    if let img = m.thumbnails[e] { Image(nsImage: img).resizable().transition(.opacity) }
                }
                .aspectRatio(1.53, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(on ? Look2.accent : Color.primary.opacity(hover ? 0.16 : 0.08), lineWidth: on ? 2 : 1))
                .brightness(hover && !on ? 0.06 : 0)
                HStack(spacing: 4) {
                    Text(e.rawValue).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color.primary : Color.primary.opacity(0.72))
                    if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Look2.accent) }
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) {
                if inside { m.hover = e } else if m.hover == e { m.hover = nil }
            }
        }
        .help(e.about)
        .accessibilityLabel(e.rawValue)
        .accessibilityHint(e.about)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Settings

private struct SettingsPage: View {
    @ObservedObject var m: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(title: "Settings", sub: "When it plays, how it looks, and how Lidfall runs.")
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 20) {
                    GroupBox2(title: "When it plays") {
                        SliderRow(label: "Plays below", help: "The lid angle where the effect begins. Nudges under 3° do nothing.",
                                  value: m.bind(\.startAngle, "startAngle"), range: 40...140, step: 1, text: "\(Int(m.startAngle.rounded()))°")
                        RowX(label: "Clear when still", help: "Hold the lid still at any angle and your desktop comes back, so you can work at that angle.") {
                            Toggle("", isOn: m.bind(\.clearWhenStill, "clearWhenStill")).toggleStyle(.switch).labelsHidden().controlSize(.small)
                        }
                        SliderRow(label: "Clear after", value: m.bind(\.stillDelay, "stillDelay"), range: 1...5, step: 0.5,
                                  text: m.stillDelay == 1 ? "1 second" : m.stillDelay.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(m.stillDelay)) seconds" : String(format: "%.1f seconds", m.stillDelay),
                                  dim: !m.clearWhenStill)
                            .disabled(!m.clearWhenStill)
                    }
                    GroupBox2(title: "Look") {
                        SliderRow(label: "Softness", help: "How much your desktop blurs as the lid comes down.",
                                  value: m.bind(\.softness, "softness"), range: 0...1, step: 0.01, text: "\(Int((m.softness * 100).rounded()))%")
                        SliderRow(label: "Strength", help: "How far the effect goes at each angle.", value: m.bind(\.strength, "strength"), range: 0...1, step: 0.01,
                                  text: abs(m.strength - 0.5) < 0.03 ? "Normal" : m.strength < 0.5 ? "Gentler" : "Stronger")
                        SliderRow(label: "Shadow", help: "How dark it gets toward the edges.",
                                  value: m.bind(\.shadow, "shadow"), range: 0...1, step: 0.01, text: "\(Int((m.shadow * 100).rounded()))%")
                    }
                }
                VStack(alignment: .leading, spacing: 20) {
                    GroupBox2(title: "While the lid closes") {
                        StackRow(label: "Desktop", help: !m.effect.needsDesktop ? "Dusk draws over your desktop, so it needs no picture of it."
                                 : m.capture == .live ? "Windows and videos keep moving as the lid closes." : "One picture as the lid starts to close. Lighter on your Mac.") {
                            Picker("", selection: m.bind(\.capture, "capture", wire: { $0.rawValue })) {
                                Text("Live").tag(CaptureMode.live)
                                Text("Still frame").tag(CaptureMode.still)
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(!m.effect.needsDesktop)
                        }
                        StackRow(label: "Smoothness", help: m.smoothness == "60" ? "60 frames a second, always." : "As smooth as your display on power, 60 Hz on battery.") {
                            Picker("", selection: m.bind(\.smoothness, "smoothness")) {
                                Text("Automatic").tag("Display")
                                Text("60 Hz").tag("60")
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                    }
                    GroupBox2(title: "General") {
                        if m.tidewall == "none" {
                            RowX(label: "Menu bar icon", help: "Opens this window from the menu bar.") {
                                Toggle("", isOn: m.bind(\.menuBarIcon, "menuBarIcon")).toggleStyle(.switch).labelsHidden().controlSize(.small)
                            }
                            if let on = m.login {
                                RowX(label: "Open at login", help: "Starts Lidfall quietly when you log in.") {
                                    Toggle("", isOn: Binding(get: { on }, set: { m.login = $0; m.act($0 ? "loginOn" : "loginOff") }))
                                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                                }
                            }
                        } else {
                            RowX(label: "Started by Tidewall", help: "Tidewall starts Lidfall and shows its controls in its own menu.") { EmptyView() }
                        }
                        RowX(label: "Update automatically", help: "Looks for a new version now and then, and installs it while you’re away.") {
                            Toggle("", isOn: m.bind(\.autoUpdate, "autoUpdate")).toggleStyle(.switch).labelsHidden().controlSize(.small)
                        }
                    }
                }
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 32).padding(.top, 54).padding(.bottom, 24)
    }
}

private struct GroupBox2<C: View>: View {
    let title: String
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 14)
            VStack(spacing: 0) {
                _VariadicView.Tree(Separated()) { content }
            }
            .card()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Rows with a hairline between them, as System Settings and Tidewall draw them.
private struct Separated: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        ForEach(children) { child in
            child
            if child.id != children.last?.id { Rectangle().fill(Look2.line).frame(height: 0.5).padding(.leading, 14) }
        }
    }
}

/// A row whose control sits beside its label, with the help under both, the row's full width.
private struct StackRow<C: View>: View {
    let label: String
    var help: String? = nil
    @ViewBuilder let control: C
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 13))
                Spacer(minLength: 8)
                control
            }
            if let help { Text(help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}

private struct RowX<C: View>: View {
    let label: String
    var help: String? = nil
    var dim = false
    @ViewBuilder let control: C
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 13))
                if let help { Text(help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .opacity(dim ? 0.5 : 1)
            Spacer(minLength: 6)
            control
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(minHeight: 52)
    }
}

/// A slider row: the label and the value on one line, the slider the row's full width under them, the help under
/// that (beside a slider, help text wraps into a narrow column).
private struct SliderRow: View {
    let label: String
    var help: String? = nil
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.system(size: 13))
                Spacer()
                Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            // continuous as you drag; the value is rounded to its step on the way to the agent
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step }), in: range)
                .controlSize(.small)
                .accessibilityLabel(label)
                .accessibilityValue(text)
            if let help { Text(help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .opacity(dim ? 0.5 : 1)
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}

// MARK: About

private struct AboutPage: View {
    @ObservedObject var m: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(title: "About", sub: "A small Mac app that reads your MacBook’s hinge.")
            HStack(alignment: .top, spacing: 26) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().interpolation(.high).frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Lidfall").font(.system(size: 24, weight: .bold))
                        Text("Version \(m.version)").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Text("Start to close the lid and your desktop goes with it. Open it again and everything is where it was. At rest it costs next to nothing and captures nothing, only listening to the lid. While the lid closes, most effects bend a picture of your screen, which never leaves this Mac.")
                        .font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460, alignment: .leading)
                    HStack(spacing: 10) {
                        if m.update["state"] == "ready" {
                            Button("Restart to Update") { m.act("restartToUpdate") }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Check for Updates") { m.act("checkUpdate") }
                        }
                        if let t = m.update["text"], !t.isEmpty { Text(t).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Free software under the GNU GPL, version 3.")
                        Text("Inspired by Shivam Chopra’s Foldbook.")
                        Text("Reading the lid sensor was first shown by Sam Henri Gold’s LidAngleSensor.")
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460, alignment: .leading)
                    HStack(spacing: 10) {
                        Button("Lidfall on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/Keshav-Madhav/lidfall")!) }
                        Button(m.tidewall != "none" || m.tidewallInstalled ? "Open in Tidewall" : "About Tidewall") { tidewallLink() }
                    }
                    .padding(.top, 4)
                    Rectangle().fill(Look2.line).frame(height: 0.5).padding(.top, 6)
                    HStack {
                        Text("Quitting stops the effect until you open Lidfall again.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Quit Lidfall", role: .destructive) { m.act("quit"); m.onClose() }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .padding(.top, 22)
        }
        .padding(.horizontal, 32).padding(.top, 54).padding(.bottom, 24)
    }

    private func tidewallLink() {
        if m.tidewall != "none" || m.tidewallInstalled {
            DistributedNotificationCenter.default().postNotificationName(.init("app.tidewall.show"), object: nil, userInfo: ["page": "addons", "id": Addon.id],
                                                                         deliverImmediately: true)
            if m.tidewall == "none", let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.tidewall") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        } else {
            NSWorkspace.shared.open(URL(string: "https://tidewall.keshav-madhav.com")!)
        }
    }
}
