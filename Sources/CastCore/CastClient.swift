import Foundation
import Network

/// The byte pipe to the bridge under a `CastClient`: TCP on the Network mod's link here (`CastTCP`), USB in the Mac's
/// Recorder. Callbacks come on the queue given to `open`, `onEnd` at most once and nothing after `close`.
public protocol CastTransport: AnyObject {
    func open(queue: DispatchQueue, onReady: @escaping () -> Void, onData: @escaping (Data) -> Void, onEnd: @escaping (String) -> Void)
    /// In order; `sent` once the bytes went out, or failed to
    func send(_ d: Data, sent: (() -> Void)?)
    func close()
}

/// The bridge's TCP port on the network
public final class CastTCP: CastTransport {
    private let host: String, port: UInt16
    private var conn: NWConnection?

    public init(host: String, port: UInt16) { self.host = host; self.port = port }

    public func open(queue: DispatchQueue, onReady: @escaping () -> Void, onData: @escaping (Data) -> Void, onEnd: @escaping (String) -> Void) {
        let params = NWParameters.tcp
        (params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        let c = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: params)
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self, self.conn != nil else { return }
            switch state {
            case .ready:
                onReady()
                self.receive(onData, onEnd)
            case .failed(let e): onEnd("connection failed: \(e)")
            case .waiting(let e): onEnd("cannot connect: \(e)")
            default: break
            }
        }
        c.start(queue: queue)
    }

    public func send(_ d: Data, sent: (() -> Void)?) {
        conn?.send(content: d, completion: sent.map { s in .contentProcessed { _ in s() } } ?? .idempotent)
    }

    public func close() {
        conn?.cancel()
        conn = nil
    }

    private func receive(_ onData: @escaping (Data) -> Void, _ onEnd: @escaping (String) -> Void) {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self, self.conn != nil else { return }
            if let data, !data.isEmpty { onData(data) }
            if let error { onEnd("read: \(error)"); return }
            if complete { onEnd("the goggles closed the connection"); return }
            self.receive(onData, onEnd)
        }
    }
}

/// One Screen Cast session: HELO for the H.264 liveview, a PING a second for the clock, the records as events.
/// Everything happens on `queue`.
public final class CastClient {
    public enum Event {
        case connected
        case info(CastWire.Info)
        case frame(ptsUs: UInt64, seq: UInt32, data: Data, receivedUs: UInt64)
        case pong(CastClock)
        case stat(CastWire.Stat)
        /// The bridge's DONE reason, or the connection's error; the session is over
        case ended(String)
    }

    public let queue: DispatchQueue
    public var onEvent: (Event) -> Void = { _ in }
    public private(set) var clock = CastClock()
    /// Bytes read in all, records or not
    public private(set) var bytesRead = 0
    private let nonce = CastWire.newNonce()
    private lazy var reader = CastReader(nonce: nonce)
    private let transport: CastTransport
    private var ready = false
    private var pinger: DispatchSourceTimer?
    private var ended = false

    /// `queue`: where everything happens and events come (a recorder that outlives the connection shares it)
    public init(transport: CastTransport, queue: DispatchQueue = DispatchQueue(label: "cast.client", autoreleaseFrequency: .workItem)) {
        self.transport = transport; self.queue = queue
    }

    public convenience init(host: String, port: UInt16 = 47800, queue: DispatchQueue = DispatchQueue(label: "cast.client", autoreleaseFrequency: .workItem)) {
        self.init(transport: CastTCP(host: host, port: port), queue: queue)
    }

    public func start() {
        transport.open(queue: queue, onReady: { [weak self] in
            guard let self, !self.ended else { return }
            self.ready = true
            self.onEvent(.connected)
            self.send(CastWire.helo(nonce: self.nonce))
            self.send(CastWire.ping(pcUs: LocalClock.nowUs()))
            self.startPinging()
        }, onData: { [weak self] in self?.received($0) }, onEnd: { [weak self] in self?.end($0) })
    }

    /// How long QUIT may take to go out before the connection is closed anyway
    static let quitWait = 1.0

    /// QUIT, then close once it went out. Keeps itself alive until then: the owner may let go right away.
    public func stop() {
        queue.async { [self] in
            guard !ended else { return }
            guard ready else { end("stopped"); return }
            transport.send(CastWire.quit) { [self] in queue.async { self.end("stopped") } }
            queue.asyncAfter(deadline: .now() + Self.quitWait) { self.end("stopped") }
        }
    }

    private func send(_ d: Data) { transport.send(d, sent: nil) }

    private func startPinging() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.send(CastWire.ping(pcUs: LocalClock.nowUs())) }
        t.resume()
        pinger = t
    }

    private func received(_ data: Data) {
        guard !ended else { return }
        let now = LocalClock.nowUs()
        bytesRead += data.count
        // each frame's sample buffers and writer objects are released per frame, not when the thread idles
        let failed: Error? = autoreleasepool {
            do {
                for r in try reader.push(data) { autoreleasepool { handle(r, now) } }
                return nil
            } catch { return error }
        }
        if let failed { end("bad stream: \(failed)") }
    }

    private func handle(_ r: CastWire.Incoming, _ now: UInt64) {
        switch r {
        case .info(let i): onEvent(.info(i))
        case .frame(let pts, let seq, let data): onEvent(.frame(ptsUs: pts, seq: seq, data: data, receivedUs: now))
        case .pong(let sent, let device):
            clock.sample(sentUs: sent, deviceUs: device, receivedUs: now)
            onEvent(.pong(clock))
        case .stat(let s): onEvent(.stat(s))
        case .done(let why): end(why)
        }
    }

    private func end(_ why: String) {
        guard !ended else { return }
        ended = true
        pinger?.cancel()
        transport.close()
        onEvent(.ended(why))
    }
}
