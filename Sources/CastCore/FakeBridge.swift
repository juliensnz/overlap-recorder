import Foundation
import Network

/// A stand-in for Screen Cast's bridge on the network (TCP, one viewer, H.264 liveview only), for the tests and the
/// `fake-goggles` tool: replays an Annex-B file as access units at `fps`, looping, answers PING and sends STAT a second.
/// `holes` drops frames like the real bridge does when its viewer falls behind: from a frame on, until the next IDR.
public final class FakeBridge {
    public let units: [Data]
    public let fps: Int
    public let width: Int, height: Int
    /// Every this many frames, drop up to the next IDR frame (0: never)
    public var holeEvery = 0
    public var startUs: UInt64 = 0
    public private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "fake.bridge")
    private var listener: NWListener?
    private var conn: NWConnection?
    private var timer: DispatchSourceTimer?
    private var stat: DispatchSourceTimer?
    private let requests = CastRequestReader()
    private var next = 0, seq: UInt32 = 0, made = 0
    private var dropping = false
    private var period = (made: UInt32(0), sent: UInt32(0), dropped: UInt32(0), bytes: UInt32(0), keys: UInt32(0))

    /// The access units of an Annex-B stream with one slice per picture (x264's default)
    public static func accessUnits(_ annexB: Data) -> [Data] {
        var out: [Data] = [], cur = Data()
        for nal in AnnexBUnit.split(annexB) {
            cur.append(contentsOf: [0, 0, 0, 1]); cur.append(nal)
            if [1, 5].contains(AnnexBUnit.type(nal)) { out.append(cur); cur = Data() }
        }
        return out
    }

    public init(annexB: Data, fps: Int = 30, width: Int = 0, height: Int = 0) {
        units = Self.accessUnits(annexB)
        self.fps = fps; self.width = width; self.height = height
    }

    /// Listens on `port` (0: any); returns the port once ready
    public func start(port: UInt16 = 0) throws -> UInt16 {
        let l = try NWListener(using: .tcp, on: port == 0 ? .any : .init(rawValue: port)!)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        listener = l
        _ = ready.wait(timeout: .now() + 5)
        self.port = l.port?.rawValue ?? 0
        return self.port
    }

    public func stop() {
        queue.sync { end("stopped") }
        listener?.cancel()
    }

    private func accept(_ c: NWConnection) {
        guard conn == nil else { c.cancel(); return }       // one viewer at a time
        conn = c
        c.start(queue: queue)
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self, self.conn === c else { return }
            for r in self.requests.push(data ?? Data()) { self.handle(r, c) }
            if complete || error != nil { self.end(nil); return }
            self.read(c)
        }
    }

    private func now() -> UInt64 { LocalClock.nowUs() + startUs }

    private func handle(_ r: CastWire.Outgoing, _ c: NWConnection) {
        switch r {
        case .helo(_, let nonce, _, _, _):
            c.send(content: CastWire.info(.init(nonce: nonce, width: width, height: height, fps: fps,
                                                pixfmt: CastWire.pixfmtH264)), completion: .idempotent)
            next = 0; dropping = false
            startStreaming(c)
        case .ping(let pc):
            c.send(content: CastWire.pong(pcUs: pc, deviceUs: now()), completion: .idempotent)
        case .quit:
            end("the PC left")
        }
    }

    private func startStreaming(_ c: NWConnection) {
        timer?.cancel(); stat?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(fps))
        t.setEventHandler { [weak self] in self?.tick(c) }
        t.resume()
        timer = t
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(deadline: .now() + 1, repeating: 1)
        s.setEventHandler { [weak self] in self?.sendStat(c) }
        s.resume()
        stat = s
    }

    private func tick(_ c: NWConnection) {
        guard !units.isEmpty else { return }
        let au = units[next % units.count]
        next += 1; made += 1; period.made += 1
        let key = AnnexBUnit(au).isKey
        if holeEvery > 0, made % holeEvery == 0 { dropping = true }
        if dropping && !key { period.dropped += 1; return }
        dropping = false
        c.send(content: CastWire.frame(ptsUs: now(), seq: seq, au), completion: .idempotent)
        seq &+= 1
        period.sent += 1; period.bytes &+= UInt32(au.count); if key { period.keys += 1 }
    }

    private func sendStat(_ c: NWConnection) {
        c.send(content: CastWire.stat(.init(deviceUs: now(), inFrames: period.made, sent: period.sent,
                                            dropped: period.dropped, bytes: period.bytes, keys: period.keys)),
               completion: .idempotent)
        period = (0, 0, 0, 0, 0)
    }

    private func end(_ why: String?) {
        timer?.cancel(); stat?.cancel(); timer = nil; stat = nil
        guard let c = conn else { return }
        conn = nil
        if let why {
            c.send(content: CastWire.done(why), completion: .contentProcessed { _ in c.cancel() })
        } else {
            c.cancel()
        }
    }
}
