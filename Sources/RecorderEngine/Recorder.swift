import CoreImage
import Foundation
import RecorderCore

/// The session: owns kp_live, sweeps the raceband, records segments, reads the sync code on every 4th frame and
/// exports one clip per race code as the clip rules close them. Everything runs on `q`, except the sync code reads.
public final class Recorder: @unchecked Sendable {
    public let o: RecorderOptions
    let q: DispatchQueue
    /// Each line of the log (also written to `recorder.log`). Called on the Recorder's queue.
    public var onLog: (String) -> Void = { print($0) }
    /// Once a second. Called on the Recorder's queue.
    public var onSnapshot: (RecorderSnapshot) -> Void = { _ in }
    /// The session ended (after `stop`): every clip exported, downloads in progress done.
    public var onFinished: () -> Void = {}
    /// The picture for the live preview (BGRA, about 30 a second, sweep included). Called on the Recorder's queue.
    public var onPreview: (CVPixelBuffer) -> Void = { _ in }
    /// A sync code was read in the feed (its code, e.g. the Mac's cockpit code seen through the quad's camera). Called on the Recorder's queue.
    public var onCodeRead: (String) -> Void = { _ in }
    private let readQ = DispatchQueue(label: "sync-reader", qos: .userInitiated)
    public let session: URL
    private let writer: SegmentWriter
    private let helper: KpHelper
    private var planner = ClipPlanner()
    private var timer: DispatchSourceTimer?

    private(set) var channel: Int?
    /// Set by hand (`--channel`, the menu); nil sweeps
    private var fixedChannel: Int?
    private struct Sweep { var i = 0; var stepEnds = Double.infinity; var best: (mhz: Int, snr: Double)?; var snr: [Double] = [] }
    private var sweep: Sweep?
    private var frameIndex = 0
    private var readerBusy = false
    /// The phone's reader: on real analog footage the Aztec decoder alone read none of the frames, Vision on the
    /// stretched and zoomed views two in three. Only used on `readQ`, one frame at a time.
    private let codeReader = SyncReading.Reader()
    /// When a code was last read (`readQ`): every view is tried while one is in view, the two best otherwise
    private var lastCodeReadAt = -Double.infinity
    private var lastStatus: KpStatus?
    private var lastFrameAt = RecorderClock.now()
    private var badSince: Double?
    private var adapter: (bus: Int, port: Int)?
    /// When the USB 3 switch last ran: after an unplug the dongle comes back on USB 2 and needs it again
    private var lastUSBSwitch: Double?
    /// Switches since the dongle was last seen on USB 3: the first may not take (it came back on USB 2 once)
    private var usbSwitchTries = 0
    private var lastMessage = ""
    private var switchingUSB = false
    /// Added to kp_live's frame times if its clock turns out not to be ours (it should be: both CLOCK_MONOTONIC_RAW)
    private var clockOffset: Double?
    private var pendingExports = 0
    private var stopping = false
    private var waitingForPhoneSince: Double?
    private var lastPreview = -Double.infinity
    /// Recording by hand: from when (Recorder clock, and the wall clock for the window)
    private var manual: (start: Double, date: Date)?
    /// A free flight started on the Mac (Cockpit, no phone): its code and when (Recorder clock, wall clock)
    private var freeFlight: (code: String, pack: RecorderClipInfo.FlightPack?, drone: String?, start: Double, date: Date)?
    private var clipsDone = 0
    private var lastStatusAt = -Double.infinity
    private let log: FileHandle?
    private let statusLog: URL
    /// Clips waiting for a phone (kept across sessions) and the link that delivers them
    public let outbox: ClipOutbox
    private var server: RecorderServer?
    /// The command-line tool's own link; the app's outlives the sessions (`init(_:server:)`)
    private let ownsServer: Bool
    /// The radio plugged in as a joystick: its sticks go beside each clip (`.sticks.json`)
    public let sticks = StickReader()

    /// Sweep step: kp_live retunes and the decoder locks in under a second, statuses come once a second
    static let sweepStep = 2.5
    /// No picture for this long, nothing recording: the pilot may have changed channel, sweep again
    static let resweepAfter = 120.0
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
        writer = try SegmentWriter(folder: session.appendingPathComponent("segments"), segmentLength: o.segmentLength,
                                   bitrate: o.bitrate)
        let logURL = session.appendingPathComponent("recorder.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        log = try? FileHandle(forWritingTo: logURL)
        statusLog = session.appendingPathComponent("status.jsonl")
        helper = KpHelper(executable: o.kp, queue: q)
        channel = o.channel
        fixedChannel = o.channel
        planner.rules.racesByCode = o.racesByCode
        planner.rules.keepFlights = o.keepFlights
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
            helper.onFrame = { [unowned self] in frame($0) }
            helper.onStatus = { [unowned self] in status($0, $1) }
            helper.onLog = { [unowned self] in kpLog($0) }
            helper.onExit = { [unowned self] code in
                guard !stopping, !switchingUSB else { return }
                say("kp_live exited (\(code)), restarting")
                q.asyncAfter(deadline: .now() + 2) { [self] in launch() }
            }
            launch()
            if o.sticks {
                sticks.onLog = { [unowned self] m in q.async { self.say(m) } }
                sticks.start()
            }
            if let server {
                server.attach(outbox: outbox, state: { [unowned self] in linkState() },
                              onRaceEnded: { [unowned self] code in raceEnded(code, from: "the phone") },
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

    // MARK: kp_live

    private func launch() {
        guard !stopping else { return }
        let mhz = channel ?? Raceband.mhz[0]
        do {
            try helper.start(mhz: mhz)
            badSince = nil
            if channel == nil { sweep = Sweep() }  // starts once kp_live streams
            say(channel == nil ? "kp_live started, sweeping R1–R8" : "kp_live started on \(Raceband.name(mhz))")
        } catch {
            say("can't start \(o.kp.path): \(error) (build it with receiver/build.sh)")
            q.asyncAfter(deadline: .now() + 5) { [self] in launch() }
        }
    }

    private func kpLog(_ line: String) {
        write("kp: " + line)
        if let a = KpLog.adapterLocation(line) { adapter = a }
        if KpLog.adapterInUse(line) { say("the dongle is in use by another program (kp_live, Chrome's kepyur page): close it") }
    }

    private func status(_ s: KpStatus, _ raw: String) {
        let now = RecorderClock.now()
        lastStatus = s
        lastStatusAt = now
        SegmentWriter.appendLine(Data("{\"t\":\(now),\"status\":\(raw)}".utf8), to: statusLog)
        if s.open { if s.usb3 { usbSwitchTries = 0 } else { switchToUSB3() } }
        if s.streaming { badSince = nil } else if badSince == nil { badSince = now }
        if let b = badSince, now - b > 8, !switchingUSB {
            say("stream \(s.rxState) for 8 s (\(s.rxError)), restarting kp_live")
            badSince = nil
            helper.stop()
            q.asyncAfter(deadline: .now() + 1) { [self] in launch() }
            return
        }
        if var sw = sweep {
            if sw.stepEnds == .infinity {
                guard s.streaming else { return }
                sw.stepEnds = now + Self.sweepStep
            } else if Int(s.watchHz / 1e6) == Raceband.mhz[sw.i], s.video.locked, let db = s.snrDb {
                sw.snr.append(db)
            }
            sweep = sw
            sweepStep(now)
            return
        }
        handle(planner.status(at: now, locked: s.video.locked, snr: s.snrDb))
    }

    private func sweepStep(_ now: Double) {
        guard var sw = sweep, now >= sw.stepEnds else { return }
        let mhz = Raceband.mhz[sw.i]
        if let best = sw.snr.max() {
            write("sweep: \(Raceband.name(mhz)) locked, SNR \(Int(best)) dB")
            if best > (sw.best?.snr ?? -1) { sw.best = (mhz, best) }
        }
        sw.i += 1
        sw.snr = []
        if sw.i < Raceband.mhz.count {
            sw.stepEnds = now + Self.sweepStep
            sweep = sw
            helper.retune(mhz: Raceband.mhz[sw.i])
            return
        }
        if let best = sw.best {
            sweep = nil
            channel = best.mhz
            helper.retune(mhz: best.mhz)
            say("receiving \(Raceband.name(best.mhz)) (SNR \(Int(best.snr)) dB)")
        } else {
            say("sweep: no video on R1–R8, is the drone on? sweeping again")
            sweep = Sweep(i: 0, stepEnds: now + Self.sweepStep)
            helper.retune(mhz: Raceband.mhz[0])
        }
    }

    /// After every plug-in the chip comes up in USB 2, too slow for 20 MS/s.
    private func switchToUSB3() {
        let now = RecorderClock.now()
        // again 15 s later if it didn't take, then once a minute
        guard !switchingUSB, now - (lastUSBSwitch ?? -.infinity) > (usbSwitchTries < 3 ? 15 : 60) else { return }
        lastUSBSwitch = now
        usbSwitchTries += 1
        guard let tool = o.usbmode, FileManager.default.isExecutableFile(atPath: tool.path) else {
            say("the dongle is on USB 2 and wsdr_usbmode isn't built: the stream won't hold (see README)")
            return
        }
        let a = adapter ?? (0, 1)
        say("the dongle is on USB 2, switching it to USB 3 (bus \(a.bus), port \(a.port))")
        switchingUSB = true
        helper.stop()
        q.asyncAfter(deadline: .now() + 1) { [self] in
            UsbSwitch.run(tool, bus: a.bus, port: a.port, log: { [weak self] m in self?.q.async { self?.say(m) } }) { [weak self] in
                self?.q.asyncAfter(deadline: .now() + 3) {
                    guard let self else { return }
                    self.switchingUSB = false
                    self.launch()
                }
            }
        }
    }

    // MARK: frames

    private func frame(_ f0: KpFrame) {
        var f = f0
        let now = RecorderClock.now()
        lastFrameAt = now
        if clockOffset == nil {
            // both clocks should be CLOCK_UPTIME_RAW; if not, fall back to arrival time
            clockOffset = abs(now - f.time) > 2 ? now - f.time : 0
            if clockOffset != 0 { say("kp_live's clock differs from the Mac's by \(Int(clockOffset!)) s: using arrival time") }
        }
        f.time += clockOffset ?? 0
        guard sweep == nil, !stopping else { preview(f, nil); return }
        handle(planner.frame(at: f.time))
        let pb: CVPixelBuffer?
        do { pb = try writer.append(f) } catch {
            say("encoder error: \(error), new segment")
            writer.roll()
            return
        }
        preview(f, pb)
        frameIndex += 1
        // every 4th frame (~15 reads/s at 60 fps): enough to see each quarter-second tick change
        guard frameIndex % 4 == 0, !readerBusy, let pb else { return }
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
                    if self.planner.recordingCode != wasRecording, let c = self.planner.recordingCode { self.say("race \(c): recording") }
                }
            }
        }
    }

    /// The writer's buffer when it has one, else a copy: the preview runs while sweeping too.
    private func preview(_ f: KpFrame, _ pb: CVPixelBuffer?) {
        guard f.time - lastPreview >= 1.0 / 31 else { return }
        lastPreview = f.time
        if let pb { onPreview(pb); return }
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
        if sweep != nil { sweepStep(now) }
        if fixedChannel == nil, sweep == nil, !planner.isRecording, now - lastFrameAt > Self.resweepAfter, helper.running {
            say("no picture for \(Int(Self.resweepAfter)) s, sweeping again")
            channel = nil
            sweep = Sweep(i: 0, stepEnds: now + Self.sweepStep)
            helper.retune(mhz: Raceband.mhz[0])
            lastFrameAt = now
        }
        server?.stateChanged()
        onSnapshot(snapshot(now))
    }

    private func snapshot(_ now: Double) -> RecorderSnapshot {
        var s = RecorderSnapshot()
        // a status older than 3 s: kp_live is gone or restarting
        if let st = lastStatus, now - lastStatusAt < 3, st.open {
            s.dongle = !st.usb3 || switchingUSB ? .usb2 : (st.streaming ? .ready : .missing)
            s.locked = st.video.locked && sweep == nil
            s.std = st.video.std
            s.fps = st.video.fps
            s.snr = st.snrDb
            s.restarts = st.restarts
        }
        if switchingUSB { s.dongle = .usb2 }
        s.channel = sweep == nil ? channel : nil
        s.sweepingChannel = sweep.map { Raceband.mhz[min($0.i, Raceband.mhz.count - 1)] }
        s.recording = planner.isRecording
        s.code = planner.recordingCode
        s.clips = clipsDone
        s.waiting = outbox.waiting.count
        s.phones = server?.phones ?? []
        s.dropped = writer.dropped
        s.stopping = stopping
        s.manualSince = manual?.date
        s.freeFlight = freeFlight.map { .init(code: $0.code, since: $0.date, pack: $0.pack?.number, drone: $0.drone) }
        s.codeReads = planner.recordingReads
        s.lastMessage = lastMessage
        s.sticks = sticks.device
        return s
    }

    /// What the phone's race screen chip shows
    private func linkState() -> RecorderState {
        RecorderState(channel: sweep == nil ? channel.map(Raceband.name) : nil, sweeping: sweep != nil,
                      locked: sweep == nil && lastStatus?.video.locked == true, snr: lastStatus?.snrDb.map { $0.rounded() },
                      recording: planner.isRecording, code: planner.recordingCode, waiting: outbox.waiting.count)
    }

    // MARK: clips

    public func raceEnded(_ code: String, from source: String = "stdin") {
        q.async { [self] in
            say("race \(code) ended (from \(source))")
            handle(planner.raceEnded(at: RecorderClock.now(), code: code))
        }
    }

    /// A raceband frequency, or nil to sweep again.
    public func setChannel(_ mhz: Int?) {
        q.async { [self] in
            fixedChannel = mhz
            guard let mhz else {
                channel = nil
                sweep = Sweep(i: 0, stepEnds: RecorderClock.now() + Self.sweepStep)
                helper.retune(mhz: Raceband.mhz[0])
                say("sweeping R1–R8")
                return
            }
            sweep = nil; channel = mhz
            helper.retune(mhz: mhz)
            say("receiving \(Raceband.name(mhz))")
        }
    }

    /// The app's recording settings, changed while running.
    public func setRules(racesByCode: Bool, keepFlights: Bool) {
        q.async { [self] in
            planner.rules.racesByCode = racesByCode
            planner.rules.keepFlights = keepFlights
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
        guard !segs.isEmpty else { say("no footage between \(Int(clip.start)) and \(Int(clip.end)) s, nothing saved"); return }
        pendingExports += 1
        let start = date(ClipExporter.origin(clip, segments: segs))
        let name = ClipExporter.fileName(clip, startDate: start)
        let url = session.appendingPathComponent(name + ".mov")
        let sidecarURL = session.appendingPathComponent(name + ".json")
        let sidecar = ClipExporter.sidecar(clip, segments: segs, startDate: start, channelMHz: channel)
        let origin = ClipExporter.origin(clip, segments: segs)
        let stickSamples = sticks.slice(from: origin, to: clip.end)
        let stickSidecar = !stickSamples.isEmpty ? StickSidecar(stickSamples, origin: origin, device: sticks.device) : nil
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
    private func date(_ t: Double) -> Date { Date(timeIntervalSinceNow: t - RecorderClock.now()) }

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
            helper.stop()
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
