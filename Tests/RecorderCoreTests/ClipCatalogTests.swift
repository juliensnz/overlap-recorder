import XCTest
@testable import RecorderCore

/// The Mac's clips with no code, for the phone's video picker (link version 9).
final class ClipCatalogTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ kind: ClipKind, name: String, at date: Date, session: String = "session-20261127-210000", sticks: Bool = false) throws {
        let folder = root.appendingPathComponent(session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mov = folder.appendingPathComponent(name + ".mov")
        try Data(count: 10).write(to: mov)
        let clip = PlannedClip(kind: kind, start: 0, end: 60, endReason: .stopped, samples: [])
        let sc = ClipExporter.sidecar(clip, segments: [Segment(file: "a.mov", start: 0, end: 60, frames: 3600)], startDate: date, channelMHz: nil)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(sc).write(to: folder.appendingPathComponent(name + ".json"))
        if sticks { try Data("{}".utf8).write(to: StickSidecar.url(beside: mov)) }
    }

    func testOnlyTheClipsWithNoCodeNewestFirst() throws {
        let now = Date()
        try write(.flight, name: "flight-a", at: now.addingTimeInterval(-3600), sticks: true)
        try write(.manual, name: "manual-b", at: now.addingTimeInterval(-60), session: "session-20261127-220000")
        try write(.race(code: "4821"), name: "race-4821", at: now.addingTimeInterval(-120))
        try write(.freeFlight(code: "7302", pack: nil, drone: nil), name: "flight-7302", at: now.addingTimeInterval(-30))
        try write(.flight, name: "flight-old", at: now.addingTimeInterval(-30 * 86400))
        let list = ClipCatalog.codeless(root: root, now: now)
        XCTAssertEqual(list.map(\.id), ["manual-b", "flight-a"], "races and the Mac's free flights go by themselves; old clips left out")
        XCTAssertEqual(list.last?.sticks, 2)
        XCTAssertNotNil(ClipCatalog.file("race-4821", root: root))
        XCTAssertNil(ClipCatalog.file("nope", root: root))
    }

    func testAClipWithNoCodeBecomesAFreeFlightForThePhone() throws {
        try write(.flight, name: "flight-a", at: Date(), sticks: true)
        let url = try XCTUnwrap(ClipCatalog.file("flight-a", root: root))
        let info = try ClipCatalog.makeFreeFlight(url, code: "1234", pack: .init(number: 2), drone: "D")
        XCTAssertEqual(info.freeFlight, true)
        XCTAssertEqual(info.code, "1234")
        XCTAssertEqual(info.pack, .init(number: 2))
        XCTAssertEqual(info.drone, "D")
        XCTAssertEqual(info.sticks, 2, "its sticks go with it")
        XCTAssertTrue(ClipCatalog.codeless(root: root).isEmpty, "no longer offered to the video picker")
    }
}
