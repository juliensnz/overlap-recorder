import CastCore
import Foundation

/// The goggles' stamps on the Recorder's clock. `CastClock`'s offset jumps whenever another round trip becomes its best
/// (tens of ms over the goggles' sleepy Wi-Fi): followed as is, the clip's frames would jump too, so once settled it is
/// only let drift slowly.
struct GoggleClock {
    /// How much later the bridge stamps a frame than the camera saw it: the iPhone's `GoggleCastTiming.pipelineDelay`,
    /// a guess until measured on a real race. The sticks line up with the picture through it.
    static let pipelineDelay = 0.08
    /// Round trips before the offset counts as settled (`CastClock` keeps the best of 8)
    static let settling = 8
    /// Most the offset moves per round trip (one a second) after that, µs: well above any crystal's drift
    static let slewUs = 1000.0

    /// The goggles' clock minus the Mac's uptime clock (`LocalClock`), µs
    private(set) var offsetUs: Double?
    private var pongs = 0

    mutating func pong(offsetUs new: Int64) {
        pongs += 1
        let new = Double(new)
        guard let old = offsetUs, pongs > Self.settling else { offsetUs = new; return }
        offsetUs = old + min(max(new - old, -Self.slewUs), Self.slewUs)
    }

    /// When the camera saw the frame stamped `ptsUs`. `sleepGap`: the Recorder's clock minus the uptime clock, seconds
    /// (the first counts the Mac's sleep, the second doesn't).
    func time(ptsUs: UInt64, sleepGap: Double) -> Double? {
        offsetUs.map { (Double(ptsUs) - $0) / 1e6 + sleepGap - Self.pipelineDelay }
    }
}
