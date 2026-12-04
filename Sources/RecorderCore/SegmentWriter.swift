import Accelerate
import AVFoundation
import CoreVideo
import Foundation

/// One finished piece of the session recording. `start`/`end` are `RecorderClock` seconds; the file's own timeline
/// starts at 0 at `start`.
public struct Segment: Codable, Equatable, Sendable {
    public var file: String
    public var start: Double
    public var end: Double
    public var frames: Int
}

/// Records the whole session as HEVC `.mov` segments (1 minute each by default), so a crash or a pulled cable loses
/// at most the segment in progress, and clips are cut from finished segments without re-encoding.
///
/// Frames carry their decode time: a gap (kp_live restarting the stream, the decoder unlocked) simply holds the
/// previous frame on screen, the timeline stays on the real clock. Not thread-safe: call from one queue.
public final class SegmentWriter {
    public let folder: URL
    public let segmentLength: Double
    public let bitrate: Int
    public private(set) var finished: [Segment] = []
    /// Frames the encoder wasn't ready for
    public private(set) var dropped = 0

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var current: Segment?
    private var size = (w: 0, h: 0)
    private var lastTime = -Double.infinity
    private var index = 0
    private let group = DispatchGroup()

    public init(folder: URL, segmentLength: Double = 60, bitrate: Int = 4_000_000) throws {
        self.folder = folder; self.segmentLength = segmentLength; self.bitrate = bitrate
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Appends a frame; returns its pixel buffer (BGRA) for the sync code reader, nil if it was dropped.
    @discardableResult
    public func append(_ f: KpFrame) throws -> CVPixelBuffer? {
        guard f.time > lastTime else { return nil }  // out of order or duplicate
        if let c = current, f.width != size.w || f.height != size.h || f.time - c.start >= segmentLength { finishSegment() }
        if writer == nil { try startSegment(f) }
        guard let input, let adaptor, let c = current else { return nil }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { dropped += 1; return nil }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { dropped += 1; return nil }
        Self.fill(pb, rgb0: f.rgb0, width: f.width, height: f.height)
        let pts = CMTime(seconds: f.time - c.start, preferredTimescale: 600_000)
        guard adaptor.append(pb, withPresentationTime: pts) else { throw writer?.error ?? CocoaError(.fileWriteUnknown) }
        lastTime = f.time
        current!.end = f.time
        current!.frames += 1
        return pb
    }

    /// Closes the segment in progress (a clip ending needs its footage in a finished file). `done` runs on a
    /// background queue once every segment closed so far is on disk.
    public func roll(_ done: (@Sendable () -> Void)? = nil) {
        finishSegment()
        if let done { group.notify(queue: .global(), execute: done) }
    }

    /// Segments overlapping `start…end`.
    public func segments(from start: Double, to end: Double) -> [Segment] {
        finished.filter { $0.end >= start && $0.start <= end }
    }

    private func startSegment(_ f: KpFrame) throws {
        index += 1
        let name = String(format: "segment-%04d.mov", index)
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        // fragments every 2 s: a crash leaves a readable file
        w.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: f.width, AVVideoHeightKey: f.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                // a keyframe every second: clips are cut without re-encoding, on keyframes
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
                AVVideoExpectedSourceFrameRateKey: 60,
            ],
        ]
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: f.width, kCVPixelBufferHeightKey as String: f.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        guard w.canAdd(i) else { throw CocoaError(.fileWriteUnknown) }
        w.add(i)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        w.startSession(atSourceTime: .zero)
        writer = w; input = i; adaptor = a
        size = (f.width, f.height)
        current = Segment(file: name, start: f.time, end: f.time, frames: 0)
    }

    private func finishSegment() {
        guard let w = writer, let i = input, let c = current else { return }
        writer = nil; input = nil; adaptor = nil; current = nil
        guard c.frames > 0 else { w.cancelWriting(); return }
        var seg = c
        seg.end = c.end + 1.0 / 60  // the last frame lasts one frame
        i.markAsFinished()
        w.endSession(atSourceTime: CMTime(seconds: seg.end - seg.start, preferredTimescale: 600_000))
        finished.append(seg)
        let index = folder.appendingPathComponent("segments.jsonl")
        if let line = try? JSONEncoder().encode(seg) { Self.appendLine(line, to: index) }
        group.enter()
        w.finishWriting { [group] in group.leave() }
    }

    public static func appendLine(_ data: Data, to url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(data); h.write(Data("\n".utf8)); try? h.close()
    }

    /// kp_live's R G B 0 into a BGRA buffer.
    public static func fill(_ pb: CVPixelBuffer, rgb0: Data, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        rgb0.withUnsafeBytes { src in
            var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress!), height: vImagePixelCount(height),
                                  width: vImagePixelCount(width), rowBytes: width * 4)
            var d = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                  rowBytes: CVPixelBufferGetBytesPerRow(pb))
            let map: [UInt8] = [2, 1, 0, 3]  // B G R from R G B
            vImagePermuteChannels_ARGB8888(&s, &d, map, vImage_Flags(kvImageNoFlags))
            // kp_live's 4th byte is 0: opaque, or Core Image reads a transparent (black) frame
            vImageOverwriteChannelsWithScalar_ARGB8888(255, &d, &d, 0x1, vImage_Flags(kvImageNoFlags))
        }
    }
}
