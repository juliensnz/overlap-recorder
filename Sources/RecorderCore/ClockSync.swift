import Foundation

/// The phone's clock seen from the Mac (docs/mac-cockpit-plan.md, phase 3), NTP style: the Mac sends `ping(t0)`, the
/// phone answers `pong(t0, t1)`, the Mac notes t2. Offset = t1 − (t0 + t2) / 2, wrong by at most half the round trip, so
/// the estimate is the ping with the shortest round trip among the last `window` ones (a route change or a drift is
/// forgotten within that many pings).
public struct ClockSync: Sendable {
    public struct Estimate: Equatable, Sendable {
        /// Phone clock − Mac clock, seconds
        public var offset: Double
        /// The round trip of the ping it comes from: the offset is right to half of it
        public var roundTrip: Double

        public init(offset: Double, roundTrip: Double) { self.offset = offset; self.roundTrip = roundTrip }

        /// Good enough for the race code: off by well under a frame (33 ms at 30 fps)
        public var isPrecise: Bool { roundTrip <= ClockSync.maxRoundTrip }
    }

    /// Longest round trip the race code is shown with (to tune at the field)
    public static let maxRoundTrip = 0.020
    public static let window = 20

    private var samples: [Estimate] = []

    public init() {}

    /// A pong came back at `t2` (Mac clock)
    public mutating func add(t0: Double, t1: Double, t2: Double) {
        guard t2 >= t0 else { return }
        samples.append(Estimate(offset: t1 - (t0 + t2) / 2, roundTrip: t2 - t0))
        if samples.count > Self.window { samples.removeFirst(samples.count - Self.window) }
    }

    public var estimate: Estimate? { samples.min { $0.roundTrip < $1.roundTrip } }

    /// A time on the phone's clock, on the Mac's
    public func macTime(phone t: Double) -> Double? { estimate.map { t - $0.offset } }
}
