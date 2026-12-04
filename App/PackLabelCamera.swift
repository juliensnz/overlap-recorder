@preconcurrency import AVFoundation
import RecorderCore
import Vision

/// The Mac's camera (built-in or Continuity Camera) reading pack labels for the cockpit (docs/mac-cockpit-plan.md, phase 4):
/// Vision's QR reader on a few frames a second, any code that is a pack label (`CockpitPackLabel`) handed on. Which pack it
/// is, the phone decides.
final class PackLabelCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Problem { case denied, noCamera }

    let session = AVCaptureSession()
    /// A label's code, on the main queue
    var onLabel: (String) -> Void = { _ in }
    private let queue = DispatchQueue(label: "pack-label-camera", qos: .userInitiated)
    private var lastLook = 0.0
    /// Frames looked at per second: a label is held up for a second or two
    static let looksPerSecond = 8.0

    /// Asks for the camera if needed and starts it; the problem otherwise
    func start() async -> Problem? {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .video) else { return .denied }
        default: return .denied
        }
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { return .noCamera }
        return await withCheckedContinuation { cont in
            queue.async { [self] in
                session.beginConfiguration()
                session.sessionPreset = .high
                guard session.inputs.isEmpty, session.canAddInput(input) else { session.commitConfiguration(); cont.resume(returning: nil); return }
                session.addInput(input)
                let out = AVCaptureVideoDataOutput()
                out.alwaysDiscardsLateVideoFrames = true
                out.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(out) { session.addOutput(out) }
                session.commitConfiguration()
                session.startRunning()
                cont.resume(returning: nil)
            }
        }
    }

    func stop() { queue.async { [session] in session.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastLook >= 1 / Self.looksPerSecond, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastLook = now
        let req = VNDetectBarcodesRequest()
        req.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([req])
        guard let code = (req.results ?? []).compactMap(\.payloadStringValue).first(where: { CockpitPackLabel.parse($0) != nil }) else { return }
        DispatchQueue.main.async { [onLabel] in onLabel(code) }
    }
}
