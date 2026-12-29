import Foundation

/// The radio's channels at one moment, from its USB joystick (EdgeTX: channels 1–8 on the joystick's axes).
/// Values are −1000…1000 like EdgeTX's outputs; `time` is `RecorderClock` seconds.
public struct StickSample: Equatable, Sendable {
    public var time: Double
    public var channels: [Int16]

    public init(time: Double, channels: [Int16]) { self.time = time; self.channels = channels }

    /// A channel as −1…1, 0 when the radio doesn't send it
    public func value(_ channel: Int) -> Double {
        channel < channels.count ? Double(channels[channel]) / 1000 : 0
    }
}

/// The four sticks, read from the channels in the radio's channel order (ExpressLRS and EdgeTX default: AETR).
public struct Sticks: Equatable, Sendable {
    public var roll = 0.0, pitch = 0.0, throttle = -1.0, yaw = 0.0

    public init(roll: Double = 0, pitch: Double = 0, throttle: Double = -1, yaw: Double = 0) {
        self.roll = roll; self.pitch = pitch; self.throttle = throttle; self.yaw = yaw
    }

    /// `order`: one letter per channel, A (aileron, roll), E (elevator, pitch), T (throttle), R (rudder, yaw)
    public init(_ s: StickSample, order: String = "AETR") {
        for (i, c) in order.uppercased().enumerated() {
            let v = s.value(i)
            switch c {
            case "A": roll = v
            case "E": pitch = v
            case "T": throttle = v
            case "R": yaw = v
            default: break
            }
        }
    }
}

/// The session's stick positions, kept at most 100 a second for the last few hours, so a clip can take the sticks of
/// its own time range. Not thread-safe: call from one queue.
public struct StickTrack: Sendable {
    public private(set) var samples: [StickSample] = []
    /// Samples in the same slot replace each other (the joystick reports up to 1000 a second, one axis at a time)
    public static let minInterval = 0.01
    /// Older samples go (about 30 MB of samples)
    public var keep = 3 * 3600.0

    public init() {}

    public mutating func append(_ s: StickSample) {
        if let last = samples.last {
            guard s.time >= last.time else { return }
            // one sample per 10 ms slot: the newest
            if (s.time / Self.minInterval).rounded(.down) == (last.time / Self.minInterval).rounded(.down) {
                samples[samples.count - 1] = s
                return
            }
        }
        samples.append(s)
        if let first = samples.first, s.time - first.time > keep + 600 {
            samples.removeFirst(samples.firstIndex { s.time - $0.time <= keep } ?? 0)
        }
    }

    /// Samples from `start` to `end`, with the last one before `start` so the clip opens on the sticks' position.
    public func slice(from start: Double, to end: Double) -> [StickSample] {
        guard let i = samples.firstIndex(where: { $0.time >= start }) else { return samples.last.map { [$0] } ?? [] }
        let from = max(0, i - 1)
        let to = samples[i...].firstIndex { $0.time > end } ?? samples.count
        return Array(samples[from..<to])
    }
}

/// The quad's rates as the radio read them over the session, so a clip can carry the ones it was flown on. Not
/// thread-safe: call from one queue.
public struct RatesTrack: Sendable {
    public private(set) var readings: [(time: Double, rates: QuadRates)] = []

    public init() {}

    /// A reading at `time` (`RecorderClock`); the same rates again change nothing
    public mutating func append(_ r: QuadRates, at time: Double) {
        if let last = readings.last, last.rates == r { return }
        readings.append((time, r))
        if readings.count > 500 { readings.removeFirst(readings.count - 500) }
    }

    /// Readings from `start` to `end` as sticks file rows (clip milliseconds from `start`), with the last one before
    /// `start`: the rates the clip opened on
    public func rows(from start: Double, to end: Double) -> [QuadRatesRow] {
        let before = readings.last { $0.time < start }
        let inside = readings.filter { $0.time >= start && $0.time <= end }
        return ([before].compactMap { $0 } + inside).map { QuadRatesRow(t: Int((($0.time - start) * 1000).rounded()), rates: $0.rates) }
    }
}

/// What goes beside a clip, `race-4821-20261123-213000.sticks.json`: the radio's channels over the clip.
public struct StickSidecar: Codable, Equatable, Sendable {
    /// The radio's channel order (letters A E T R), for `Sticks`
    public var order: String
    /// The joystick's name (EdgeTX: the radio's)
    public var device: String?
    /// One row per sample: clip time in milliseconds (negative for the position held at the start), then the channels
    public var rows: [[Int]]
    /// The quad's rates over the clip, when the radio script read them (nil from a joystick or an older script)
    public var rates: [QuadRatesRow]?

    /// `race-4821-….mov` → `race-4821-….sticks.json`
    public static func url(beside clip: URL) -> URL { RecorderWire.sticksFile(beside: clip) }

    public init(order: String, device: String?, rows: [[Int]], rates: [QuadRatesRow]? = nil) {
        self.order = order; self.device = device; self.rows = rows; self.rates = rates
    }

    /// `origin`: the recorder time of the clip's time 0
    public init(_ samples: [StickSample], origin: Double, order: String = "AETR", device: String?, rates: [QuadRatesRow]? = nil) {
        self.order = order
        self.device = device
        self.rates = rates
        rows = samples.map { [Int(((($0.time - origin) * 1000)).rounded())] + $0.channels.map(Int.init) }
    }

    public var samples: [StickSample] {
        rows.compactMap { r in
            guard let t = r.first else { return nil }
            return StickSample(time: Double(t) / 1000, channels: r.dropFirst().map { Int16(clamping: $0) })
        }
    }
}
