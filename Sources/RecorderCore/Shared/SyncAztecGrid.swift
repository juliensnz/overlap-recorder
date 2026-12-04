import Foundation

/// Reads the sync code's 15 × 15 modules (compact one-layer Aztec, see `SyncQR`) once they have been sampled from a
/// frame: orientation marks, mode message (Reed–Solomon over GF(16)), data (over GF(64)), then the text.
/// The layout and tables follow ISO/IEC 24778 (the same as ZXing's encoder).
enum SyncAztecGrid {
    static let size = 15
    static let center = 7

    /// `dark[y * 15 + x]`: how dark each module looks, 0 (light) … 1 (dark). The code may be turned or seen mirrored.
    static func decode(_ dark: [Double]) -> String? {
        guard dark.count == size * size else { return nil }
        var tried = 0
        for t in orientations(dark) {
            if let s = decode(dark, transform: t) { return s }
            tried += 1
            if tried == 2 { break }
        }
        return nil
    }

    // MARK: orientation

    /// One of the 8 ways the code can lie: quarter turns, and mirrored
    struct Transform {
        var turns: Int
        var mirrored: Bool
        /// Grid index of the module at `x`, `y` of the upright code
        func index(_ x: Int, _ y: Int) -> Int {
            var u = x - SyncAztecGrid.center, v = y - SyncAztecGrid.center
            if mirrored { u = -u }
            for _ in 0..<turns { (u, v) = (-v, u) }
            return (v + SyncAztecGrid.center) * SyncAztecGrid.size + u + SyncAztecGrid.center
        }
    }

    /// The modules around the corners of the mode-message ring: 3 dark top left, 2 top right, 1 bottom right, none bottom left
    static let orientationMarks: [(x: Int, y: Int, dark: Bool)] = {
        let c = center, s = 5
        return [
            (c - s, c - s, true), (c - s + 1, c - s, true), (c - s, c - s + 1, true),
            (c + s, c - s, true), (c + s, c - s + 1, true), (c + s - 1, c - s, false),
            (c + s, c + s - 1, true), (c + s, c + s, false), (c + s - 1, c + s, false),
            (c - s, c + s, false), (c - s + 1, c + s, false), (c - s, c + s - 1, false),
        ]
    }()

    /// The transforms by how well the orientation marks match, best first
    static func orientations(_ dark: [Double]) -> [Transform] {
        let all = (0..<8).map { Transform(turns: $0 % 4, mirrored: $0 >= 4) }
        let scores = all.map { t in orientationMarks.reduce(0.0) { $0 + ($1.dark ? dark[t.index($1.x, $1.y)] : 1 - dark[t.index($1.x, $1.y)]) } }
        return all.indices.sorted { scores[$0] > scores[$1] }.map { all[$0] }
    }

    // MARK: layout

    /// The 28 mode-message modules, in bit order
    static let modeModules: [(x: Int, y: Int)] = {
        let c = center
        var m = [(x: Int, y: Int)](repeating: (0, 0), count: 28)
        for i in 0..<7 {
            let o = c - 3 + i
            m[i] = (o, c - 5)
            m[i + 7] = (c + 5, o)
            m[20 - i] = (o, c + 5)
            m[27 - i] = (c - 5, o)
        }
        return m
    }()

    /// The 104 data modules of the one layer, in bit order
    static let dataModules: [(x: Int, y: Int)] = {
        var m = [(x: Int, y: Int)](repeating: (0, 0), count: 104)
        let last = size - 1
        for j in 0..<13 {
            for k in 0..<2 {
                m[j * 2 + k] = (k, j)
                m[26 + j * 2 + k] = (j, last - k)
                m[52 + j * 2 + k] = (last - k, last - j)
                m[78 + j * 2 + k] = (last - j, k)
            }
        }
        return m
    }()

    /// Data words of the 8-digit payload (then of the 7-digit one of builds up to 1.0.0), tried when the mode message
    /// itself can't be read
    static let digitPayloadWords = [7, 6]

    // MARK: decoding

    static func decode(_ dark: [Double], transform t: Transform) -> String? {
        let modeBits = modeModules.map { dark[t.index($0.x, $0.y)] }
        var candidates = digitPayloadWords
        if var mode = correctedWords(modeBits, wordSize: 4, skip: 0, ecCount: 5, rs: .gf16, maxErasures: 1) {
            let layers = (mode[0] >> 2) + 1
            guard layers == 1 else { return nil }
            candidates = [((mode[0] & 3) << 4 | mode[1]) + 1]
            mode.removeAll()
        }
        let bits = dataModules.map { dark[t.index($0.x, $0.y)] }
        for dataWords in candidates {
            if let s = decodeData(bits, dataWords: dataWords) { return s }
        }
        return nil
    }

    private static func decodeData(_ bits: [Double], dataWords: Int) -> String? {
        guard (1..<17).contains(dataWords) else { return nil }
        let ec = 17 - dataWords
        guard let words = correctedWords(bits, wordSize: 6, skip: 2, ecCount: ec, rs: .gf64, maxErasures: max(0, ec - 6)) else { return nil }
        // unstuff: a word of all zeros or all ones never appears; 00…01 and 11…10 carry one bit less
        var stream: [Bool] = []
        for w in words.prefix(dataWords) {
            if w == 0 || w == 63 { return nil }
            if w == 1 || w == 62 { stream += [Bool](repeating: w > 1, count: 5); continue }
            for b in (0..<6).reversed() { stream.append(w >> b & 1 == 1) }
        }
        return text(stream)
    }

    /// Reads the words from soft bits and corrects them; when that fails, erases the least certain words and tries again
    static func correctedWords(_ soft: [Double], wordSize: Int, skip: Int, ecCount: Int, rs: ReedSolomon, maxErasures: Int) -> [Int]? {
        let count = (soft.count - skip) / wordSize
        var words: [Int] = [], certainty: [Double] = []
        for i in 0..<count {
            var w = 0, c = 1.0
            for b in 0..<wordSize {
                let d = soft[skip + i * wordSize + b]
                w = w << 1 | (d > 0.5 ? 1 : 0)
                c = min(c, abs(d - 0.5))
            }
            words.append(w); certainty.append(c)
        }
        let doubtful = words.indices.sorted { certainty[$0] < certainty[$1] }
        var erasures = 0
        while true {
            var w = words
            if rs.correct(&w, ecCount: ecCount, erasures: Array(doubtful.prefix(erasures))) { return w }
            if erasures >= maxErasures { return nil }
            erasures = min(maxErasures, erasures + 2)
        }
    }

    // MARK: text

    private static let upper = ["^P", " "] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + ["^L", "^M", "^D", "^B"]
    private static let lower = ["^P", " "] + "abcdefghijklmnopqrstuvwxyz".map(String.init) + ["^S", "^M", "^D", "^B"]
    private static let mixed = ["^P", " "] + (1...13).map { String(UnicodeScalar(UInt8($0))) }
        + ["\u{1B}", "\u{1C}", "\u{1D}", "\u{1E}", "\u{1F}", "@", "\\", "^", "_", "`", "|", "~", "\u{7F}", "^L", "^U", "^Q", "^B"]
    private static let punct = ["^F", "\r", "\r\n", ". ", ", ", ": ", "!", "\"", "#", "$", "%", "&", "'", "(", ")", "*", "+",
                                ",", "-", ".", "/", ":", ";", "<", "=", ">", "?", "[", "]", "{", "}", "^U"]
    private static let digit = ["^P", " "] + "0123456789".map(String.init) + [",", ".", "^U", "^S"]

    private enum Mode { case upper, lower, mixed, punct, digit, binary }

    /// Control entries: "^" + target mode; ^S shifts to upper for one character, ^P to punctuation, ^B to bytes;
    /// the others latch. (ZXing's tables, renamed.)
    private static func table(_ m: Mode) -> [String] {
        switch m {
        case .upper: upper
        case .lower: lower
        case .mixed: mixed
        case .punct: punct
        case .digit: digit
        case .binary: []
        }
    }

    static func text(_ bits: [Bool]) -> String? {
        var i = 0
        func read(_ n: Int) -> Int { var v = 0; for _ in 0..<n { v = v << 1 | (bits[i] ? 1 : 0); i += 1 }; return v }
        var latch = Mode.upper, shift = Mode.upper
        var out = ""
        while i < bits.count {
            if shift == .binary {
                guard bits.count - i >= 5 else { break }
                var n = read(5)
                if n == 0 { guard bits.count - i >= 11 else { break }; n = read(11) + 31 }
                for _ in 0..<n { guard bits.count - i >= 8 else { return nil }; out.unicodeScalars.append(UnicodeScalar(UInt8(read(8)))) }
                shift = latch
                continue
            }
            let width = shift == .digit ? 4 : 5
            guard bits.count - i >= width else { break }
            let entry = table(shift)[read(width)]
            guard entry.hasPrefix("^"), entry.count == 2 else { out += entry; shift = latch; continue }
            switch entry.dropFirst() {
            case "P": shift = .punct
            case "B": shift = .binary
            case "S": shift = .upper
            case "L": latch = .lower; shift = .lower
            case "M": latch = .mixed; shift = .mixed
            case "D": latch = .digit; shift = .digit
            case "U": latch = .upper; shift = .upper
            case "Q": latch = .punct; shift = .punct
            default: return nil                         // FLG(n): not used by the sync codes
            }
        }
        return out
    }
}
