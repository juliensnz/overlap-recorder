import Foundation
import Vision
import CoreImage

/// Reads sync codes (Aztec, and QR from the first builds) in a frame with Vision.
/// The current detector (machine learning) reads small, blurred codes far better; where it can't run (the
/// simulator: "Could not create inference context") the classic detector of revision 2 takes over.
/// The simulator always uses the classic one: on some hosts (CI runners) the current detector doesn't fail, it just reads nothing.
enum SyncQRReader {
    #if targetEnvironment(simulator)
    private nonisolated(unsafe) static var classic = true
    #else
    private nonisolated(unsafe) static var classic = false
    #endif

    static func payloads(_ pb: CVPixelBuffer) -> [String] { payloads { VNImageRequestHandler(cvPixelBuffer: pb, options: [:]) } }
    static func payloads(_ img: CGImage) -> [String] { payloads { VNImageRequestHandler(cgImage: img, options: [:]) } }
    static func payloads(_ img: CIImage) -> [String] { payloads { VNImageRequestHandler(ciImage: img, options: [:]) } }

    private static func payloads(_ handler: () -> VNImageRequestHandler) -> [String] {
        let req = VNDetectBarcodesRequest()
        if classic {
            req.revision = VNDetectBarcodesRequestRevision2      // before the symbologies, which depend on it
            (req as CPUOnlyRequest).usesCPUOnly = true          // otherwise it also asks for the missing inference context
        }
        req.symbologies = [.aztec, .qr]
        do {
            try handler().perform([req])
        } catch {
            guard !classic else { return [] }
            classic = true
            return payloads(handler)
        }
        return (req.results ?? []).compactMap(\.payloadStringValue)
    }
}

/// Reads the sync code in the frames of one video. Analog goggle cameras expose for the room, so the phone screen
/// comes out washed out: its black modules turn light grey and nothing decodes. Stretching the grey levels of the
/// bright end back to black–white recovers them (in a real DVR clip: 0 frames read as they are, 171 of 250 with
/// these stretches).
/// Outdoors the code is small (a phone leaning on something, filmed from the ground: 60–120 px of a 640×480 frame),
/// slanted and partly hidden by the sky's reflection, and Vision reads none of it in the whole frame. Zoomed in on
/// part of the frame it does (four clips: 0 frames read as they are, 8–50% of them zoomed in).
/// Each frame is tried whole, stretched, or zoomed in; the views that work best for this video move to the front.
/// Before them comes the app's own decoder (`SyncAztecReader`), built for this one symbol: it reads past slants and
/// glare that defeat Vision (same four clips: 41–94% of the frames showing the code) in a few milliseconds.
final class SyncCodeReader {
    /// nil: the frame as it is; otherwise the grey range mapped to black…white
    static let stretches: [(lo: Double, hi: Double)?] = [nil, (0.6, 0.95), (0.5, 1.0), (0.35, 0.75), (0.45, 0.85), (0.7, 0.98)]
    /// Parts of the frame (unit rectangles) looked at enlarged: the four corners' two-thirds and the middle half
    static let zooms: [CGRect] = [
        CGRect(x: 0, y: 0, width: 2.0 / 3, height: 2.0 / 3), CGRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 2.0 / 3),
        CGRect(x: 0, y: 1.0 / 3, width: 2.0 / 3, height: 2.0 / 3), CGRect(x: 1.0 / 3, y: 1.0 / 3, width: 2.0 / 3, height: 2.0 / 3),
        CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
    ]
    /// Every way of looking at a frame: the sync-code decoder, then Vision on the stretches and the zooms
    static var viewCount: Int { 1 + stretches.count + zooms.count }

    private var order = Array(0..<SyncCodeReader.viewCount)
    private var wins = [Int](repeating: 0, count: SyncCodeReader.viewCount)
    private var turn = 0

    /// `tries`: how many of the best views to attempt (fewer while searching, all once the code is in view). Below all
    /// of them, one more of the others is tried in turn, so every view gets its chance while the code is searched for.
    func payloads(_ image: CIImage, tries: Int) -> [String] {
        var views = Array(order.prefix(tries))
        let rest = order.dropFirst(tries)
        if !rest.isEmpty { views.append(rest[rest.startIndex + turn % rest.count]); turn += 1 }
        for k in views {
            let found = k == 0 ? SyncAztecReader.payloads(image) : SyncQRReader.payloads(Self.view(k - 1, of: image))
            if !found.isEmpty {
                wins[k] += 1
                order.sort { wins[$0] > wins[$1] || wins[$0] == wins[$1] && $0 < $1 }
                return found
            }
        }
        return []
    }

    /// Vision's `k`th view: a stretch, then a zoom
    static func view(_ k: Int, of image: CIImage) -> CIImage {
        if k < stretches.count { return stretches[k].map { stretch(image, $0.lo, $0.hi) } ?? image }
        return zoom(image, zooms[k - stretches.count])
    }

    /// `unit` of the image, enlarged as a 640-px-wide frame ×3 (Vision misses codes that are small in the picture)
    static func zoom(_ i: CIImage, _ unit: CGRect) -> CIImage {
        let e = i.extent
        let r = CGRect(x: e.minX + unit.minX * e.width, y: e.minY + unit.minY * e.height, width: unit.width * e.width, height: unit.height * e.height)
        let k = max(1, 3 * 640 / e.width)
        return i.cropped(to: r).transformed(by: CGAffineTransform(scaleX: k, y: k).translatedBy(x: -r.minX, y: -r.minY))
    }

    static func stretch(_ i: CIImage, _ lo: Double, _ hi: Double) -> CIImage {
        let k = 1 / (hi - lo)
        return i.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputBiasVector": CIVector(x: -lo * k, y: -lo * k, z: -lo * k, w: 0),
            ])
            .applyingFilter("CIColorClamp")
    }
}

/// `usesCPUOnly` is deprecated since iOS 17, but revision 2 of the classic detector still needs it (its replacement,
/// `setComputeDevice`, is not what the old detector reads). Going through a protocol keeps the deprecation out of the build log.
private protocol CPUOnlyRequest: AnyObject { var usesCPUOnly: Bool { get set } }
extension VNRequest: CPUOnlyRequest {}
