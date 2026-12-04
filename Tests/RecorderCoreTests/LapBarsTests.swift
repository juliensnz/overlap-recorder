import Testing
import RecorderCore

/// The cockpit's lap bars follow the race's own spread: a short track or one crash lap doesn't flatten the others.
@Suite struct LapBarsTests {
    @Test func shortTrackKeepsBarsApart() {
        // Table loop: best 3.14, most laps within a second of it
        let bars = CockpitState.lapBars([3.14, 3.6, 3.9, 4.2, 3.4, 12.0])
        #expect(bars[0] == 1)
        #expect(bars[1] > 0.5 && bars[1] < 1)          // a usual lap is clearly long, not a stub
        #expect(bars[3] > 0.08 && bars[3] < bars[2])   // slower is shorter
        #expect(bars[5] < 0.15 && bars[5] < bars[3])    // the crash lap is a stub, but slow laps aren't
    }

    @Test func slowLapsStayReadable() {
        // The screenshot's race: best 7.07, median ≈ 8.7. A 10 s lap is no stub, a 17 s one is clearly short.
        let bars = CockpitState.lapBars([7.07, 7.71, 8.69, 8.71, 9.08, 10.23, 17.23])
        #expect(bars[5] > 0.35)
        #expect(bars[6] < bars[5] && bars[6] > 0.08)
    }

    @Test func medianReachesSixtyPercent() {
        let bars = CockpitState.lapBars([7.0, 7.5, 8.0])
        #expect(abs(bars[1] - 0.6) < 1e-9)
    }

    @Test func equalLapsAndEmpty() {
        #expect(CockpitState.lapBars([7.31, 7.31]) == [1, 1])
        #expect(CockpitState.lapBars([]).isEmpty)
    }
}
