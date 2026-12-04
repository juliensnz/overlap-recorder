import CoreImage
import Foundation

/// Public face of the iOS app's sync code files (shared as symlinks in `Shared/`, internal to this module).
public struct CodeRead: Equatable, Sendable {
    public var code: String
    public var tick: Int
    /// Seconds per tick: 0.25 now, 1 in builds up to 1.0.0
    public var step: Double

    public init(code: String, tick: Int, step: Double = 0.25) { self.code = code; self.tick = tick; self.step = step }

    /// Seconds since Start race at which this value appeared
    public var time: Double { Double(tick) * step }

    init(_ p: SyncCode.Payload) { self.init(code: p.code, tick: p.tick, step: p.step) }
}

/// A code read in the frame at `time` (seconds, any clock).
public struct SyncSample: Equatable, Sendable, Codable {
    public var time: Double
    public var tick: Int
    public var step: Double

    public init(time: Double, tick: Int, step: Double) { self.time = time; self.tick = tick; self.step = step }
    public init(time: Double, _ r: CodeRead) { self.init(time: time, tick: r.tick, step: r.step) }
}

/// Where the race clock read 0 in a clip, as `SyncAligner` finds it on the phone.
public struct SyncAlignment: Equatable, Sendable, Codable {
    /// Clip time (s) at which Start race was tapped; negative when the clip starts after it
    public var origin: Double
    public var precision: Double
    public var confidence: Double
    public var read: Int
    public var agree: Int
}

public enum SyncReading {
    /// Sync codes in an image (normally one).
    public static func read(_ image: CIImage) -> [CodeRead] {
        SyncAztecReader.payloads(image).compactMap(SyncCode.parse).map(CodeRead.init)
    }

    /// Sync codes through the phone's multi-view reader: its own decoder, then Vision on contrast-stretched and
    /// zoomed-in views (analog cameras wash the phone screen out). `reader` keeps the views that work in front.
    public static func read(_ image: CIImage, with reader: Reader, tries: Int) -> [CodeRead] {
        reader.r.payloads(image, tries: tries).compactMap(SyncCode.parse).map(CodeRead.init)
    }

    /// One per video stream: it learns which views read this camera's codes.
    public final class Reader: @unchecked Sendable {
        let r = SyncCodeReader()
        public init() {}
        public static var viewCount: Int { SyncCodeReader.viewCount }
    }

    public static func align(_ samples: [SyncSample], frameDuration: Double) -> SyncAlignment? {
        let s = samples.map { SyncAligner.Sample(time: $0.time, tick: $0.tick, step: $0.step) }
        guard let a = SyncAligner.align(s, frameDuration: frameDuration) else { return nil }
        return SyncAlignment(origin: a.origin, precision: a.precision, confidence: a.confidence, read: a.read, agree: a.agree)
    }

    /// The code image the race screen shows (for `kp-fake` and tests).
    public static func codeImage(code: String, tick: Int) -> CGImage? {
        SyncQR.cgImage(SyncCode.payload(code: code, tick: tick))
    }
}
