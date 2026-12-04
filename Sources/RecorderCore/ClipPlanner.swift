import Foundation

/// When the clip rules end, start and drop clips (PLAN.md section 4). Times are seconds on `RecorderClock`.
public struct ClipRules: Sendable {
    /// A race clip starts this long before the first read of its code
    public var preRoll = 5.0
    /// After the phone says the race ended
    public var endedTail = 3.0
    /// No picture for longer than this ends the clip (drone powered off)…
    public var lostTimeout = 10.0
    /// …unless the signal was weak just before (far end of the track): a race clip then waits this long for the
    /// picture to come back before ending
    public var dropoutTimeout = 60.0
    /// Mean SNR over `weakWindow` before the loss under which a loss counts as a far-end dropout
    public var weakSNR = 15.0
    public var weakWindow = 3.0
    /// A new code counts once read this many times within `confirmWindow`, with consistent ticks (one misread
    /// mustn't cut a race in two)
    public var confirmReads = 2
    public var confirmWindow = 2.0
    /// Footage with no code shorter than this isn't kept (power-on before a race, a few seconds between clips)
    public var minFlight = 10.0
    /// Off: codes are ignored, no race clip is cut (the app's "Record races by their code")
    public var racesByCode = true
    /// Off: footage with no code isn't kept as a clip
    public var keepFlights = true

    public init() {}
}

public enum ClipKind: Equatable, Sendable {
    case race(code: String)
    /// Footage with no race code: a practice pack, or the drone left on after a race
    case flight
    /// Recorded by hand (Record, Save last): never cut by the rules, kept on the Mac
    case manual
    /// A free flight started on the Mac with no phone (Cockpit: Start flight to Landed). Its code is the one the Mac
    /// showed; the clip goes to the phone, which makes it a free flight with that code.
    case freeFlight(code: String, pack: RecorderClipInfo.FlightPack?, drone: String?)
}

public enum ClipEndReason: String, Sendable, Codable {
    case raceEnded, pictureLost, newCode, stopped
}

public struct PlannedClip: Equatable, Sendable {
    public var kind: ClipKind
    public var start: Double
    public var end: Double
    public var endReason: ClipEndReason
    /// Sync code reads, frame times on `RecorderClock`
    public var samples: [SyncSample]

    public init(kind: ClipKind, start: Double, end: Double, endReason: ClipEndReason, samples: [SyncSample]) {
        self.kind = kind; self.start = start; self.end = end; self.endReason = endReason; self.samples = samples
    }

    public var duration: Double { end - start }
    public var code: String? { if case .race(let c) = kind { c } else { nil } }
    /// The race's or the Mac free flight's code: the clips that go to the phone
    public var syncCode: String? {
        switch kind { case .race(let c), .freeFlight(let c, _, _): c; case .flight, .manual: nil }
    }
}

/// Turns the feed (frames, kp_live status, code reads, the phone's "race ended") into clips: one per race code, plus
/// the footage with no code. Pure logic, fed in time order; every input returns the clips it closed.
///
/// The pilot may or may not power the drone off between races, so no rule relies on either: a race ends at the
/// first of the phone's "race ended", the picture lost (drone off), a new code, or stop.
public struct ClipPlanner {
    /// Changed on the fly by the app's settings
    public var rules: ClipRules

    struct Open {
        var kind: ClipKind
        var start: Double
        var samples: [SyncSample] = []
        /// A race clip still waiting for the picture after a weak loss
        var suspended = false
        /// Close at this time (the phone's "race ended" + tail)
        var closeAt: Double?
    }

    struct Candidate {
        var code: String
        var reads: [(t: Double, p: CodeRead)]
    }

    private(set) var open: Open?
    private var candidate: Candidate?
    private var lastPicture: Double?
    /// When the picture came back after the last loss: footage can't start before it
    private var pictureSince: Double?
    private var statusLocked = true
    private var statusTime = -Double.infinity
    private var snr: [(t: Double, db: Double)] = []
    private var lastEnd = -Double.infinity
    /// Codes the phone ended: later reads (the race screen still showing it) don't open a clip again
    private var endedCodes: Set<String> = []

    public init(rules: ClipRules = ClipRules()) { self.rules = rules }

    public var recordingCode: String? { if case .race(let c) = open?.kind { return c }; return nil }
    public var isRecording: Bool { open != nil }
    /// Code reads in the race clip being recorded
    public var recordingReads: Int { recordingCode == nil ? 0 : open?.samples.count ?? 0 }

    // MARK: inputs

    /// A decoded frame arrived.
    public mutating func frame(at t: Double) -> [PlannedClip] {
        let out = timeouts(at: t)
        // a frame is picture unless the latest status (1 Hz) says unlocked; a stale status doesn't hold back a relock
        guard statusLocked || t - statusTime > 1.5 else { return out }
        if lastPicture == nil || t - lastPicture! > rules.lostTimeout || pictureSince == nil { pictureSince = t }
        lastPicture = t
        if open?.suspended == true { open!.suspended = false }
        if open == nil { open = Open(kind: .flight, start: t) }
        return out
    }

    /// kp_live's status line (once a second).
    public mutating func status(at t: Double, locked: Bool, snr db: Double?) -> [PlannedClip] {
        statusLocked = locked
        statusTime = t
        if let db, locked {
            snr.append((t, db))
            snr.removeAll { $0.t < t - 30 }
        }
        return timeouts(at: t)
    }

    /// A sync code read in the frame at `t`.
    public mutating func code(at t: Double, _ p: CodeRead) -> [PlannedClip] {
        var out = timeouts(at: t)
        guard rules.racesByCode else { return out }
        if case .race(let c) = open?.kind, c == p.code {
            open!.samples.append(.init(time: t, p))
            return out
        }
        guard !endedCodes.contains(p.code) else { return out }
        if var c = candidate, c.code == p.code, let first = c.reads.first, t - first.t <= rules.confirmWindow,
           abs((t - first.t) - (p.time - first.p.time)) <= 1 {
            c.reads.append((t, p))
            candidate = c
        } else {
            candidate = Candidate(code: p.code, reads: [(t, p)])
        }
        guard let c = candidate, c.reads.count >= rules.confirmReads else { return out }
        candidate = nil
        let first = c.reads[0].t
        let start = max(first - rules.preRoll, lastEnd, pictureSince ?? first)
        out += close(at: start, .newCode)
        open = Open(kind: .race(code: c.code), start: start, samples: c.reads.map { .init(time: $0.t, $0.p) })
        return out
    }

    /// The phone says the race with `code` ended (Stop on the phone or the watch).
    public mutating func raceEnded(at t: Double, code: String) -> [PlannedClip] {
        endedCodes.insert(code)
        if candidate?.code == code { candidate = nil }
        guard case .race(let c) = open?.kind, c == code else { return timeouts(at: t) }
        if open!.suspended { return close(at: lastPicture ?? t, .raceEnded) }
        open!.closeAt = t + rules.endedTail
        return timeouts(at: t)
    }

    /// Call regularly (every second) when no frame or status arrives, e.g. while the helper restarts.
    public mutating func tick(at t: Double) -> [PlannedClip] { timeouts(at: t) }

    public mutating func stop(at t: Double) -> [PlannedClip] {
        var out = timeouts(at: t)
        out += close(at: min(t, lastPicture ?? t), .stopped)
        return out
    }

    // MARK: rules

    private mutating func timeouts(at t: Double) -> [PlannedClip] {
        guard let o = open else { return [] }
        if let at = o.closeAt, t >= at { return close(at: min(at, max(lastPicture ?? at, o.start)), .raceEnded) }
        guard let last = lastPicture else { return [] }
        let gap = t - last
        guard gap > rules.lostTimeout else { return [] }
        if case .race = o.kind, gap <= rules.dropoutTimeout, weakBefore(last) {
            open!.suspended = true
            return []
        }
        return close(at: last, .pictureLost)
    }

    private func weakBefore(_ t: Double) -> Bool {
        let w = snr.filter { $0.t >= t - rules.weakWindow && $0.t <= t + 1 }
        guard !w.isEmpty else { return false }
        return w.map(\.db).reduce(0, +) / Double(w.count) < rules.weakSNR
    }

    private mutating func close(at t: Double, _ reason: ClipEndReason) -> [PlannedClip] {
        guard let o = open else { return [] }
        open = nil
        let end = max(t, o.start)
        lastEnd = max(lastEnd, end)
        let clip = PlannedClip(kind: o.kind, start: o.start, end: end, endReason: reason, samples: o.samples)
        if case .flight = o.kind, clip.duration < rules.minFlight || !rules.keepFlights { return [] }
        return [clip]
    }
}
