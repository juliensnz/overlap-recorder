import Foundation

/// The few messages of tinkerglass' control protocol the Recorder needs to start Screen Cast over USB
/// (`contract/tinkerglass-control.proto` in tinkerglass, usable under MIT), written and read by hand: hello, launch a
/// mod, open and close its stream. Field numbers are the same in both protocols; streams exist only in V2.
enum GoggleControl {
    /// tinkerglass 0.1.1 to 0.4.0; the video has a USB interface of its own
    static let v1: UInt64 = 1
    /// After 0.4.0: the video is a stream on the control connection
    static let v2: UInt64 = 2

    // MARK: frames: 'T', version 1, channel, 0, length u32le, payload

    static let headerSize = 8
    /// The most bytes of a stream in one frame (`limits.link_stream_chunk`)
    static let maxPayload = 65536

    static func frame(_ payload: Data, channel: UInt8 = 0) -> Data {
        var d = Data([0x54, 1, channel, 0])
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }

    /// Joins USB transfers into frames; drops what isn't one (left from an earlier program)
    struct FrameReader {
        private var buffer = Data()
        mutating func push(_ d: Data) -> [(channel: UInt8, payload: Data)] {
            buffer.append(d)
            var out: [(UInt8, Data)] = []
            while buffer.count >= headerSize {
                let b = [UInt8](buffer.prefix(headerSize))
                let n = Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24
                guard b[0] == 0x54, b[1] == 1, b[3] == 0, n <= maxPayload else { buffer = Data(); break }
                guard buffer.count >= headerSize + n else { break }
                let s = buffer.startIndex + headerSize
                out.append((b[2], Data(buffer[s..<s + n])))
                buffer = Data(buffer[(s + n)...])
            }
            return out
        }
    }

    // MARK: protobuf

    struct Fields {
        private(set) var data = Data()
        private mutating func varint(_ v: UInt64) {
            var v = v
            while v >= 0x80 { data.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            data.append(UInt8(v))
        }
        mutating func put(_ field: UInt64, _ v: UInt64) { varint(field << 3); varint(v) }
        mutating func put(_ field: UInt64, _ d: Data) { varint(field << 3 | 2); varint(UInt64(d.count)); data.append(d) }
        mutating func put(_ field: UInt64, _ s: String) { put(field, Data(s.utf8)) }
    }

    /// A message's fields; the last one wins when a field comes twice
    struct Message {
        private(set) var numbers: [UInt64: UInt64] = [:]
        private(set) var bytes: [UInt64: Data] = [:]

        /// nil: not a protobuf message
        init?(_ d: Data) {
            let b = [UInt8](d)
            var i = 0
            func varint() -> UInt64? {
                var v: UInt64 = 0, shift: UInt64 = 0
                while i < b.count, shift < 64 {
                    let x = b[i]; i += 1
                    v |= UInt64(x & 0x7F) << shift
                    if x & 0x80 == 0 { return v }
                    shift += 7
                }
                return nil
            }
            while i < b.count {
                guard let key = varint() else { return nil }
                switch key & 7 {
                case 0: guard let v = varint() else { return nil }; numbers[key >> 3] = v
                case 2:
                    guard let n = varint(), n <= UInt64(b.count - i) else { return nil }
                    bytes[key >> 3] = Data(b[i..<i + Int(n)]); i += Int(n)
                case 1: i += 8
                case 5: i += 4
                default: return nil
                }
            }
            if i > b.count { return nil }
        }
        func message(_ field: UInt64) -> Message? { bytes[field].flatMap(Message.init) }
        func string(_ field: UInt64) -> String { bytes[field].map { String(decoding: $0, as: UTF8.self) } ?? "" }
        func number(_ field: UInt64) -> UInt64 { numbers[field] ?? 0 }
    }

    static func hello(_ version: UInt64) -> Data {
        var h = Fields(), m = Fields()
        h.put(1, 2)                         // ROLE_PC_APP
        h.put(2, version)
        h.put(3, "OverLap Recorder")
        m.put(1, h.data)
        return m.data
    }

    private static func request(_ id: UInt64, _ field: UInt64, _ body: Fields) -> Data {
        var r = Fields(), m = Fields()
        r.put(1, id)
        r.put(field, body.data)
        m.put(2, r.data)
        return m.data
    }

    /// Starts Screen Cast's bridge for USB, in place of one that runs
    static func launch(id: UInt64, readyMs: UInt64) -> Data {
        var l = Fields()
        l.put(1, "screencast"); l.put(3, 1); l.put(4, readyMs)
        return request(id, 2, l)
    }

    static func openStream(id: UInt64, pid: UInt64) -> Data {
        var s = Fields()
        s.put(1, "screencast"); s.put(2, pid)
        return request(id, 37, s)
    }

    static func closeStream(id: UInt64, channel: UInt8) -> Data {
        var s = Fields()
        s.put(1, UInt64(channel))
        return request(id, 38, s)
    }

    enum Reply: Equatable {
        case welcome(protocol: UInt64, version: String)
        /// `code` 0 is OK; `pid` of a launch, `channel` of a stream
        case response(id: UInt64, code: UInt64, message: String, pid: UInt64, channel: UInt64)
        case closing(String)
        case streamClosed(channel: UInt64, reason: String)
        case other

        init(_ d: Data) {
            guard let m = Message(d) else { self = .other; return }
            if let w = m.message(1) {
                self = .welcome(protocol: w.number(1), version: w.string(2))
            } else if let r = m.message(2) {
                self = .response(id: r.number(1), code: r.number(2), message: r.string(3),
                                 pid: r.message(4)?.number(1) ?? 0, channel: r.message(20)?.number(1) ?? 0)
            } else if let e = m.message(3), let c = e.message(3) {
                self = .closing(c.string(1))
            } else if let e = m.message(3), let c = e.message(7) {
                self = .streamClosed(channel: c.number(1), reason: c.string(2))
            } else { self = .other }
        }
    }
}
