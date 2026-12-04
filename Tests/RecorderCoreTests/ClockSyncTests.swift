import Testing
@testable import RecorderCore

@Suite struct ClockSyncTests {
    @Test func theShortestRoundTripWins() {
        var c = ClockSync()
        #expect(c.estimate == nil)
        // the phone is 100 s ahead; a slow ping with an asymmetric path, then a fast one
        c.add(t0: 10, t1: 110.040, t2: 10.050)
        c.add(t0: 11, t1: 111.002, t2: 11.004)
        let e = try! #require(c.estimate)
        #expect(abs(e.offset - 100) < 0.001)
        #expect(abs(e.roundTrip - 0.004) < 1e-9)
        #expect(e.isPrecise)
        #expect(abs(c.macTime(phone: 150)! - 50) < 0.001)
    }

    @Test func oldPingsAreForgotten() {
        var c = ClockSync()
        c.add(t0: 0, t1: 100.001, t2: 0.002)          // fast, but on a route that's gone
        for i in 1...ClockSync.window { c.add(t0: Double(i), t1: Double(i) + 200.015, t2: Double(i) + 0.030) }
        let e = try! #require(c.estimate)
        #expect(abs(e.offset - 200) < 0.001)
        #expect(!e.isPrecise)
    }

    @Test func aPongFromBeforeItsPingIsIgnored() {
        var c = ClockSync()
        c.add(t0: 5, t1: 1, t2: 4)
        #expect(c.estimate == nil)
    }
}
