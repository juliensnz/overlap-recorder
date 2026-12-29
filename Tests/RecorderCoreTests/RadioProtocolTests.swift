import Foundation
@testable import RecorderCore
import Testing

@Suite struct RadioProtocolTests {
    @Test func parsesTheRadioLines() {
        #expect(RadioLine.parse("S 1234 -1024 10 0 1024 990 1 1") ==
                .sticks(tick: 1234, roll: -1024, pitch: 10, yaw: 0, throttle: 1024, aux: 990, armed: true, link: true))
        #expect(RadioLine.parse("S 1 0 0 0 0 0 -1 0\r") ==
                .sticks(tick: 1, roll: 0, pitch: 0, yaw: 0, throttle: 0, aux: 0, armed: nil, link: false))
        #expect(RadioLine.parse("N READING") == .name(.reading))
        #expect(RadioLine.parse("N OK AIR75 F") == .name(.ok(own: "AIR75 F")))
        #expect(RadioLine.parse("N FAIL sent=15 got=0 msp=0") == .name(.failed(detail: "sent=15 got=0 msp=0")))
        #expect(RadioLine.parse("A L3 32.41") == .shown("L3 32.41"))
        #expect(RadioLine.parse("A") == .shown(nil))
        #expect(RadioLine.parse("R 3 3 38 55 60 32 45 60 22 35 50 45 20 1 80") ==
                .rates(QuadRates(profile: 3, type: 3, roll: [38, 55, 60], pitch: [32, 45, 60], yaw: [22, 35, 50],
                                 throttleMid: 45, throttleExpo: 20, throttleLimitType: 1, throttleLimitPercent: 80)))
        #expect(RadioLine.parse("R OLD") == .rates(nil))
        #expect(RadioLine.parse("R 7 3 38 55 60 32 45 60 22 35 50 45 20 1 80") == nil)   // profiles are 1–6
        #expect(RadioLine.parse("R 3 3 38 55") == nil)
        // pieces of lines cut when the port opened, unknown lines
        #expect(RadioLine.parse("84 -5 -5 -3 -1024 -1024 -1 1") == nil)
        #expect(RadioLine.parse("S 1 2") == nil)
        #expect(RadioLine.parse("Z what") == nil)
        #expect(RadioLine.parse("") == nil)
    }

    @Test func showsAtMost16PrintableCharacters() {
        #expect(RadioLine.show("L3 32.41") == "O L3 32.41\n")
        #expect(RadioLine.show(nil) == "O\n")
        #expect(RadioLine.show("") == "O\n")
        #expect(RadioLine.show("L12 1:02.40 é\nxxxxxxxx") == "O L12 1:02.40 xxxx\n")
    }

    @Test func clockTakesTheLeastDelayedLine() {
        var c = RadioClock()
        // radio tick 100 (1 s) arrives at 50.020, tick 105 at 50.051: the second was 1 ms faster
        #expect(abs(c.time(tick: 100, arrival: 50.020) - 50.020) < 1e-9)
        #expect(abs(c.time(tick: 105, arrival: 50.051) - 50.051) < 1e-9)
        // a late line keeps the best offset (49.001)
        #expect(abs(c.time(tick: 110, arrival: 50.200) - 50.101) < 1e-9)
        // the radio restarted: start over
        #expect(abs(c.time(tick: 3, arrival: 60.000) - 60.000) < 1e-9)
    }

    @Test func sticksInChannelOrder() {
        let s = StickSample(time: 1, roll: 1024, pitch: -512, yaw: 0, throttle: -1024, aux: 1024)
        #expect(s.channels == [1000, -500, -1000, 0, 1000])
        let sticks = Sticks(s)
        #expect(sticks.roll == 1 && sticks.pitch == -0.5 && sticks.throttle == -1 && sticks.yaw == 0)
    }

    @Test func sticksWhereTheySitWhateverTheMode() {
        // roll 1024, pitch 512, yaw -1024, throttle -512, by function
        func ch(_ mode: Int) -> [Int16] { StickSample(time: 0, roll: 1024, pitch: 512, yaw: -1024, throttle: -512, aux: 0, mode: mode).channels }
        #expect(ch(2) == [1000, 500, -500, -1000, 0])
        #expect(ch(4) == [-1000, 500, -500, 1000, 0])   // roll on the left stick: in yaw's place
        #expect(ch(1) == [1000, -500, 500, -1000, 0])   // pitch on the left stick: in throttle's place
        #expect(ch(3) == [-1000, -500, 500, 1000, 0])
    }

    @Test func osdShowsTheLastLap() {
        var s = CockpitState()
        s.phase = .racing
        #expect(RadioOSD.text(s) == nil)
        s.laps = [31.2, 30.517]
        #expect(RadioOSD.text(s) == "L2 30.52")
        s.laps.append(62.4)
        #expect(RadioOSD.text(s) == "L3 1:02.40")
        s.phase = .saved
        s.result = CockpitResult(laps: [31.2, 30.5], newPersonalBest: false, pack: nil)
        #expect(RadioOSD.text(s) == "L2 30.50")
        s.phase = .countdown
        #expect(RadioOSD.text(s) == nil)   // the Mac keeps showing the last one
        s.phase = .flying
        #expect(RadioOSD.text(s) == nil)
        #expect(RadioOSD.text(nil) == nil)
    }

    @Test func osdShowsTheLastLapsInARow() {
        var s = CockpitState()
        s.phase = .racing
        s.consecutiveLaps = 3
        s.laps = [7.5, 7.31]
        #expect(RadioOSD.text(s) == "L2 7.31")
        s.laps.append(7.4)
        #expect(RadioOSD.text(s) == "3L 22.21")
        s.laps.append(7.2)
        #expect(RadioOSD.text(s) == "3L 21.91")
        s.consecutiveLaps = 1
        #expect(RadioOSD.text(s) == "L4 7.20")
    }
}
