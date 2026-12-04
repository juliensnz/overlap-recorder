import Foundation

/// What the race screen shows to the drone camera before lap 1: 8 digits, the race code then the quarter seconds
/// since Start race ("4821" + "0048" = 12 s). Drawn as a compact one-layer Aztec code: 15×15 modules and no quiet zone,
/// so each module is about twice as big as in the smallest QR on the same screen — the difference between
/// readable and not in analog goggle footage, where the code is only ~50–80 px wide.
///
/// The value changes every 0.25 s so a second of footage holds several timecodes and a change: enough to pin the
/// race start to one frame. The 8th digit costs no correction: the code still fixes 5 bad codewords (10 EC words, 11 with 7).
/// Builds up to 1.0.0 showed 7 digits, whole seconds ("4821" + "012"): still read, told apart by length.
enum SyncCode {
    /// Seconds per value of the codes shown now
    static let step = 0.25

    struct Payload: Equatable {
        var code: String
        /// The value shown
        var tick: Int
        /// Seconds per value: `SyncCode.step`, or 1 in the codes of builds up to 1.0.0
        var step: Double = SyncCode.step

        /// Seconds since Start race at which this value appeared
        var time: Double { Double(tick) * step }
        /// Whole seconds since Start race, for the timecode labels
        var second: Int { Int(time.rounded(.down)) }
    }

    static func newCode() -> String { String(format: "%04d", Int.random(in: 0...9999)) }

    static func payload(code: String, tick: Int) -> String { code + String(format: "%04d", min(max(tick, 0), 9999)) }

    /// The code showing `second` (its first quarter).
    static func payload(code: String, second: Int) -> String { payload(code: code, tick: Int((Double(second) / step).rounded())) }

    /// Value shown `date` into a code that started at `start`.
    static func tick(at date: Date, since start: Date) -> Int { max(0, Int((date.timeIntervalSince(start) / step).rounded(.down))) }

    static func parse(_ s: String) -> Payload? {
        if (s.count == 7 || s.count == 8), s.allSatisfy(\.isASCII), s.allSatisfy(\.isNumber) {
            let value = Int(s.dropFirst(4))!
            return Payload(code: String(s.prefix(4)), tick: value, step: s.count == 8 ? step : 1)
        }
        // first builds: QR "FPV:<track tag>:<code>:<seconds>"
        let p = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4, p[0] == "FPV", p[2].count == 4, let sec = Int(p[3]), sec >= 0 else { return nil }
        return Payload(code: p[2], tick: sec, step: 1)
    }
}

/// Lines a video up with the phone's clock from the timecodes read in its frames.
///
/// A frame at video time t showing a value that appeared s seconds after Start race, and lasts `step`, says the clock's
/// zero lies in (t − s − step, t − s]. Every read narrows that window; the two frames around a value changing pin it to one frame. Reads don't need to be in neighbouring
/// frames (washed-out footage only decodes some of them), and a misread is outvoted: the zero is the point the most
/// reads agree with.
enum SyncAligner {
    /// One frame where the code was decoded: the video time of the frame and the value it showed.
    struct Sample: Equatable {
        var time: Double
        var tick: Int
        /// Seconds per value (`SyncCode.Payload.step`)
        var step: Double = SyncCode.step

        init(time: Double, tick: Int, step: Double = SyncCode.step) { self.time = time; self.tick = tick; self.step = step }
        init(time: Double, _ p: SyncCode.Payload) { self.init(time: time, tick: p.tick, step: p.step) }

        /// Seconds since Start race at which the value shown appeared
        var shown: Double { Double(tick) * step }
    }

    struct Alignment: Equatable {
        /// Video time at which the code's clock read 0 (the moment Start race was tapped).
        var origin: Double
        /// Video times where the code was first / last read
        var qrStart: Double
        var qrEnd: Double
        /// Different timecodes read, and how many of them agree with the result
        var read: Int
        var agree: Int
        /// Width of the window the zero is known to lie in (s)
        var precision: Double
        /// 0...1: share of reads that agree × how tightly they pin the zero
        var confidence: Double
    }

    /// `frameDuration`: spacing of the video's frames.
    static func align(_ samples: [Sample], frameDuration: Double) -> Alignment? {
        guard !samples.isEmpty else { return nil }
        // sweep the windows' ends: where the most windows overlap
        var ends: [(x: Double, open: Bool)] = []
        for s in samples {
            let hi = s.time - s.shown
            ends.append((hi - s.step, true)); ends.append((hi, false))
        }
        ends.sort { $0.x < $1.x || $0.x == $1.x && $0.open && !$1.open }
        var depth = 0, best = 0, lo = 0.0, hi = 0.0
        for (k, e) in ends.enumerated() {
            if e.open {
                depth += 1
                if depth > best { best = depth; lo = e.x; hi = ends[k + 1].x }
            } else {
                depth -= 1
            }
        }
        let origin = (lo + hi) / 2
        let agreeing = samples.filter { let w = $0.time - $0.shown; return w - $0.step <= origin + 1e-9 && origin <= w + 1e-9 }
        let read = Set(samples.map(\.shown)).count
        let agree = Set(agreeing.map(\.shown)).count
        let width = hi - lo
        // within two frames: full marks; a quarter of a second wide or more: little
        let tightness = max(0.2, min(1, 1 - (width - 2 * frameDuration) / 0.3))
        let conf = Double(best) / Double(samples.count) * tightness * min(1, 0.6 + 0.2 * Double(read - 1))
        let times = samples.map(\.time)
        return Alignment(origin: origin, qrStart: times.min()!, qrEnd: times.max()!, read: read, agree: agree, precision: width, confidence: conf)
    }
}
