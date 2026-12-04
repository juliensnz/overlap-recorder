import Foundation

/// Reed–Solomon over GF(2^m), as Aztec codes use it: GF(16) (x⁴+x+1) for the mode message, GF(64) (x⁶+x+1) for the
/// data of the small codes, generator roots α¹…αⁿ. Corrects e errors and f erasures (known-bad words) while 2e + f ≤ n.
/// A codeword is the array of its words, the first one the coefficient of the highest power.
struct ReedSolomon {
    let size: Int
    private let exp: [Int]
    private let log: [Int]

    static let gf16 = ReedSolomon(bits: 4, poly: 0x13)
    static let gf64 = ReedSolomon(bits: 6, poly: 0x43)

    init(bits: Int, poly: Int) {
        size = 1 << bits
        var exp = [Int](repeating: 0, count: 2 * size), log = [Int](repeating: 0, count: size)
        var x = 1
        for i in 0..<(size - 1) {
            exp[i] = x; log[x] = i
            x <<= 1
            if x >= size { x ^= poly }
        }
        for i in (size - 1)..<(2 * size) { exp[i] = exp[i - (size - 1)] }
        self.exp = exp; self.log = log
    }

    func mul(_ a: Int, _ b: Int) -> Int { a == 0 || b == 0 ? 0 : exp[log[a] + log[b]] }
    func inv(_ a: Int) -> Int { exp[size - 1 - log[a]] }
    /// α^k
    func pow(_ k: Int) -> Int { exp[((k % (size - 1)) + (size - 1)) % (size - 1)] }

    /// Polynomials below: lowest power first
    private func eval(_ p: [Int], _ x: Int) -> Int {
        var y = 0
        for c in p.reversed() { y = mul(y, x) ^ c }
        return y
    }

    /// The `ecCount` check words to append to `data`
    func checkWords(_ data: [Int], ecCount: Int) -> [Int] {
        var g = [1]
        for i in 1...ecCount {
            var n = [Int](repeating: 0, count: g.count + 1)
            for (k, c) in g.enumerated() { n[k + 1] ^= c; n[k] ^= mul(c, pow(i)) }
            g = n
        }
        // remainder of data·x^ec by g (highest power first while dividing)
        var rem = [Int](repeating: 0, count: ecCount)
        for d in data {
            let f = d ^ rem[0]
            rem.removeFirst(); rem.append(0)
            for k in 0..<ecCount { rem[k] ^= mul(f, g[ecCount - 1 - k]) }
        }
        return rem
    }

    /// Corrects `words` in place (the last `ecCount` are check words); `erasures`: indices of words known to be
    /// unreliable. False when there are too many errors.
    func correct(_ words: inout [Int], ecCount: Int, erasures: [Int] = []) -> Bool {
        let n = words.count
        let synd = (0..<ecCount).map { j in eval(Array(words.reversed()), pow(j + 1)) }
        if synd.allSatisfy({ $0 == 0 }) { return true }
        guard erasures.count <= ecCount else { return false }
        // locator of the erasures, then Berlekamp–Massey from it
        var lam = [1]
        for e in erasures { lam = polyMul(lam, [1, pow(n - 1 - e)]) }
        var old = lam
        for i in 0..<(ecCount - erasures.count) {
            let k = erasures.count + i
            var delta = synd[k]
            for j in 1..<lam.count where k - j >= 0 { delta ^= mul(lam[j], synd[k - j]) }
            old.insert(0, at: 0)
            if delta != 0 {
                if old.count > lam.count {
                    let new = old.map { mul($0, delta) }
                    old = lam.map { mul($0, inv(delta)) }
                    lam = new
                }
                lam = polyAdd(lam, old.map { mul($0, delta) })
            }
        }
        while lam.count > 1 && lam.last == 0 { lam.removeLast() }
        let degree = lam.count - 1
        guard 2 * (degree - erasures.count) + erasures.count <= ecCount else { return false }
        // Chien search, then Forney
        var omega = polyMul(synd, lam)
        if omega.count > ecCount { omega.removeLast(omega.count - ecCount) }
        let dLam = lam.enumerated().dropFirst().map { $0.offset % 2 == 1 ? $0.element : 0 }
        var found = 0
        for i in 0..<n {
            let xInv = pow(-(n - 1 - i))
            guard eval(lam, xInv) == 0 else { continue }
            let den = eval(dLam, xInv)
            guard den != 0 else { return false }
            words[i] ^= mul(eval(omega, xInv), inv(den))
            found += 1
        }
        guard found == degree else { return false }
        return (0..<ecCount).allSatisfy { j in eval(Array(words.reversed()), pow(j + 1)) == 0 }
    }

    private func polyMul(_ a: [Int], _ b: [Int]) -> [Int] {
        var r = [Int](repeating: 0, count: a.count + b.count - 1)
        for (i, x) in a.enumerated() where x != 0 { for (j, y) in b.enumerated() { r[i + j] ^= mul(x, y) } }
        return r
    }

    private func polyAdd(_ a: [Int], _ b: [Int]) -> [Int] {
        var r = [Int](repeating: 0, count: max(a.count, b.count))
        for (i, x) in a.enumerated() { r[i] ^= x }
        for (i, x) in b.enumerated() { r[i] ^= x }
        return r
    }
}
