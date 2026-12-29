import CoreVideo
import Foundation
import RecorderCore

/// One frame of the feed, `time` on `RecorderClock`.
struct FeedFrame {
    enum Pixels {
        case dongle(KpFrame)
        case goggles(CVPixelBuffer)
    }
    var pixels: Pixels
    var time: Double
}

/// What a source tells the session. Every call comes on the Recorder's queue.
struct FeedEvents {
    /// `record` false: only for the preview (the dongle is sweeping the channels)
    var frame: (_ f: FeedFrame, _ record: Bool) -> Void = { _, _ in }
    /// The dongle's lock and SNR, once a second
    var signal: (_ time: Double, _ locked: Bool, _ snr: Double?) -> Void = { _, _, _ in }
    /// For the log and the window
    var say: (String) -> Void = { _ in }
    /// For the log only
    var write: (String) -> Void = { _ in }
}

/// Where the video comes from: the Wi-Fi dongle (`DongleSource`) or the goggles over Screen Cast (`GoggleSource`).
/// Everything runs on the Recorder's queue.
protocol FeedSource: AnyObject {
    var events: FeedEvents { get set }
    /// Frames a second at most: a clip's last frame lasts that long
    var frameRate: Double { get }
    /// The sync code is looked for in one frame out of this many (10 to 15 a second)
    var readEvery: Int { get }
    /// Frames a second shown live, at most
    var previewRate: Double { get }
    /// The raceband channel being received, MHz
    var channel: Int? { get }
    func start()
    func stop()
    /// Once a second; `recording`: a clip is open
    func tick(_ now: Double, recording: Bool)
    /// A raceband frequency, nil to look for it
    func setChannel(_ mhz: Int?)
    /// The source's part of the snapshot
    func fill(_ s: inout RecorderSnapshot, now: Double)
    /// What the clip rules must be with this source, whatever the settings say
    func adjust(_ rules: inout ClipRules)
}

extension FeedSource {
    func setChannel(_ mhz: Int?) {}
    func adjust(_ rules: inout ClipRules) {}
}
