import Foundation
import IOKit.hid
import RecorderCore

/// Reads the radio's sticks over USB: EdgeTX radios (the Pocket, …) show up as a joystick when plugged in and set
/// to "USB Joystick (HID)", with channels 1–8 on its axes (X, Y, Z, Rx, Ry, Rz, then the sliders). Plugged in as
/// "USB Serial (VCP)" with the OverLap radio script instead, `RadioSerial` feeds the sticks here (`feed`); a joystick
/// wins when both are there. Keeps the track for the clips and the latest position for the window. Any thread may read it.
public final class StickReader: @unchecked Sendable {
    private let q = DispatchQueue(label: "sticks", qos: .userInteractive)
    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var _track = StickTrack()
    private var _rates = RatesTrack()
    private var _latest: StickSample?
    private var _joystick: String?
    /// The radio on its serial port (`feed`), when no joystick is plugged in
    private var _serial: String?
    /// The device's axes in channel order, and their ranges
    private var axes: [(cookie: IOHIDElementCookie, min: Int, max: Int)] = []
    private var current: [Int16] = []
    private var connected: IOHIDDevice?
    /// Mach ticks → seconds (HID values carry mach_absolute_time, which stops while the Mac sleeps)
    private let tickSeconds: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()

    public var onLog: (String) -> Void = { _ in }

    public init() {}

    /// The joystick's name, nil when none is plugged in
    public var device: String? { lock.withLock { _joystick ?? _serial } }
    /// The latest position, nil when none is plugged in
    public var latest: StickSample? { lock.withLock { _joystick == nil && _serial == nil ? nil : _latest } }

    public func slice(from start: Double, to end: Double) -> [StickSample] {
        lock.withLock { _track.slice(from: start, to: end) }
    }

    /// A sample from the radio's serial port (`RadioSerial`), ignored while a joystick is plugged in
    public func feed(_ s: StickSample, device name: String) {
        lock.withLock {
            guard _joystick == nil else { return }
            _serial = name
            _latest = s
            _track.append(s)
        }
    }

    /// The quad's rates, read by the radio script (`RadioSerial`), at `time` (`RecorderClock`)
    public func feedRates(_ r: QuadRates, at time: Double) {
        lock.withLock { _rates.append(r, at: time) }
    }

    /// The rates over a clip, nil when none was read
    public func rates(from start: Double, to end: Double) -> [QuadRatesRow]? {
        let rows = lock.withLock { _rates.rows(from: start, to: end) }
        return rows.isEmpty ? nil : rows
    }

    /// The radio left its serial port
    public func feedEnded() { lock.withLock { _serial = nil } }

    public func start() {
        q.async { [self] in
            guard manager == nil else { return }
            let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let match: [[String: Any]] = [kHIDUsage_GD_Joystick, kHIDUsage_GD_GamePad, kHIDUsage_GD_MultiAxisController].map {
                [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0]
            }
            IOHIDManagerSetDeviceMatchingMultiple(m, match as CFArray)
            let me = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, dev in
                Unmanaged<StickReader>.fromOpaque(ctx!).takeUnretainedValue().attach(dev)
            }, me)
            IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, dev in
                Unmanaged<StickReader>.fromOpaque(ctx!).takeUnretainedValue().detach(dev)
            }, me)
            IOHIDManagerRegisterInputValueCallback(m, { ctx, _, _, value in
                Unmanaged<StickReader>.fromOpaque(ctx!).takeUnretainedValue().input(value)
            }, me)
            IOHIDManagerSetDispatchQueue(m, q)
            // without opening, macOS sends no input values
            let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
            if r != kIOReturnSuccess { onLog("sticks: can't open the joystick (\(String(format: "0x%x", r)))") }
            IOHIDManagerActivate(m)
            manager = m
        }
    }

    public func stop() {
        q.sync {
            guard let m = manager else { return }
            IOHIDManagerCancel(m)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
            connected = nil
            lock.withLock { _joystick = nil }
        }
    }

    // MARK: on `q`

    private func attach(_ dev: IOHIDDevice) {
        guard connected == nil else { return }  // the first joystick plugged in
        let elements = IOHIDDeviceCopyMatchingElements(dev, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        let found = elements.filter {
            IOHIDElementGetUsagePage($0) == kHIDPage_GenericDesktop
                && (kHIDUsage_GD_X...kHIDUsage_GD_Wheel).contains(Int(IOHIDElementGetUsage($0)))
                && IOHIDElementGetType($0) == kIOHIDElementTypeInput_Misc
        }
        // channel order: X, Y, Z, Rx, Ry, Rz, Slider, Dial, Wheel; two sliders in the order the radio declares them
        .sorted { (IOHIDElementGetUsage($0), IOHIDElementGetCookie($0)) < (IOHIDElementGetUsage($1), IOHIDElementGetCookie($1)) }
        guard !found.isEmpty else { return }
        axes = found.map { (IOHIDElementGetCookie($0), IOHIDElementGetLogicalMin($0), IOHIDElementGetLogicalMax($0)) }
        current = Array(repeating: 0, count: axes.count)
        connected = dev
        let name = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? "Joystick"
        lock.withLock { _joystick = name }
        onLog("sticks: \(name) (\(axes.count) channels)")
        // the joystick only reports changes: start from where the sticks are
        for (i, e) in found.enumerated() {
            var v = Unmanaged.passUnretained(IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, e, 0, 0))
            if IOHIDDeviceGetValue(dev, e, &v) == kIOReturnSuccess { current[i] = scaled(IOHIDValueGetIntegerValue(v.takeUnretainedValue()), axes[i]) }
        }
        let s = StickSample(time: RecorderClock.now(), channels: current)
        lock.withLock { _latest = s; _track.append(s) }
    }

    private func detach(_ dev: IOHIDDevice) {
        guard let c = connected, CFEqual(c, dev) else { return }
        connected = nil
        lock.withLock { _joystick = nil }
        onLog("sticks: joystick unplugged")
    }

    private func input(_ value: IOHIDValue) {
        let el = IOHIDValueGetElement(value)
        guard let c = connected, CFEqual(IOHIDElementGetDevice(el), c),
              let i = axes.firstIndex(where: { $0.cookie == IOHIDElementGetCookie(el) }) else { return }
        current[i] = scaled(IOHIDValueGetIntegerValue(value), axes[i])
        let s = StickSample(time: time(of: value), channels: current)
        lock.withLock {
            _latest = s
            _track.append(s)
        }
    }

    private func scaled(_ v: Int, _ a: (cookie: IOHIDElementCookie, min: Int, max: Int)) -> Int16 {
        a.max > a.min ? Int16(clamping: ((v - a.min) * 2000) / (a.max - a.min) - 1000) : 0
    }

    /// The value's time on `RecorderClock` (which counts sleep, mach time doesn't): the offset, measured now
    private func time(of value: IOHIDValue) -> Double {
        let nowTicks = Double(mach_absolute_time()) * tickSeconds
        let at = Double(IOHIDValueGetTimeStamp(value)) * tickSeconds
        return RecorderClock.now() - (nowTicks - at)
    }
}
