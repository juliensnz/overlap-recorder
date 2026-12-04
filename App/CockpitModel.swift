import Foundation
import Observation
import RecorderCore

/// The cockpit (docs/mac-cockpit-plan.md): the phone's race screen as it last sent it, and the commands to it. The phone
/// decides: a command only asks, the next state says what happened.
@Observable
@MainActor
final class CockpitModel {
    /// nil: no phone on its race screen (or the link dropped)
    private(set) var state: CockpitState?
    private(set) var phone: String?
    /// The last command sent and when: buttons dim until the phone answers (or for a second)
    private(set) var pending: (command: CockpitCommand, at: Date)?
    @ObservationIgnored var sender: (CockpitCommand) -> Void = { _ in }
    /// The free flight's Start on this Mac's clock, for its code: the earliest of "arrival − elapsed" over the states of
    /// that flight (the least delayed one is the closest)
    private(set) var flightStart: (code: String, at: Date)?
    /// The phone's clock against this Mac's (nil: no ping answered, or a phone older than link version 4)
    private(set) var clock: ClockSync.Estimate?
    /// The race code's zero on this Mac's clock, while the phone shows the code
    private(set) var raceCodeStart: (code: String, at: Date)?

    /// The phone's packs as it last sent them (kept across launches): a free flight flown from the Mac picks among them
    private(set) var knownPacks: [CockpitPack] = {
        guard let d = UserDefaults.standard.data(forKey: "knownPacks") else { return [] }
        return (try? JSONDecoder().decode([CockpitPack].self, from: d)) ?? []
    }()

    /// The phone's drones as it last sent them (kept across launches)
    private(set) var knownDrones: [CockpitDrone] = {
        guard let d = UserDefaults.standard.data(forKey: "knownDrones") else { return [] }
        return (try? JSONDecoder().decode([CockpitDrone].self, from: d)) ?? []
    }()

    /// After a saved race, Race again opens the pack choice here first; Start race there launches it
    var choosingPack = false

    /// The last sync code the feed read (through the quad's camera and the goggles) and when
    private(set) var codeSeen: (code: String, at: Date)?

    func codeRead(_ code: String) { codeSeen = (code, Date()) }

    /// When the feed last read this code (nil: not read)
    func seen(_ code: String) -> Date? { codeSeen.flatMap { $0.code == code ? $0.at : nil } }

    /// Start race pressed while the phone was still on its pack step: its Continue went first, Start follows when it can
    private var startWhenReady = false

    /// The Start race button: one press, whether the phone first has to leave its pack step or not
    func startRace() {
        if state?.canStart != true, state?.canContinue == true { startWhenReady = true }
        send(.start)
    }

    var connected: Bool { state != nil }

    func update(_ s: CockpitState?, phone name: String?) {
        state = s
        phone = s == nil ? nil : name
        pending = nil
        if startWhenReady, let s, s.canStart, s.canContinue != true { startWhenReady = false; send(.start) }
        else if startWhenReady, s?.canContinue != true, s?.canStart != true { startWhenReady = false }
        if s?.phase != .saved { choosingPack = false }
        if let d = s?.drones, d != knownDrones {
            knownDrones = d
            UserDefaults.standard.set(try? JSONEncoder().encode(d), forKey: "knownDrones")
        }
        if let p = s?.packs, !p.isEmpty, p != knownPacks {
            knownPacks = p
            UserDefaults.standard.set(try? JSONEncoder().encode(p), forKey: "knownPacks")
        }
        if let f = s?.flight {
            let at = Date().addingTimeInterval(-f.elapsed)
            if flightStart?.code != f.code || at < flightStart!.at { flightStart = (f.code, at) }
        }
        placeRaceCode()
    }

    func updateClock(_ e: ClockSync.Estimate?) {
        clock = e
        placeRaceCode()
    }

    /// The race code shows here only with a precise clock: the quad's camera may film it instead of the phone's
    var showsRaceCode: Bool { raceCodeStart != nil && clock?.isPrecise == true }

    private func placeRaceCode() {
        guard let rc = state?.raceCode, let e = clock else { raceCodeStart = nil; return }
        let at = Date().addingTimeInterval(rc.start - e.offset - RecorderWire.linkClock())
        // a new value only when it moves the code: the TimelineView restarts on each one
        if raceCodeStart?.code != rc.code || abs(raceCodeStart!.at.timeIntervalSince(at)) > 0.002 { raceCodeStart = (rc.code, at) }
    }

    func send(_ c: CockpitCommand) {
        let at = Date()
        pending = (c, at)
        sender(c)
        // `waiting` reads the clock: without a change to redraw on, a phone that never answers would leave buttons dimmed
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.05))
            if let p = self?.pending, p.at == at { self?.pending = nil }
        }
    }

    /// A command sent less than a second ago and not answered yet
    var waiting: Bool { pending.map { -$0.at.timeIntervalSinceNow < 1 } ?? false }

    // MARK: what the screens show

    /// The pack a step of ← / → lands on
    func packStep(_ by: Int) -> Int? {
        guard let s = state, !s.packs.isEmpty else { return nil }
        let i = s.packs.firstIndex { $0.number == s.pack } ?? (by > 0 ? -1 : 0)
        return s.packs[((i + by) % s.packs.count + s.packs.count) % s.packs.count].number
    }

    static func best(_ laps: [Double]) -> Double? { laps.min() }

    /// The last lap against the best of the laps before it (nil on the first lap)
    static func delta(_ laps: [Double]) -> Double? {
        guard let last = laps.last, let before = laps.dropLast().min() else { return nil }
        return last - before
    }
}

extension CockpitState {
    var isLive: Bool { phase == .countdown || phase == .armed || phase == .racing || phase == .paused }
}
