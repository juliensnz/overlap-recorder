import AVFoundation
import Foundation

/// What goes beside a clip, `race-4821-20261123-213000.json`: enough for the phone to link it without scanning the
/// whole clip (phase 2), and to debug the clip rules.
public struct ClipSidecar: Codable, Sendable {
    public var kind: String           // "race", "flight", "manual" or "freeFlight" (started on the Mac)
    public var code: String?
    public var startDate: Date
    public var duration: Double
    public var endReason: ClipEndReason
    public var channelMHz: Int?
    /// Where the race clock read 0, in clip time (s)
    public var alignment: SyncAlignment?
    /// Code reads, clip times
    public var samples: [SyncSample]
    /// A Mac free flight's pack
    public var pack: RecorderClipInfo.FlightPack?
    public var drone: String?
}

/// Cuts a clip out of the session's segments without re-encoding. Time is kept: a gap between two segments (the
/// helper restarting) stays a gap in the clip, so clip time = recorder time − clip start, always.
public enum ClipExporter {
    public enum Failure: Error { case noFootage, exportFailed(String) }

    public static func export(_ clip: PlannedClip, segments: [Segment], folder: URL, to url: URL) async throws {
        let comp = AVMutableComposition()
        guard let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.noFootage
        }
        var inserted = false
        let origin = Self.origin(clip, segments: segments)
        for seg in segments.sorted(by: { $0.start < $1.start }) {
            let a = max(clip.start, seg.start), b = min(clip.end, seg.end)
            guard b > a else { continue }
            let asset = AVURLAsset(url: folder.appendingPathComponent(seg.file))
            guard let src = try await asset.loadTracks(withMediaType: .video).first else { continue }
            if !inserted { track.preferredTransform = try await src.load(.preferredTransform) }
            let range = CMTimeRange(start: time(a - seg.start), end: time(b - seg.start))
            let at = time(a - origin)
            if comp.duration < at { comp.insertEmptyTimeRange(CMTimeRange(start: comp.duration, end: at)) }
            try track.insertTimeRange(range, of: src, at: at)
            inserted = true
        }
        guard inserted else { throw Failure.noFootage }
        try? FileManager.default.removeItem(at: url)
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.exportFailed("no export session")
        }
        try await session.export(to: url, as: .mov)
    }

    /// Recorder time of the clip's time 0: its start, or its first footage when the segments start later (no empty lead-in).
    public static func origin(_ clip: PlannedClip, segments: [Segment]) -> Double {
        let first = segments.filter { $0.end > clip.start && $0.start < clip.end }.map(\.start).min() ?? clip.start
        return max(clip.start, first)
    }

    public static func sidecar(_ clip: PlannedClip, segments: [Segment], startDate: Date, channelMHz: Int?,
                               frameDuration: Double = 1.0 / 60) -> ClipSidecar {
        let o = origin(clip, segments: segments)
        let samples = clip.samples.map { SyncSample(time: $0.time - o, tick: $0.tick, step: $0.step) }
        return ClipSidecar(kind: kindName(clip.kind), code: clip.syncCode, startDate: startDate,
                           duration: clip.end - o, endReason: clip.endReason, channelMHz: channelMHz,
                           alignment: SyncReading.align(samples, frameDuration: frameDuration), samples: samples,
                           pack: { if case .freeFlight(_, let p, _) = clip.kind { p } else { nil } }(),
                           drone: { if case .freeFlight(_, _, let d) = clip.kind { d } else { nil } }())
    }

    static func kindName(_ k: ClipKind) -> String {
        switch k { case .race: "race"; case .flight: "flight"; case .manual: "manual"; case .freeFlight: "freeFlight" }
    }

    /// `race-4821-20261123-213000.mov`, `flight-20261123-213000.mov`, `flight-4821-20261123-213000.mov` (a Mac free flight)
    public static func fileName(_ clip: PlannedClip, startDate: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: startDate)
        if let code = clip.code { return "race-\(code)-\(stamp)" }
        if case .freeFlight(let code, _, _) = clip.kind { return "flight-\(code)-\(stamp)" }
        return (clip.kind == .manual ? "manual-" : "flight-") + stamp
    }

    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600_000) }
}
