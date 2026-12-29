import CastCore
import CoreVideo
import Foundation
import RecorderCore

/// The goggles' own picture, over Wi-Fi or USB: DJI Goggles 3 with tinkerglass' Screen Cast mod serve their H.264
/// liveview (the whole goggles screen, 1080p, 30 to 45 fps), over TCP on the Network mod's link or on the cable
/// (`GoggleUSBTransport`). Finds them, keeps the session up and decodes the frames.
/// The bridge has one viewer at a time: the phone's own goggle recording and the web app's panel take its place.
final class GoggleSource: FeedSource, @unchecked Sendable {
    var events = FeedEvents()
    /// The bridge announces 60; measured: a steady 45 over USB (Dec 28 2026), 30 over Wi-Fi with no drone (Dec 17)
    let frameRate = 45.0
    let readEvery = 3
    let previewRate = 60.0
    let channel: Int? = nil

    /// Nothing received for this long: the link is dead, whatever TCP says
    static let silence = 8.0
    /// The same while connecting over USB: the goggles start the bridge first, its own timeouts end that
    static let usbPatience = 40.0
    static let retryAfter = 2.0
    /// Decoded frames waiting for the Recorder's queue: past this they're dropped, each holds 3 MB
    static let maxPending = 15

    private let q: DispatchQueue
    /// The session's queue: reading and decoding stay off the Recorder's
    private let castQ = DispatchQueue(label: "goggle-source", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let fixed: (host: String, port: UInt16)?
    /// Makes the USB connection; nil over Wi-Fi
    private let usb: (() -> CastTransport)?

    // on `q`
    private var client: CastClient?
    private var info = RecorderSnapshot.Goggles()
    /// Counts the attempts: what an earlier one still sends is ignored
    private var attempt = 0
    private var stopped = false
    private var lastHeard = RecorderClock.now()
    private var lastFrameAt = -Double.infinity
    private var period = (since: RecorderClock.now(), frames: 0, bytes: 0)
    private var fps = 0.0
    private var saidLooking = false

    private let lock = NSLock()
    private var pending = 0
    private var dropped = 0

    init(host: String?, queue: DispatchQueue) {
        q = queue
        fixed = host.map(Self.parse)
        usb = nil
        info.host = fixed?.host
    }

    /// Over the cable; the tests bring their own goggles
    init(queue: DispatchQueue, usb: @escaping () -> CastTransport = { GoggleUSBTransport() }) {
        q = queue
        fixed = nil
        self.usb = usb
        info.usb = true
    }

    /// "192.168.4.1" or "192.168.4.1:47800"
    static func parse(_ s: String) -> (host: String, port: UInt16) {
        let p = s.split(separator: ":").map(String.init)
        if p.count == 2, let port = UInt16(p[1]) { return (p[0], port) }
        return (s, 47800)
    }

    // MARK: FeedSource

    func start() { look() }

    func stop() {
        stopped = true
        attempt += 1
        client?.stop()
        client = nil
    }

    func tick(_ now: Double, recording: Bool) {
        let dt = now - period.since
        if dt > 0 {
            fps = Double(period.frames) / dt
            info.mbps = Double(period.bytes) * 8 / 1e6 / dt
        }
        period = (now, 0, 0)
        let limit = usb != nil && info.link != .live ? Self.usbPatience : Self.silence
        if client != nil, now - lastHeard > limit { lost("nothing received for \(Int(limit)) s") }
    }

    func fill(_ s: inout RecorderSnapshot, now: Double) {
        s.goggles = info
        s.locked = info.link == .live && now - lastFrameAt < 2
        s.fps = fps
        s.dropped += lock.withLock { dropped }
    }

    func adjust(_ rules: inout ClipRules) {
        // the goggles always show something (their menus, a drone that is off): with no code there is no flight to find
        rules.keepFlights = false
        // and no picture means the link dropped, not that the quad is off: a race waits for it to come back
        rules.lostTimeout = rules.dropoutTimeout
    }

    // MARK: the session

    private func look() {
        guard !stopped else { return }
        attempt += 1
        if let usb { connect(usb()); return }
        if let fixed { connect(fixed.host, fixed.port); return }
        info.link = .looking
        if !saidLooking { saidLooking = true; events.say("looking for the goggles (Screen Cast)") }
        let n = attempt, known = info.host
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hit = CastDiscovery.find(also: known.map { [$0] } ?? [])
            self?.q.async {
                guard let self, n == self.attempt else { return }
                if let hit { self.connect(hit.0, hit.1) } else { self.retry() }
            }
        }
    }

    private func retry() {
        let n = attempt
        q.asyncAfter(deadline: .now() + Self.retryAfter) { [weak self] in
            guard let self, n == self.attempt else { return }
            self.look()
        }
    }

    private func connect(_ host: String, _ port: UInt16) {
        info.host = host
        connect(CastTCP(host: host, port: port))
    }

    private func connect(_ transport: CastTransport) {
        // over USB there may be no goggles at all: still looking until the picture comes
        info.link = usb != nil ? .looking : .connecting
        lastHeard = RecorderClock.now()
        let n = attempt
        let c = CastClient(transport: transport, queue: castQ)
        let decoder = GoggleDecoder()
        var clock = GoggleClock()
        // on castQ
        c.onEvent = { [weak self] e in
            guard let self else { return }
            switch e {
            case .connected, .stat: self.heard(n)
            case .info(let i): self.q.async { self.opened(i, n) }
            case .pong(let k):
                if let o = k.offsetUs { clock.pong(offsetUs: o) }
                self.heard(n)
            case .frame(let pts, _, let data, _):
                // every unit is decoded, wanted or not: the next ones need it
                let failures = decoder.failures
                let pb = decoder.decode(data, ptsUs: pts)
                if decoder.failures > failures { self.q.async { self.events.write("goggles: a frame didn't decode, waiting for the next key frame") } }
                let gap = RecorderClock.now() - Double(LocalClock.nowUs()) / 1e6
                self.deliver(pb, clock.time(ptsUs: pts, sleepGap: gap), data.count, n)
            case .ended(let why): self.q.async { if n == self.attempt { self.lost(why) } }
            }
        }
        client = c
        c.start()
    }

    private func heard(_ n: Int) {
        q.async { if n == self.attempt { self.lastHeard = RecorderClock.now() } }
    }

    private func opened(_ i: CastWire.Info, _ n: Int) {
        guard n == attempt else { return }
        lastHeard = RecorderClock.now()
        info.width = i.width; info.height = i.height
        events.say("connected to the goggles \(usb != nil ? "over USB" : "at \(info.host ?? "?")"), \(i.width)×\(i.height)")
    }

    /// From `castQ`; `time` nil until the first PONG
    private func deliver(_ pb: CVPixelBuffer?, _ time: Double?, _ bytes: Int, _ n: Int) {
        let full = lock.withLock {
            if pending >= Self.maxPending { dropped += 1; return true }
            pending += 1
            return false
        }
        if full { return }
        q.async { [self] in
            lock.withLock { pending -= 1 }
            guard n == attempt else { return }
            let now = RecorderClock.now()
            lastHeard = now
            period.bytes += bytes
            guard let pb, let time else { return }
            period.frames += 1
            lastFrameAt = now
            if info.link != .live {
                info.link = .live
                info.problem = nil
                info.width = CVPixelBufferGetWidth(pb); info.height = CVPixelBufferGetHeight(pb)
                events.say("receiving the goggles' picture")
            }
            events.frame(FeedFrame(pixels: .goggles(pb), time: time), true)
        }
    }

    private func lost(_ why: String) {
        guard !stopped else { return }
        attempt += 1
        client?.onEvent = { _ in }
        client?.stop()
        client = nil
        // the same reason every 2 s while they're away: once is enough
        if info.problem != why { events.say("goggles: \(why), trying again") }
        info.problem = why
        info.link = .looking
        retry()
    }
}
