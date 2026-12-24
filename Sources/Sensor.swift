import Foundation
import IOKit
import IOKit.hid

/// The MacBook's lid angle sensor: HID usage page 0x20, usage 0x8A, on Apple's sensor coprocessor (a MagAlpha magnetic
/// angle sensor; the identifiers were documented by Sam Henri Gold's LidAngleSensor). Report 1 is an input report:
/// whole degrees in 9 bits, 0 to 360.
///
/// What it does, as measured on a 14-inch MacBook Pro (M5 Pro), macOS 27: left alone it pushes one report a second and
/// nothing on change. Its driver takes a `ReportInterval` (microseconds), and then pushes every report at that interval,
/// down to its floor of 100 ms: it refreshes its reading 10 times a second, so a faster interval, or polling, only
/// repeats the same value. The interval is the sensor's, not this process's: it outlives the process, so it's set back
/// to the sensor's own (0) on close, and a reader that sees reports come slower than it asked (another reader reset it)
/// asks again.
///
/// So nothing polls: the agent asks for 100 ms while the lid moves and for something slower at rest, depending on how
/// far the lid rests above the start angle, and every report arrives by itself on the main run loop. Should the driver
/// ever refuse the interval, it polls at the same pace instead. The panel reads passively and never sets anything.
final class LidSensor {
    /// Each reading, on the main thread.
    var onReading: (Reading) -> Void = { _ in }
    private(set) var isOpen = false
    /// The sensor's floor: it refreshes its reading every 100 ms.
    static let fastest = 0.1

    private let passive: Bool
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var driver: io_service_t = 0
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    /// The interval asked for (0: the sensor's own once a second), whether the driver took it, and the fallback poll.
    private(set) var interval = 0.0
    private var setOK = true
    private var poll: DispatchSourceTimer?
    private var lastReport = 0.0, slow = 0

    /// `passive`: listens only, never sets the interval (the panel, test copies).
    init(passive: Bool = false) { self.passive = passive }
    deinit { close(); buffer.deallocate() }

    /// Whether this Mac has the sensor, without opening anything: an IORegistry match on its usage pair.
    static func present() -> Bool {
        guard let m = IOServiceMatching("IOHIDDevice") as NSMutableDictionary? else { return false }
        m["PrimaryUsagePage"] = 0x20
        m["PrimaryUsage"] = 0x8A
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(it) }
        let s = IOIteratorNext(it)
        if s != 0 { IOObjectRelease(s) }
        return s != 0
    }

    /// Whole degrees from report 1, or nil for anything else.
    static func angle(_ bytes: UnsafePointer<UInt8>, _ length: Int) -> Int? {
        guard length >= 3, bytes[0] == 1 else { return nil }
        let v = (Int(bytes[1]) | Int(bytes[2]) << 8) & 0x1FF
        return v <= 360 ? v : nil
    }

    /// The sensor's driver (AppleSPUHIDDriver), where the report interval is set.
    private static func findDriver() -> io_service_t {
        guard let m = IOServiceMatching("AppleSPUHIDDriver") as NSMutableDictionary? else { return 0 }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            func n(_ k: String) -> Int? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int }
            if n("PrimaryUsagePage") == 0x20 && n("PrimaryUsage") == 0x8A { return s }
            IOObjectRelease(s)
        }
        return 0
    }

    @discardableResult
    func open() -> Bool {
        guard !isOpen else { return true }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDDeviceUsagePageKey: 0x20, kIOHIDDeviceUsageKey: 0x8A] as CFDictionary)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let d = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first,
              IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
            return false
        }
        (manager, device, isOpen) = (m, d, true)
        if !passive { driver = LidSensor.findDriver() }
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, { ctx, result, _, _, _, report, length in
            guard result == kIOReturnSuccess, let ctx, let a = LidSensor.angle(report, length) else { return }
            Unmanaged<LidSensor>.fromOpaque(ctx).takeUnretainedValue().pushed(a)
        }, me)
        IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        return true
    }

    func close() {
        poll?.cancel()
        poll = nil
        if interval > 0 { apply(0) }                     // (the sensor's own once a second again: the setting outlives us)
        interval = 0
        if driver != 0 { IOObjectRelease(driver); driver = 0 }
        if let d = device {
            IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let m = manager { IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone)) }
        (device, manager, isOpen) = (nil, nil, false)
    }

    /// Asks the sensor to report every `seconds` (at least its 100 ms floor; 0: its own once a second). Passive: nothing.
    func want(_ seconds: Double) {
        guard !passive, isOpen else { return }
        let s = seconds <= 0 ? 0 : max(LidSensor.fastest, seconds)
        guard s != interval else { return }
        interval = s
        apply(s)
    }

    private func apply(_ s: Double) {
        if driver != 0 {
            setOK = IORegistryEntrySetCFProperty(driver, "ReportInterval" as CFString, Int((s * 1_000_000).rounded()) as CFNumber) == KERN_SUCCESS
        } else { setOK = false }
        slow = 0
        // the driver refused (or isn't there): poll at the same pace instead
        poll?.cancel()
        poll = nil
        guard !setOK, s > 0, device != nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + s, repeating: s, leeway: .milliseconds(s < 0.2 ? 5 : 20))
        t.setEventHandler { [weak self] in
            guard let self, let a = self.readNow() else { return }
            self.onReading(Reading(time: ProcessInfo.processInfo.systemUptime, angle: Double(a)))
        }
        t.resume()
        poll = t
    }

    /// Opens, reads once and closes (a passive reader): for the checks.
    func readOnce() -> Int? {
        guard open() else { return nil }
        defer { close() }
        return readNow()
    }

    /// One read, now (a feature report, as the sensor answers it), or nil.
    func readNow() -> Int? {
        guard let d = device else { return nil }
        var bytes = [UInt8](repeating: 0, count: 8), n = bytes.count
        guard IOHIDDeviceGetReport(d, kIOHIDReportTypeFeature, 1, &bytes, &n) == kIOReturnSuccess else { return nil }
        return bytes.withUnsafeBufferPointer { LidSensor.angle($0.baseAddress!, n) }
    }

    private func pushed(_ a: Int) {
        let t = ProcessInfo.processInfo.systemUptime
        // reports slower than asked, twice running: someone set the sensor back (another reader closed). Ask again.
        if setOK, interval > 0, lastReport > 0, t - lastReport > interval * 1.8 + 0.05 {
            slow += 1
            if slow >= 2 { apply(interval) }
        } else { slow = 0 }
        lastReport = t
        onReading(Reading(time: t, angle: Double(a)))
    }
}
