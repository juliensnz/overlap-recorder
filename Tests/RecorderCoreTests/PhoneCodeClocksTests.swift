import Foundation
import Testing
@testable import RecorderCore

/// The cockpit phone's codes and their clocks on the Mac: the sticks of a race the Mac had no picture of go to the phone
/// on that clock.
@Suite struct PhoneCodeClocksTests {
    private func race(_ code: String, start: Double) -> CockpitState {
        var s = CockpitState()
        s.phase = .countdown
        s.raceCode = CockpitRaceCode(code: code, start: start)
        return s
    }

    private func flying(_ code: String, elapsed: Double) -> CockpitState {
        var s = CockpitState()
        s.phase = .flying
        s.flight = CockpitFlight(code: code, elapsed: elapsed)
        return s
    }

    @Test func aRaceCodeIsPlacedOnTheMacClock() throws {
        var c = PhoneCodeClocks()
        // the phone's clock is 100 s ahead: its code started at 1100 there, 1000 here
        c.cockpit(race("4821", start: 1100), at: 1002, clock: .init(offset: 100, roundTrip: 0.03))
        c.cockpit(race("4821", start: 1100), at: 1003, clock: .init(offset: 100.02, roundTrip: 0.004))
        c.cockpit(race("4821", start: 1100), at: 1004, clock: .init(offset: 99, roundTrip: 0.05))      // worse: ignored
        let ended = c.ended("4821")
        let e = try #require(ended)
        #expect(abs(e.zero - 999.98) < 1e-9)
        #expect(e.since == 1002)
        #expect(!e.flight)
        #expect(c.ended("4821") == nil, "forgotten once ended")
    }

    @Test func withoutThePhoneClockARaceCodeIsNotKept() {
        var c = PhoneCodeClocks()
        c.cockpit(race("4821", start: 1100), at: 1002, clock: nil)
        #expect(c.ended("4821") == nil)
    }

    @Test func aFlightTakesItsEarliestZero() throws {
        var c = PhoneCodeClocks()
        c.cockpit(flying("7302", elapsed: 3), at: 503.2, clock: nil)        // came 0.2 s late
        c.cockpit(flying("7302", elapsed: 4), at: 504.05, clock: nil)
        var landed = flying("7302", elapsed: 60)
        landed.phase = .landed
        c.cockpit(landed, at: 900, clock: nil)                                // not flying: says nothing of its clock
        let ended = c.ended("7302")
        let e = try #require(ended)
        #expect(abs(e.zero - 500.05) < 1e-9)
        #expect(e.flight)
    }

    @Test func theSameCodeOnALaterRaceReplacesTheOldOne() throws {
        var c = PhoneCodeClocks()
        let clock = ClockSync.Estimate(offset: 0, roundTrip: 0.004)
        c.cockpit(race("1234", start: 100), at: 101, clock: clock)
        c.cockpit(race("1234", start: 5000), at: 5001, clock: clock)
        #expect(c.codes.count == 1)
        #expect(c.ended("1234")?.zero == 5000)
    }

    @Test func onlyTheLatestCodesAreKept() {
        var c = PhoneCodeClocks()
        for i in 0..<(PhoneCodeClocks.keep + 5) {
            c.cockpit(race(String(format: "%04d", i), start: Double(i)), at: Double(i), clock: .init(offset: 0, roundTrip: 0.004))
        }
        #expect(c.codes.count == PhoneCodeClocks.keep)
        #expect(c.ended("0000") == nil)
        #expect(c.ended(String(format: "%04d", PhoneCodeClocks.keep + 4)) != nil)
    }
}
