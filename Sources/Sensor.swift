import Foundation
import IOKit
import IOKit.hid

/// The MacBook's lid angle sensor: HID usage page 0x20, usage 0x8A, on Apple's sensor coprocessor. (The identifiers were
/// documented by Sam Henri Gold's LidAngleSensor.) Report 1 is an input report: whole degrees in 9 bits, 0 to 360.
///
/// Read without polling: the sensor pushes report 1 by itself (once a second at rest), so the agent registers an
/// input-report callback on the main run loop and needs no timer. If the sensor turns out to push only its heartbeat
/// and not each change (`Cadence`, saved once learnt), it falls back to polling, 10 times a second at rest and 60 while
/// the lid moves. The device is opened without exclusive access and nothing is ever written to it.
final class LidSensor {
    /// Each reading, on the main thread.
    var onReading: (Reading) -> Void = { _ in }
    /// The verdict changed (the agent saves it).
    var onCadence: (Cadence.Verdict) -> Void = { _ in }
    private(set) var cadence: Cadence
    private(set) var isOpen = false

    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var poll: DispatchSourceTimer?
    private var pollRate = 0.0
    private var lastChange = 0.0, lastAngle = -1

    init(cadence: Cadence.Verdict = .unknown) { self.cadence = Cadence(cadence) }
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
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, { ctx, result, _, _, _, report, length in
            guard result == kIOReturnSuccess, let ctx, let a = LidSensor.angle(report, length) else { return }
            Unmanaged<LidSensor>.fromOpaque(ctx).takeUnretainedValue().pushed(a)
        }, me)
        IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        if cadence.verdict == .heartbeat { setPolling(10) }
        return true
    }

    func close() {
        poll?.cancel()
        poll = nil
        pollRate = 0
        if let d = device {
            IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let m = manager { IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone)) }
        (device, manager, isOpen) = (nil, nil, false)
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
        if let v = cadence.saw(t, a) {
            onCadence(v)
            setPolling(v == .heartbeat ? 10 : 0)
        }
        deliver(a, at: t)
    }

    private func deliver(_ a: Int, at t: Double) {
        if a != lastAngle { lastChange = t; lastAngle = a }
        onReading(Reading(time: t, angle: Double(a)))
        // polling (only when the sensor beats without pushing changes): 60 a second while it moves, 10 at rest
        if pollRate > 0 { setPolling(t - lastChange < 0.6 ? 60 : 10) }
    }

    /// Polls `rate` times a second (0: stops).
    private func setPolling(_ rate: Double) {
        guard rate != pollRate else { return }
        pollRate = rate
        poll?.cancel()
        poll = nil
        guard rate > 0, device != nil else { return }
        let s = DispatchSource.makeTimerSource(queue: .main)
        s.schedule(deadline: .now() + 1 / rate, repeating: 1 / rate, leeway: .milliseconds(rate > 30 ? 2 : 20))
        s.setEventHandler { [weak self] in
            guard let self, let a = self.readNow() else { return }
            self.deliver(a, at: ProcessInfo.processInfo.systemUptime)
        }
        s.resume()
        poll = s
    }
}
