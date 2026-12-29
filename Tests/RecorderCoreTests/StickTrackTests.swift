import Foundation
@testable import RecorderCore
import Testing

@Suite struct StickTrackTests {
    private func s(_ t: Double, _ v: Int16 = 0) -> StickSample { StickSample(time: t, channels: [v, 0, -1000, 0]) }

    @Test func keepsOneSamplePerSlot() {
        var track = StickTrack()
        // the joystick reports each axis on its own, 1 ms apart
        for i in 0..<30 { track.append(s(100 + Double(i) * 0.001, Int16(i))) }
        #expect(track.samples.count == 3)
        // each slot keeps its newest values
        #expect(track.samples.map { $0.channels[0] } == [9, 19, 29])
        // out of order: dropped
        track.append(s(99, 500))
        #expect(track.samples.count == 3)
    }

    @Test func sliceStartsOnTheHeldPosition() {
        var track = StickTrack()
        for i in 0..<100 { track.append(s(Double(i) * 0.1, Int16(i))) }
        let cut = track.slice(from: 2.05, to: 3.0)
        #expect(cut.first?.channels[0] == 20)   // the position at 2.05 s
        #expect(cut.last?.channels[0] == 30)
        #expect(track.slice(from: 50, to: 60).map { $0.channels[0] } == [99])
        #expect(StickTrack().slice(from: 0, to: 1).isEmpty)
    }

    @Test func dropsOldSamples() {
        var track = StickTrack()
        track.keep = 60
        for i in 0..<800 { track.append(s(Double(i))) }
        #expect(track.samples.first!.time >= 800 - 1 - 60 - 600)
        #expect(track.samples.last!.time == 799)
    }

    @Test func sidecarRoundTrip() throws {
        let samples = [s(9.99, 100), s(10.5, -250)]
        let sc = StickSidecar(samples, origin: 10, device: "Radiomaster Pocket Joystick")
        #expect(sc.rows == [[-10, 100, 0, -1000, 0], [500, -250, 0, -1000, 0]])
        let back = try JSONDecoder().decode(StickSidecar.self, from: JSONEncoder().encode(sc))
        #expect(back.samples.map(\.time) == [-0.01, 0.5])
        #expect(StickSidecar.url(beside: URL(fileURLWithPath: "/a/race-1-x.mov")).lastPathComponent == "race-1-x.sticks.json")
    }

    @Test func sticksFollowTheChannelOrder() {
        let sample = StickSample(time: 0, channels: [500, -500, 1000, 250])
        #expect(Sticks(sample) == Sticks(roll: 0.5, pitch: -0.5, throttle: 1, yaw: 0.25))
        #expect(Sticks(sample, order: "TAER") == Sticks(roll: -0.5, pitch: 1, throttle: 0.5, yaw: 0.25))
    }

    @Test func ratesTrackKeepsTheRatesAClipWasFlownOn() throws {
        func r(_ profile: Int, _ center: Int = 7) -> QuadRates {
            QuadRates(profile: profile, type: 3, roll: [center, 67, 0], pitch: [7, 67, 0], yaw: [7, 67, 0],
                      throttleMid: 50, throttleExpo: 0, throttleLimitType: 0, throttleLimitPercent: 100)
        }
        var track = RatesTrack()
        track.append(r(1), at: 5)
        track.append(r(1), at: 7)              // the same again: nothing new
        track.append(r(3), at: 20)
        track.append(r(3, 38), at: 30)
        #expect(track.readings.count == 3)
        #expect(track.rows(from: 10, to: 25) == [QuadRatesRow(t: -5000, rates: r(1)), QuadRatesRow(t: 10000, rates: r(3))])
        #expect(track.rows(from: 40, to: 50) == [QuadRatesRow(t: -10000, rates: r(3, 38))])
        #expect(RatesTrack().rows(from: 0, to: 10).isEmpty)
        #expect(r(1).sameRates(as: r(3)))

        let sc = StickSidecar([s(10, 0)], origin: 10, device: "EdgeTX radio (serial)", rates: track.rows(from: 10, to: 25))
        let back = try JSONDecoder().decode(StickSidecar.self, from: JSONEncoder().encode(sc))
        #expect(back.rates == sc.rates)
        let old = try JSONDecoder().decode(StickSidecar.self, from: Data(#"{"order":"AETR","rows":[[0,1,2,3,4]]}"#.utf8))
        #expect(old.rates == nil)
    }
}
