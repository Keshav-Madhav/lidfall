import AppKit
import Combine
import SwiftUI

/// The window's view of Lidfall: what the agent last said (its state message), and the live lid angle, which the window
/// reads itself. Every change goes to the agent as a `set`; the agent saves it and answers with its state.
final class PanelModel: ObservableObject {
    enum Page: String, CaseIterable { case effect = "Effect", settings = "Settings", about = "About" }
    @Published var page = Page.effect
    @Published var enabled = true
    @Published var effect = Effect.card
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
    @Published var closeNoteSeen = false
    @Published var reduceMotion = false
    @Published var tidewall = "none"                    // none, tidewall, both (what Tidewall's menu does for Lidfall)
    @Published var tidewallInstalled = false
    @Published var login: Bool?                         // nil: not for a test copy
    @Published var update: [String: String] = [:]
    @Published var version = Addon.version
    @Published var connected = false
    /// The effect under the pointer in the row of tiles: the preview plays it while it's there.
    @Published var hover: Effect?
    /// Allow Screen Recording… was clicked: the note then says what to do in System Settings.
    @Published var askedPermission = false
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
        $reduceMotion.sink { [weak self] rm in self?.preview.motion.reduced = rm; self?.preview.orbit.reduced = rm }.store(in: &bag)
        Publishers.CombineLatest4($effect, $hover, $permitted, $reduceMotion).sink { [weak self] e, h, ok, rm in
            self?.preview.effect = h ?? PanelModel.plays(e, permitted: ok, reduceMotion: rm)   // (what will really play)
        }.store(in: &bag)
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
        closeNoteSeen = info["closeNoteSeen"] as? Bool ?? closeNoteSeen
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

    /// What a fold plays now: the chosen effect, or Dusk standing in (no Screen Recording yet, or Reduce Motion).
    static func plays(_ e: Effect, permitted: Bool, reduceMotion: Bool) -> Effect { (e.needsDesktop && !permitted) || reduceMotion ? .dusk : e }
    var plays: Effect { PanelModel.plays(effect, permitted: permitted, reduceMotion: reduceMotion) }
    /// Dusk is standing in for the chosen effect.
    var standIn: Bool { plays != effect }
    /// What the preview shows: the effect under the pointer, or what a fold plays now.
    /// What the drawing shows: the effect pointed at, else what will really play.
    var shown: Effect { hover ?? plays }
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
    /// The light on the preview's table under its MacBook: a faint lift in the dark, nothing in the light.
    static let pool = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 1, alpha: 0)
    })
    /// A disabled slider's knob: solid, a step down from white in both modes.
    static let knobOff = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(white: 0.55, alpha: 1) : NSColor(white: 0.93, alpha: 1)
    })
    /// The stand-in's colour: an amber dark enough to read on white (orange was about 2:1), orange in the dark.
    static let amber = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 1.0, green: 0.66, blue: 0.3, alpha: 1) : NSColor(srgbRed: 0.6, green: 0.32, blue: 0.0, alpha: 1)
    })
    /// A chosen segment: the card in light, a lighter grey in the dark (the dark card all but vanished in its well).
    static let raised = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.36, green: 0.36, blue: 0.38, alpha: 1) : .white
    })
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
    /// (shots) taller than the window, so a scrolling page is pictured whole
    var height = PanelHost.size.height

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
        .frame(width: PanelHost.size.width, height: height)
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
            if !m.menuBarIcon && m.tidewall == "none" && m.sensor && m.enabled && !m.closeNoteSeen {   // (until the window has closed once)   // (otherwise the way back is the icon, or Tidewall's menu; off, it isn't news)
                Text("Lidfall keeps running when you close this window. Open it again from Spotlight.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.bottom, 2)
            }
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

/// The sidebar's foot, as Tidewall's "now showing" card: is Lidfall on and what plays, with its switch. One line: what
/// the state means is said once, by the page's note.
private struct StatusCard: View {
    @ObservedObject var m: PanelModel
    private var state: (dot: Color, title: String) {
        if !m.sensor { return (.secondary, "No lid sensor") }
        if !m.enabled { return (Color.secondary.opacity(0.6), "Off") }
        if m.standIn { return (m.reduceMotion ? .green : .orange, "On · Dusk") }   // (orange only when something is yours to do: Reduce Motion is a choice, not a fault)          // (why: the page's note, the drawing's line and the dot's help)
        return (.green, "On · \(m.effect.rawValue)")
    }
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(state.dot).frame(width: 8, height: 8)
            Text(state.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 6)
            if m.sensor {
                Toggle("", isOn: Binding(get: { m.enabled }, set: { m.enabled = $0; m.set("enabled", $0) }))
                    .toggleStyle(FamilySwitch()).labelsHidden()
                    .help(Settings.field("enabled")?.help ?? "")
                    .accessibilityLabel("Lidfall")
            }
        }
        .padding(.horizontal, 12).frame(height: 48)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .help(m.standIn ? (m.reduceMotion ? "Dusk plays while Reduce Motion is on." : "Dusk plays until you allow Screen Recording.") : "")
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
            PageTitle(title: "Effect", sub: m.sensor ? "Start to close the lid and your desktop goes with it." : "What each effect does as a MacBook’s lid closes.")
            let note = Banner.note(m)
            if let note { BannerCard(note: note).padding(.top, 10) }
            HStack(alignment: .top, spacing: 16) {
                Stage(m: m)
                EffectCard(m: m)
            }
            .frame(height: Scene.pointSize.height)                   // (the card as tall as the preview, never taller)
            .padding(.top, note == nil ? 18 : 10)
            Color.clear.frame(height: note == nil ? 22 : 14)                 // (no heading: "Effect", "Effects" and the card's name competed)
            Tiles(m: m).padding(.top, 10)
        }
        .padding(.horizontal, 32).padding(.top, 54).padding(.bottom, 18)
    }
}

/// One note at a time, the most useful first, each with what to do about it: no sensor, off, the permission, Tidewall
/// now carrying the controls, Reduce Motion. Said here only (the sidebar has one word, the card none).
private enum Banner {
    enum Tone { case info, warning, quiet }
    struct Note { var icon: String; var title: String? = nil; let text: String; var button: String? = nil; var prominent = true; var tone = Tone.info; var image: NSImage? = nil; var action: () -> Void = {} }
    static func note(_ m: PanelModel) -> Note? {
        if !m.sensor { return Note(icon: "info.circle", text: "This Mac has no lid angle sensor that Lidfall can read. You can still preview every effect.", tone: .quiet) }
        if !m.enabled {
            return Note(icon: "power", text: "Lidfall is off. Your desktop stays put when you close the lid.", button: "Turn On", tone: .quiet) {
                m.enabled = true; m.set("enabled", true)
            }
        }
        if m.shownNeedsPermission {
            if m.askedPermission {
                return Note(icon: "rectangle.dashed.badge.record",
                            text: "Turn on Lidfall under Screen Recording in System Settings, then come back here. Until then, Dusk plays.",
                            button: "Open System Settings…") { openScreenRecordingSettings() }
            }
            return Note(icon: "rectangle.dashed.badge.record",
                        text: "\(m.effect.rawValue) works on a picture of your desktop, so it needs Screen Recording. The picture is never saved or sent. Until you allow it, Dusk plays.",
                        button: "Allow Screen Recording…") { m.askedPermission = true; allowScreenRecording() }
        }
        if m.governed && !m.governedNoteSeen {
            return Note(icon: "menubar.rectangle", text: "Lidfall’s controls are in Tidewall’s menu now. You can still change everything here.",
                        button: "OK", prominent: false, image: Tidewall.icon) { m.governedNoteSeen = true; m.set("governedNoteSeen", true) }
        }
        if m.reduceMotion && m.effect != .dusk {
            return Note(icon: "figure.walk.motion", text: "With Reduce Motion on, Lidfall plays Dusk, whichever effect you choose.", tone: .quiet)   // (no button: it isn't Lidfall's place to steer you off an accessibility setting)
        }
        return nil
    }

    static func allowScreenRecording() {
        if !CGRequestScreenCaptureAccess() { openScreenRecordingSettings() }
    }
    static func openScreenRecordingSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}

/// Tidewall's own icon, when it's on this Mac (read only).
enum Tidewall {
    static let icon: NSImage? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.tidewall").map { NSWorkspace.shared.icon(forFile: $0.path) }
}

private struct BannerCard: View {
    let note: Banner.Note
    var body: some View {
        HStack(spacing: 12) {
            if let img = note.image { Image(nsImage: img).resizable().interpolation(.high).frame(width: 24, height: 24) }
            else { Image(systemName: note.icon).font(.system(size: 15)).foregroundStyle(iconColor).frame(width: 22) }
            ((note.title.map { Text($0 + " ").fontWeight(.semibold) } ?? Text("")) + Text(note.text)).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let b = note.button {
                if note.prominent { Button(b, action: note.action).buttonStyle(.borderedProminent).controlSize(.regular).fixedSize() }
                else { Button(b, action: note.action).buttonStyle(SoftButton2()).fixedSize() }   // (a dismissal isn't the page's main action)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(minHeight: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
    }
    private var iconColor: Color { note.tone == .warning ? .orange : note.tone == .quiet ? .secondary : Look2.accent }
    private var fill: Color { note.tone == .warning ? Color.orange.opacity(0.13) : note.tone == .quiet ? Color.primary.opacity(0.05) : Look2.accentSoft }
}

/// A plain button on a card, as Tidewall's .btn: readable in both modes.
private struct SoftButton2: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Look2.card.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
    }
}

/// The preview: the 3D MacBook, from the front left, whose lid closes as its screen plays the effect. Its one angle readout says whose angle it is:
/// the demo's, or your lid's while it follows it. Drawn from the StagePart pieces, which Tidewall's live preview of
/// Lidfall (Embed) draws too, so the two look the same.
private struct Stage: View {
    @ObservedObject var m: PanelModel
    @ObservedObject var driver: PreviewDriver
    @State private var over = false
    init(m: PanelModel) { self.m = m; driver = m.preview }
    var body: some View {
        let st = StageState(m: m, driver: driver, over: over)
        ZStack(alignment: .topLeading) {
            StagePart.back
            // where the effect starts: a dashed lid, drawn under the MacBook, so where it's behind the lid the lid covers it;
            // in front of the lid (above the start) the part across the screen is drawn again, faintly, over it. Within a few
            // degrees of the lid the lid itself shows it. (It vanished above the start, then, drawn over the lid either
            // way, read as clutter across the screen, to critics.)
            if st.dashesUnder { StagePart.dashes(start: st.start).allowsHitTesting(false) }
            MacBookView(driver: driver, still: m.still).frame(width: Scene.pointSize.width, height: Scene.pointSize.height)
                .accessibilityLabel("Preview of \(m.shown.rawValue): a MacBook closing its lid. Drag the lid to move it, drag around it to turn the MacBook, double-click to turn it back.")
            StagePart.dashes(start: st.start).opacity(st.dashesOver).allowsHitTesting(false)
            // its label, above the dashed lid's top edge and the real lid's, whichever is higher there (over the lid's edge
            // it was grey on black, to critics)
            if st.showLabel {
                let at = st.labelCenter
                StagePart.label(start: st.start).position(x: at.x, y: at.y)
                    .transition(.opacity)
            }
            VStack(alignment: .leading) {
                HStack(alignment: .top) {
                    Spacer()
                    if st.showReadout { StagePart.readout(following: st.following, angle: st.shown) }
                }
                Spacer()
                // one line at the foot, in the room kept below the MacBook: what it previews, Dusk standing in, or how to
                // move it
                HStack {
                    Spacer()
                    if let foot = st.foot { StagePart.foot(foot).transition(.opacity) }
                    Spacer()
                }
            }
            .padding(.horizontal, StagePart.pad).padding(.top, StagePart.pad).padding(.bottom, StagePart.footPad)
            .allowsHitTesting(false)
        }
        .frame(width: Scene.pointSize.width, height: Scene.pointSize.height)
        // off, the whole card steps back evenly, toward the page (a veil over the drawing alone turned the black MacBook
        // into see-through grey in light mode, to critics)
        .overlay(StagePart.veil(on: !m.enabled).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: StagePart.radius, style: .continuous))
        .overlay(StagePart.border)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { over = h } }
    }
}

/// What the stage round the MacBook shows now, worked out once for the window's Stage and for Embed.
struct StageState: Equatable {
    var start: Double, shown: Int, atHome: Bool, following: Bool, readoutHidden: Bool
    var foot: StagePart.Line?
    init(m: PanelModel, driver: PreviewDriver, over: Bool) {
        start = m.startAngle
        shown = m.pretend ? Int(m.stillAngle) : driver.shownAngle
        atHome = m.pretend || driver.atHome
        following = m.pretend ? m.shotFollowing : driver.motion.following
        readoutHidden = !following && (m.pretend ? m.reduceMotion : driver.motion.reduced)   // (holding still under Reduce Motion, a "Demo" angle said nothing)
        foot = StageState.foot(m: m, driver: driver, over: over, following: following)
    }
    var front: Bool { Double(shown) > start }
    // (from the three-quarter view only: turned round, it would sit at the wrong place over the MacBook)
    var near: Bool { abs(Double(shown) - start) < 6 || !atHome }
    var dashesUnder: Bool { !near }
    var dashesOver: Double { near || !front ? 0 : 0.16 }
    var showLabel: Bool { atHome }
    var showReadout: Bool { !readoutHidden }
    /// The label's middle (on whole points, so it's sharp at 1x).
    var labelCenter: CGPoint {
        let at = Scene.labelSpot(start: start, lid: Double(shown))
        return CGPoint(x: (at.x + 70).rounded(), y: at.y.rounded())
    }

    /// One line at the stage's foot: what it previews, Dusk standing in, or (with the pointer over it) how to move it.
    static func foot(m: PanelModel, driver: PreviewDriver, over: Bool, following: Bool) -> StagePart.Line? {
        if let h = m.hover, h != m.effect { return .init(icon: "eye", text: "Previewing \(h.rawValue)") }
        if m.standIn { return .init(icon: "moon.stars", text: "Dusk plays instead") }
        if following { return nil }                              // (the readout says "Your lid")
        if driver.motion.holding && !m.pretend { return .init(icon: "hand.draw", text: "Let go and the demo plays again") }
        if !m.pretend && !driver.atHome && driver.over != .lid { return over ? .init(icon: "arrow.uturn.backward", text: "Double-click to turn it back") : nil }
        // (what a drag does from where the pointer is: the lid, or turning; the pointer's own shape says it too)
        if !m.pretend && driver.over == .lid { return .init(icon: "hand.draw", text: "Drag the lid to close or open it") }
        if !m.pretend && driver.over == .around { return .init(icon: "rotate.3d", text: "Drag here to turn the MacBook") }
        return over ? .init(icon: "hand.draw", text: "Drag the lid to tilt it, or anywhere else to turn the MacBook") : nil
    }
}

/// The stage's pieces, each drawn the one way the window and Embed both use.
enum StagePart {
    static let radius = 14.0, pad = 16.0, footPad = 11.0
    struct Line: Equatable { var icon: String, text: String }

    static var back: some View {
        ZStack {
            LinearGradient(colors: [Look2.card, Look2.stage], startPoint: .top, endPoint: .bottom)
            // a soft light on the table under the MacBook, so its dark lid keeps its outline on the dark card (a near-black
            // lid nearly vanished into it at low angles, to critics)
            EllipticalGradient(colors: [Look2.pool, Look2.pool.opacity(0)], center: UnitPoint(x: 0.56, y: 0.62), startRadiusFraction: 0, endRadiusFraction: 0.55)
                .allowsHitTesting(false)
        }
    }
    static func dashes(start: Double) -> some View {
        let g = Scene.guide(start: start)
        return Path { p in p.addLines(g.outline); p.closeSubpath() }
            .stroke(Look2.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 5]))
    }
    static func label(start: Double) -> some View {
        Text("Effect starts at \(Int(start.rounded()))°").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look2.accent)   // (the dashes' colour: in grey it read as the lid's own label, to critics)
            .fixedSize().frame(width: 140, alignment: .leading)
    }
    static func readout(following: Bool, angle: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(following ? "Your lid" : "Demo").font(.system(size: 11, weight: .medium)).foregroundStyle(following ? Look2.accent : .secondary)
            // (room for three digits whatever the angle, the number beside "Demo": neither moves as it goes from 112° to 99°)
            Text("888°").font(.system(size: 20, weight: .regular)).monospacedDigit().hidden()
                .overlay(alignment: .leading) { Text("\(angle)°").font(.system(size: 20, weight: .regular)).monospacedDigit() }
        }
        .accessibilityElement(children: .combine)
    }
    static func foot(_ l: Line) -> some View {
        Label(l.text, systemImage: l.icon).font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Look2.card.opacity(0.94)).shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5))   // (no hairline stroke: it left stray lines at the ends, to critics)
    }
    static func veil(on: Bool) -> some View { Look2.card.opacity(on ? 0.45 : 0) }
    static var border: some View { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5) }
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
    var body: some View {
        let e = m.effect, dusk = e == .dusk
        VStack(alignment: .leading, spacing: 0) {
            Text(e.rawValue).font(.system(size: 20, weight: .bold))
            Text(e.about).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            HStack(spacing: 6) {
                Image(systemName: e.needsDesktop ? "rectangle.dashed.badge.record" : "checkmark.shield").frame(width: 18, alignment: .leading)
                Text(e.needsDesktop ? "Uses Screen Recording" : "No permission needed")
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 8)
            Rectangle().fill(Look2.line).frame(height: 0.5).padding(.top, 14).padding(.bottom, 4)
            // how it looks, beside the preview that shows it (Dusk has no picture to blur: only what it uses). Live even while
            // Dusk stands in: they are saved for the effect you chose (greyed out, they read as broken, to critics)
            Group {
                CompactSlider(m: m, key: "strength", value: m.bind(\.strength, "strength"), text: "\(Int((m.strength * 100).rounded()))%")
                if !dusk { CompactSlider(m: m, key: "softness", value: m.bind(\.softness, "softness"), text: "\(Int((m.softness * 100).rounded()))%") }
                CompactSlider(m: m, key: "shadow", value: m.bind(\.shadow, "shadow"), text: "\(Int((m.shadow * 100).rounded()))%")
            }
                                                                            // (live and solid while Dusk stands in: yours to set for when it plays; dimmed, they read as broken)
            // (at the card's foot, the card as tall as the drawing; when it can't play, no button, the line alone says why: a
            // disabled Try It read as broken in dark and as live in light)
            Spacer(minLength: 18)
            let can = m.enabled && !m.standIn
            if can { Button("Try It") { m.act("try") }.buttonStyle(.borderedProminent).controlSize(.regular).padding(.bottom, 6) }
            Text(can ? "Plays once. Esc stops it." : !m.enabled ? "Turn Lidfall on to try it." : m.reduceMotion ? "Try It plays with Reduce Motion off." : "Try It plays once you allow Screen Recording.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)   // (the drawing's height, the two bottoms in line)
        .card()
    }
}

/// A look setting in the card: its name and value on one line, the slider under them.
private struct CompactSlider: View {
    @ObservedObject var m: PanelModel
    let key: String
    let value: Binding<Double>
    let text: String
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(Settings.field(key)?.label ?? key).font(.system(size: 12.5))
                Spacer()
                Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            FamilySlider(value: value, range: Settings.range(key), step: 0.01, label: Settings.field(key)?.label ?? key, valueText: text)
        }
        .padding(.top, 8)
        .opacity(enabled ? 1 : 0.5)
        .help(Settings.field(key)?.help ?? "")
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
        .opacity(m.enabled ? 1 : 0.6)                                   // (off: the tiles step back with the card above them)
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
                    .strokeBorder(on ? Look2.accent : Color.primary.opacity(hover ? 0.35 : 0.08), lineWidth: on ? 2 : 1))   // (an accent ring under the pointer looked chosen)
                .overlay(alignment: .topTrailing) {
                    EmptyView()                                               // (no badges: six alike were noise; the card and the note say it)
                }
                .shadow(color: .black.opacity(hover && !on ? 0.2 : 0), radius: 7, y: 4)
                .offset(y: hover && !on ? -1.5 : 0)
                HStack(spacing: 4) {
                    Text(e.rawValue).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color.primary : Color.primary.opacity(hover ? 0.9 : 0.72))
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
    private func f(_ k: String) -> Field { Settings.field(k)! }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings").font(.system(size: 26, weight: .bold))
                VStack(alignment: .leading, spacing: 20) {
                    GroupBox2(title: "When it plays") {
                        SliderRow(label: f("startAngle").label, help: f("startAngle").help,
                                  value: m.bind(\.startAngle, "startAngle"), range: 40...140, step: 1, text: "\(Int(m.startAngle.rounded()))°", ends: ("40°", "140°"))
                        RowX(label: f("clearWhenStill").label, help: f("clearWhenStill").help) {
                            Toggle("", isOn: m.bind(\.clearWhenStill, "clearWhenStill")).toggleStyle(FamilySwitch()).labelsHidden()
                        }
                        SliderRow(label: f("stillDelay").label, help: f("stillDelay").help, value: m.bind(\.stillDelay, "stillDelay"), range: 1...5, step: 0.5,
                                  text: m.stillDelay.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(m.stillDelay)) s" : String(format: "%.1f s", m.stillDelay),
                                  ends: ("1 s", "5 s"))
                            .disabled(!m.clearWhenStill)
                    }
                    GroupBox2(title: "While the lid closes") {
                        RowX(label: f("capture").label, help: !m.effect.needsDesktop ? "Dusk draws over your desktop, so it needs no picture of it."
                             : m.capture == .live ? "Windows and videos keep moving as the lid closes." : "Takes one picture as the lid starts to close. Uses less power.") {
                            Segments(selection: m.bind(\.capture, "capture", wire: { $0.rawValue }), options: [(CaptureMode.live, "Live"), (.still, "Still frame")])
                                .disabled(!m.effect.needsDesktop)
                        }
                        RowX(label: f("smoothness").label, help: m.smoothness == "60" ? "Always 60 Hz." : "Your display’s own rate when plugged in, 60 Hz on battery.") {
                            Segments(selection: m.bind(\.smoothness, "smoothness"), options: [("Display", "Automatic"), ("60", "60 Hz")])
                        }
                    }
                    GroupBox2(title: "General") {
                        if m.tidewall == "none" {
                            RowX(label: "Menu bar icon", help: "Opens this window from the menu bar.") {
                                Toggle("", isOn: m.bind(\.menuBarIcon, "menuBarIcon")).toggleStyle(FamilySwitch()).labelsHidden()
                            }
                            if let on = m.login {
                                RowX(label: "Open at login", help: "Starts Lidfall quietly when you log in.") {
                                    Toggle("", isOn: Binding(get: { on }, set: { m.login = $0; m.act($0 ? "loginOn" : "loginOff") }))
                                        .toggleStyle(FamilySwitch()).labelsHidden()
                                }
                            }
                        } else {
                            RowX(label: "Runs with Tidewall", help: "Lidfall opens with Tidewall and appears in its menu and settings.") {
                                Button("Open Tidewall") { openTidewall(m) }.buttonStyle(SoftButton2())
                            }
                        }
                        RowX(label: f("autoUpdate").label, help: f("autoUpdate").help) {
                            Toggle("", isOn: m.bind(\.autoUpdate, "autoUpdate")).toggleStyle(FamilySwitch()).labelsHidden()
                        }
                    }
                    GroupBox2(title: "Keyboard") {
                        RowX(label: "Stop an effect", help: "Works in any app while an effect plays.") {
                            HStack(spacing: 5) {
                                KeyCap(text: "Esc")
                                Text("or").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 3)
                                KeyCap(text: "⌃⌥⌘L")
                            }
                            .accessibilityElement(children: .ignore).accessibilityLabel("Escape, or Control Option Command L")
                        }
                    }
                }
                .padding(.top, 22)
                .frame(maxWidth: 760, alignment: .leading)                    // (a column you can read across: full width, the sliders ran 1,100 pt)
            }
            .padding(.horizontal, 32).padding(.top, 54).padding(.bottom, 28)
        }
        .scrollIndicators(.automatic)
    }
}

private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))   // (as text, in the label's colour: framed they read as buttons, grey as disabled)
    }
}

/// Tidewall's page for Lidfall (Tidewall opens itself if it isn't running).
private func openTidewall(_ m: PanelModel) {
    DistributedNotificationCenter.default().postNotificationName(.init("app.tidewall.show"), object: nil, userInfo: ["page": "addon:lidfall", "id": Addon.id],
                                                                 deliverImmediately: true)
    if m.tidewall == "none", let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.tidewall") {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Tidewall's switch: its own drawing (AppKit's switch draws itself inactive in a window that isn't key, and in the
/// off-screen shots), the accent when on.
private struct FamilySwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { withAnimation(.easeOut(duration: 0.2)) { configuration.isOn.toggle() } } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Look2.accentFill : Color(white: 0.47).opacity(0.32))
                Circle().fill(Color.white).shadow(color: .black.opacity(0.25), radius: 1.5, y: 1).padding(2)
            }
            .frame(width: 38, height: 22)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityElement()
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// Tidewall's segmented control: a soft well, the chosen one raised on a card.
private struct Segments<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { withAnimation(.easeOut(duration: 0.15)) { selection = value } } label: {
                    ZStack {
                        Text(label).font(.system(size: 12, weight: .semibold)).hidden()       // (the width it needs when chosen)
                        Text(label).font(.system(size: 12, weight: on ? .semibold : .regular))
                    }
                        .padding(.horizontal, 11).frame(maxWidth: .infinity).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Look2.raised : .clear)
                            .shadow(color: .black.opacity(on ? 0.14 : 0), radius: 1.5, y: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(width: 176)                                                  // (both choices one width, their edges in line)
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(white: 0.47).opacity(0.14)))
        .fixedSize()
        .opacity(enabled ? 1 : 0.55)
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
    var icon: NSImage? = nil
    @ViewBuilder let control: C
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 28, height: 28) }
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

/// A slider row: the label and the value on one line, the help under the label (as every row has it), the slider the
/// row's full width under them.
private struct SliderRow: View {
    let label: String
    var help: String? = nil
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var ends: (String, String)? = nil
    var indent = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.system(size: 13))
                Spacer()
                Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            .opacity(enabled ? 1 : 0.45)
            if let help { Text(help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).opacity(enabled ? 1 : 0.45) }
            HStack(spacing: 8) {
                if let ends { Text(ends.0).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().opacity(enabled ? 1 : 0.45).frame(width: 34, alignment: .leading) }
                FamilySlider(value: value, range: range, step: step, label: label, valueText: text)
                if let ends { Text(ends.1).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().opacity(enabled ? 1 : 0.45).frame(width: 34, alignment: .trailing) }
            }
            .padding(.top, 5)
        }
        .padding(.leading, indent ? 32 : 14).padding(.trailing, 14).padding(.vertical, 11)
    }
}

/// Tidewall's slider (its .rng): a thin track, the accent up to the value, a white knob with a hairline ring, so it shows
/// on a white card (AppKit's knob all but vanished there, to critics). Continuous as you drag; rounded to its step.
private struct FamilySlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let valueText: String
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, k: CGFloat = 18
            let x = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)) * (w - k)
            ZStack(alignment: .leading) {
                // (the track the full width, the knob's travel inside it: the track's ends line up with the text above it)
                Capsule().fill(Color(white: 0.47).opacity(enabled ? 0.25 : 0.15)).frame(height: 4)
                Capsule().fill(enabled ? Look2.accentFill : Color(white: 0.55).opacity(0.45)).frame(width: max(0, x + k / 2), height: 4)
                Circle().fill(enabled ? Color.white : Look2.knobOff)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: 1.5, y: 1)
                    .frame(width: k, height: k).offset(x: x)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                guard enabled else { return }
                let f = min(1, max(0, Double((d.location.x - k / 2) / (w - k))))
                value = ((range.lowerBound + f * (range.upperBound - range.lowerBound)) / step).rounded() * step
            })
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { dir in
            let d = (range.upperBound - range.lowerBound) / 20
            value = min(range.upperBound, max(range.lowerBound, value + (dir == .increment ? d : -d)))
        }
    }
}

// MARK: About

private struct AboutPage: View {
    @ObservedObject var m: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("About").font(.system(size: 26, weight: .bold))
            HStack(alignment: .top, spacing: 26) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().interpolation(.high).frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Lidfall").font(.system(size: 24, weight: .bold))
                        Text("Version \(m.version)").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Text("Lidfall reads your MacBook’s lid angle and moves your desktop with it as the lid closes. Most effects work on a picture of your screen, which is never saved or sent.")
                        .font(.system(size: 13)).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) {
                        if let t = m.update["text"], !t.isEmpty {
                            Text(t).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440, alignment: .leading)
                        }
                        if m.update["state"] == "ready" {
                            Button("Restart to Update") { m.act("restartToUpdate") }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Check for Updates") { m.act("checkUpdate") }.buttonStyle(SoftButton2())
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Free software under the GNU GPL, version 3.")
                        Text("Inspired by Shivam Chopra’s Foldbook.")
                        Text("Reading the lid angle was first shown in Sam Henri Gold’s LidAngleSensor.")
                        Text("Tidewall, by the same developer, is a live wallpaper for your Mac.")
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460, alignment: .leading)
                    HStack(spacing: 10) {
                        Button("Lidfall on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/Keshav-Madhav/lidfall")!) }.buttonStyle(SoftButton2())
                        Button(m.tidewall != "none" || m.tidewallInstalled ? "Open in Tidewall" : "Get Tidewall") { tidewallLink() }.buttonStyle(SoftButton2())
                    }
                    .padding(.top, 4)
                    Rectangle().fill(Look2.line).frame(height: 0.5).padding(.top, 6)
                    HStack {
                        Text("Quitting stops the effect until you open Lidfall again.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Quit Lidfall", role: .destructive) { m.act("quit"); m.onClose() }.buttonStyle(SoftButton2())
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
