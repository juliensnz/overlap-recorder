import CoreGraphics
import Foundation

/// Synthetic camera frames for `kp-fake` and the tests: a grey scene with moving bars, and the race screen's sync
/// code when one is shown, as kp_live would hand them over (R G B 0).
public enum FrameSynth {
    /// `background`: a picture to show instead of the grey scene (kp-fake's `KPFAKE_VIDEO`), stretched to the frame.
    public static func frame(width: Int = 720, height: Int = 480, index: Int, code: (code: String, tick: Int)?,
                             background: CGImage? = nil) -> Data {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            if let background {
                ctx.interpolationQuality = .medium
                ctx.draw(background, in: CGRect(x: 0, y: 0, width: width, height: height))
            } else {
                ctx.setFillColor(gray: 0.45, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                // something that moves, so the encoder has work to do
                ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1)
                let x = CGFloat((index * 6) % width)
                ctx.fill(CGRect(x: x, y: 0, width: 40, height: CGFloat(height)))
            }
            if let code, let img = SyncReading.codeImage(code: code.code, tick: code.tick) {
                // the phone held up to the camera: a white screen around the code, code ~150 px wide
                let side = CGFloat(min(width, height)) * 0.32
                let r = CGRect(x: (CGFloat(width) - side) / 2, y: (CGFloat(height) - side) / 2, width: side, height: side)
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(r.insetBy(dx: -side * 0.25, dy: -side * 0.25))
                ctx.interpolationQuality = .none
                ctx.draw(img, in: r)
            }
        }
        return data
    }
}
