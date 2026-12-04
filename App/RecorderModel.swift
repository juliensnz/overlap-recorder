import AppKit
import Foundation
import Observation
import RecorderCore
import RecorderEngine
import ServiceManagement

/// The app's state: the receiver (one Recorder session from Start to Stop), recording by hand, the settings, the
/// housekeeping. One per app (`shared`): the window, the menu bar icon and the app delegate all use it.
@Observable
@MainActor
final class RecorderModel {
    static let shared = RecorderModel()

    enum Phase: Equatable { case idle, running, stopping }
    private(set) var phase = Phase.idle
    private(set) var snapshot = RecorderSnapshot()
    private(set) var session: URL?
    /// Why the last Start failed
    private(set) var problem: String?
    private(set) var freed: Housekeeping.Result?
    /// SNR once a second over the last minute (nil: no picture)
    private(set) var snrHistory: [Double?] = []
    private(set) var freeBytes: Int64?
    /// Bumped when clips appear, are deleted or change state: the library reloads
    private(set) var clipsVersion = 0

    /// The live picture: fed straight from the Recorder's queue
    @ObservationIgnored let preview = PreviewSink()
    /// The phone link, up while the app runs: the cockpit uses it between sessions, each session's clips go through it
    @ObservationIgnored let link = RecorderServer(queue: DispatchQueue(label: "recorder"))
    /// The phone's race screen, driven from here
    let cockpit = CockpitModel()

    /// Raceband MHz, 0 = find it (sweep)
    var channel: Int = UserDefaults.standard.integer(forKey: Keys.channel) {
        didSet { UserDefaults.standard.set(channel, forKey: Keys.channel); recorder?.setChannel(channel == 0 ? nil : channel) }
    }
    var racesByCode: Bool = UserDefaults.standard.object(forKey: Keys.racesByCode) as? Bool ?? true {
        didSet { UserDefaults.standard.set(racesByCode, forKey: Keys.racesByCode); applyRules() }
    }
    var keepFlights: Bool = UserDefaults.standard.object(forKey: Keys.keepFlights) as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepFlights, forKey: Keys.keepFlights); applyRules() }
    }
    /// How far back Save last reaches, seconds
    var saveLastSeconds: Int = UserDefaults.standard.object(forKey: Keys.saveLast) as? Int ?? 30 {
        didSet { UserDefaults.standard.set(saveLastSeconds, forKey: Keys.saveLast) }
    }
    var keepDays: Int = UserDefaults.standard.object(forKey: Keys.keepDays) as? Int ?? 14 {
        didSet { UserDefaults.standard.set(keepDays, forKey: Keys.keepDays) }
    }
    var startOnLaunch: Bool = UserDefaults.standard.object(forKey: Keys.startOnLaunch) as? Bool ?? true {
        didSet { UserDefaults.standard.set(startOnLaunch, forKey: Keys.startOnLaunch) }
    }
    /// Closing the window leaves the receiver running, with an icon in the menu bar
    var runInBackground: Bool = UserDefaults.standard.object(forKey: Keys.background) as? Bool ?? true {
        didSet { UserDefaults.standard.set(runInBackground, forKey: Keys.background) }
    }
    var out: URL = UserDefaults.standard.url(forKey: Keys.out) ?? RecorderOptions.defaultOut {
        didSet {
            UserDefaults.standard.set(out, forKey: Keys.out); clipsVersion += 1; updateFreeSpace()
            let link = link, out = out
            link.queue.async { link.libraryRoot = out }
        }
    }
    var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    var isRecordingByHand: Bool { snapshot.manualSince != nil }
    /// Record and Save last need footage
    var canRecord: Bool { phase == .running && snapshot.dongle == .ready && snapshot.sweepingChannel == nil }
    /// The receiver runs with the window closed
    var keepsRunning: Bool { runInBackground && phase != .idle }

    enum Keys {
        static let channel = "channel", keepDays = "keepDays", startOnLaunch = "startOnLaunch", out = "outputFolder"
        static let racesByCode = "racesByCode", keepFlights = "keepFlights", saveLast = "saveLastSeconds"
        static let background = "runInBackground"
    }

    @ObservationIgnored private var recorder: Recorder?
    /// The radio's sticks while the receiver runs (the window reads them 30 times a second)
    var sticks: StickReader? { recorder?.sticks }
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var housekeepingTimer: Timer?
    @ObservationIgnored private var whenFinished: [() -> Void] = []

    private init() {
        let link = link, cockpit = cockpit
        #if DEBUG
        // OVERLAP_LINK_NAME=… names this build's link, so `rec-client --mac …` finds it among other Recorders
        link.serviceName = ProcessInfo.processInfo.environment["OVERLAP_LINK_NAME"]
        #endif
        link.onCockpit = { s, name in Task { @MainActor in cockpit.update(s, phone: name) } }
        link.onClock = { e in Task { @MainActor in cockpit.updateClock(e) } }
        cockpit.sender = { c in link.queue.async { link.send(c) } }
        let out = out
        link.queue.async { link.libraryRoot = out; link.start() }
        housekeep()
        updateFreeSpace()
        housekeepingTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.housekeep() }
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-noAutoStart") { return }
        #endif
        if startOnLaunch { start() }
    }

    /// The helpers, inside the app (Contents/Helpers).
    static func helpers() -> (kp: URL, usbmode: URL?)? {
        // development: OVERLAP_KP=.build/debug/kp-fake runs the app against the fake receiver
        if let fake = ProcessInfo.processInfo.environment["OVERLAP_KP"] { return (URL(fileURLWithPath: fake), nil) }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        let kp = bundled.appendingPathComponent("kp_live")
        if FileManager.default.isExecutableFile(atPath: kp.path) { return (kp, bundled.appendingPathComponent("wsdr_usbmode")) }
        return nil
    }

    // MARK: the receiver

    func start() {
        guard phase == .idle else { return }
        problem = nil
        guard let h = Self.helpers() else {
            problem = String(localized: "The receiver helper is missing from the app. Reinstall OverLap Recorder.",
                             comment: "Live: kp_live, the program that talks to the Wi-Fi dongle, isn't inside the app")
            return
        }
        var o = RecorderOptions(kp: h.kp, usbmode: h.usbmode, out: out, channel: channel == 0 ? nil : channel)
        o.phoneLink = true
        o.racesByCode = racesByCode
        o.keepFlights = keepFlights
        let r: Recorder
        do { r = try Recorder(o, server: link) } catch {
            problem = String(localized: "Can’t write to \(out.path): \(error.localizedDescription)",
                             comment: "Live: the recordings folder can't be created (path, then the system's reason)")
            return
        }
        let sink = preview
        r.onLog = { _ in }       // recorder.log has it all
        r.onPreview = { sink.show($0) }
        r.onCodeRead = { [cockpit] code in Task { @MainActor in cockpit.codeRead(code) } }
        r.onSnapshot = { [weak self] s in Task { @MainActor in self?.update(s) } }
        r.onFinished = { [weak self] in Task { @MainActor in self?.finished() } }
        recorder = r
        session = r.session
        snapshot = RecorderSnapshot()
        snrHistory = []
        phase = .running
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Recording the analog feed")
        r.start()
    }

    func stop() {
        guard phase == .running else { return }
        phase = .stopping
        recorder?.stop()
    }

    private func update(_ s: RecorderSnapshot) {
        if s.clips != snapshot.clips || s.waiting != snapshot.waiting { clipsVersion += 1 }
        snapshot = s
        snrHistory = Array((snrHistory + [s.locked ? s.snr : nil]).suffix(60))
    }

    private func finished() {
        recorder = nil
        phase = .idle
        snapshot = RecorderSnapshot()
        preview.clear()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        clipsVersion += 1
        housekeep()
        updateFreeSpace()
        let w = whenFinished
        whenFinished = []
        w.forEach { $0() }
    }

    /// Quitting: a session stops first (its last clips are exported and offered to the phone).
    func stopThen(_ done: @escaping () -> Void) {
        guard phase != .idle else { done(); return }
        whenFinished.append(done)
        stop()
    }

    private func applyRules() { recorder?.setRules(racesByCode: racesByCode, keepFlights: keepFlights) }

    // MARK: recording by hand

    func toggleRecord() {
        guard let recorder else { return }
        if isRecordingByHand {
            recorder.stopManual()
            snapshot.manualSince = nil
        } else {
            guard canRecord else { return }
            recorder.startManual()
            snapshot.manualSince = Date()     // the next snapshot confirms it
        }
    }

    func saveLast() {
        guard canRecord else { return }
        recorder?.saveLast(Double(saveLastSeconds))
    }

    // MARK: free flight with no phone

    /// The free flight this Mac is recording (Cockpit, no phone)
    var freeFlight: RecorderSnapshot.FreeFlight? { snapshot.freeFlight }
    /// The last one landed this session: its code and air time
    private(set) var landedFlight: (code: String, airTime: Double)?

    /// The next Mac free flight's pack: picked in the phone's last pack list, or read off its label
    var flightPack: RecorderClipInfo.FlightPack?

    func pickFlightPack(_ number: Int) { flightPack = .init(number: number) }

    /// The next Mac free flight's drone (its uid on the phone), kept across launches: the drone in the bag stays. nil:
    /// the phone proposes one from the pack, as its race screen does
    var flightDrone: String? = UserDefaults.standard.string(forKey: "flightDrone") {
        didSet { UserDefaults.standard.set(flightDrone, forKey: "flightDrone") }
    }

    func droneName(_ id: String?) -> String? { id.flatMap { id in cockpit.knownDrones.first { $0.id == id }?.name } }

    /// ← / →: the next or previous pack in the phone's list
    func stepFlightPack(_ by: Int) {
        let packs = cockpit.knownPacks
        guard !packs.isEmpty else { return }
        let i = packs.firstIndex { $0.number == flightPack?.number } ?? (by > 0 ? -1 : 0)
        flightPack = .init(number: packs[((i + by) % packs.count + packs.count) % packs.count].number)
    }

    /// A label read by the Mac's camera; false when the phone's last pack list has no pack with that number
    @discardableResult
    func scannedFlightPack(_ payload: String) -> Bool {
        guard let n = CockpitPackLabel.parse(payload)?.number else { return false }
        let packs = cockpit.knownPacks
        guard packs.isEmpty || packs.contains(where: { $0.number == n }) else { return false }
        flightPack = .init(number: n, label: payload)
        return true
    }

    /// "#3 · 4S 850", or "#3" when the phone's list doesn't have it
    func packName(_ number: Int) -> String {
        guard let p = cockpit.knownPacks.first(where: { $0.number == number }) else { return "#\(number)" }
        return "#\(number) · \(p.name)"
    }

    func startFreeFlight() {
        guard let recorder, canRecord, freeFlight == nil else { return }
        let code = CockpitCode.newCode()
        // a drone the phone no longer lists (retired, deleted): the phone proposes one instead
        let drone = droneName(flightDrone) != nil ? flightDrone : nil
        recorder.startFreeFlight(code: code, pack: flightPack, drone: drone)
        snapshot.freeFlight = .init(code: code, since: Date(), pack: flightPack?.number, drone: drone)     // the next snapshot confirms it
    }

    func landFreeFlight() {
        guard let f = freeFlight else { return }
        recorder?.landFreeFlight()
        landedFlight = (f.code, Date().timeIntervalSince(f.since))
        snapshot.freeFlight = nil
        // that pack is flat: the next one in the list comes up, as the phone's rotation would
        if flightPack != nil { stepFlightPack(1) }
    }

    func cancelFreeFlight() {
        recorder?.cancelFreeFlight()
        snapshot.freeFlight = nil
    }

    // MARK: clips

    /// Send to phone again
    func resend(_ id: String) {
        if let recorder { recorder.resend(id) } else { ClipOutbox(root: out).resend(id) }
        clipsVersion += 1
    }

    /// Send as a free flight: a clip with no code goes to the phone like a free flight flown from the cockpit
    func sendAsFreeFlight(_ clip: ClipItem, pack: Int?, drone: String?) {
        let p = pack.map { RecorderClipInfo.FlightPack(number: $0) }
        let d = droneName(drone) != nil ? drone : nil
        if let recorder {
            recorder.sendAsFreeFlight(clip.id, pack: p, drone: d) { [weak self] _ in Task { @MainActor in self?.clipsVersion += 1 } }
        } else if let info = try? ClipCatalog.makeFreeFlight(clip.url, code: CockpitCode.newCode(), pack: p, drone: d) {
            // between sessions: it waits in the outbox for the next one
            ClipOutbox(root: out).add(info, file: clip.url)
            clipsVersion += 1
        }
    }

    func delete(_ clip: ClipItem) {
        try? FileManager.default.removeItem(at: clip.url)
        try? FileManager.default.removeItem(at: clip.url.deletingPathExtension().appendingPathExtension("json"))
        try? FileManager.default.removeItem(at: StickSidecar.url(beside: clip.url))
        if let recorder { recorder.forget([clip.id]) } else { ClipOutbox(root: out).forget([clip.id]) }
        clipsVersion += 1
        updateFreeSpace()
    }

    // MARK: settings and housekeeping

    func setStartsAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
            problem = error.localizedDescription
        }
    }

    /// Only between sessions: a running Recorder holds the outbox.
    func housekeep() {
        guard phase == .idle else { return }
        let r = Housekeeping.run(root: out, outbox: ClipOutbox(root: out), days: keepDays)
        if r.bytes > 0 { freed = r; clipsVersion += 1 }
    }

    func updateFreeSpace() {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let v = try? out.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeBytes = v?.volumeAvailableCapacityForImportantUsage
    }

    func openFolder() {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        NSWorkspace.shared.open(out)
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = out
        if p.runModal() == .OK, let u = p.url { out = u }
    }

    func openLicenses() {
        if let u = Bundle.main.url(forResource: "NOTICE", withExtension: "md", subdirectory: "Licenses") { NSWorkspace.shared.open(u) }
    }
}
