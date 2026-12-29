import Foundation

public enum CastWireError: Error, Equatable { case bogusLength(Int) }

/// The bridge's records, from the INFO that answers this session's HELO (bytes before it, left by an earlier session,
/// are skipped and counted). Same logic as Screen Cast's `web/wire.ts` Reader.
public final class CastReader {
    public private(set) var skipped = 0
    private var buf = Data()
    private var synced = false
    private let magic: Data

    public init(nonce: UInt32) {
        // length prefix, tag, version, nonce: the first 16 bytes of the INFO we wait for
        magic = CastWire.info(.init(nonce: nonce, width: 0, height: 0, fps: 0, pixfmt: 0)).prefix(16)
    }

    public func push(_ chunk: Data) throws -> [CastWire.Incoming] {
        buf.append(chunk)
        if !synced { synced = sync(); if !synced { return [] } }
        var out: [CastWire.Incoming] = []
        var at = buf.startIndex
        while buf.endIndex - at >= 8 {
            let n = Int(buf.be32(at - buf.startIndex))
            guard n >= 4, n <= CastWire.maxRecord else { throw CastWireError.bogusLength(n) }
            guard buf.endIndex - at >= 4 + n else { break }
            let tag = String(decoding: buf[at + 4..<at + 8], as: UTF8.self)
            let body = Data(buf[at + 8..<at + 4 + n])
            at += 4 + n
            if let r = Self.parse(tag, body) { out.append(r) }
        }
        buf = Data(buf[at...])
        return out
    }

    static func parse(_ tag: String, _ b: Data) -> CastWire.Incoming? {
        switch tag {
        case "INFO" where b.count >= CastWire.infoBody:
            return .info(.init(version: b.be32(0), nonce: b.be32(4), width: Int(b.be32(8)), height: Int(b.be32(12)),
                               fps: Int(b.be32(16)), pixfmt: b.be32(20)))
        case "FRAM" where b.count >= 12:
            return .frame(ptsUs: b.be64(0), seq: b.be32(8), data: Data(b.dropFirst(12)))
        case "PONG" where b.count >= 16:
            return .pong(pcUs: b.be64(0), deviceUs: b.be64(8))
        case "STAT" where b.count >= CastWire.statBody:
            return .stat(.init(deviceUs: b.be64(0), intervalMs: b.be32(8), inFrames: b.be32(12), sent: b.be32(16),
                               dropped: b.be32(20), queue: b.be32(24), bytes: b.be32(28), minFrame: b.be32(32),
                               maxFrame: b.be32(36), keys: b.be32(40), lagUs: b.be32(44), writeMaxUs: b.be32(48)))
        case "DONE":
            return .done(String(decoding: b, as: UTF8.self))
        default:
            return nil
        }
    }

    private func sync() -> Bool {
        if let r = buf.firstRange(of: magic) {
            skipped += r.lowerBound - buf.startIndex
            buf = Data(buf[r.lowerBound...])
            return true
        }
        let keep = min(buf.count, magic.count - 1)      // a magic split across chunks
        skipped += buf.count - keep
        buf = Data(buf.suffix(keep))
        return false
    }
}

/// What a PC sends, for the fake goggles: records from the first HELO on.
public final class CastRequestReader {
    private var buf = Data()
    public init() {}

    public func push(_ chunk: Data) -> [CastWire.Outgoing] {
        buf.append(chunk)
        var out: [CastWire.Outgoing] = []
        var at = buf.startIndex
        while buf.endIndex - at >= 8 {
            let n = Int(buf.be32(at - buf.startIndex))
            guard n >= 4, n <= 1024 else { buf = Data(); return out }
            guard buf.endIndex - at >= 4 + n else { break }
            let tag = String(decoding: buf[at + 4..<at + 8], as: UTF8.self)
            let b = Data(buf[at + 8..<at + 4 + n])
            at += 4 + n
            switch tag {
            case "HELO" where b.count >= CastWire.heloBody:
                out.append(.helo(version: b.be32(0), nonce: b.be32(4), pixfmt: b.be32(8), scale: b.be32(12), fps: b.be32(16)))
            case "PING" where b.count >= 8: out.append(.ping(pcUs: b.be64(0)))
            case "QUIT": out.append(.quit)
            default: break
            }
        }
        buf = Data(buf[at...])
        return out
    }
}
