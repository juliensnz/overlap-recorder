import Foundation

/// The clips on this Mac that no phone asks for by itself (no race code: a flight with no code, one recorded by hand),
/// for the phone's video picker to choose from (link version 9). Read from the sidecars in the session folders.
public enum ClipCatalog {
    /// Newest first, at most `limit`, recorded in the last `days`
    public static func codeless(root: URL, days: Double = 14, limit: Int = 60, now: Date = Date()) -> [RecorderClipInfo] {
        Array(entries(root: root).filter { $0.info.code == nil && now.timeIntervalSince($0.info.startDate) <= days * 86400 }
            .sorted { $0.info.startDate > $1.info.startDate }.prefix(limit).map(\.info))
    }

    /// A clip's file by its id (any kind), nil when it's gone
    public static func file(_ id: String, root: URL) -> URL? {
        let fm = FileManager.default
        for s in sessions(root) {
            let u = s.appendingPathComponent(id + ".mov")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Makes a clip with no code a free flight for the phone (as if flown from the Mac's cockpit): its sidecar gets
    /// `code`, the pack and the drone, and the announcement to send comes back. Its sticks stay beside it.
    public static func makeFreeFlight(_ clip: URL, code: String, pack: RecorderClipInfo.FlightPack?, drone: String?) throws -> RecorderClipInfo {
        let side = clip.deletingPathExtension().appendingPathExtension("json")
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var sc = try dec.decode(ClipSidecar.self, from: Data(contentsOf: side))
        sc.kind = "freeFlight"; sc.code = code; sc.pack = pack; sc.drone = drone
        sc.alignment = nil; sc.samples = []
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try enc.encode(sc).write(to: side, options: .atomic)
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: clip.path)[.size] as? NSNumber)?.int64Value ?? 0
        let sticks = (try? fm.attributesOfItem(atPath: StickSidecar.url(beside: clip).path)[.size] as? NSNumber)?.int64Value
        return ClipOutbox.info(id: clip.deletingPathExtension().lastPathComponent, sidecar: sc, size: size, sticks: sticks)
    }

    static func entries(root: URL) -> [(info: RecorderClipInfo, url: URL)] {
        let fm = FileManager.default
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var out: [(RecorderClipInfo, URL)] = []
        for s in sessions(root) {
            for f in (try? fm.contentsOfDirectory(at: s, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where f.pathExtension == "mov" {
                let side = f.deletingPathExtension().appendingPathExtension("json")
                guard let d = try? Data(contentsOf: side), let sc = try? dec.decode(ClipSidecar.self, from: d) else { continue }
                let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let sticks = StickSidecar.url(beside: f)
                let sticksSize = (try? fm.attributesOfItem(atPath: sticks.path)[.size] as? NSNumber)?.int64Value
                out.append((ClipOutbox.info(id: f.deletingPathExtension().lastPathComponent, sidecar: sc, size: size, sticks: sticksSize), f))
            }
        }
        return out
    }

    private static func sessions(_ root: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("session-") }
    }
}
