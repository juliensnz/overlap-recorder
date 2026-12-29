import Foundation

/// Screen Cast's wire format (tinkerglass-mod-screencast `bridge/bridge.h`, protocol version 5): records of a 4-byte
/// big-endian length (tag + body) and a payload that starts with a 4-byte ASCII tag; integers big-endian.
public enum CastWire {
    public static let version: UInt32 = 5
    public static let pixfmtH264: UInt32 = 1
    public static let pixfmtNV12: UInt32 = 2
    /// `limits.screencast_record_max` in tinkerglass' contract/device.json
    public static let maxRecord = 16 * 1024 * 1024
    static let heloBody = 20, infoBody = 24, statBody = 52

    public struct Info: Equatable, Sendable {
        public var version: UInt32, nonce: UInt32, width: Int, height: Int, fps: Int, pixfmt: UInt32
        public init(version: UInt32 = CastWire.version, nonce: UInt32, width: Int, height: Int, fps: Int, pixfmt: UInt32) {
            self.version = version; self.nonce = nonce; self.width = width; self.height = height; self.fps = fps
            self.pixfmt = pixfmt
        }
    }

    /// The bridge's counters over about a second
    public struct Stat: Equatable, Sendable, Codable {
        public var deviceUs: UInt64, intervalMs: UInt32, inFrames: UInt32, sent: UInt32, dropped: UInt32, queue: UInt32
        public var bytes: UInt32, minFrame: UInt32, maxFrame: UInt32, keys: UInt32, lagUs: UInt32, writeMaxUs: UInt32
        public init(deviceUs: UInt64, intervalMs: UInt32 = 1000, inFrames: UInt32 = 0, sent: UInt32 = 0, dropped: UInt32 = 0,
                    queue: UInt32 = 0, bytes: UInt32 = 0, minFrame: UInt32 = 0, maxFrame: UInt32 = 0, keys: UInt32 = 0,
                    lagUs: UInt32 = 0, writeMaxUs: UInt32 = 0) {
            self.deviceUs = deviceUs; self.intervalMs = intervalMs; self.inFrames = inFrames; self.sent = sent
            self.dropped = dropped; self.queue = queue; self.bytes = bytes; self.minFrame = minFrame
            self.maxFrame = maxFrame; self.keys = keys; self.lagUs = lagUs; self.writeMaxUs = writeMaxUs
        }
    }

    public enum Incoming: Equatable, Sendable {
        case info(Info)
        /// One Annex-B access unit (H.264) or NV12 frame; pts is the bridge's clock when it arrived there
        case frame(ptsUs: UInt64, seq: UInt32, data: Data)
        case pong(pcUs: UInt64, deviceUs: UInt64)
        case stat(Stat)
        case done(String)
    }

    /// What the PC sends (the fake goggles reads these)
    public enum Outgoing: Equatable, Sendable {
        case helo(version: UInt32, nonce: UInt32, pixfmt: UInt32, scale: UInt32, fps: UInt32)
        case ping(pcUs: UInt64)
        case quit
    }

    // MARK: encoding

    public static func record(_ tag: String, _ body: Data) -> Data {
        var out = Data(capacity: 8 + body.count)
        out.appendBE(UInt32(4 + body.count))
        out.append(contentsOf: Array(tag.utf8.prefix(4)))
        out.append(body)
        return out
    }

    /// pixfmt 0 is the bridge's default, the H.264 liveview
    public static func helo(nonce: UInt32, pixfmt: UInt32 = pixfmtH264, scale: UInt32 = 0, fps: UInt32 = 0) -> Data {
        var b = Data()
        for v in [version, nonce, pixfmt, scale, fps] { b.appendBE(v) }
        return record("HELO", b)
    }

    public static func ping(pcUs: UInt64) -> Data { var b = Data(); b.appendBE(pcUs); return record("PING", b) }
    public static let quit = record("QUIT", Data())

    public static func info(_ i: Info) -> Data {
        var b = Data()
        for v in [i.version, i.nonce, UInt32(i.width), UInt32(i.height), UInt32(i.fps), i.pixfmt] { b.appendBE(v) }
        return record("INFO", b)
    }

    public static func frame(ptsUs: UInt64, seq: UInt32, _ data: Data) -> Data {
        var b = Data(capacity: 12 + data.count)
        b.appendBE(ptsUs); b.appendBE(seq); b.append(data)
        return record("FRAM", b)
    }

    public static func pong(pcUs: UInt64, deviceUs: UInt64) -> Data {
        var b = Data(); b.appendBE(pcUs); b.appendBE(deviceUs); return record("PONG", b)
    }

    public static func stat(_ s: Stat) -> Data {
        var b = Data()
        b.appendBE(s.deviceUs)
        for v in [s.intervalMs, s.inFrames, s.sent, s.dropped, s.queue, s.bytes, s.minFrame, s.maxFrame, s.keys, s.lagUs,
                  s.writeMaxUs] { b.appendBE(v) }
        return record("STAT", b)
    }

    public static func done(_ reason: String) -> Data { record("DONE", Data(reason.utf8)) }

    /// A random nonce, never 0
    public static func newNonce() -> UInt32 { UInt32.random(in: 1...UInt32.max) }
}

extension Data {
    mutating func appendBE(_ v: UInt32) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func appendBE(_ v: UInt64) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    func be32(_ at: Int) -> UInt32 {
        let s = startIndex + at
        return self[s..<s + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    func be64(_ at: Int) -> UInt64 {
        let s = startIndex + at
        return self[s..<s + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
