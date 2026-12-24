import Foundation

/// One reading of the lid: whole degrees, 0 shut, about 110 open, and when it came (seconds, any clock).
struct Reading { let time: Double; let angle: Double }

/// What a fold looks like at one moment, for the renderer.
struct Visual: Equatable {
    var progress = 0.0      // 0 open … 1 shut, smoothed: what the effect draws
    var target = 0.0        // where the lid is now, unsmoothed
    var defocus = 0.0       // 0…1: barely there for the first few degrees, strong by 15°
    var coverage = 1.0      // the overlay's opacity: 1 while folding, fading to 0 as the desktop comes back
    var angle = 0.0         // the smoothed lid angle, degrees
    var rest = 0.0          // the angle this fold started from
    var travel = 0.0        // how far the lid has moved this fold (in progress units)
    var moving = false      // false: nothing would visibly change, so frames can stop
}

/// The rules a fold follows. The defaults are the app's; checks change them.
struct FoldRules {
    var startAngle = 90.0
    var deadBand = 3.0          // degrees the lid must drop from where it rested before anything starts
    var clearWhenStill = true
    var stillDelay = 2.0        // seconds the lid holds still before the desktop comes back
    var hysteresis = 2.0        // a change smaller than this is the sensor's jitter, never motion
    var restDwell = 2.5         // seconds still before a new resting angle counts (armed)
    var shut = 4.0              // the angle that reads as shut: black
    var clearTime = 0.45        // the desktop coming back
    var gap = 2.5               // seconds without a reading while folding: let go at once
    var readyTimeout = 1.0      // the picture didn't come: let go
    /// One quarter of a pixel, in progress units, on the display (1964 px tall on a 14-inch MacBook Pro).
    var visible = 0.25 / 1964
}

/// Lidfall's states, driven by readings and the clock (both handed in, so a check can drive it with a pretend lid):
///
///     off ──power on──▶ armed ──lid drops 3° below its rest, under the start angle──▶ starting (picture coming)
///      ▲                  ▲                                                                │
///      │                  └── clearing ◀── still for `stillDelay`, or back open ── showing ◀┘ picture ready
///      └──power off────────────────────────────────────────────────────────────────────────┘
///
/// The angle the lid last rested at is where the next fold starts from, so a small move stays a small change. Jitter
/// under 2° is never motion. The tilt follows the lid through a critically damped filter, so whole-degree steps never
/// show, and it settles to a stop: `Visual.moving` goes false and frames can pause.
final class Fold {
    enum Phase: String { case off, armed, starting, showing, clearing }
    enum Event: Equatable { case begin, clear, end(failOpen: Bool) }

    private(set) var phase = Phase.off
    var rules = FoldRules()
    var onEvent: (Event) -> Void = { _ in }

    /// Where the lid last rested, and the last reading.
    private(set) var rest: Double?
    private(set) var angle: Double?
    /// This fold's starting angle: where it rested, or the start angle if it rested above it.
    private(set) var reference = 0.0
    private var anchor = 0.0, lastMove = 0.0, lastReading = 0.0, began = 0.0
    private var tilt = 0.0, speed = 0.0, lastStep: Double?, travel = 0.0
    private var clearFrom: (time: Double, tilt: Double)?
    /// Rate of the filter: settles in about 120 ms.
    private let omega = 30.0

    func arm(at t: Double) {
        guard phase == .off else { return }
        phase = .armed
        lastMove = t
    }

    func disarm(at t: Double) {
        if phase == .starting || phase == .showing || phase == .clearing { finish(at: t, failOpen: true) }
        phase = .off
    }

    /// A new reading.
    func read(_ r: Reading) {
        lastReading = r.time
        angle = r.angle
        switch phase {
        case .off, .clearing: return
        case .armed:
            guard let was = rest else {
                (rest, anchor, lastMove) = (r.angle, r.angle, r.time)
                return
            }
            if abs(r.angle - anchor) >= rules.hysteresis { (anchor, lastMove) = (r.angle, r.time) }
            if r.angle > was + rules.hysteresis / 2 { rest = r.angle }                   // opening: it rests higher at once
            else if r.time - lastMove >= rules.restDwell { rest = anchor }              // still a while: it rests here
            let base = rest ?? r.angle
            if r.angle < rules.startAngle && r.angle <= base - rules.deadBand { begin(r, from: base) }
        case .starting, .showing:
            if abs(r.angle - anchor) >= rules.hysteresis { (anchor, lastMove) = (r.angle, r.time) }
            if phase == .showing && r.angle >= reference + rules.hysteresis { return clear(at: r.time) }   // back open
        }
    }

    private func begin(_ r: Reading, from base: Double) {
        reference = min(base, rules.startAngle)
        (anchor, lastMove, began) = (r.angle, r.time, r.time)
        (tilt, speed, travel, lastStep, clearFrom) = (0, 0, 0, nil, nil)
        phase = .starting
        onEvent(.begin)
    }

    /// The picture is ready (or none is needed): the overlay goes up. Its first frame is the desktop as it is.
    func ready(at t: Double) {
        guard phase == .starting else { return }
        phase = .showing
        lastStep = t
    }

    /// Esc, a sensor gap, sleep, a Space change, a display change, the lock: let go at once, no animation.
    func stop(at t: Double) {
        guard phase == .starting || phase == .showing || phase == .clearing else { return }
        finish(at: t, failOpen: true)
    }

    /// The timers: stillness, a gap in readings, the end of the clear. Call it at `deadline`, and whenever convenient.
    func tick(_ t: Double) {
        switch phase {
        case .starting:
            if t - began >= rules.readyTimeout || t - lastReading >= rules.gap { finish(at: t, failOpen: true) }
        case .showing:
            if t - lastReading >= rules.gap { return finish(at: t, failOpen: true) }
            if rules.clearWhenStill && t - lastMove >= rules.stillDelay { clear(at: t) }
        case .clearing:
            if let c = clearFrom, t - c.time >= rules.clearTime { finish(at: t, failOpen: false) }
        default: break
        }
    }

    /// When `tick` must next run (nil: nothing is waiting on the clock).
    var deadline: Double? {
        switch phase {
        case .starting: return min(began + rules.readyTimeout, lastReading + rules.gap)
        case .showing: return min(lastReading + rules.gap, rules.clearWhenStill ? lastMove + rules.stillDelay : .infinity)
        case .clearing: return clearFrom.map { $0.time + rules.clearTime }
        default: return nil
        }
    }

    private func clear(at t: Double) {
        guard phase == .showing else { return }
        _ = visual(at: t)                                       // (the tilt as it is now)
        clearFrom = (t, tilt)
        phase = .clearing
        onEvent(.clear)
    }

    private func finish(at t: Double, failOpen: Bool) {
        let a = angle ?? reference
        (rest, anchor, lastMove) = (a, a, t)
        (tilt, speed, clearFrom) = (0, 0, nil)
        phase = .armed
        onEvent(.end(failOpen: failOpen))
    }

    /// Where the lid is, as progress from this fold's start to shut.
    var target: Double {
        guard let a = angle, reference > rules.shut else { return 0 }
        return min(1, max(0, (reference - a) / (reference - rules.shut)))
    }

    /// The fold at time t: steps the smoothing filter up to t.
    func visual(at t: Double) -> Visual {
        var v = Visual(rest: reference)
        v.target = target
        switch phase {
        case .showing:
            var dt = min(0.1, max(0, t - (lastStep ?? t)))
            lastStep = t
            let before = tilt
            while dt > 0 {                                      // (small steps: stable at any frame rate)
                let h = min(dt, 1.0 / 480)
                speed += (omega * omega * (v.target - tilt) - 2 * omega * speed) * h
                tilt = min(1, max(0, tilt + speed * h))
                dt -= h
            }
            travel += abs(tilt - before)
            v.moving = abs(v.target - tilt) > rules.visible || abs(speed) * (1.0 / 120) > rules.visible
            if !v.moving { (tilt, speed) = (v.target, 0) }
            v.progress = tilt
        case .clearing:
            guard let c = clearFrom else { break }
            let x = min(1, max(0, (t - c.time) / rules.clearTime)), e = x * x * (3 - 2 * x)
            v.progress = c.tilt * (1 - e)
            v.coverage = 1 - e
            v.moving = x < 1
        default:
            v.coverage = 0
        }
        let degrees = v.progress * (reference - rules.shut)
        v.defocus = degrees * degrees / (degrees * degrees + 81)
        v.angle = reference - degrees
        v.travel = travel
        return v
    }
}

/// Whether the sensor reports each change as it happens, or only its once-a-second heartbeat (then the agent polls).
/// Judged from pushed reports only: a change that comes within half a second of the last report means it pushes; a
/// jump of 3° or more exactly a heartbeat after the last one, three times over, means it only beats.
struct Cadence {
    enum Verdict: String { case unknown, pushes, heartbeat }
    private(set) var verdict: Verdict
    private var last: (time: Double, angle: Int)?
    private var beats = 0

    init(_ v: Verdict = .unknown) { verdict = v }

    /// A pushed report. Returns the verdict when it changes.
    mutating func saw(_ t: Double, _ angle: Int) -> Verdict? {
        defer { last = (t, angle) }
        guard let l = last, angle != l.angle else { return nil }
        let gap = t - l.time, jump = abs(angle - l.angle)
        if gap < 0.5 {
            beats = 0
            if verdict != .pushes { verdict = .pushes; return .pushes }
        } else if gap > 0.85 && gap < 1.25 && jump >= 3 && verdict != .pushes {
            beats += 1
            if beats >= 3 && verdict != .heartbeat { verdict = .heartbeat; return .heartbeat }
        }
        return nil
    }
}

extension Visual {
    /// A still moment of a fold from `reference` degrees, as the machine would show it once settled (checks, tiles).
    static func settled(_ p: Double, reference: Double = 100, shut: Double = 4) -> Visual {
        var v = Visual(progress: p, target: p, rest: reference)
        let degrees = p * (reference - shut)
        v.defocus = degrees * degrees / (degrees * degrees + 81)
        v.angle = reference - degrees
        v.travel = p
        return v
    }
}
