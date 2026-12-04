import Foundation

/// Frees the disk: a session's 1-minute segments (≈ 30 MB a minute, the whole session) go once they're older than
/// `days`, and so do clips a phone acknowledged that long ago. Clips no phone took yet are never deleted.
public enum Housekeeping {
    public struct Result: Equatable, Sendable {
        public var segmentFolders = 0
        public var clips = 0
        public var bytes: Int64 = 0
    }

    @discardableResult
    public static func run(root: URL, outbox: ClipOutbox, days: Int, now: Date = Date()) -> Result {
        var r = Result()
        let limit = now.addingTimeInterval(-Double(days) * 86_400)
        let fm = FileManager.default
        let sessions = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for s in sessions where s.lastPathComponent.hasPrefix("session-") {
            let seg = s.appendingPathComponent("segments")
            guard fm.fileExists(atPath: seg.path), let d = sessionDate(s) ?? modified(s), d < limit else { continue }
            r.bytes += size(seg)
            if (try? fm.removeItem(at: seg)) != nil { r.segmentFolders += 1 }
        }
        var gone: Set<String> = []
        for e in outbox.entries {
            guard let delivered = e.delivered, delivered < limit else { continue }
            guard let file = outbox.file(e.info.id) else { gone.insert(e.info.id); continue }   // deleted by hand
            r.bytes += size(file)
            let sidecar = file.deletingPathExtension().appendingPathExtension("json")
            if (try? fm.removeItem(at: file)) != nil { r.clips += 1; gone.insert(e.info.id) }
            try? fm.removeItem(at: sidecar)
            try? fm.removeItem(at: StickSidecar.url(beside: file))
        }
        outbox.forget(gone)
        return r
    }

    /// `session-20261123-213000`
    static func sessionDate(_ url: URL) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return f.date(from: String(url.lastPathComponent.dropFirst("session-".count)))
    }

    static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func size(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0 }
        let items = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])?.compactMap { $0 as? URL } ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }
}
