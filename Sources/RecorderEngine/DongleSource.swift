import Foundation
import RecorderCore

/// The analog feed: owns kp_live (the Wi-Fi dongle as a receiver), sweeps the raceband for the drone, switches the
/// dongle to USB 3 after each plug-in and restarts the stream when it stalls.
final class DongleSource: FeedSource {
    var events = FeedEvents()
    let frameRate = 60.0
    let readEvery = 4
    let previewRate = 30.0
    private let q: DispatchQueue
    private let kp: URL
    private let usbmode: URL?
    private let statusLog: URL
    private let helper: KpHelper

    private(set) var channel: Int?
    /// Set by hand (`--channel`, the menu); nil sweeps
    private var fixedChannel: Int?
    private struct Sweep { var i = 0; var stepEnds = Double.infinity; var best: (mhz: Int, snr: Double)?; var snr: [Double] = [] }
    private var sweep: Sweep?
    private var lastStatus: KpStatus?
    private var lastStatusAt = -Double.infinity
    private var lastFrameAt = RecorderClock.now()
    private var badSince: Double?
    private var adapter: (bus: Int, port: Int)?
    /// When the USB 3 switch last ran: after an unplug the dongle comes back on USB 2 and needs it again
    private var lastUSBSwitch: Double?
    /// Switches since the dongle was last seen on USB 3: the first may not take (it came back on USB 2 once)
    private var usbSwitchTries = 0
    private var switchingUSB = false
    /// Added to kp_live's frame times if its clock turns out not to be ours (it should be: both CLOCK_MONOTONIC_RAW)
    private var clockOffset: Double?
    private var stopping = false

    /// Sweep step: kp_live retunes and the decoder locks in under a second, statuses come once a second
    static let sweepStep = 2.5
    /// No picture for this long, nothing recording: the pilot may have changed channel, sweep again
    static let resweepAfter = 120.0

    init(kp: URL, usbmode: URL?, channel: Int?, statusLog: URL, queue: DispatchQueue) {
        self.kp = kp; self.usbmode = usbmode; self.statusLog = statusLog
        self.channel = channel
        fixedChannel = channel
        q = queue
        helper = KpHelper(executable: kp, queue: queue)
    }

    func start() {
        helper.onFrame = { [unowned self] in frame($0) }
        helper.onStatus = { [unowned self] in status($0, $1) }
        helper.onLog = { [unowned self] in kpLog($0) }
        helper.onExit = { [unowned self] code in
            guard !stopping, !switchingUSB else { return }
            events.say("kp_live exited (\(code)), restarting")
            q.asyncAfter(deadline: .now() + 2) { [self] in launch() }
        }
        launch()
    }

    func stop() {
        stopping = true
        helper.stop()
    }

    func tick(_ now: Double, recording: Bool) {
        if sweep != nil { sweepStep(now) }
        if fixedChannel == nil, sweep == nil, !recording, now - lastFrameAt > Self.resweepAfter, helper.running {
            events.say("no picture for \(Int(Self.resweepAfter)) s, sweeping again")
            channel = nil
            sweep = Sweep(i: 0, stepEnds: now + Self.sweepStep)
            helper.retune(mhz: Raceband.mhz[0])
            lastFrameAt = now
        }
    }

    func setChannel(_ mhz: Int?) {
        fixedChannel = mhz
        guard let mhz else {
            channel = nil
            sweep = Sweep(i: 0, stepEnds: RecorderClock.now() + Self.sweepStep)
            helper.retune(mhz: Raceband.mhz[0])
            events.say("sweeping R1–R8")
            return
        }
        sweep = nil; channel = mhz
        helper.retune(mhz: mhz)
        events.say("receiving \(Raceband.name(mhz))")
    }

    func fill(_ s: inout RecorderSnapshot, now: Double) {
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
    }

    private func frame(_ f0: KpFrame) {
        var f = f0
        let now = RecorderClock.now()
        lastFrameAt = now
        if clockOffset == nil {
            // both clocks should be CLOCK_UPTIME_RAW; if not, fall back to arrival time
            clockOffset = abs(now - f.time) > 2 ? now - f.time : 0
            if clockOffset != 0 { events.say("kp_live's clock differs from the Mac's by \(Int(clockOffset!)) s: using arrival time") }
        }
        f.time += clockOffset ?? 0
        events.frame(FeedFrame(pixels: .dongle(f), time: f.time), sweep == nil)
    }

    // MARK: kp_live

    private func launch() {
        guard !stopping else { return }
        let mhz = channel ?? Raceband.mhz[0]
        do {
            try helper.start(mhz: mhz)
            badSince = nil
            if channel == nil { sweep = Sweep() }  // starts once kp_live streams
            events.say(channel == nil ? "kp_live started, sweeping R1–R8" : "kp_live started on \(Raceband.name(mhz))")
        } catch {
            events.say("can't start \(kp.path): \(error) (build it with receiver/build.sh)")
            q.asyncAfter(deadline: .now() + 5) { [self] in launch() }
        }
    }

    private func kpLog(_ line: String) {
        events.write("kp: " + line)
        if let a = KpLog.adapterLocation(line) { adapter = a }
        if KpLog.adapterInUse(line) { events.say("the dongle is in use by another program (kp_live, Chrome's kepyur page): close it") }
    }

    private func status(_ s: KpStatus, _ raw: String) {
        let now = RecorderClock.now()
        lastStatus = s
        lastStatusAt = now
        SegmentWriter.appendLine(Data("{\"t\":\(now),\"status\":\(raw)}".utf8), to: statusLog)
        if s.open { if s.usb3 { usbSwitchTries = 0 } else { switchToUSB3() } }
        if s.streaming { badSince = nil } else if badSince == nil { badSince = now }
        if let b = badSince, now - b > 8, !switchingUSB {
            events.say("stream \(s.rxState) for 8 s (\(s.rxError)), restarting kp_live")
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
        events.signal(now, s.video.locked, s.snrDb)
    }

    private func sweepStep(_ now: Double) {
        guard var sw = sweep, now >= sw.stepEnds else { return }
        let mhz = Raceband.mhz[sw.i]
        if let best = sw.snr.max() {
            events.write("sweep: \(Raceband.name(mhz)) locked, SNR \(Int(best)) dB")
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
            events.say("receiving \(Raceband.name(best.mhz)) (SNR \(Int(best.snr)) dB)")
        } else {
            events.say("sweep: no video on R1–R8, is the drone on? sweeping again")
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
        guard let tool = usbmode, FileManager.default.isExecutableFile(atPath: tool.path) else {
            events.say("the dongle is on USB 2 and wsdr_usbmode isn't built: the stream won't hold (see README)")
            return
        }
        let a = adapter ?? (0, 1)
        events.say("the dongle is on USB 2, switching it to USB 3 (bus \(a.bus), port \(a.port))")
        switchingUSB = true
        helper.stop()
        q.asyncAfter(deadline: .now() + 1) { [self] in
            UsbSwitch.run(tool, bus: a.bus, port: a.port, log: { [weak self] m in self?.q.async { self?.events.say(m) } }) { [weak self] in
                self?.q.asyncAfter(deadline: .now() + 3) {
                    guard let self else { return }
                    self.switchingUSB = false
                    self.launch()
                }
            }
        }
    }
}
