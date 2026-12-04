import Foundation
import CoreImage

/// Reads the app's own sync code (compact one-layer Aztec, `SyncQR`) where Vision can't: a few dozen pixels wide in
/// analog goggle footage, slanted, squashed and partly washed out by reflections.
/// Finds the bull's-eye (`SyncAztecImage.candidates`), follows rays out of it to the edges of its rings, fits the
/// perspective that maps those edges onto squares, samples the 15 × 15 modules against grey levels learnt from the
/// rings, and lets `SyncAztecGrid` correct and read them.
enum SyncAztecReader {
    static func payloads(_ image: CIImage) -> [String] {
        guard let img = SyncAztecImage(image) else { return [] }
        return read(img).map { [$0] } ?? []
    }

    static func read(_ img: SyncAztecImage) -> String? {
        for c in img.candidates() {
            guard let g = fit(img, c), let dark = modules(img, c, g) else { continue }
            if let s = SyncAztecGrid.decode(dark) { return s }
        }
        return nil
    }

    // MARK: ring edges

    /// A point on the boundary between two rings, in module units around the candidate's centre; `r`: the ring
    /// boundary's distance from the centre in modules (0.5 around the centre module, 1.5, …)
    struct Edge { var x: Double; var y: Double; var r: Double }

    static func edges(_ img: SyncAztecImage, _ c: SyncAztecImage.Candidate, rays: Int = 72) -> [Edge] {
        let step = 0.5, maxT = 14 * c.module
        var out: [Edge] = []
        var profile: [Double] = []
        for a in 0..<rays {
            let th = 2 * Double.pi * Double(a) / Double(rays)
            let dx = cos(th), dy = sin(th)
            profile.removeAll(keepingCapacity: true)
            var t = 0.0
            while t <= maxT {
                let x = c.x + t * dx, y = c.y + t * dy
                guard x >= 0, y >= 0, x < Double(img.width), y < Double(img.height) else { break }
                profile.append(img.at(x, y)); t += step
            }
            guard profile.count > 8 else { continue }
            // first threshold: the mean over the rings as seen along the row; then the middle of the rings' own levels
            let near = profile.prefix(min(profile.count, Int(4.5 * c.module / step) + 1))
            var threshold = near.reduce(0, +) / Double(near.count)
            var fitted: (a: Double, b: Double, ts: [(t: Double, r: Double)])?
            for _ in 0..<2 {
                guard let f = ringSteps(profile, step: step, threshold: threshold) else { fitted = nil; break }
                fitted = f
                var d = 0.0, l = 0.0, nd = 0.0, nl = 0.0
                for k in 0...4 {
                    let i = Int((f.a * Double(k) + f.b) / step + 0.5)
                    guard i >= 0, i < profile.count else { continue }
                    if k % 2 == 0 { d += profile[i]; nd += 1 } else { l += profile[i]; nl += 1 }
                }
                guard nd > 0, nl > 0 else { break }
                threshold = (d / nd + l / nl) / 2
            }
            guard let f = fitted else { continue }
            for (t, r) in f.ts where r >= 1.5 { out.append(Edge(x: t * dx / c.module, y: t * dy / c.module, r: r)) }
        }
        return out
    }

    /// The crossings of `threshold` along a ray, numbered as ring boundaries, if they fall at even steps
    /// (t ≈ a·r + b); the boundary after the last dark ring (4.5) only when it fits too
    static func ringSteps(_ p: [Double], step: Double, threshold: Double) -> (a: Double, b: Double, ts: [(t: Double, r: Double)])? {
        var crossings: [(t: Double, toLight: Bool)] = []
        for i in 1..<p.count {
            let a = p[i - 1] - threshold, b = p[i] - threshold
            guard (a < 0) != (b < 0) else { continue }
            crossings.append(((Double(i - 1) + a / (a - b)) * step, b >= 0))
            if crossings.count == 6 { break }
        }
        guard let first = crossings.first else { return nil }
        let r0 = first.toLight ? 0.5 : 1.5
        let ts = crossings.enumerated().map { (t: $0.element.t, r: r0 + Double($0.offset)) }
        let inner = ts.filter { $0.r <= 3.5 }
        guard inner.count >= 3 else { return nil }
        let n = Double(inner.count)
        let sr = inner.reduce(0) { $0 + $1.r }, st = inner.reduce(0) { $0 + $1.t }
        let srr = inner.reduce(0) { $0 + $1.r * $1.r }, srt = inner.reduce(0) { $0 + $1.r * $1.t }
        let a = (n * srt - sr * st) / (n * srr - sr * sr), b = (st - a * sr) / n
        guard a > 0.8, abs(b) < 0.75 * a else { return nil }
        guard inner.allSatisfy({ abs($0.t - (a * $0.r + b)) < 0.3 * a }) else { return nil }
        var kept = inner
        if let outer = ts.first(where: { $0.r == 4.5 }), abs(outer.t - (a * 4.5 + b)) < 0.25 * a { kept.append(outer) }
        return (a, b, kept)
    }

    // MARK: perspective

    /// Image (module units around the candidate) → code modules (centre module at 0, ring boundaries at ±r)
    static func fit(_ img: SyncAztecImage, _ c: SyncAztecImage.Candidate) -> Homography? {
        let e = edges(img, c)
        guard e.count >= 40, var g = affineStart(e) else { return nil }
        var used = e
        for round in 0..<6 {
            guard let next = refine(g, used) else { return nil }
            g = next
            if round >= 2 {
                // drop edges far from their square (reflections, the frame around the code), refit
                let kept = used.filter { residual(g, $0) < 0.25 }
                guard kept.count >= max(30, used.count / 2) else { return nil }
                used = kept
            }
        }
        let mean = used.reduce(0) { $0 + residual(g, $1) } / Double(used.count)
        return mean < 0.12 && used.count >= e.count / 2 ? g : nil
    }

    /// How far an edge lands from its ring's square, in modules
    static func residual(_ g: Homography, _ e: Edge) -> Double {
        let m = g.apply(e.x, e.y)
        return abs(max(abs(m.x), abs(m.y)) - e.r)
    }

    /// The affine map that turns the rings into squares: whiten the edge points (a square's outline has no preferred
    /// direction), then turn so the corners — the farthest points — sit on the diagonals
    static func affineStart(_ e: [Edge]) -> Homography? {
        let n = Double(e.count)
        let ox = e.reduce(0) { $0 + $1.x } / n, oy = e.reduce(0) { $0 + $1.y } / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for p in e {
            let qx = (p.x - ox) / p.r, qy = (p.y - oy) / p.r
            sxx += qx * qx; sxy += qx * qy; syy += qy * qy
        }
        sxx /= n; sxy /= n; syy /= n
        // M^(-1/2) of the symmetric 2 × 2 moment matrix
        let tr = sxx + syy, det = sxx * syy - sxy * sxy
        guard det > 1e-9 else { return nil }
        let l1 = tr / 2 + sqrt(max(0, tr * tr / 4 - det)), l2 = tr / 2 - sqrt(max(0, tr * tr / 4 - det))
        guard l2 > 1e-6 else { return nil }
        let th = 0.5 * atan2(2 * sxy, sxx - syy)
        let (cs, sn) = (cos(th), sin(th))
        let i1 = 1 / sqrt(l1), i2 = 1 / sqrt(l2)
        let w = [cs * cs * i1 + sn * sn * i2, cs * sn * (i1 - i2), cs * sn * (i1 - i2), sn * sn * i1 + cs * cs * i2]
        // the corners: the 4th harmonic of the whitened outline's radius
        var re = 0.0, im = 0.0
        var white: [(x: Double, y: Double)] = []
        for p in e {
            let qx = (p.x - ox) / p.r, qy = (p.y - oy) / p.r
            let wx = w[0] * qx + w[1] * qy, wy = w[2] * qx + w[3] * qy
            let rho = (wx * wx + wy * wy).squareRoot(), phi = atan2(wy, wx)
            re += rho * cos(4 * phi); im += rho * sin(4 * phi)
            white.append((wx, wy))
        }
        let turn = Double.pi / 4 - atan2(im, re) / 4
        let (ct, st) = (cos(turn), sin(turn))
        var sides = white.map { max(abs(ct * $0.x - st * $0.y), abs(st * $0.x + ct * $0.y)) }
        sides.sort()
        let s = 1 / sides[sides.count / 2]
        let a = [s * (ct * w[0] - st * w[2]), s * (ct * w[1] - st * w[3]), s * (st * w[0] + ct * w[2]), s * (st * w[1] + ct * w[3])]
        return Homography([a[0], a[1], -(a[0] * ox + a[1] * oy), a[2], a[3], -(a[2] * ox + a[3] * oy), 0, 0, 1])
    }

    /// One linear least-squares step: each edge lies on the side of its square the current map puts it on
    /// (x = ±r or y = ±r in module space), which is linear in the map's 8 unknowns once multiplied out.
    /// The perspective terms are held back a little: the rings are small, so they only loosely pin them.
    static func refine(_ g: Homography, _ e: [Edge]) -> Homography? {
        var ata = [Double](repeating: 0, count: 64), atb = [Double](repeating: 0, count: 8)
        var vertical = 0, horizontal = 0
        for p in e {
            let m = g.apply(p.x, p.y)
            let ax = abs(m.x), ay = abs(m.y)
            guard abs(ax - ay) > 0.12 * p.r else { continue }       // near a corner: side unknown
            var row = [Double](repeating: 0, count: 8)
            let s = (ax > ay ? (m.x < 0 ? -1.0 : 1) : (m.y < 0 ? -1.0 : 1)) * p.r
            let o = ax > ay ? 0 : 3
            row[o] = p.x; row[o + 1] = p.y; row[o + 2] = 1
            row[6] = -s * p.x; row[7] = -s * p.y
            if ax > ay { vertical += 1 } else { horizontal += 1 }
            for i in 0..<8 where row[i] != 0 {
                atb[i] += row[i] * s
                for j in 0..<8 { ata[i * 8 + j] += row[i] * row[j] }
            }
        }
        guard vertical >= 8, horizontal >= 8 else { return nil }
        let ridge = Double(vertical + horizontal) * 2
        ata[6 * 8 + 6] += ridge; ata[7 * 8 + 7] += ridge
        guard let x = solve(ata, atb, 8) else { return nil }
        return Homography([x[0], x[1], x[2], x[3], x[4], x[5], x[6], x[7], 1])
    }

    static func solve(_ a: [Double], _ b: [Double], _ n: Int) -> [Double]? {
        var m = a, v = b
        for col in 0..<n {
            guard let p = (col..<n).max(by: { abs(m[$0 * n + col]) < abs(m[$1 * n + col]) }), abs(m[p * n + col]) > 1e-12 else { return nil }
            if p != col {
                for j in 0..<n { m.swapAt(p * n + j, col * n + j) }
                v.swapAt(p, col)
            }
            for r in (col + 1)..<n {
                let f = m[r * n + col] / m[col * n + col]
                guard f != 0 else { continue }
                for j in col..<n { m[r * n + j] -= f * m[col * n + j] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for j in (r + 1)..<n { s -= m[r * n + j] * x[j] }
            x[r] = s / m[r * n + r]
        }
        return x
    }

    // MARK: modules

    /// How dark each of the 15 × 15 modules is (0…1), against dark and light levels fitted (as planes, for a glare
    /// across the screen) to the bull's-eye's rings
    static func modules(_ img: SyncAztecImage, _ c: SyncAztecImage.Candidate, _ g: Homography) -> [Double]? {
        guard let h = g.inverse else { return nil }
        let size = SyncAztecGrid.size, mid = SyncAztecGrid.center
        var grey = [Double](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                var sum = 0.0
                for (du, dv) in [(0.0, 0.0), (-0.22, 0), (0.22, 0), (0, -0.22), (0, 0.22)] {
                    let p = h.apply(Double(x - mid) + du, Double(y - mid) + dv)
                    sum += img.at(c.x + p.x * c.module, c.y + p.y * c.module)
                }
                grey[y * size + x] = sum / 5
            }
        }
        var darkFit = PlaneFit(), lightFit = PlaneFit()
        for y in (mid - 4)...(mid + 4) {
            for x in (mid - 4)...(mid + 4) {
                let d = max(abs(x - mid), abs(y - mid))
                guard d >= 1 else { continue }
                if d % 2 == 0 { darkFit.add(Double(x - mid), Double(y - mid), grey[y * size + x]) }
                else { lightFit.add(Double(x - mid), Double(y - mid), grey[y * size + x]) }
            }
        }
        guard let dark = darkFit.solve(), let light = lightFit.solve(), light(0, 0) - dark(0, 0) >= 5 else { return nil }
        return (0..<(size * size)).map { k in
            let u = Double(k % size - mid), v = Double(k / size - mid)
            let lo = dark(u, v), hi = light(u, v)
            guard hi - lo > 2 else { return 0.5 }
            return min(1, max(0, (hi - grey[k]) / (hi - lo)))
        }
    }
}

/// Least-squares plane z = a + b·x + c·y
struct PlaneFit {
    private var s = [Double](repeating: 0, count: 9), t = [Double](repeating: 0, count: 3)

    mutating func add(_ x: Double, _ y: Double, _ z: Double) {
        let row = [1, x, y]
        for i in 0..<3 { t[i] += row[i] * z; for j in 0..<3 { s[i * 3 + j] += row[i] * row[j] } }
    }

    func solve() -> ((Double, Double) -> Double)? {
        guard let p = SyncAztecReader.solve(s, t, 3) else { return nil }
        return { p[0] + p[1] * $0 + p[2] * $1 }
    }
}

/// A plane projective map, row-major 3 × 3
struct Homography {
    var m: [Double]
    init(_ m: [Double]) { self.m = m }

    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let w = m[6] * x + m[7] * y + m[8]
        return ((m[0] * x + m[1] * y + m[2]) / w, (m[3] * x + m[4] * y + m[5]) / w)
    }

    var inverse: Homography? {
        let a = m
        let c0 = a[4] * a[8] - a[5] * a[7], c1 = a[5] * a[6] - a[3] * a[8], c2 = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * c0 + a[1] * c1 + a[2] * c2
        guard abs(det) > 1e-12 else { return nil }
        return Homography([
            c0 / det, (a[2] * a[7] - a[1] * a[8]) / det, (a[1] * a[5] - a[2] * a[4]) / det,
            c1 / det, (a[0] * a[8] - a[2] * a[6]) / det, (a[2] * a[3] - a[0] * a[5]) / det,
            c2 / det, (a[1] * a[6] - a[0] * a[7]) / det, (a[0] * a[4] - a[1] * a[3]) / det,
        ])
    }
}
