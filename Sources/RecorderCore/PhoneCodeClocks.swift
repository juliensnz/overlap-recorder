import Foundation

/// The sync codes the cockpit phone's screen showed, and when each code's clock read 0 on this Mac (`RecorderClock`): a
/// race's from `raceCode` (the phone's clock moved over with `ClockSync`), a free flight's from `flight` (its elapsed time
/// as the state arrived). When the phone says that race ended and the Mac had no picture of it (no dongle, no signal),
/// the radio's sticks over it still go to the phone, alone and on the code's clock (`RecorderClipInfo.sticksOnly`).
/// Not thread-safe: the Recorder uses it on its queue.
public struct PhoneCodeClocks: Sendable {
    public struct Code: Equatable, Sendable {
        public var code: String
        /// When the code's clock read 0 (`RecorderClock`): a race's code shown, a free flight's Start
        public var zero: Double
        /// When the Mac first saw it on the phone's screen
        public var since: Double
        /// A free flight's code, not a race's
        public var flight: Bool
        /// The round trip of the clock estimate a race's zero came from (nil: a flight, timed on arrival)
        public var roundTrip: Double?

        public init(code: String, zero: Double, since: Double, flight: Bool, roundTrip: Double? = nil) {
            self.code = code; self.zero = zero; self.since = since; self.flight = flight; self.roundTrip = roundTrip
        }
    }

    public private(set) var codes: [Code] = []
    /// The codes kept waiting for their end (a race may never say it ended: the phone left)
    public static let keep = 20
    /// A zero further than this from the one known for the code: the same 4 digits on a later race
    static let sameRace = 2.0

    public init() {}

    /// A state from the cockpit phone, arrived at `now` (`RecorderClock`), with the clock estimate at hand.
    public mutating func cockpit(_ s: CockpitState, at now: Double, clock: ClockSync.Estimate?) {
        // a race's code is on the phone from Start to the first crossing; without the phone's clock it can't be placed
        if let rc = s.raceCode, let clock {
            note(Code(code: rc.code, zero: rc.start - clock.offset, since: now, flight: false, roundTrip: clock.roundTrip))
        }
        if let f = s.flight, s.phase == .flying {
            note(Code(code: f.code, zero: now - f.elapsed, since: now, flight: true))
        }
    }

    /// The phone ended the race or flight with this code: its clock, which is forgotten. nil when it was never seen.
    public mutating func ended(_ code: String) -> Code? {
        guard let i = codes.lastIndex(where: { $0.code == code }) else { return nil }
        return codes.remove(at: i)
    }

    private mutating func note(_ c: Code) {
        guard let i = codes.lastIndex(where: { $0.code == c.code }), abs(codes[i].zero - c.zero) <= Self.sameRace else {
            codes.removeAll { $0.code == c.code }
            codes.append(c)
            if codes.count > Self.keep { codes.removeFirst(codes.count - Self.keep) }
            return
        }
        var o = codes[i]
        if c.flight {
            // a state only ever arrives late: the earliest zero is the truest
            o.zero = min(o.zero, c.zero)
        } else if let rt = c.roundTrip, rt < (o.roundTrip ?? .infinity) {
            o.zero = c.zero; o.roundTrip = rt
        }
        codes[i] = o
    }
}
