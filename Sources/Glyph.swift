import AppKit
import Carbon.HIToolbox

/// Lidfall's menu-bar glyph, drawn in code as a template (macOS colours it), from the app icon: the lid leaning toward
/// you with the notch in its top edge, and the deck below it, wider. tools/icon.swift draws the same.
enum Glyph {
    static var image: NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let lid = NSBezierPath()
            lid.move(to: NSPoint(x: 7.6, y: 3.6)); lid.line(to: NSPoint(x: 3.4, y: 3.6)); lid.line(to: NSPoint(x: 4.6, y: 11.4))
            lid.line(to: NSPoint(x: 13.4, y: 11.4)); lid.line(to: NSPoint(x: 14.6, y: 3.6)); lid.line(to: NSPoint(x: 10.4, y: 3.6))
            lid.lineWidth = 1.5
            lid.lineJoinStyle = .round
            lid.lineCapStyle = .round
            lid.stroke()
            NSBezierPath(roundedRect: NSRect(x: 7.6, y: 2.85, width: 2.8, height: 2.3), xRadius: 0.9, yRadius: 0.9).fill()   // the notch
            let deck = NSBezierPath()
            deck.move(to: NSPoint(x: 1.9, y: 14.2)); deck.line(to: NSPoint(x: 16.1, y: 14.2))
            deck.lineWidth = 1.5
            deck.lineCapStyle = .round
            deck.stroke()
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

    /// Whether both keys were taken (a test copy says so: --check verify presses them for real only then).
    @discardableResult
    func register() -> Bool {
        guard refs.isEmpty else { return true }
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
        return refs.count == 2
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        if let h = handler { RemoveEventHandler(h) }
        handler = nil
    }
}
