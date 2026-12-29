import Foundation

// The link between OverLap Recorder (the Mac that records the analog feed, macos/OverLapRecorder) and the app: a Bonjour
// TCP service found over peer-to-peer Wi-Fi as well as a shared network (README.md, phase 2).
// Shared with the Recorder through a symlink: keep this file Foundation only. Public for the Recorder's sake (it's a
// module there); in the app it changes nothing.
//
// Each message is a 4-byte big-endian length then a JSON `RecorderMessage`. A `clipData` message is followed by `size`
// raw bytes of the clip file, a `sticksData` by `size` bytes of its sticks file. The Recorder speaks first (hello,
// state, a clipReady for every clip still waiting); the phone asks for the clips it wants one at a time (then for the
// clip's sticks when it has some), and acks each once linked: the Mac keeps a clip until then.

public enum RecorderWire {
    public static let service = "_overlaprec._tcp"
    /// 2: the cockpit's control connection (`CockpitProtocol`); 3: free flights; 4: `ping`/`pong` and the race code on
    /// the Mac's screen; 5: pack labels read by the Mac's camera; 6: Discard and Continue from the Mac; 7: the track changed
    /// from the Mac; 8: free flights started on the Mac with no phone (`RecorderClipInfo.freeFlight`); 9: the phone's video
    /// picker lists the Mac's clips with no code (`listClips`, `clipList`) and downloads one with `getClip`; 10: the radio's
    /// sticks over a race or flight the Mac had no picture of (`RecorderClipInfo.sticksOnly`)
    public static let version = 10
    /// The hello role of the phone's control connection
    public static let controlRole = "phone-control"
    /// The clock both ends stamp `ping` and `pong` with: monotonic, seconds (CLOCK_MONOTONIC_RAW, the Recorder's
    /// `RecorderClock` too). Only the offset between the phone's and the Mac's matters.
    public static func linkClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    /// Longest JSON message accepted (a clip announcement is a few hundred bytes)
    public static let maxMessage = 1 << 20

    /// The radio's sticks over a clip, beside it: `race-4821-….mov` → `race-4821-….sticks.json` (`StickSidecar` on the Mac)
    public static func sticksFile(beside clip: URL) -> URL {
        clip.deletingPathExtension().appendingPathExtension("sticks.json")
    }
}

/// A clip the Recorder cut: one race (its 4-digit code) or a flight with no code.
public struct RecorderClipInfo: Codable, Equatable, Sendable, Identifiable {
    /// The file name without its extension, unique on that Mac: `race-4821-20261123-213000`
    public var id: String
    public var code: String?
    public var startDate: Date
    public var duration: Double
    public var size: Int64
    public var alignment: Alignment?
    /// Size of the clip's sticks file (the radio's channels over the clip), nil when the Mac has none. An older Mac
    /// never sets it, so the phone only asks a Mac that knows `getSticks`.
    public var sticks: Int64?
    /// A free flight started on the Mac with no phone (version 8): the phone makes it a free flight with `code`, whose
    /// clock reads 0 at the clip's start. nil for a race (and from an older Mac).
    public var freeFlight: Bool?
    /// The Mac free flight's pack (version 8), picked on the Mac from the phone's last pack list or read off its label
    public var pack: FlightPack?
    /// The Mac free flight's drone (version 8): its uid on the phone (`CockpitDrone.id`); nil lets the phone propose one
    public var drone: String?
    /// Version 10: no clip, only the radio's sticks over the race or flight with `code` (the Mac had no picture: no dongle,
    /// no signal). The phone fetches them with `getSticks`; their times are on the code's clock (0: the code's first tick),
    /// for the phone to move onto whatever video the race gets. Only announced to a phone of version 10 or more.
    public var sticksOnly: Bool?

    /// A pack as the Mac knows it: its number on the phone, and the label's code when it was scanned (the phone
    /// checks it's one of its own packs; a number alone is taken among the packs in service).
    public struct FlightPack: Codable, Equatable, Sendable {
        public var number: Int
        public var label: String?
        public init(number: Int, label: String? = nil) { self.number = number; self.label = label }
    }

    /// Where the race clock read 0 in the clip, as `SyncAligner.Alignment` has it (clip times, seconds).
    public struct Alignment: Codable, Equatable, Sendable {
        public var origin: Double
        public var qrStart: Double
        public var qrEnd: Double
        public var read: Int
        public var agree: Int
        public var precision: Double
        public var confidence: Double

        public init(origin: Double, qrStart: Double, qrEnd: Double, read: Int, agree: Int, precision: Double, confidence: Double) {
            self.origin = origin; self.qrStart = qrStart; self.qrEnd = qrEnd
            self.read = read; self.agree = agree; self.precision = precision; self.confidence = confidence
        }
    }

    public init(id: String, code: String?, startDate: Date, duration: Double, size: Int64, alignment: Alignment?,
                sticks: Int64? = nil, freeFlight: Bool? = nil, pack: FlightPack? = nil, drone: String? = nil, sticksOnly: Bool? = nil) {
        self.id = id; self.code = code; self.startDate = startDate; self.duration = duration; self.size = size
        self.alignment = alignment; self.sticks = sticks; self.freeFlight = freeFlight
        self.pack = pack; self.drone = drone; self.sticksOnly = sticksOnly
    }

    /// The link version a phone needs for this announcement
    public var since: Int { sticksOnly == true ? 10 : 1 }
}

/// The quad's active rate profile and its rates, read by the radio script over MSP (`radio/edgetx/SCRIPTS/OLAP/rates.lua`)
/// and kept in the clip's sticks file (`rates`). Values are Betaflight's CLI values, as `DroneTune` keeps them.
public struct QuadRates: Codable, Equatable, Sendable {
    /// The active rate profile, 1–6 as the Configurator numbers them
    public var profile: Int
    /// Betaflight's `rates_type`: 0 Betaflight, 1 Raceflight, 2 KISS, 3 Actual, 4 Quick
    public var type: Int
    /// rc rate, super rate, expo (`roll_rc_rate`, `roll_srate`, `roll_expo`)
    public var roll: [Int]
    public var pitch: [Int]
    public var yaw: [Int]
    public var throttleMid: Int
    public var throttleExpo: Int
    /// `throttle_limit_type`: 0 off, 1 scale, 2 clip
    public var throttleLimitType: Int
    public var throttleLimitPercent: Int
    /// The quad's own craft name, when the radio read it
    public var craft: String?

    public init(profile: Int, type: Int, roll: [Int], pitch: [Int], yaw: [Int], throttleMid: Int, throttleExpo: Int,
                throttleLimitType: Int, throttleLimitPercent: Int, craft: String? = nil) {
        self.profile = profile; self.type = type; self.roll = roll; self.pitch = pitch; self.yaw = yaw
        self.throttleMid = throttleMid; self.throttleExpo = throttleExpo
        self.throttleLimitType = throttleLimitType; self.throttleLimitPercent = throttleLimitPercent; self.craft = craft
    }

    /// The same rates, whatever the profile number and craft name
    public func sameRates(as o: QuadRates) -> Bool {
        var a = self, b = o
        a.profile = 0; b.profile = 0; a.craft = nil; b.craft = nil
        return a == b
    }
}

/// A rates reading in a clip's sticks file: clip time in milliseconds (negative: read before the clip started)
public struct QuadRatesRow: Codable, Equatable, Sendable {
    public var t: Int
    public var rates: QuadRates
    public init(t: Int, rates: QuadRates) { self.t = t; self.rates = rates }
}

/// What the Recorder is doing, sent on connection and whenever it changes.
public struct RecorderState: Codable, Equatable, Sendable {
    /// "R8"; nil while sweeping or before the first lock
    public var channel: String?
    public var sweeping: Bool
    public var locked: Bool
    public var snr: Double?
    /// The race being recorded; `recording` without a code is a flight
    public var recording: Bool
    public var code: String?
    /// Clips cut and not acknowledged by a phone yet
    public var waiting: Int

    public init(channel: String?, sweeping: Bool, locked: Bool, snr: Double?, recording: Bool, code: String?, waiting: Int) {
        self.channel = channel; self.sweeping = sweeping; self.locked = locked; self.snr = snr
        self.recording = recording; self.code = code; self.waiting = waiting
    }
}

public enum RecorderMessage: Codable, Equatable, Sendable {
    /// First message each way. `role`: "recorder" or "phone"
    case hello(role: String, version: Int, name: String)
    case state(RecorderState)
    case clipReady(RecorderClipInfo)
    /// The phone wants this clip; answered by `clipData` (then the bytes) or `clipMissing`
    case getClip(id: String)
    case clipData(id: String, size: Int64)
    case clipMissing(id: String)
    /// The phone wants the clip's sticks (only when its `clipReady` had `sticks`); answered by `sticksData`, then the
    /// bytes (`size` 0: none any more)
    case getSticks(id: String)
    case sticksData(id: String, size: Int64)
    /// The phone linked the clip: the Mac stops announcing it
    case ack(id: String)
    /// The race with this code was stopped on the phone (or the watch): the Mac closes its clip a few seconds later
    case raceEnded(code: String)
    /// Control connection only (version 2): the race screen, phone → Mac
    case cockpit(CockpitState)
    /// Control connection only (version 2): Mac → phone
    case command(CockpitCommand)
    /// Control connection only (version 4): the Mac's clock sync, `t0` on the Mac's `linkClock`, answered at once by
    /// `pong` with the phone's `linkClock` as it answered (`t1`)
    case ping(t0: Double)
    case pong(t0: Double, t1: Double)
    /// Version 9, clip connection: the phone's video picker asks for the Mac's clips with no code (a flight with no code,
    /// one recorded by hand), answered by `clipList`, newest first; `getClip` then sends one like a race clip (no ack)
    case listClips
    case clipList([RecorderClipInfo])

    /// Every case's JSON key: a message with another key comes from a newer peer and is skipped, not fatal
    static let known: Set<String> = ["hello", "state", "clipReady", "getClip", "clipData", "clipMissing", "getSticks",
                                     "sticksData", "ack", "raceEnded", "cockpit", "command", "ping", "pong", "listClips", "clipList"]
}

/// Turns the byte stream into messages and clip bytes, and messages into frames.
public struct RecorderFramer {
    public enum Event: Equatable {
        case message(RecorderMessage)
        /// Part of the file announced by the last `clipData` or `sticksData`
        case bytes(Data)
        case clipEnd(id: String)
        case sticksEnd(id: String)
    }
    public enum Failure: Error, Equatable { case tooLong(Int), badMessage(String) }

    private var buffer = Data()
    private var clip: (id: String, left: Int64, sticks: Bool)?

    public init() {}

    public static func frame(_ m: RecorderMessage) -> Data {
        let json = (try? JSONEncoder.recorder.encode(m)) ?? Data()
        var len = UInt32(json.count).bigEndian
        return Data(bytes: &len, count: 4) + json
    }

    public mutating func push(_ data: Data) throws -> [Event] {
        buffer.append(data)
        var events: [Event] = []
        while true {
            if let c = clip {
                if c.left == 0 { clip = nil; events.append(c.sticks ? .sticksEnd(id: c.id) : .clipEnd(id: c.id)); continue }
                guard !buffer.isEmpty else { break }
                let n = Int(min(Int64(buffer.count), c.left))
                events.append(.bytes(buffer.prefix(n)))
                buffer = Data(buffer.dropFirst(n))
                clip = (c.id, c.left - Int64(n), c.sticks)
                continue
            }
            guard buffer.count >= 4 else { break }
            let len = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard len <= RecorderWire.maxMessage else { throw Failure.tooLong(len) }
            guard buffer.count >= 4 + len else { break }
            let json = buffer.dropFirst(4).prefix(len)
            buffer = Data(buffer.dropFirst(4 + len))
            let m: RecorderMessage
            do { m = try JSONDecoder.recorder.decode(RecorderMessage.self, from: Data(json)) } catch {
                if Self.isFromNewerPeer(Data(json)) { continue }
                throw Failure.badMessage(String(decoding: json.prefix(200), as: UTF8.self))
            }
            events.append(.message(m))
            if case .clipData(let id, let size) = m { clip = (id, max(0, size), false) }
            if case .sticksData(let id, let size) = m { clip = (id, max(0, size), true) }
        }
        return events
    }
}

extension RecorderFramer {
    /// One key that no case of ours has: a message added after this build
    static func isFromNewerPeer(_ json: Data) -> Bool {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], o.count == 1, let k = o.keys.first else { return false }
        return !RecorderMessage.known.contains(k)
    }
}

extension JSONEncoder {
    static var recorder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}

extension JSONDecoder {
    static var recorder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
