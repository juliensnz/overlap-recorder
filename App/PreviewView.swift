import AppKit
import AVFoundation
import SwiftUI

/// Shows the receiver's frames as they come, from the Recorder's queue, without going through SwiftUI. Each view on
/// screen gets its own display layer (a layer has one superlayer), all fed the same frames.
final class PreviewSink: @unchecked Sendable {
    private let lock = NSLock()
    private var layers: [WeakLayer] = []

    private struct WeakLayer { weak var layer: AVSampleBufferDisplayLayer? }

    /// A new layer showing the feed, for one view
    func makeLayer() -> AVSampleBufferDisplayLayer {
        let l = AVSampleBufferDisplayLayer()
        // analog pixels aren't square: 720×576 (PAL) and 720×480 (NTSC) both fill a 4:3 frame
        l.videoGravity = .resize
        l.backgroundColor = NSColor.black.cgColor
        lock.withLock {
            layers.removeAll { $0.layer == nil }
            layers.append(WeakLayer(layer: l))
        }
        return l
    }

    private var live: [AVSampleBufferDisplayLayer] { lock.withLock { layers.compactMap(\.layer) } }

    func show(_ pb: CVPixelBuffer) {
        let targets = live
        guard !targets.isEmpty else { return }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) == noErr,
              let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        for l in targets {
            let r = l.sampleBufferRenderer
            if r.status == .failed { r.flush() }
            r.enqueue(sample)
        }
    }

    func clear() { live.forEach { $0.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) } }
}

/// The live picture, 4:3.
struct PreviewView: NSViewRepresentable {
    let sink: PreviewSink

    func makeNSView(context: Context) -> NSView {
        let v = LayerView()
        v.displayLayer = sink.makeLayer()
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class LayerView: NSView {
        var displayLayer: AVSampleBufferDisplayLayer?
        override func makeBackingLayer() -> CALayer { displayLayer ?? CALayer() }
    }
}
