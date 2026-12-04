import XCTest
@testable import RecorderCore

/// Scripted sessions: the drone powered off between some races and left on between others, with and without the
/// phone's "race ended".
final class ClipPlannerTests: XCTestCase {
    /// Feeds a session second by second at 12 frames/s (enough for the rules), status once a second.
    struct Session {
        var planner = ClipPlanner()
        var clips: [PlannedClip] = []
        var t = 0.0

        /// Picture on from now for `seconds`, with `snr`, showing `code` during `codeAt` (seconds from start of race)
        mutating func picture(_ seconds: Double, snr: Double = 40, code: (String, ClosedRange<Double>)? = nil,
                              raceZero: Double = 0) {
            let start = t
            for i in 0..<Int(seconds * 12) {
                t = start + Double(i) / 12
                clips += planner.frame(at: t)
                if let (c, w) = code, w.contains(t) {
                    clips += planner.code(at: t, CodeRead(code: c, tick: Int(((t - raceZero) / 0.25).rounded(.down))))
                }
                if i % 12 == 0 { clips += planner.status(at: t, locked: true, snr: snr) }
            }
            t = start + seconds
        }

        /// No picture for `seconds` (drone off, or out of range): status still says unlocked once a second
        mutating func dark(_ seconds: Double) {
            let start = t
            for i in 0..<Int(seconds) {
                t = start + Double(i)
                clips += planner.status(at: t, locked: false, snr: nil)
            }
            t = start + seconds
        }

        mutating func ended(_ code: String) { clips += planner.raceEnded(at: t, code: code) }
        mutating func stop() { clips += planner.stop(at: t) }
    }

    func assertClip(_ c: PlannedClip?, _ kind: ClipKind, _ start: Double, _ end: Double, _ reason: ClipEndReason,
                    file: StaticString = #filePath, line: UInt = #line) {
        guard let c else { return XCTFail("missing clip", file: file, line: line) }
        XCTAssertEqual(c.kind, kind, file: file, line: line)
        XCTAssertEqual(c.start, start, accuracy: 0.2, "start", file: file, line: line)
        XCTAssertEqual(c.end, end, accuracy: 0.2, "end", file: file, line: line)
        XCTAssertEqual(c.endReason, reason, file: file, line: line)
    }

    func testDroneOffBetweenRaces() {
        var s = Session()
        s.picture(100, code: ("4821", 5...15))        // race A, code read from 5 s
        s.dark(60)                                      // drone off
        s.picture(100, code: ("1234", 165...175), raceZero: 170)
        s.dark(15)
        s.stop()
        XCTAssertEqual(s.clips.count, 2, "\(s.clips)")
        assertClip(s.clips.first, .race(code: "4821"), 0, 100, .pictureLost)
        // power-on at 160, code read at 165: starts at power-on, not before
        assertClip(s.clips.last, .race(code: "1234"), 160, 260, .pictureLost)
        XCTAssertGreaterThan(s.clips[0].samples.count, 100)
    }

    func testDroneLeftOnNoPhone() {
        var s = Session()
        s.picture(150, code: ("4821", 10...20))
        s.picture(150, code: ("1234", 150...160), raceZero: 150)
        s.stop()
        XCTAssertEqual(s.clips.count, 2, "\(s.clips)")  // the first 5 s with no code are too short to keep
        assertClip(s.clips.first, .race(code: "4821"), 5, 145, .newCode)
        assertClip(s.clips.last, .race(code: "1234"), 145, 300, .stopped)
    }

    func testDroneLeftOnPhoneEndsRace() {
        var s = Session()
        s.picture(100, code: ("4821", 10...20))
        s.ended("4821")
        s.picture(50)                                   // pilot walks back, drone on, no code
        s.picture(100, code: ("1234", 150...160), raceZero: 150)
        s.stop()
        XCTAssertEqual(s.clips.count, 3, "\(s.clips)")
        assertClip(s.clips[0], .race(code: "4821"), 5, 103, .raceEnded)
        assertClip(s.clips[1], .flight, 103, 145, .newCode)
        assertClip(s.clips[2], .race(code: "1234"), 145, 250, .stopped)
    }

    func testRaceEndedThenDroneOff() {
        var s = Session()
        s.picture(60, code: ("4821", 10...20))
        s.ended("4821")
        s.picture(2)                                    // drone switched off right after Stop
        s.dark(20)
        s.stop()
        XCTAssertEqual(s.clips.count, 1, "\(s.clips)")
        assertClip(s.clips[0], .race(code: "4821"), 5, 62, .raceEnded)
    }

    func testWeakDropoutAtFarEndKeepsTheRace() {
        var s = Session()
        s.picture(50, code: ("4821", 10...20))
        s.picture(5, snr: 8)                            // signal fades at the far end
        s.dark(25)                                      // > lostTimeout, < dropoutTimeout
        s.picture(40)                                   // back in range
        s.stop()
        XCTAssertEqual(s.clips.count, 1, "\(s.clips)")
        assertClip(s.clips[0], .race(code: "4821"), 5, 120, .stopped)
    }

    func testLongWeakDropoutEndsAtLastPicture() {
        var s = Session()
        s.picture(50, code: ("4821", 10...20))
        s.picture(5, snr: 8)
        s.dark(70)                                      // crashed out of range
        s.stop()
        XCTAssertEqual(s.clips.count, 1, "\(s.clips)")
        assertClip(s.clips[0], .race(code: "4821"), 5, 55, .pictureLost)
    }

    func testStrongLossIsDroneOff() {
        var s = Session()
        s.picture(50, code: ("4821", 10...20))
        s.dark(12)
        XCTAssertEqual(s.clips.count, 1)
        assertClip(s.clips.first, .race(code: "4821"), 5, 50, .pictureLost)
    }

    func testOneMisreadDoesNotSplit() {
        var s = Session()
        s.picture(30, code: ("4821", 10...20))
        s.clips += s.planner.code(at: s.t, CodeRead(code: "9999", tick: 3))
        s.picture(30)
        s.stop()
        XCTAssertEqual(s.clips.count, 1, "\(s.clips)")
        XCTAssertEqual(s.clips[0].code, "4821")
    }

    func testEndedCodeStillOnScreenDoesNotReopen() {
        var s = Session()
        s.picture(60, code: ("4821", 10...20))
        s.ended("4821")
        s.picture(30, code: ("4821", 64...80))          // race screen still shows the old code
        s.stop()
        XCTAssertEqual(s.clips.map(\.kind), [.race(code: "4821"), .flight])
    }

    func testPracticePackWithoutCode() {
        var s = Session()
        s.picture(90)
        s.dark(15)
        s.stop()
        XCTAssertEqual(s.clips.count, 1)
        assertClip(s.clips.first, .flight, 0, 90, .pictureLost)
    }

    func testRacesByCodeOffKeepsOneFlight() {
        var s = Session()
        s.planner.rules.racesByCode = false
        s.picture(100, code: ("4821", 5...15))
        s.dark(15)
        s.stop()
        XCTAssertEqual(s.clips.count, 1, "\(s.clips)")
        assertClip(s.clips.first, .flight, 0, 100, .pictureLost)
    }

    func testKeepFlightsOffKeepsOnlyRaces() {
        var s = Session()
        s.planner.rules.keepFlights = false
        s.picture(60)                                    // practice pack, no code
        s.dark(15)
        s.picture(100, code: ("4821", 80...90))
        s.dark(15)
        s.stop()
        XCTAssertEqual(s.clips.map(\.kind), [.race(code: "4821")])
    }
}
