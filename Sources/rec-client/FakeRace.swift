import Foundation
import RecorderCore

/// `rec-client --cockpit`: a stand-in race screen for the Mac's cockpit. It follows the commands as the phone does
/// (Start → countdown → armed with the race code for 8 s → racing with a lap every 7–8 s, End → paused, Save → saved, Race again) and sends its state.
/// `--cockpit-flight`: the free flight screen instead (Start flight → flying → Landed → Next flight).
/// Its packs' labels are `PK<n>-F4KE` (n 1–6, 6 retired): any other label is refused as another phone's. Three tracks to
/// switch to during the setup; "I moved the phone" leaves the zone to check for 5 s, as if the pilot touched it up.
final class FakeRace: @unchecked Sendable {
    private let client: RecorderClient
    private let q = DispatchQueue(label: "fake-race")
    private var s = CockpitState()
    private var timer: DispatchSourceTimer?
    private var nextLapAt = Date.distantFuture
    private var flightStart: Date?
    private var firstCrossingAt = Date.distantFuture
    private var zoneCheckedAt = Date.distantFuture
    private let tracks = [CockpitTrack(id: "1", name: "Backyard", races: 86, best: 7.12, lastFlown: Date()),
                          CockpitTrack(id: "2", name: "Backyard figure 8", races: 14, best: 11.4),
                          CockpitTrack(id: "3", name: "Garage loop", races: 0)]

    init(client: RecorderClient, flight: Bool = false) {
        self.client = client
        s.track = flight ? "" : "Backyard"
        s.phase = flight ? .flightReady : .ready
        s.consecutiveLaps = 3
        s.packs = (1...5).map { CockpitPack(number: $0, name: $0 == 5 ? "1S 300" : "1S 450", cycles: 10 + $0 * 7) }
        s.pack = 3
        s.format = CockpitFormat(kind: .laps, lapCount: 5)
        s.battery = 0.64
        s.takesLabels = true
        s.trackID = "1"
        refresh()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func handle(_ c: CockpitCommand) {
        q.async { [self] in
            print("command: \(c)")
            switch c {
            case .start where s.canStart:
                s.phase = .countdown; s.countdown = 3; s.laps = []; s.result = nil; s.autoEnded = false
                s.raceCode = CockpitRaceCode(code: String(format: "%04d", Int.random(in: 0...9999)), start: RecorderWire.linkClock())
            case .end where s.canEnd: s.phase = .paused; s.raceCode = nil
            case .save where s.canSave:
                s.result = CockpitResult(laps: s.laps, newPersonalBest: s.laps.contains { $0 < 7.2 }, pack: s.pack)
                s.phase = .saved; s.racingSince = nil
            case .discard where s.canDiscard == true:
                s.phase = .ready; s.laps = []; s.racingSince = nil; s.autoEnded = false     // the race screen stays, as the phone's does
            case .resume where s.canResume: s.phase = .racing; nextLapAt = Date().addingTimeInterval(7.5)
            case .pack(let n) where s.canPickPack: s.pack = n
            case .packLabel(let payload) where s.canPickPack:
                let label = CockpitPackLabel.parse(payload)
                if let l = label, l.uid == "F4KE", (1...5).contains(l.number) { s.pack = l.number; break }
                let reason: CockpitRefusedLabel.Reason = label?.uid == "F4KE" && label?.number == 6 ? .retired : .notYours
                s.refusedLabel = CockpitRefusedLabel(payload: payload, reason: reason, id: (s.refusedLabel?.id ?? 0) + 1)
            case .format(let f) where s.canChangeFormat: s.format = f
            case .track(let id, let same) where s.canSwitchTrack:
                guard let t = tracks.first(where: { $0.id == id }) else { break }
                s.trackID = id; s.track = t.name
                if s.phase == .saved { s.phase = .ready; s.result = nil }
                s.zoneToCheck = !same
                zoneCheckedAt = same ? .distantFuture : Date().addingTimeInterval(5)
            case .startFlight where s.canStart:
                flightStart = Date(); s.phase = .flying
                s.flight = CockpitFlight(code: String(format: "%04d", Int.random(in: 0...9999)), elapsed: 0, usual: 200)
            case .landFlight where s.canEnd, .cancelFlight where s.canEnd:
                if let code = s.flight?.code { client.raceEnded(code) }
                if case .cancelFlight = c { s.phase = .flightReady; s.flight = nil } else {
                    s.phase = .landed; s.flightsToday += 1
                    s.flight?.airTime = Date().timeIntervalSince(flightStart ?? Date())
                }
                flightStart = nil
            default: print("  ignored (\(s.phase))")
            }
            refresh()
        }
    }

    private func tick() {
        if Date() >= zoneCheckedAt { zoneCheckedAt = .distantFuture; s.zoneToCheck = false; refresh() }
        switch s.phase {
        case .countdown where s.countdown > 1: s.countdown -= 1
        case .countdown:
            s.phase = .armed; firstCrossingAt = Date().addingTimeInterval(8)
        case .armed where Date() >= firstCrossingAt:
            s.phase = .racing; s.raceCode = nil; s.racingSince = Date(); nextLapAt = Date().addingTimeInterval(8)
        case .racing where Date() >= nextLapAt:
            s.laps.append(Double.random(in: 7.1...8.2).rounded(toPlaces: 2))
            nextLapAt = Date().addingTimeInterval(s.laps.last ?? 7.5)
            if s.format.kind == .laps, s.laps.count >= s.format.lapCount { s.phase = .paused; s.autoEnded = true }
        default: return
        }
        refresh()
    }

    private func refresh() {
        if let t = flightStart { s.flight?.elapsed = Date().timeIntervalSince(t) }
        let setup = [.ready, .saved, .placing, .flightReady, .landed].contains(s.phase)
        s.canStart = [.ready, .saved, .flightReady, .landed].contains(s.phase)
        s.canEnd = [.countdown, .armed, .racing, .flying].contains(s.phase)
        s.canSave = s.phase == .paused
        s.canResume = s.phase == .paused && !s.autoEnded
        s.canDiscard = s.phase == .paused
        s.nothingToSave = s.phase == .paused && s.laps.isEmpty
        s.canPickPack = setup
        s.canChangeFormat = setup && !s.phase.isFlight
        s.tracks = setup && !s.phase.isFlight ? tracks : nil
        if [.ready, .saved, .placing].contains(s.phase) == false { s.zoneToCheck = false }
        client.cockpit(s)
    }
}

private extension Double {
    func rounded(toPlaces p: Int) -> Double { let m = pow(10, Double(p)); return (self * m).rounded() / m }
}
