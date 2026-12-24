import AppKit
import SwiftUI

/// The panel's view of Lidfall: what the agent last said (its state message), and the live lid angle, which the panel
/// reads itself. Every change goes to the agent as a `set`; the agent saves it and answers with its state.
final class PanelModel: ObservableObject {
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
    @Published var unfolded: Fold?
    enum Fold { case still, more, about }
    /// Shots: no messages, no sensor.
    var pretend = false
    var onClose: () -> Void = {}
    var thumbnails: [Effect: NSImage] = [:]

    func take(_ info: [String: Any]) {
        connected = true
        if let v = info["values"] as? [String: Any] {
            enabled = v["enabled"] as? Bool ?? enabled
            effect = (v["effect"] as? String).flatMap(Effect.init) ?? effect
            capture = (v["capture"] as? String).flatMap(CaptureMode.init) ?? capture
            smoothness = v["smoothness"] as? String ?? smoothness
            for (k, p) in [("strength", \PanelModel.strength), ("startAngle", \.startAngle), ("stillDelay", \.stillDelay), ("softness", \.softness), ("shadow", \.shadow)] as [(String, ReferenceWritableKeyPath<PanelModel, Double>)] {
                if let n = v[k] as? Double { self[keyPath: p] = n }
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
}

/// Blue hour: the family's panel grid (Afterglow's), in Lidfall's periwinkle.
private let accent = Color(red: 0.427, green: 0.525, blue: 0.941)

struct Panel: View {
    static let width: CGFloat = 300
    @ObservedObject var m: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Lidfall").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: m.bind(\.enabled, "enabled")).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("Lidfall")
                    .help(Settings.field("enabled")?.help ?? "")
            }
            .padding(.horizontal, 14).padding(.bottom, 4)
            Group {
                Dial(m: m).padding(.horizontal, 14)
                note
                strip
                Divider().padding(.horizontal, 6).padding(.bottom, 4)
                rows
            }
            .disabled(!m.enabled)
            .opacity(m.enabled ? 1 : 0.45)
            Divider().padding(.horizontal, 6).padding(.vertical, 6)
            footer
        }
        .padding(.top, 10).padding(.bottom, 12)
        .frame(width: Panel.width)
        .tint(accent)
    }

    // the one-time notes: Screen Recording, Tidewall carrying the controls
    @ViewBuilder private var note: some View {
        if !m.sensor {
            Note(text: "This Mac has no lid sensor, so Lidfall has nothing to follow.")
        } else if m.effect.needsDesktop && !m.permitted {
            Note(text: "\(m.effect.rawValue) needs Screen Recording, to see your desktop as the lid closes. It never leaves this Mac. Until then, Dusk plays instead.",
                 button: "Allow…") { allowScreenRecording() }
        } else if m.governed && !m.governedNoteSeen {
            Note(text: "Lidfall’s controls are in Tidewall’s menu now. Everything is here and in Tidewall’s settings too.")
        } else if m.reduceMotion {
            Note(text: "Reduce Motion is on, so Dusk plays whichever effect you choose.")
        }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                ForEach(Effect.allCases) { e in
                    Button { m.effect = e; m.set("effect", e.rawValue) } label: {
                        VStack(spacing: 3) {
                            Group {
                                if let img = m.thumbnails[e] { Image(nsImage: img).resizable() } else { Rectangle().fill(Color.secondary.opacity(0.2)) }
                            }
                            .aspectRatio(120.0 / 78.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(m.effect == e ? accent : Color.primary.opacity(0.1), lineWidth: m.effect == e ? 2 : 1))
                            Text(e.rawValue).font(.system(size: 9.5, weight: m.effect == e ? .semibold : .regular))
                                .foregroundStyle(m.effect == e ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(e.about)
                    .accessibilityLabel(e.rawValue)
                    .accessibilityAddTraits(m.effect == e ? .isSelected : [])
                }
            }
            Text(m.effect.about).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            Row(label: "Clear when still", help: Settings.field("clearWhenStill")?.help, open: m.unfolded == .still, fold: { flip(.still) }) {
                Toggle("", isOn: m.bind(\.clearWhenStill, "clearWhenStill")).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            if m.unfolded == .still {
                Well {
                    SliderRow(label: "After", value: m.bind(\.stillDelay, "stillDelay"), range: 1...5, step: 0.5, text: String(format: "%.1f s", m.stillDelay))
                        .disabled(!m.clearWhenStill)
                }
            }
            Row(label: "Softness", help: Settings.field("softness")?.help) {
                SliderControl(value: m.bind(\.softness, "softness"), range: 0...1, step: 0.01, text: "\(Int((m.softness * 100).rounded()))%")
            }
            Row(label: "More", open: m.unfolded == .more, fold: { flip(.more) }) { EmptyView() }
            if m.unfolded == .more { more }
        }
    }

    private var more: some View {
        Well {
            SliderRow(label: "Strength", value: m.bind(\.strength, "strength"), range: 0...1, step: 0.01,
                      text: abs(m.strength - 0.5) < 0.03 ? "Normal" : m.strength < 0.5 ? "Gentler" : "Stronger")
            SliderRow(label: "Shadow", value: m.bind(\.shadow, "shadow"), range: 0...1, step: 0.01, text: "\(Int((m.shadow * 100).rounded()))%")
            PickRow(label: "Desktop", help: Settings.field("capture")?.help, selection: m.bind(\.capture, "capture", wire: { $0.rawValue }),
                    options: CaptureMode.allCases.map { ($0, $0.label) })
                .disabled(!m.effect.needsDesktop)
            PickRow(label: "Smoothness", help: Settings.field("smoothness")?.help, selection: m.bind(\.smoothness, "smoothness"),
                    options: [("Display", "Match display"), ("60", "60 Hz")])
            if m.tidewall == "none" {
                ToggleRow(label: "Menu bar icon", help: "Lidfall needs no icon. With one, its panel is a click away.", value: m.bind(\.menuBarIcon, "menuBarIcon"))
                if let on = m.login {
                    ToggleRow(label: "Open at login", help: "With Tidewall, Tidewall starts Lidfall instead.",
                              value: Binding(get: { on }, set: { m.login = $0; m.act($0 ? "loginOn" : "loginOff") }))
                }
            }
            ToggleRow(label: "Check for updates automatically", help: Settings.field("autoUpdate")?.help, value: m.bind(\.autoUpdate, "autoUpdate"))
            Button { flip(.about) } label: {
                HStack { Text("About Lidfall"); Spacer(); Image(systemName: m.unfolded == .about ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).frame(minHeight: 26)
            if m.unfolded == .about { about }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Version \(m.version). Free software under the GNU GPL, version 3.")
            Text("Inspired by Foldbook, by Shivam Chopra. Lidfall is written from scratch and shares none of its code.")
            Text("The lid sensor was documented by Sam Henri Gold’s LidAngleSensor.")
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            FootRow(label: "Try It", help: "Plays the effect once on the built-in display. Esc stops it.") { m.act("try") }.disabled(!m.enabled || !m.sensor)
            if m.update["state"] == "ready" {
                FootRow(label: "Restart to Update", help: m.update["text"]) { m.act("restartToUpdate") }
            } else {
                FootRow(label: "Check for Updates…", help: m.update["text"]) { m.act("checkUpdate") }
            }
            FootRow(label: "Quit Lidfall", key: "⌘Q") { m.act("quit"); m.onClose() }
            Button { tidewallLink() } label: {
                Text(m.tidewall != "none" || m.tidewallInstalled ? "All settings in Tidewall ↗" : "Works with Tidewall, live wallpaper for Mac ↗")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.horizontal, 14).padding(.top, 8)
        }
    }

    private func flip(_ f: PanelModel.Fold) { withAnimation(.easeOut(duration: 0.16)) { m.unfolded = m.unfolded == f ? nil : f } }

    private func allowScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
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
        m.onClose()
    }
}

/// The lid in side view: the deck, the lid at its live angle, the band where the effect plays (below the start angle),
/// and a handle on that band's edge to drag the start angle.
struct Dial: View {
    @ObservedObject var m: PanelModel
    private let hinge = CGPoint(x: 56, y: 128), radius: CGFloat = 96, lidLength: CGFloat = 112

    private func point(_ deg: Double, _ r: CGFloat) -> CGPoint {
        CGPoint(x: hinge.x + r * cos(deg * .pi / 180), y: hinge.y - r * sin(deg * .pi / 180))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { c, _ in
                var wedge = Path()
                wedge.move(to: hinge)
                wedge.addArc(center: hinge, radius: radius, startAngle: .degrees(0), endAngle: .degrees(-m.startAngle), clockwise: true)
                wedge.closeSubpath()
                c.fill(wedge, with: .linearGradient(Gradient(colors: [accent.opacity(0.05), accent.opacity(0.36)]), startPoint: hinge, endPoint: CGPoint(x: hinge.x + radius, y: hinge.y)))
                var arc = Path()
                arc.addArc(center: hinge, radius: radius, startAngle: .degrees(0), endAngle: .degrees(-m.startAngle), clockwise: true)
                c.stroke(arc, with: .color(accent), style: StrokeStyle(lineWidth: 2, dash: [2, 5]))
                c.fill(Path(roundedRect: CGRect(x: 40, y: 126, width: 200, height: 8), cornerRadius: 4), with: .color(.secondary.opacity(0.55)))
                if let a = m.angle {
                    var lid = Path()
                    lid.move(to: hinge)
                    lid.addLine(to: point(a, lidLength))
                    c.stroke(lid, with: a < m.startAngle ? .color(accent) : .color(.primary.opacity(0.88)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                }
                c.fill(Path(ellipseIn: CGRect(x: hinge.x - 6, y: hinge.y - 6, width: 12, height: 12)), with: .color(Color(nsColor: .windowBackgroundColor)))
                c.stroke(Path(ellipseIn: CGRect(x: hinge.x - 6, y: hinge.y - 6, width: 12, height: 12)), with: .color(accent.opacity(0.9)), lineWidth: 2)
                let h = point(m.startAngle, radius)
                c.fill(Path(ellipseIn: CGRect(x: h.x - 7, y: h.y - 7, width: 14, height: 14)), with: .color(.white))
                c.stroke(Path(ellipseIn: CGRect(x: h.x - 7, y: h.y - 7, width: 14, height: 14)), with: .color(accent), lineWidth: 2)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(m.angle.map { "\(Int($0.rounded()))°" } ?? "·").font(.system(size: 34, weight: .light)).monospacedDigit()
                Text(m.sensor ? "Lid now" : "No lid sensor").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer().frame(height: 18)
                Text("Plays below \(Int(m.startAngle.rounded()))°").font(.system(size: 11.5)).foregroundStyle(accent)
            }
            .frame(width: 252, alignment: .trailing)
            .padding(.top, 18)
        }
        .frame(width: 272, height: 150)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let a = atan2(hinge.y - g.location.y, g.location.x - hinge.x) * 180 / .pi
            let v = min(140, max(40, a.rounded()))
            if v != m.startAngle { m.startAngle = v; m.set("startAngle", v) }
        })
        .help("Drag the handle to where the effect starts. It also waits for the lid to drop 3° from where it rested.")
        .accessibilityElement()
        .accessibilityLabel("Lid at \(m.angle.map { "\(Int($0)) degrees" } ?? "unknown"). Plays below \(Int(m.startAngle)) degrees.")
        .accessibilityAdjustableAction { d in
            let v = min(140, max(40, m.startAngle + (d == .increment ? 1 : -1)))
            m.startAngle = v
            m.set("startAngle", v)
        }
    }
}

// MARK: the rows (Afterglow's grid: 6 pt insets, 32 pt rows, 24 pt chevrons)

private struct Row<C: View>: View {
    let label: String
    var help: String? = nil
    var open: Bool? = nil
    var fold: (() -> Void)? = nil
    @ViewBuilder let control: C
    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            control
            if let open, let fold {
                Button(action: fold) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(open ? "Fold \(label)" : "Unfold \(label)")
            } else { Spacer().frame(width: 24) }
        }
        .font(.system(size: 13))
        .frame(minHeight: 32)
        .padding(.leading, 8)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { fold?() }
        .help(help ?? "")
    }
}

private struct Well<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 6).padding(.bottom, 4)
    }
}

private struct SliderControl: View {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            // (continuous, rounded to the step: a stepped slider draws a tick for every step)
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step }), in: range)
                .controlSize(.mini).frame(width: 104)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().frame(width: 52, alignment: .trailing)
        }
    }
}

private struct SliderRow: View {
    let label: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var body: some View {
        HStack { Text(label); Spacer(); SliderControl(value: value, range: range, step: step, text: text) }.frame(minHeight: 26)
    }
}

private struct ToggleRow: View {
    let label: String
    var help: String? = nil
    let value: Binding<Bool>
    var body: some View {
        HStack { Text(label).fixedSize(horizontal: false, vertical: true); Spacer(); Toggle("", isOn: value).toggleStyle(.switch).controlSize(.mini).labelsHidden() }
            .frame(minHeight: 26).help(help ?? "")
    }
}

private struct PickRow<T: Hashable>: View {
    let label: String
    var help: String? = nil
    let selection: Binding<T>
    let options: [(T, String)]
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Picker("", selection: selection) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
                .labelsHidden().controlSize(.small).fixedSize()
        }
        .frame(minHeight: 26).help(help ?? "")
    }
}

private struct FootRow: View {
    let label: String
    var key: String? = nil
    var help: String? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack { Text(label); Spacer(); if let key { Text(key).foregroundStyle(.tertiary) } }
                .font(.system(size: 13)).padding(.horizontal, 8).frame(minHeight: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Color.primary.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 6).onHover { hover = $0 }.help(help ?? "")
    }
}

private struct Note: View {
    let text: String
    var button: String? = nil
    var action: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let button { Button(button, action: action).controlSize(.small).buttonStyle(.borderedProminent) }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.2)))
        .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 4)
    }
}
