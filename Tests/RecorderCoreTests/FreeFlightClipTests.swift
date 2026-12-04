import XCTest
@testable import RecorderCore

/// A free flight started on the Mac with no phone: its clip carries its code, goes to the phone, and says it's a flight.
final class FreeFlightClipTests: XCTestCase {
    private let clip = PlannedClip(kind: .freeFlight(code: "7302", pack: .init(number: 3, label: "PK3-AB12"), drone: "D-UID"), start: 100, end: 280, endReason: .stopped, samples: [])
    private let segments = [Segment(file: "a.mov", start: 90, end: 300, frames: 12600)]
    private let date = Date(timeIntervalSince1970: 1_795_000_000)

    func testCodeAndName() {
        XCTAssertNil(clip.code, "not a race: the planner's race rules leave it alone")
        XCTAssertEqual(clip.syncCode, "7302")
        XCTAssertTrue(ClipExporter.fileName(clip, startDate: date).hasPrefix("flight-7302-"))
        let flight = PlannedClip(kind: .flight, start: 0, end: 20, endReason: .pictureLost, samples: [])
        XCTAssertNil(flight.syncCode)
        XCTAssertFalse(ClipExporter.fileName(flight, startDate: date).contains("7302"))
    }

    func testAnnouncedAsFreeFlight() {
        let sc = ClipExporter.sidecar(clip, segments: segments, startDate: date, channelMHz: 5917)
        XCTAssertEqual(sc.kind, "freeFlight")
        XCTAssertEqual(sc.code, "7302")
        XCTAssertEqual(sc.duration, 180, accuracy: 0.001)
        let info = ClipOutbox.info(id: "flight-7302", sidecar: sc, size: 10, sticks: 4)
        XCTAssertEqual(info.freeFlight, true)
        XCTAssertEqual(info.code, "7302")
        XCTAssertNil(info.alignment)
        XCTAssertEqual(info.sticks, 4)
        XCTAssertEqual(info.pack, .init(number: 3, label: "PK3-AB12"), "the pack picked on the Mac goes with it")
        XCTAssertEqual(info.drone, "D-UID")
    }

    func testRaceIsNotAFreeFlight() {
        let race = PlannedClip(kind: .race(code: "4821"), start: 100, end: 200, endReason: .raceEnded, samples: [])
        let sc = ClipExporter.sidecar(race, segments: segments, startDate: date, channelMHz: nil)
        XCTAssertEqual(sc.kind, "race")
        XCTAssertNil(ClipOutbox.info(id: "race-4821", sidecar: sc, size: 10).freeFlight)
    }

    func testOlderPeerDecodes() throws {
        // a phone or Mac without the field reads the announcement as before
        let info = RecorderClipInfo(id: "x", code: "7302", startDate: date, duration: 3, size: 1, alignment: nil, freeFlight: true)
        let json = try JSONEncoder().encode(info)
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        dict.removeValue(forKey: "freeFlight")
        let old = try JSONDecoder().decode(RecorderClipInfo.self, from: JSONSerialization.data(withJSONObject: dict))
        XCTAssertNil(old.freeFlight)
    }
}
