import Foundation
import Testing
@testable import RecorderCore

struct HousekeepingTests {
    @Test func oldSegmentsAndOldDeliveredClipsGoUndeliveredClipsStay() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("housekeeping-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let now = Housekeeping.sessionDate(URL(fileURLWithPath: "session-20261130-120000"))!
        func session(_ name: String) throws -> URL {
            let s = root.appendingPathComponent(name)
            try fm.createDirectory(at: s.appendingPathComponent("segments"), withIntermediateDirectories: true)
            try Data(count: 1000).write(to: s.appendingPathComponent("segments/seg-0001.mov"))
            return s
        }
        let old = try session("session-20261120-120000")
        let recent = try session("session-20261129-120000")
        let box = ClipOutbox(root: root)
        func clip(_ id: String, in s: URL) throws -> RecorderClipInfo {
            let f = s.appendingPathComponent(id + ".mov")
            try Data(count: 100).write(to: f)
            try Data("{}".utf8).write(to: s.appendingPathComponent(id + ".json"))
            let i = RecorderClipInfo(id: id, code: "1", startDate: now, duration: 1, size: 100, alignment: nil)
            box.add(i, file: f)
            return i
        }
        _ = try clip("race-old-delivered", in: old)
        _ = try clip("race-old-waiting", in: old)
        _ = try clip("race-recent-delivered", in: recent)
        box.delivered("race-old-delivered", at: now.addingTimeInterval(-10 * 86_400))
        box.delivered("race-recent-delivered", at: now.addingTimeInterval(-86_400))

        let r = Housekeeping.run(root: root, outbox: box, days: 7, now: now)
        #expect(r == .init(segmentFolders: 1, clips: 1, bytes: 1100))
        #expect(!fm.fileExists(atPath: old.appendingPathComponent("segments").path))
        #expect(fm.fileExists(atPath: recent.appendingPathComponent("segments").path))
        #expect(!fm.fileExists(atPath: old.appendingPathComponent("race-old-delivered.mov").path))
        #expect(!fm.fileExists(atPath: old.appendingPathComponent("race-old-delivered.json").path))
        #expect(fm.fileExists(atPath: old.appendingPathComponent("race-old-waiting.mov").path))
        #expect(fm.fileExists(atPath: recent.appendingPathComponent("race-recent-delivered.mov").path))
        #expect(Set(ClipOutbox(root: root).entries.map(\.info.id)) == ["race-old-waiting", "race-recent-delivered"])
    }
}
