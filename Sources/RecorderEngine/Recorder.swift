import CoreImage
import Foundation
import RecorderCore

/// The session: takes the frames of its `FeedSource` (the dongle or the goggles), records segments, reads the sync code
/// about 15 times a second and exports one clip per race code as the clip rules close them. Everything runs on `q`,
/// except the sync code reads.
public final class Recorder: @unchecked Sendable {
    public let o: RecorderOptions
    let q: DispatchQueue
    /// Each line of the log (also written to `recorder.log`). Called on the Recorder's queue.
    public var onLog: (String) -> Void = { print($0) }
    /// Once a second. Called on the Recorder's queue.
    public var onSnapshot: (RecorderSnapshot) -> Void = { _ in }
    /// The session ended (after `stop`): every clip exported, downloads in progress done.
    public var onFinished: () -> Void = {}
    /// The picture for the live preview (about 30 a second from the dongle, sweep included; every frame of the goggles). Called on the Recorder's queue.
    public var onPreview: (CVPixelBuffer) -> Void = { _ in }
    /// A sync code was read in the feed (its code, e.g. the Mac's cockpit code seen through the quad's camera). Called on the Recorder's queue.
    public var onCodeRead: (String) -> Void = { _ in }
    private let readQ = DispatchQueue(label: "sync-reader", qos: .userInitiated)
    public let session: URL
    private let writer: SegmentWriter
    private let source: FeedSource
    private var planner = ClipPlanner()
    private var timer: DispatchSourceTimer?

    private var frameIndex = 0
    private var readerBusy = false
    /// The phone's reader: on real analog footage the Aztec decoder alone read none of the frames, Vision on the
    /// stretched and zoomed views two in three. Only used on `readQ`, one frame at a time.
    private let codeReader = SyncReading.Reader()
    /// When a code was last read (`readQ`): every view is tried while one is in view, the two best otherwise
    private var lastCodeReadAt = -Double.infinity
    private var lastMessage = ""
    private var pendingExports = 0
    private var stopping = false
    private var waitingForPhoneSince: Double?
    private var lastPreview = -Double.infinity
    /// Recording by hand: from when (Recorder clock, and the wall clock for the window)
    private var manual: (start: Double, date: Date)?
    /// A free flight started on the Mac (Cockpit, no phone): its code and when (Recorder clock, wall clock)
    private var freeFlight: (code: String, pack: RecorderClipInfo.FlightPack?, drone: String?, start: Double, date: Date)?
    private var clipsDone = 0
    private let log: FileHandle?
    /// Clips waiting for a phone (kept across sessions) and the link that delivers them
    public let outbox: ClipOutbox
    var server: RecorderServer?
    /// The command-line tool's own link; the app's outlives the sessions (`init(_:server:)`)
    private let ownsServer: Bool
    /// The radio plugged in as a joystick: its sticks go beside each clip (`.sticks.json`)
    public let sticks = StickReader()
    /// The cockpit phone's race and flight codes and their clocks, for the sticks of a race with no picture (`Recorder+Sticks`)
    var phoneCodes = PhoneCodeClocks()
    /// The race codes read in the picture lately: those races have a clip, their sticks go with it
    var pictured: [String] = []

    /// On stop, how long a download in progress may hold the exit
    static let stopGrace = 60.0

    /// `server`: the app's phone link, kept up between sessions (the session runs on its queue). Without one, `o.phoneLink`
    /// makes the session's own.
    public init(_ o: RecorderOptions, server: RecorderServer? = nil) throws {
        self.o = o
        q = server?.queue ?? DispatchQueue(label: "recorder")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        session = o.out.appendingPathComponent("session-" + f.string(from: Date()))
        let segments = session.appendingPathComponent("segments")
        switch o.source {
        case .dongle:
            source = DongleSource(kp: o.kp, usbmode: o.usbmode, channel: o.channel,
                                  statusLog: session.appendingPathComponent("status.jsonl"), queue: q)
        case .goggles(let host):
            source = GoggleSource(host: host, queue: q)
        case .goggleUSB:
            source = GoggleSource(queue: q)
        }
        writer = try SegmentWriter(folder: segments, segmentLength: o.segmentLength, bitrate: o.bitrate, frameRate: source.frameRate)
        let logURL = session.appendingPathComponent("recorder.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        log = try? FileHandle(forWritingTo: logURL)
        planner.rules.racesByCode = o.racesByCode
        planner.rules.keepFlights = o.keepFlights
        source.adjust(&planner.rules)
        outbox = ClipOutbox(root: o.out)
        if let server {
            self.server = server
            ownsServer = false
        } else {
            if o.phoneLink { self.server = RecorderServer(queue: q, outbox: outbox) }
            ownsServer = true
        }
    }

    public func start() {
        q.async { [self] in
            say("session folder: \(session.path)")
            source.events = FeedEvents(
                frame: { [unowned self] in frame($0, record: $1) },
                signal: { [unowned self] in handle(planner.status(at: $0, locked: $1, snr: $2)) },
                say: { [unowned self] in say($0) }, write: { [unowned self] in write($0) })
            source.start()
            if o.sticks {
                sticks.onLog = { [unowned self] m in q.async { self.say(m) } }
                sticks.start()
            }
            if let server {
                server.attach(outbox: outbox, state: { [unowned self] in linkState() },
                              onRaceEnded: { [unowned self] code in raceEnded(code, from: "the phone") },
                              onCockpit: { [unowned self] s, clock in phoneCodes.cockpit(s, at: RecorderClock.now(), clock: clock) },
                              log: { [unowned self] in say($0) })
                if ownsServer { server.start() }
                if !outbox.waiting.isEmpty { say("\(outbox.waiting.count) clip(s) from earlier sessions waiting for the phone") }
            }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [unowned self] in tick() }
            t.resume()
            timer = t
        }
    }

    // MARK: frames

    private func frame(_ f: FeedFrame, record: Bool) {
        guard record, !stopping else { preview(f, nil); return }
        handle(planner.frame(at: f.time))
        let pb: CVPixelBuffer?
        do {
            pb = switch f.pixels {
            case .dongle(let kp): try writer.append(kp)
            case .goggles(let buffer): try writer.append(buffer, time: f.time)
            }
        } catch {
            say("encoder error: \(error), new segment")
            writer.roll()
            return
        }
        preview(f, pb)
        frameIndex += 1
        // ~15 reads/s: enough to see each quarter-second tick change
        guard frameIndex % source.readEvery == 0, !readerBusy, let pb else { return }
        readerBusy = true
        let t = f.time
        readQ.async { [weak self] in
            guard let self else { return }
            let tries = t - self.lastCodeReadAt < 3 ? SyncReading.Reader.viewCount : 2
            let reads = SyncReading.read(CIImage(cvPixelBuffer: pb), with: self.codeReader, tries: tries)
            if !reads.isEmpty { self.lastCodeReadAt = t }
            self.q.async {
                self.readerBusy = false
                for r in reads where !self.stopping {
                    self.onCodeRead(r.code)
                    // the Mac's own free flight code, filmed off its screen: not a race
                    if r.code == self.freeFlight?.code { continue }
                    let wasRecording = self.planner.recordingCode
                    self.handle(self.planner.code(at: t, r))
                    if self.planner.recordingCode != wasRecording, let c = self.planner.recordingCode {
                        self.say("race \(c): recording")
                        self.pictured = Array((self.pictured + [c]).suffix(20))
                    }
                }
            }
        }
    }

    /// The writer's buffer when it has one, else a copy: the preview runs while sweeping too.
    private func preview(_ f: FeedFrame, _ pb: CVPixelBuffer?) {
        guard f.time - lastPreview >= 1 / (source.previewRate + 1) else { return }
        lastPreview = f.time
        if let pb { onPreview(pb); return }
        guard case .dongle(let f) = f.pixels else {
            if case .goggles(let buffer) = f.pixels { onPreview(buffer) }
            return
        }
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, f.width, f.height, kCVPixelFormatType_32BGRA, attrs, &out) == kCVReturnSuccess,
              let out else { return }
        SegmentWriter.fill(out, rgb0: f.rgb0, width: f.width, height: f.height)
        onPreview(out)
    }

    private func tick() {
        let now = RecorderClock.now()
        if !stopping { handle(planner.tick(at: now)) }
        if !stopping { source.tick(now, recording: planner.isRecording) }
        server?.stateChanged()
        onSnapshot(snapshot(now))
    }

    private func snapshot(_ now: Double) -> RecorderSnapshot {
        var s = RecorderSnapshot()
        source.fill(&s, now: now)
        s.recording = isRecordingClip
        s.code = planner.recordingCode
        s.clips = clipsDone
        s.waiting = outbox.waiting.count
        s.phones = server?.phones ?? []
        s.dropped += writer.dropped
        s.stopping = stopping
        s.manualSince = manual?.date
        s.freeFlight = freeFlight.map { .init(code: $0.code, since: $0.date, pack: $0.pack?.number, drone: $0.drone) }
        s.codeReads = planner.recordingReads
        s.lastMessage = lastMessage
        s.sticks = sticks.device
        return s
    }

    /// The goggles always show something: footage with no code is open all along there, and never kept
    private var isRecordingClip: Bool { planner.recordingCode != nil || (planner.isRecording && o.source == .dongle) }

    /// What the phone's race screen chip shows
    private func linkState() -> RecorderState {
        var s = RecorderSnapshot()
        source.fill(&s, now: RecorderClock.now())
        return RecorderState(channel: s.goggles != nil ? "Goggles" : s.channel.map(Raceband.name), sweeping: s.sweepingChannel != nil,
                             locked: s.locked, snr: s.snr?.rounded(), recording: isRecordingClip, code: planner.recordingCode,
                             waiting: outbox.waiting.count)
    }

    // MARK: clips

    public func raceEnded(_ code: String, from source: String = "stdin") {
        q.async { [self] in
            say("race \(code) ended (from \(source))")
            handle(planner.raceEnded(at: RecorderClock.now(), code: code))
            sticksAlone(ended: code, tail: planner.rules.endedTail, preRoll: planner.rules.preRoll)
        }
    }

    /// A raceband frequency, or nil to sweep again.
    public func setChannel(_ mhz: Int?) {
        q.async { [self] in
            source.setChannel(mhz)
        }
    }

    /// The app's recording settings, changed while running.
    public func setRules(racesByCode: Bool, keepFlights: Bool) {
        q.async { [self] in
            planner.rules.racesByCode = racesByCode
            planner.rules.keepFlights = keepFlights
            source.adjust(&planner.rules)
        }
    }

    // MARK: by hand

    /// Record: a clip from now until `stopManual`, whatever the rules do meanwhile.
    public func startManual() {
        q.async { [self] in
            guard manual == nil, !stopping else { return }
            manual = (RecorderClock.now(), Date())
            say("recording by hand")
        }
    }

    public func stopManual() {
        q.async { [self] in
            guard let m = manual else { return }
            manual = nil
            export(PlannedClip(kind: .manual, start: m.start, end: RecorderClock.now(), endReason: .stopped, samples: []))
        }
    }

    // MARK: free flight on the Mac

    /// Start flight with no phone: a clip from now until `landFreeFlight`, with its sticks, for the phone to make a free
    /// flight with `code` (the code the Mac shows meanwhile).
    public func startFreeFlight(code: String, pack: RecorderClipInfo.FlightPack?, drone: String?) {
        q.async { [self] in
            guard freeFlight == nil, !stopping else { return }
            freeFlight = (code, pack, drone, RecorderClock.now(), Date())
            say("free flight \(code): recording")
        }
    }

    /// Landed: the flight's clip goes to the phone.
    public func landFreeFlight() {
        q.async { [self] in
            guard let f = freeFlight else { return }
            freeFlight = nil
            say("free flight \(f.code): landed")
            export(PlannedClip(kind: .freeFlight(code: f.code, pack: f.pack, drone: f.drone), start: f.start, end: RecorderClock.now(), endReason: .stopped, samples: []))
        }
    }

    /// A clip with no code sent to the phone as a free flight (the Clips' Send as a free flight): announced like one
    /// flown from the cockpit. `done` gets false when it couldn't be (on the Recorder's queue).
    public func sendAsFreeFlight(_ id: String, pack: RecorderClipInfo.FlightPack?, drone: String?, done: @escaping (Bool) -> Void = { _ in }) {
        q.async { [self] in
            guard let url = ClipCatalog.file(id, root: o.out),
                  let info = try? ClipCatalog.makeFreeFlight(url, code: CockpitCode.newCode(), pack: pack, drone: drone) else { done(false); return }
            outbox.add(info, file: url)
            server?.announce(info)
            say("\(id): sent to the phone as free flight \(info.code ?? "")")
            done(true)
        }
    }

    /// Didn't take off: nothing is kept.
    public func cancelFreeFlight() {
        q.async { [self] in
            guard let f = freeFlight else { return }
            freeFlight = nil
            say("free flight \(f.code): cancelled")
        }
    }

    /// Save last: the footage of the last `seconds` as a clip (the session is recorded all along).
    public func saveLast(_ seconds: Double) {
        q.async { [self] in
            guard !stopping else { return }
            let now = RecorderClock.now()
            say("saving the last \(Int(seconds)) s")
            export(PlannedClip(kind: .manual, start: now - seconds, end: now, endReason: .stopped, samples: []))
        }
    }

    /// Send to phone again: the clip is announced until a phone takes it again.
    public func resend(_ id: String) {
        q.async { [self] in
            guard let info = outbox.resend(id) else { return }
            server?.announce(info)
        }
    }

    /// The app deleted these clips.
    public func forget(_ ids: Set<String>) { q.async { [self] in outbox.forget(ids) } }

    private func handle(_ clips: [PlannedClip]) {
        for clip in clips { export(clip) }
    }

    private func export(_ clip: PlannedClip) {
        writer.roll()
        let segs = writer.segments(from: clip.start, to: clip.end)
        guard !segs.isEmpty else {
            say("no footage between \(Int(clip.start)) and \(Int(clip.end)) s, no clip")
            // a free flight flown from the Mac with no picture: its sticks still go to the phone
            if case .freeFlight(let code, let pack, let drone) = clip.kind {
                exportSticks(code: code, origin: clip.start, from: clip.start, to: clip.end, freeFlight: (pack, drone))
            }
            return
        }
        pendingExports += 1
        let start = date(ClipExporter.origin(clip, segments: segs))
        let name = ClipExporter.fileName(clip, startDate: start)
        let url = session.appendingPathComponent(name + ".mov")
        let sidecarURL = session.appendingPathComponent(name + ".json")
        let sidecar = ClipExporter.sidecar(clip, segments: segs, startDate: start, channelMHz: source.channel,
                                            frameDuration: 1 / source.frameRate)
        let origin = ClipExporter.origin(clip, segments: segs)
        let stickSamples = sticks.slice(from: origin, to: clip.end)
        let stickSidecar = !stickSamples.isEmpty
            ? StickSidecar(stickSamples, origin: origin, device: sticks.device, rates: sticks.rates(from: origin, to: clip.end)) : nil
        let folder = writer.folder
        say("\(name): \(String(format: "%.0f", clip.duration)) s, ended by \(clip.endReason.rawValue), exporting")
        writer.roll { [weak self] in
            Task {
                var message: String
                var ready: RecorderClipInfo?
                do {
                    try await ClipExporter.export(clip, segments: segs, folder: folder, to: url)
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
                    try enc.encode(sidecar).write(to: sidecarURL)
                    if let stickSidecar { try JSONEncoder().encode(stickSidecar).write(to: StickSidecar.url(beside: url)) }
                    let a = sidecar.alignment.map { String(format: ", race start at %.2f s (±%.2f)", $0.origin, $0.precision / 2) } ?? ""
                    message = "saved \(url.lastPathComponent)\(a)"
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                    let sticksSize = (try? FileManager.default.attributesOfItem(atPath: StickSidecar.url(beside: url).path)[.size] as? NSNumber)?.int64Value
                    ready = ClipOutbox.info(id: name, sidecar: sidecar, size: size, sticks: stickSidecar == nil ? nil : sticksSize)
                } catch {
                    message = "export of \(name) failed: \(error)"
                }
                self?.q.async {
                    guard let self else { return }
                    self.say(message)
                    // a race clip (or a Mac free flight's) waits for its phone; the others stay on the Mac
                    if let ready, clip.syncCode != nil {
                        self.outbox.add(ready, file: url)
                        self.server?.announce(ready)
                    }
                    self.clipsDone += 1
                    self.pendingExports -= 1
                    self.finishIfDone()
                }
            }
        }
    }

    /// Recorder clock → wall clock
    func date(_ t: Double) -> Date { Date(timeIntervalSinceNow: t - RecorderClock.now()) }

    public func stop() {
        q.async { [self] in
            guard !stopping else { return }
            stopping = true
            say("stopping")
            let now = RecorderClock.now()
            handle(planner.stop(at: now))
            if let m = manual {
                manual = nil
                export(PlannedClip(kind: .manual, start: m.start, end: now, endReason: .stopped, samples: []))
            }
            if let f = freeFlight {
                freeFlight = nil
                export(PlannedClip(kind: .freeFlight(code: f.code, pack: f.pack, drone: f.drone), start: f.start, end: now, endReason: .stopped, samples: []))
            }
            source.stop()
            writer.roll { [weak self] in self?.q.async { self?.finishIfDone() } }
            // after the exports above took their sticks
            q.async { [self] in sticks.stop() }
        }
    }

    private func finishIfDone() {
        guard stopping, pendingExports == 0 else { return }
        // a phone downloading the last clip gets the time to finish (the clip would wait for the next session otherwise)
        if let server, !server.phones.isEmpty {
            let now = RecorderClock.now()
            let since = waitingForPhoneSince ?? now
            if waitingForPhoneSince == nil { waitingForPhoneSince = now; say("giving the phone time to download") }
            // 3 s for the phone to ask for the clip just announced, then as long as a download runs (up to the grace)
            if (now - since < 3 || server.busy) && now - since < Self.stopGrace {
                q.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.finishIfDone() }
                return
            }
        }
        say("done: \(clipsDone) clip(s) in \(session.path)")
        try? log?.close()
        timer?.cancel()
        if !ownsServer { server?.detach() }
        onFinished()
    }

    // MARK: output

    func say(_ s: String) { lastMessage = s; onLog(s); write(s) }

    private func write(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        log?.write(Data("\(f.string(from: Date())) \(s)\n".utf8))
    }
}
