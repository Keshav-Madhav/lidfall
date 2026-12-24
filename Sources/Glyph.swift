import AppKit
import Carbon.HIToolbox

/// Lidfall's menu-bar glyph, drawn in code as a template (macOS colours it): the lid tipping toward you over the deck,
/// with the light along the hinge. The app icon's gesture at 18 points.
enum Glyph {
    static var image: NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let lid = NSBezierPath()
            lid.move(to: NSPoint(x: 5.2, y: 12.2)); lid.line(to: NSPoint(x: 12.8, y: 12.2))
            lid.line(to: NSPoint(x: 14.4, y: 4.6)); lid.line(to: NSPoint(x: 3.6, y: 4.6)); lid.close()
            lid.lineWidth = 1.5
            lid.lineJoinStyle = .round
            lid.stroke()
            let deck = NSBezierPath()
            deck.move(to: NSPoint(x: 2, y: 14.6)); deck.line(to: NSPoint(x: 16, y: 14.6))
            deck.lineWidth = 1.5
            deck.lineCapStyle = .round
            deck.stroke()
            NSColor.black.withAlphaComponent(0.55).setStroke()
            let light = NSBezierPath()
            light.move(to: NSPoint(x: 6.4, y: 10.6)); light.line(to: NSPoint(x: 11.6, y: 10.6))
            light.lineWidth = 1.5
            light.lineCapStyle = .round
            light.stroke()
            return true
        }
        i.isTemplate = true
        return i
    }
}

/// Esc and ⌃⌥⌘L stop a fold from anywhere. Registered only while one shows, so Lidfall never holds a key otherwise.
final class Hotkeys {
    var onPress: () -> Void = {}
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    func register() {
        guard refs.isEmpty else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            Unmanaged<Hotkeys>.fromOpaque(ctx).takeUnretainedValue().onPress()
            return noErr
        }, 1, &spec, me, &handler)
        for (i, (key, mods)) in [(kVK_Escape, 0), (kVK_ANSI_L, controlKey | optionKey | cmdKey)].enumerated() {
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x4C444655), id: UInt32(i + 1)),
                                   GetApplicationEventTarget(), 0, &ref) == noErr, let ref { refs.append(ref) }
        }
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        if let h = handler { RemoveEventHandler(h) }
        handler = nil
    }
}
