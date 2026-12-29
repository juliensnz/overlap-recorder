import Foundation

/// The clips waiting for a phone, kept across sessions in `<out>/outbox.json`: a clip stays announced until a phone
/// acknowledges it (it linked it to its race). Not thread safe: the Recorder uses it on its queue.
public final class ClipOutbox {
    public struct Entry: Codable, Equatable, Sendable {
        public var info: RecorderClipInfo
        /// The clip file, relative to the output folder
        public var path: String
        public var delivered: Date?
    }

    public let root: URL
    public var url: URL { root.appendingPathComponent("outbox.json") }
    public private(set) var entries: [Entry] = []

    public init(root: URL) {
        self.root = root
        if let d = try? Data(contentsOf: url), let e = try? JSONDecoder.recorder.decode([Entry].self, from: d) { entries = e }
    }

    /// Clips not acknowledged yet whose file is still there, oldest first
    public var waiting: [RecorderClipInfo] {
        entries.filter { $0.delivered == nil && FileManager.default.fileExists(atPath: file(for: $0).path) }.map(\.info)
    }

    public func add(_ info: RecorderClipInfo, file: URL) {
        let rel = file.path.hasPrefix(root.path + "/") ? String(file.path.dropFirst(root.path.count + 1)) : file.path
        entries.removeAll { $0.info.id == info.id }
        entries.append(Entry(info: info, path: rel))
        save()
    }

    public func file(_ id: String) -> URL? {
        guard let e = entries.first(where: { $0.info.id == id }) else { return nil }
        let u = file(for: e)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The clip's sticks file, nil when it has none (sticks alone: the entry's own file)
    public func sticksFile(_ id: String) -> URL? {
        guard let clip = file(id) else { return nil }
        if isSticksOnly(id) { return clip }
        let u = StickSidecar.url(beside: clip)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The entry is the radio's sticks alone, with no clip (`RecorderClipInfo.sticksOnly`)
    public func isSticksOnly(_ id: String) -> Bool { entries.first { $0.info.id == id }?.info.sticksOnly == true }

    /// Returns false for an unknown or already delivered clip.
    @discardableResult
    public func delivered(_ id: String, at date: Date = Date()) -> Bool {
        guard let i = entries.firstIndex(where: { $0.info.id == id }), entries[i].delivered == nil else { return false }
        entries[i].delivered = date
        save()
        return true
    }

    /// "Send to phone again": announced again until a phone acks it. Returns its announcement.
    @discardableResult
    public func resend(_ id: String) -> RecorderClipInfo? {
        guard let i = entries.firstIndex(where: { $0.info.id == id }) else { return nil }
        entries[i].delivered = nil
        save()
        return entries[i].info
    }

    /// Housekeeping deleted the clip: no need to remember it.
    public func forget(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.info.id) }
        save()
    }

    private func file(for e: Entry) -> URL { e.path.hasPrefix("/") ? URL(fileURLWithPath: e.path) : root.appendingPathComponent(e.path) }

    private func save() {
        let enc = JSONEncoder.recorder
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? enc.encode(entries).write(to: url, options: .atomic)
    }

    /// The announcement of a clip from its sidecar: the phone links it with this alignment, without scanning it.
    /// `sticks`: the size of its sticks file, nil when it has none.
    public static func info(id: String, sidecar s: ClipSidecar, size: Int64, sticks: Int64? = nil) -> RecorderClipInfo {
        let alignment = s.alignment.map { a in
            RecorderClipInfo.Alignment(origin: a.origin, qrStart: s.samples.map(\.time).min() ?? a.origin,
                                       qrEnd: s.samples.map(\.time).max() ?? a.origin, read: a.read, agree: a.agree,
                                       precision: a.precision, confidence: a.confidence)
        }
        let free = s.kind == "freeFlight"
        return RecorderClipInfo(id: id, code: s.code, startDate: s.startDate, duration: s.duration, size: size,
                                alignment: free ? nil : alignment, sticks: sticks, freeFlight: free ? true : nil,
                                pack: s.pack, drone: s.drone)
    }
}
