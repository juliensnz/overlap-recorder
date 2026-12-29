import Foundation

/// The offset between the bridge's clock and ours, from PING/PONG round trips: of the last 8, the one with the shortest
/// round trip (the least queueing behind a big frame) wins. Same as Screen Cast's `web/health.ts` Clock.
public struct CastClock: Sendable {
    /// device µs minus local µs; nil before the first PONG
    public private(set) var offsetUs: Int64?
    public private(set) var rttUs: Int64?
    private var samples: [(rtt: Int64, off: Int64)] = []

    public init() {}

    public mutating func sample(sentUs: UInt64, deviceUs: UInt64, receivedUs: UInt64) {
        let rtt = Int64(receivedUs) - Int64(sentUs)
        guard rtt >= 0 else { return }
        samples.append((rtt, Int64(deviceUs) - (Int64(sentUs) + rtt / 2)))
        if samples.count > 8 { samples.removeFirst() }
        let best = samples.min { $0.rtt < $1.rtt }!
        offsetUs = best.off
        rttUs = best.rtt
    }

    /// A bridge timestamp on our clock, µs
    public func toLocal(_ deviceUs: UInt64) -> Int64? { offsetUs.map { Int64(deviceUs) - $0 } }
}

/// Our clock for PING and the offset, µs: the host clock (`mach_absolute_time`, what `CMClockGetHostTimeClock` and the
/// race engine's `hostNow` read), so a frame's stamp maps straight onto the race's go.
public enum LocalClock {
    public static func nowUs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }
}
