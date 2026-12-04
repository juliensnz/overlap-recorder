import AVFoundation
import CoreImage
import XCTest
@testable import RecorderCore

/// The media path: frames → HEVC segments → a clip cut across two segments with a gap → the code still reads.
final class RecordingTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testSyncCodeReadsInSynthFrame() throws {
        let rgb0 = FrameSynth.frame(index: 0, code: ("4821", 37))
        let pb = try pixelBuffer(rgb0)
        XCTAssertEqual(SyncReading.read(CIImage(cvPixelBuffer: pb)), [CodeRead(code: "4821", tick: 37)])
    }

    func testSegmentsAndClipKeepRealTime() async throws {
        let writer = try SegmentWriter(folder: folder.appendingPathComponent("segments"), segmentLength: 2)
        let t0 = 1000.0
        // 3 s of 30 fps, a 1.5 s gap (helper restart), 2 s more; the code shows from 0.5 to 1.5 s
        var times = (0..<90).map { t0 + Double($0) / 30 }
        times += (0..<60).map { t0 + 4.5 + Double($0) / 30 }
        for (i, t) in times.enumerated() {
            let shown = t - t0 >= 0.5 && t - t0 < 1.5
            let code = shown ? ("4821", Int(((t - t0) / 0.25).rounded(.down))) : nil
            let f = KpFrame(width: 720, height: 480, seq: UInt32(i), time: t, rgb0: FrameSynth.frame(index: i, code: code))
            try writer.append(f)
            try await Task.sleep(nanoseconds: 16_000_000)  // kp_live's pace, ~60 fps
        }
        let rolled = expectation(description: "segments on disk")
        writer.roll { rolled.fulfill() }
        await fulfillment(of: [rolled], timeout: 20)
        XCTAssertGreaterThanOrEqual(writer.finished.count, 3, "rolls every 2 s, plus at the gap")
        XCTAssertLessThan(writer.dropped, 3, "the encoder keeps up with 60 fps")

        let clip = PlannedClip(kind: .race(code: "4821"), start: t0 + 0.2, end: t0 + 6, endReason: .stopped, samples: [])
        let url = folder.appendingPathComponent("clip.mov")
        try await ClipExporter.export(clip, segments: writer.segments(from: clip.start, to: clip.end),
                                      folder: writer.folder, to: url)
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 5.8, accuracy: 0.6, "the 1.5 s gap stays in the clip")

        // a frame at clip time 1.0 s = recorder 1001.2 s shows tick 4 (1.0–1.25 s)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        let (img, _) = try await gen.image(at: CMTime(seconds: 1.0, preferredTimescale: 600))
        let reads = SyncReading.read(CIImage(cgImage: img))
        XCTAssertEqual(reads.first?.code, "4821")
        XCTAssertEqual(reads.first?.tick ?? -1, 4, accuracy: 1)
    }

    func pixelBuffer(_ rgb0: Data) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 720, 480, kCVPixelFormatType_32BGRA, nil, &pb)
        let b = try XCTUnwrap(pb)
        SegmentWriter.fill(b, rgb0: rgb0, width: 720, height: 480)
        return b
    }
}
