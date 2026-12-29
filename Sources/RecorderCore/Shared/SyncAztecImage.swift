import Foundation
import CoreImage

/// A grey frame for the sync-code decoder, and the search for the code's bull's-eye in it.
struct SyncAztecImage {
    let width: Int
    let height: Int
    /// Row-major grey levels, top row first
    let px: [UInt8]

    init(width: Int, height: Int, px: [UInt8]) {
        self.width = width; self.height = height; self.px = px
    }

    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    /// The frame in grey, at most `maxWidth` wide (the decoder works in the frame's own pixels; larger frames are scaled down)
    init?(_ image: CIImage, maxWidth: Int = 1280) {
        #if targetEnvironment(simulator)
        // on a busy Mac the simulator's GPU sometimes draws an older frame than the one asked for: read a decoded frame directly
        if let pb = image.pixelBuffer, CVPixelBufferGetWidth(pb) <= maxWidth, let grey = Self(luma: pb) { self = grey; return }
        #endif
        // luma in the red channel, which an L8 render keeps
        var img = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)])
        if img.extent.width > CGFloat(maxWidth) {
            let k = CGFloat(maxWidth) / img.extent.width
            img = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
        }
        let w = Int(img.extent.width.rounded(.down)), h = Int(img.extent.height.rounded(.down))
        guard w >= 32, h >= 32, w * h < 1 << 24 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes {
            Self.context.render(img, toBitmap: $0.baseAddress!, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .L8, colorSpace: nil)
        }
        self.init(width: w, height: h, px: px)
    }

    #if targetEnvironment(simulator)
    /// The grey plane of a decoded frame, copied without Core Image; nil for other pixel formats
    private init?(luma pb: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0), row = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        guard w >= 32, h >= 32, let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
        var px: [UInt8] = []
        px.reserveCapacity(w * h)
        for y in 0..<h { px.append(contentsOf: UnsafeRawBufferPointer(start: base + y * row, count: w)) }
        self.init(width: w, height: h, px: px)
    }
    #endif

    /// Bilinear grey level at (x, y), pixel centres at integer + 0.5
    @inline(__always) func at(_ x: Double, _ y: Double) -> Double {
        let fx = min(max(x - 0.5, 0), Double(width - 1)), fy = min(max(y - 0.5, 0), Double(height - 1))
        let x0 = min(Int(fx), width - 2), y0 = min(Int(fy), height - 2)
        let ax = fx - Double(x0), ay = fy - Double(y0)
        let i = y0 * width + x0
        let top = Double(px[i]) * (1 - ax) + Double(px[i + 1]) * ax
        let bottom = Double(px[i + width]) * (1 - ax) + Double(px[i + width + 1]) * ax
        return top * (1 - ay) + bottom * ay
    }

    // MARK: bull's-eye search

    /// A place that looks like the bull's-eye: the centre and the module size along the row that found it
    struct Candidate {
        var x: Double
        var y: Double
        var module: Double
        var rows: Int
    }

    /// Every line through the bull's-eye's centre crosses its rings at equal steps, whatever the slant: along a row,
    /// dark–light–dark–light–dark–light–dark–light–dark with the seven middle runs alike. Rows are thresholded against
    /// their neighbourhood's mean, so a glare or a dim screen doesn't matter; hits on neighbouring rows are merged.
    func candidates(limit: Int = 6, minContrast: Double = 6) -> [Candidate] {
        let w = width, h = height, r = max(6, w / 48)
        var integral = [Int32](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row: Int32 = 0
            for x in 0..<w {
                row += Int32(px[y * w + x])
                integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row
            }
        }
        var hits: [Candidate] = []
        var runs: [Int] = [], starts: [Int] = []
        runs.reserveCapacity(w); starts.reserveCapacity(w)
        for y in 0..<h {
            let y0 = max(0, y - r), y1 = min(h, y + r + 1)
            runs.removeAll(keepingCapacity: true); starts.removeAll(keepingCapacity: true)
            var firstDark = false, last = false
            for x in 0..<w {
                let x0 = max(0, x - r), x1 = min(w, x + r + 1)
                let area = Int32((x1 - x0) * (y1 - y0))
                let sum = integral[y1 * (w + 1) + x1] - integral[y0 * (w + 1) + x1] - integral[y1 * (w + 1) + x0] + integral[y0 * (w + 1) + x0]
                let dark = Int32(px[y * w + x]) * area < sum
                if x == 0 { firstDark = dark; runs.append(1); starts.append(0) }
                else if dark == last { runs[runs.count - 1] += 1 }
                else { runs.append(1); starts.append(x) }
                last = dark
            }
            guard runs.count >= 9 else { continue }
            // runs[k] is dark when k has the parity of the first dark run
            var s = firstDark ? 0 : 1
            while s + 8 < runs.count {
                if let hit = ringHit(runs, starts, s, y) { hits.append(hit) }
                s += 2
            }
        }
        return merge(hits, minContrast: minContrast).prefix(limit).map { $0 }
    }

    private func ringHit(_ runs: [Int], _ starts: [Int], _ s: Int, _ y: Int) -> Candidate? {
        var total = 0
        for k in 1...7 { total += runs[s + k] }
        let unit = Double(total) / 7
        guard unit >= 1.6, unit <= Double(width) / 24 else { return nil }
        for k in 1...7 {
            let v = Double(runs[s + k])
            guard v >= 0.45 * unit, v <= 1.75 * unit else { return nil }
        }
        guard Double(runs[s]) >= 0.45 * unit, Double(runs[s + 8]) >= 0.45 * unit else { return nil }
        return Candidate(x: Double(starts[s + 4]) + Double(runs[s + 4]) / 2, y: Double(y) + 0.5, module: unit, rows: 1)
    }

    /// Light runs minus dark runs across the rings, along the hit's row
    private func contrast(_ c: Candidate) -> Double {
        var dark = 0.0, light = 0.0, nd = 0.0, nl = 0.0
        let y = min(height - 1, Int(c.y))
        for k in -3...3 {
            let x = Int(c.x + Double(k) * c.module)
            guard x >= 0, x < width else { continue }
            let v = Double(px[y * width + x])
            if k % 2 == 0 { dark += v; nd += 1 } else { light += v; nl += 1 }
        }
        return nd > 0 && nl > 0 ? light / nl - dark / nd : 0
    }

    private func merge(_ hits: [Candidate], minContrast: Double) -> [Candidate] {
        var groups: [(c: Candidate, lastY: Double)] = []
        for hit in hits where contrast(hit) >= minContrast {
            if let g = groups.lastIndex(where: { hit.y - $0.lastY <= 2.5 && abs(hit.x - $0.c.x) <= max(1.5, 0.6 * $0.c.module)
                                                && abs(hit.module - $0.c.module) <= 0.45 * $0.c.module }) {
                var c = groups[g].c
                let n = Double(c.rows)
                c.x = (c.x * n + hit.x) / (n + 1); c.y = (c.y * n + hit.y) / (n + 1)
                c.module = (c.module * n + hit.module) / (n + 1); c.rows += 1
                groups[g] = (c, hit.y)
            } else {
                groups.append((hit, hit.y))
            }
        }
        return groups.map(\.c).sorted { $0.rows > $1.rows }
    }
}
