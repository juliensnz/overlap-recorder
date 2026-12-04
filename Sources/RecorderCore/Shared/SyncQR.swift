import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Sync code images: compact one-layer Aztec, cropped to its 15×15 modules, drawn with crisp modules.
/// Cached: the same handful are drawn every second.
enum SyncQR {
    private static let context = CIContext()
    private static var cache: [String: CGImage] = [:]

    /// `layers`: 1 for the sync codes (15×15 modules); nil lets Core Image size it (pack labels hold more)
    static func cgImage(_ payload: String, layers: Int? = 1) -> CGImage? {
        let cacheKey = layers == nil ? "*" + payload : payload
        if let i = cache[cacheKey] { return i }
        let f = CIFilter.aztecCodeGenerator()
        f.message = Data(payload.utf8)
        f.compactStyle = 1
        if let layers { f.layers = Float(layers) }
        f.correctionLevel = 23
        // Core Image adds a 2-module margin; Aztec needs none (the bull's-eye finds it), so every pixel goes to modules
        guard let raw = f.outputImage else { return nil }
        let core = raw.cropped(to: raw.extent.insetBy(dx: 2, dy: 2))
        let out = core.transformed(by: CGAffineTransform(translationX: -core.extent.minX, y: -core.extent.minY).scaledBy(x: 10, y: 10))
        guard let cg = context.createCGImage(out, from: out.extent) else { return nil }
        if cache.count > 64 { cache.removeAll() }
        cache[cacheKey] = cg
        return cg
    }

    /// Seconds shown by a code that started at `start`.
    static func second(at date: Date, since start: Date) -> Int { max(0, Int(date.timeIntervalSince(start).rounded(.down))) }
}
