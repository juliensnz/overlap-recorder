import CastCore
import CoreVideo
import Foundation
import VideoToolbox

/// The goggles' H.264 access units decoded to pixel buffers, in order (their stream has no B-frames). Not thread-safe.
final class GoggleDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    /// Frames after a hole or an error are garbage until the next key frame
    private var needsKey = true
    private(set) var failures = 0

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// nil: waiting for a key frame, or the decoder refused the frame
    func decode(_ data: Data, ptsUs: UInt64) -> CVPixelBuffer? {
        let unit = AnnexBUnit(data)
        if unit.isKey {
            if let fd = unit.formatDescription() { use(fd) }
            needsKey = false
        }
        guard !needsKey, let session, let format,
              let sample = unit.sampleBuffer(format: format, pts: CMTime(value: CMTimeValue(ptsUs), timescale: 1_000_000)) else { return nil }
        var out: CVPixelBuffer?
        // no asynchronous flag: the handler runs before this returns
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { out = image }
        }
        if status != noErr || out == nil {
            failures += 1
            needsKey = true
            // a dead session (the Mac slept) never recovers: the next key frame makes a new one
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }
        return out
    }

    private func use(_ fd: CMVideoFormatDescription) {
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: fd) { format = fd; return }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fd, decoderSpecification: nil,
                                           imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &session) == noErr, let session else { return }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = fd
    }
}
