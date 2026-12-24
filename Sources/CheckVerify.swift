import AppKit
import ApplicationServices
import Carbon.HIToolbox

extension Check {
    /// `verify`: what the owner would otherwise check by hand, proven on test copies that draw off screen:
    /// - the menu-bar icon on and off: a real status item (it shows in the menu bar for a moment), found and then gone
    ///   in the window server's list of windows;
    /// - Esc and ⌃⌥⌘L stop a fold: pressed for real (posted to the system's event stream) during Try It, only once the
    ///   copy says it holds both keys, so neither press can reach another app;
    /// - a Space change, sleep, the displays sleeping, a display change and the lock each let go of a fold;
    /// - Try It plays one fold; Reduce Motion plays Dusk whatever the effect.
    /// Needs the lid sensor (to arm) and, for the keys, permission to post events (else SKIP).
    static func verify() throws {
        guard LidSensor.present() else { return print("SKIP  no lid sensor: a test copy can't arm") }
        let id = "testver"
        scrub(id)
        defer { scrub(id) }
        // the icon
        do {
            let a = try Copy(["-addonID", id, "-testIcon", "YES", "-enabled", "YES"])   // (no -menuBarIcon: an argument would outvote the set)
            defer { a.quit() }
            _ = a.wait(for: "[fold] armed", within: 8)
            // (macOS 27 hosts the menu bar's items itself, so they're no window of the app's in the window server's
            // list; the Accessibility API still lists each app's own: its extras menu bar)
            guard AXIsProcessTrusted() else { return print("SKIP  menu bar icon: this process may not read other apps' menu bar items (Accessibility)") }
            func iconWindows() -> Int {
                var bar: CFTypeRef?
                guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(a.pid), "AXExtrasMenuBar" as CFString, &bar) == .success, let bar else { return 0 }
                var kids: CFTypeRef?
                AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids)
                return (kids as? [AXUIElement])?.count ?? 0
            }
            let before = iconWindows()
            func settle(_ want: Int) -> Int {                       // (the menu bar takes a moment to list a change)
                let end = Date().addingTimeInterval(4)
                var n = iconWindows()
                while n != want && Date() < end { wait(0.2); n = iconWindows() }
                return n
            }
            post(Addon.Name.panelSet, ["id": id, "key": "menuBarIcon", "value": true])
            let shown = a.wait(for: "[icon] shown", within: 3)
            let on = settle(1)
            post(Addon.Name.panelSet, ["id": id, "key": "menuBarIcon", "value": false])
            let hidden = a.wait(for: "[icon] hidden", within: 3)
            let off = settle(0)
            if !shown || !hidden { note("the copy said: \(a.lines("[icon]").joined(separator: "; "))") }
            say(before == 0 && on == 1 && off == 0, "menu bar icon: none, then on (\(on) item in its menu bar extras, read through Accessibility), then off (\(off))")
        }
        // a fold, Esc and ⌃⌥⌘L, the system's let-go events, Try It, Reduce Motion
        let a = try Copy(["-addonID", id, "-testDraw", "YES", "-testKeys", "YES", "-enabled", "YES", "-effect", "Ghost", "-capture", "Still"])
        defer { a.quit() }
        guard a.wait(for: "[fold] armed", within: 8) else { return say(false, "the test copy arms") }
        wait(1)
        var folds = 0
        /// Starts Try It and waits for the fold to be showing.
        func tryIt() -> Bool {
            let n = a.count("[fold] begins")
            post(Addon.Name.panelAction, ["id": id, "action": "try"])
            return a.wait(for: "[fold] begins", after: n, within: 3) && { wait(0.35); return true }()
        }
        func letGo(within s: Double = 1) -> Bool {
            defer { folds += 1 }
            return a.wait(for: "[fold] ends (let go)", after: folds, within: s)
        }
        // Try It, whole
        let done0 = a.count("[try] done")
        let played = tryIt() && a.wait(for: "[try] done", after: done0, within: 7) && a.count("[fold] ends") >= 1
        if !played { note("the copy said: " + (a.lines("[try]") + a.lines("[fold]")).suffix(6).joined(separator: "; ")) }
        say(played, "Try It plays one fold and ends")
        folds = a.count("[fold] ends (let go)")
        // the keys, for real
        let canPost = CGPreflightPostEventAccess()
        for (name, key, flags) in [("⌃⌥⌘L", CGKeyCode(kVK_ANSI_L), CGEventFlags([.maskControl, .maskAlternate, .maskCommand])), ("Esc", CGKeyCode(kVK_Escape), CGEventFlags())] {
            guard canPost else { print("SKIP  \(name): this process may not post key events (Privacy & Security ▸ Accessibility)"); continue }
            let keys0 = a.count("[keys] Esc and ⌃⌥⌘L registered")
            guard tryIt(), a.wait(for: "[keys] Esc and ⌃⌥⌘L registered", after: keys0, within: 1) else { say(false, "\(name): a fold showing, with both keys held"); continue }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: key, keyDown: down)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
            }
            say(letGo(), "\(name), pressed for real during a fold: it lets go at once")
            wait(0.5)
        }
        // the system's events
        for (event, what) in [("space", "a Space change"), ("sleep", "the Mac going to sleep"), ("displaysleep", "the displays sleeping (the lid shut)"),
                              ("screens", "a display change (the lid shut with a display attached)"), ("lock", "the screen locking")] {
            guard tryIt() else { say(false, "\(what): a fold to let go of"); continue }
            post(.init("app.lidfall.test"), ["id": id, "event": event])
            say(letGo(), "\(what): it lets go at once")
            wait(0.5)
        }
        a.quit()
        // Reduce Motion
        let r = try Copy(["-addonID", id, "-testDraw", "YES", "-testReduceMotion", "YES", "-enabled", "YES", "-effect", "Fold"])
        defer { r.quit() }
        guard r.wait(for: "[fold] armed", within: 8) else { return say(false, "the test copy arms") }
        wait(1)
        post(Addon.Name.panelAction, ["id": id, "action": "try"])
        say(r.wait(for: "[try] done", within: 6) && r.lines("[fold] ").contains { $0.contains("Dusk, no picture") } && !r.lines("[fold] ").contains { $0.contains("Fold, ") },
            "Reduce Motion on, Fold chosen: Dusk plays")
    }
}
