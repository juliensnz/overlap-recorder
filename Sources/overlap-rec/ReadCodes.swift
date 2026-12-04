import AVFoundation
import CoreImage
import Foundation
import RecorderCore

/// `overlap-rec --read-codes FILE`: how many frames of a clip each reader decodes (the app's own Aztec decoder alone,
/// and the phone's multi-view reader), to tune the reading on real analog footage.
enum ReadCodes {
    static func run(_ path: String, until: Double = .infinity) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { print("no video"); return }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out)
        reader.startReading()
        let multi = SyncReading.Reader()
        var frames = 0, own = 0, all = 0
        var codes: [String: Int] = [:]
        var ownTime = 0.0, allTime = 0.0
        var index = 0
        while let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            index += 1
            if t > until { break }
            guard index % 4 == 0 else { continue }      // as the Recorder: every 4th frame
            frames += 1
            let img = CIImage(cvPixelBuffer: pb)
            var c = Date()
            let a = SyncReading.read(img)
            ownTime += -c.timeIntervalSinceNow
            c = Date()
            let b = SyncReading.read(img, with: multi, tries: SyncReading.Reader.viewCount)
            allTime += -c.timeIntervalSinceNow
            if !a.isEmpty { own += 1 }
            if let r = b.first { all += 1; codes[r.code, default: 0] += 1; print(String(format: "%7.2f s  %@ tick %d%@", t, r.code, r.tick, a.isEmpty ? "  (Vision)" : "")) }
        }
        print("\(frames) frames: own decoder \(own), multi-view \(all); codes \(codes)")
        print(String(format: "per frame: own %.1f ms, multi-view %.1f ms", ownTime / Double(max(frames, 1)) * 1000, allTime / Double(max(frames, 1)) * 1000))
    }
}
