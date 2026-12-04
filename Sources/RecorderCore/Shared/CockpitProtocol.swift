import Foundation

// The Mac cockpit (docs/mac-cockpit-plan.md): the Recorder app drives the race screen from the couch, as the watch does.
// It rides on the Recorder link (`RecorderProtocol`) but on a connection of its own, the control connection (hello role
// `phone-control`), which the phone opens only to a Mac whose hello says version 2 or more. A command never waits
// behind a clip download that way, and an older Mac or phone never sees these messages. Version 3 adds the free flight
// screen (`Phase.since`): its states only go to a Mac that knows them. Version 4 adds the race code (`raceCode`), which the
// Mac draws on its screen once its clock agrees with the phone's (`ping`/`pong`); an older Mac ignores the field. Version 5
// adds the pack label read by the Mac's camera (`packLabel`), sent only to a phone that says it takes them (`takesLabels`).
// Version 6 adds Discard and Continue from the Mac (`discard`, `canDiscard`, `canContinue`). Version 7 adds the track change (`track`): the phone lists its tracks (`tracks`) while the race screen can switch.
// Shared with the Recorder through a symlink: keep this file Foundation only.

/// The race screen (or the free flight screen) as the Mac shows it: sent by the phone on the control connection whenever
/// it changes.
public struct CockpitState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Setup step 1 or the phone not placed yet: the Mac can pick the pack and the format, not start
        case placing
        /// Phone placed, zone set: Start works
        case ready
        case countdown, armed, racing
        /// "End race?" is open (on both)
        case paused
        /// The race was saved: its result is in `result`, Start races again
        case saved
        /// The free flight screen (version 3): picking the pack, then Start flight
        case flightReady
        /// A free flight in the air: its code is in `flight`, for the Mac to show
        case flying
        /// The flight's timer stopped: Next flight starts the next pack
        case landed

        /// The link version that knows this phase
        public var since: Int {
            switch self {
            case .flightReady, .flying, .landed: 3
            default: 2
            }
        }

        public var isFlight: Bool { since == 3 }
    }

    public var phase: Phase = .placing
    public var countdown = 0
    public var track = ""
    /// The race in progress: its laps that count, in seconds
    public var laps: [Double] = []
    /// The track's "N laps in a row" (nil: not set)
    public var consecutiveLaps: Int?
    /// When the race clock started, on the phone's wall clock: the Mac shows the time flown (and left)
    public var racingSince: Date?
    public var landCall = false
    /// The race ended by itself (Timed or Laps): Keep racing isn't offered
    public var autoEnded = false
    public var format = CockpitFormat()
    public var canChangeFormat = false
    /// The race's pack (its number) and the packs to pick from (in service, the picker's order; only while they can be picked)
    public var pack: Int?
    public var packs: [CockpitPack] = []
    public var canPickPack = false
    public var canStart = false
    /// The phone is on its pack step with a pack chosen: Start (the command) moves it on, like its Continue button; nil from an older phone
    public var canContinue: Bool?
    public var canEnd = false
    public var canSave = false
    public var canResume = false
    /// Version 6: the End panel's Discard race can come from the Mac (a solo race with laps); nil from an older phone
    public var canDiscard: Bool?
    public var result: CockpitResult?
    /// The phone's battery, 0…1 (nil: unknown)
    public var battery: Double?
    /// The free flight in the air or just landed
    public var flight: CockpitFlight?
    /// Free flight screen: the flights flown today before the next one
    public var flightsToday = 0
    /// The race's sync code while the phone shows it (from Start to the first crossing), for the Mac to show too
    public var raceCode: CockpitRaceCode?
    /// Version 5: the phone takes pack labels read by the Mac (`packLabel`); nil from an older phone
    public var takesLabels: Bool?
    /// The last label from the Mac the phone turned down, so the Mac can say why
    public var refusedLabel: CockpitRefusedLabel?
    /// Version 7: the race screen's track (`CockpitTrack.id`) and the tracks it can switch to, only while it can (the
    /// setup, not a competition); nil from an older phone
    public var trackID: String?
    public var tracks: [CockpitTrack]?
    /// Version 7: the End panel has nothing to save (no lap at all, not even a dismissed one): Discard drops the race with
    /// no confirmation and the race screen stays. nil from an older phone: the Mac then confirms
    public var nothingToSave: Bool?
    /// Version 7: the track was switched with "I moved the phone": its zone is to be checked on the phone before the race
    public var zoneToCheck: Bool?

    /// Version 8: the phone's drones in service, most recently flown first, for a free flight flown from the Mac; nil from
    /// an older phone or without drones
    public var drones: [CockpitDrone]?

    public var canSwitchTrack: Bool { !(tracks ?? []).isEmpty }

    public init() {}

    /// Each lap's bar on the Mac (longer is faster), 0.08…1. Scaled on the race's own spread, not on a fixed share of the
    /// best: the best fills the bar, the median lap reaches 60 %, and slower laps shrink along a curve that never drops
    /// straight to the floor (a lap twice as far from the best as the median: 43 %, three times: 33 %). A linear fall left
    /// every lap a little slower than the median a stub, whatever the track. (A fixed 30 % of the best did the same on a
    /// short track, where a second is a third of a lap.)
    public static func lapBars(_ laps: [Double]) -> [Double] {
        guard let best = laps.min() else { return [] }
        let sorted = laps.sorted()
        let median = sorted[sorted.count / 2]
        let unit = max(median - best, best * 0.02)
        return laps.map { max(0.08, min(1, 1 / (1 + (2.0 / 3) * ($0 - best) / unit))) }
    }

    /// The fastest total of `n` laps in a row, nil with fewer laps
    public static func bestRun(_ times: [Double], n: Int) -> Double? {
        guard n > 0, times.count >= n else { return nil }
        return (0...(times.count - n)).map { times[$0..<($0 + n)].reduce(0, +) }.min()
    }
}

/// Free, Timed (seconds) or Laps (a number of laps), as `RaceFormat` has it.
public struct CockpitFormat: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case free, timed, laps }
    public var kind: Kind = .free
    public var duration = 180
    public var lapCount = 5

    public init(kind: Kind = .free, duration: Int = 180, lapCount: Int = 5) {
        self.kind = kind; self.duration = duration; self.lapCount = lapCount
    }
}

public struct CockpitPack: Codable, Equatable, Sendable, Identifiable {
    public var number: Int
    /// "4S 850"
    public var name: String
    public var cycles: Int
    public var id: Int { number }

    public init(number: Int, name: String, cycles: Int) {
        self.number = number; self.name = name; self.cycles = cycles
    }
}

/// A drone of the phone's hangar (version 8): its id is the drone's uid.
public struct CockpitDrone: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// A track the race screen can switch to (version 7).
public struct CockpitTrack: Codable, Equatable, Sendable, Identifiable {
    /// Stable across the phone's states: its creation date in milliseconds
    public var id: String
    public var name: String
    public var races: Int
    /// The track's best lap, seconds (nil: no race yet)
    public var best: Double?
    public var lastFlown: Date?

    public init(id: String, name: String, races: Int, best: Double? = nil, lastFlown: Date? = nil) {
        self.id = id; self.name = name; self.races = races; self.best = best; self.lastFlown = lastFlown
    }
}

/// The race just saved, for the Mac's result card.
public struct CockpitResult: Codable, Equatable, Sendable {
    public var laps: [Double]
    public var newPersonalBest: Bool
    public var pack: Int?

    public init(laps: [Double], newPersonalBest: Bool, pack: Int?) {
        self.laps = laps; self.newPersonalBest = newPersonalBest; self.pack = pack
    }
}

/// A free flight for the Mac: its code, drawn on the Mac's screen for the quad's camera, and its clock.
public struct CockpitFlight: Codable, Equatable, Sendable {
    /// The flight's 4-digit sync code; its clock (the code's tick) starts at the flight's Start
    public var code: String
    /// Seconds since Start when the state was sent: the Mac sets the code's clock from it as it arrives (a few ms late at
    /// most over the link, which a free flight doesn't mind), not from the phone's wall clock
    public var elapsed: Double
    /// Start to Landed, once landed
    public var airTime: Double?
    /// The pack's usual air time, seconds (nil: not known yet)
    public var usual: Double?

    public init(code: String, elapsed: Double, airTime: Double? = nil, usual: Double? = nil) {
        self.code = code; self.elapsed = elapsed; self.airTime = airTime; self.usual = usual
    }
}

/// The race's sync code and its clock, for the Mac to draw the same value as the phone at the same moment.
public struct CockpitRaceCode: Codable, Equatable, Sendable {
    public var code: String
    /// When the code's clock read 0, on the phone's `RecorderWire.linkClock`: the Mac moves it to its own clock with the
    /// offset `ping`/`pong` measured
    public var start: Double

    public init(code: String, start: Double) { self.code = code; self.start = start }
}

/// A pack label the phone turned down. `id` grows with each refusal: the same label read twice is refused twice.
public struct CockpitRefusedLabel: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Made on another phone or an old install: no pack here has that number and id
        case notYours
        case retired
    }
    public var payload: String
    public var reason: Reason
    public var id: Int

    public init(payload: String, reason: Reason, id: Int) { self.payload = payload; self.reason = reason; self.id = id }
}

/// The code on a pack's sticker, `PK<number>-<first 4 of the pack's uid>` (QR). The app's `PackLabel` builds on it.
public enum CockpitPackLabel {
    public static let prefix = "PK"

    /// The number and id start of a label's code; nil for anything else (a sync code is digits only)
    public static func parse(_ s: String) -> (number: Int, uid: String)? {
        guard s.hasPrefix(prefix), let dash = s.firstIndex(of: "-") else { return nil }
        guard let n = Int(s[s.index(s.startIndex, offsetBy: prefix.count)..<dash]) else { return nil }
        let uid = String(s[s.index(after: dash)...])
        return uid.count == 4 ? (n, uid) : nil
    }
}

/// What the Mac asks the race screen. The phone applies the same rules as for the watch: a command that doesn't fit
/// the moment is ignored, and the next state says what happened.
public enum CockpitCommand: Codable, Equatable, Sendable {
    /// Start the race (from Ready, or Race again once saved); on the phone's pack step with `canContinue`, its Continue
    case start
    /// Pause and open "End race?"
    case end
    case save
    case resume
    case pack(number: Int)
    case format(CockpitFormat)
    /// Free flight screen (version 3): Start flight, or Next flight once landed
    case startFlight
    case landFlight
    /// Didn't take off: the flight is deleted
    case cancelFlight
    /// Version 5: a pack label read by the Mac's camera (its whole code); the phone picks that pack if it's one of its own
    case packLabel(payload: String)
    /// Version 6: Discard race, from the End panel (the Mac asked its pilot first)
    case discard
    /// Version 7: race on another track from now on. `sameGate`: the phone wasn't moved, the new track takes the zone in
    /// use (its own is replaced); otherwise the phone opens the zone step on the new track's zone
    case track(id: String, sameGate: Bool)

    /// The link version that decodes this command: an older phone would drop the connection on it
    public var since: Int {
        switch self {
        case .track: 7
        case .discard: 6
        case .packLabel: 5
        case .startFlight, .landFlight, .cancelFlight: 3
        default: 2
        }
    }
}
