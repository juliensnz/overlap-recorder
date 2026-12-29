import Foundation

// The radio plugged in as "USB Serial (VCP)" and running the OverLap radio script (`radio/` at the repository root,
// `radio/README.md`): ASCII lines over the serial port. The Mac sends the text for the quad's OSD, the radio sends its
// sticks and what the quad shows.

/// One line from the radio.
public enum RadioMessage: Equatable, Sendable {
    /// `S <tick> <roll> <pitch> <yaw> <thr> <aux> <armed> <link>`: tick in 10 ms radio ticks, sticks −1024…1024
    case sticks(tick: Int, roll: Int, pitch: Int, yaw: Int, throttle: Int, aux: Int, armed: Bool?, link: Bool)
    /// `N …`: reading the quad's own craft name, or it was read, or the quad never answered
    case name(RadioNameState)
    /// `A <text>` (the quad confirmed showing it) or `A` (its own name is back)
    case shown(String?)
    /// `R <profile> <type> <roll rc srate expo> <pitch …> <yaw …> <thr_mid> <thr_expo> <limit type> <limit %>`: the quad's
    /// active rate profile and its rates; `R OLD` (nil): its Betaflight is too old to read them
    case rates(QuadRates?)
}

public enum RadioNameState: Equatable, Sendable {
    case reading
    case ok(own: String)
    /// The radio's counters after it gave up: frames sent, frames received, MSP replies among them
    case failed(detail: String)
}

public enum RadioLine {
    /// nil for anything else (a line cut in two when the port opened, a newer script's line)
    public static func parse(_ line: String) -> RadioMessage? {
        let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
        guard let head = line.first else { return nil }
        let rest = line.count > 2 ? String(line.dropFirst(2)) : ""
        switch head {
        case "S":
            let f = rest.split(separator: " ").compactMap { Int($0) }
            guard f.count == 8, line.dropFirst().first == " " else { return nil }
            return .sticks(tick: f[0], roll: f[1], pitch: f[2], yaw: f[3], throttle: f[4], aux: f[5],
                           armed: f[6] == 1 ? true : f[6] == 0 ? false : nil, link: f[7] == 1)
        case "N":
            if rest == "READING" { return .name(.reading) }
            if rest.hasPrefix("OK") { return .name(.ok(own: String(rest.dropFirst(3)))) }
            if rest.hasPrefix("FAIL") { return .name(.failed(detail: String(rest.dropFirst(5)))) }
            return nil
        case "R":
            guard line.dropFirst().first == " " else { return nil }
            if rest == "OLD" { return .rates(nil) }
            let f = rest.split(separator: " ").compactMap { Int($0) }
            guard f.count == 15, (1...6).contains(f[0]) else { return nil }
            return .rates(QuadRates(profile: f[0], type: f[1], roll: Array(f[2..<5]), pitch: Array(f[5..<8]), yaw: Array(f[8..<11]),
                                    throttleMid: f[11], throttleExpo: f[12], throttleLimitType: f[13], throttleLimitPercent: f[14]))
        case "A":
            guard line.count == 1 || line.dropFirst().first == " " else { return nil }
            return .shown(rest.isEmpty ? nil : rest)
        default:
            return nil
        }
    }

    /// What the Mac sends once a second (it's the ping too): the text, or "O" alone for the quad's own name.
    /// The radio uppercases it and keeps 16 characters; it puts the name back after 5 s without a line.
    public static func show(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "O\n" }
        let clean = String(text.unicodeScalars.filter { $0.value >= 32 && $0.value < 127 }.map(Character.init))
        return "O \(clean.prefix(16))\n"
    }
}

/// Radio ticks → `RecorderClock` seconds. Each line arrives a little after its tick, by a varying delay: the earliest
/// arrival against the tick over the last 30 s is the closest, so the offset is the smallest one seen.
public struct RadioClock: Sendable {
    private var offset: Double?
    private var offsetAt = 0.0
    private var lastTick: Int?

    public init() {}

    public mutating func time(tick: Int, arrival: Double) -> Double {
        let radio = Double(tick) / 100
        if let last = lastTick, tick < last { offset = nil }   // the radio restarted
        lastTick = tick
        let o = arrival - radio
        if offset == nil || o < offset! || arrival - offsetAt > 30 {
            offset = o
            offsetAt = arrival
        }
        return min(arrival, radio + offset!)
    }
}

public extension StickSample {
    /// The sticks in AETR order, then the aux channel, −1000…1000, as "USB Joystick" sends them: by where they sit on
    /// the radio, in Mode 2's places (right stick roll and pitch, left stick throttle and yaw). The script sends them by
    /// function, so `mode` (the radio's stick mode, 1–4) puts each back where it sits: Mode 4 swaps roll and yaw,
    /// Mode 1 pitch and throttle, Mode 3 both.
    init(time: Double, roll: Int, pitch: Int, yaw: Int, throttle: Int, aux: Int, mode: Int = 2) {
        func scaled(_ v: Int) -> Int16 { Int16(clamping: (v * 1000) / 1024) }
        var (r, p, y, t) = (roll, pitch, yaw, throttle)
        if mode == 3 || mode == 4 { swap(&r, &y) }
        if mode == 1 || mode == 3 { swap(&p, &t) }
        self.init(time: time, channels: [r, p, t, y, aux].map(scaled))
    }
}

/// What the quad's OSD shows for a race, one or the other as the track's objective asks: the last lap, "L3 32.41", or on
/// an "N laps in a row" track once N laps are flown, only the last N together, "3L 22.40". nil when the phone has no lap to show: the Mac then
/// keeps the last text, so the OSD always shows the latest lap (the quad's name comes back when the Recorder quits).
public enum RadioOSD {
    public static func text(_ s: CockpitState?) -> String? {
        guard let s else { return nil }
        let laps: [Double]
        switch s.phase {
        case .armed, .racing, .paused: laps = s.laps
        case .saved: laps = s.result?.laps ?? s.laps
        default: return nil
        }
        guard let last = laps.last else { return nil }
        if let n = s.consecutiveLaps, n > 1, laps.count >= n {
            return "\(n)L \(lap(laps.suffix(n).reduce(0, +)))"
        }
        return "L\(laps.count) \(lap(last))"
    }

    /// 7.31, 1:02.40
    public static func lap(_ t: Double) -> String {
        t < 60 ? String(format: "%.2f", t) : String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}
