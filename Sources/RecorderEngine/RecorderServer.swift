import Foundation
import Network
import RecorderCore

/// The Mac's end of the phone link (`RecorderProtocol`): a Bonjour service, reachable over peer-to-peer Wi-Fi
/// (AWDL) as well as a shared network. While a Recorder session runs (`attach`) it announces every waiting clip to each
/// phone, streams the ones asked for, marks them delivered on ack, passes "race ended" on. The app keeps it up between
/// sessions too, for the cockpit: a phone's control connection (hello role `phone-control`) sends the race screen
/// (`onCockpit`) and takes the commands (`send(_:)`), never behind a clip. Everything runs on `queue`, the Recorders' too.
public final class RecorderServer: @unchecked Sendable {
    public let queue: DispatchQueue
    /// The running session's clips; nil between sessions (nothing is announced, a clip asked for is missing)
    private(set) var outbox: ClipOutbox?
    var state: () -> RecorderState = RecorderServer.off
    var onRaceEnded: (String) -> Void = { _ in }
    /// The running session's view of the cockpit phone's race screen, with the clock estimate at hand (the sticks of a race
    /// it has no picture of)
    var onSessionCockpit: (CockpitState, ClockSync.Estimate?) -> Void = { _, _ in }
    var log: (String) -> Void = { _ in }
    /// The latest race screen of the phone on the control connection, with its name; nil once it left. Called on `queue`.
    public var onCockpit: (CockpitState?, String?) -> Void = { _, _ in }
    /// The cockpit phone's clock against this Mac's (`RecorderWire.linkClock`), after every pong; nil once it left or
    /// with a phone older than version 4. Called on `queue`.
    public var onClock: (ClockSync.Estimate?) -> Void = { _ in }
    /// The app's log, when no session lends its own
    public var baseLog: (String) -> Void = { _ in } { didSet { if outbox == nil { log = baseLog } } }

    /// The Bonjour name (default: the Mac's name)
    public var serviceName: String?

    static let off: () -> RecorderState = { RecorderState(channel: nil, sweeping: false, locked: false, snr: nil, recording: false, code: nil, waiting: 0) }

    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var lastState: RecorderState?
    private var lastStateSent = 0.0

    static let chunk = 256 * 1024

    init(queue: DispatchQueue, outbox: ClipOutbox?) {
        self.queue = queue; self.outbox = outbox
    }

    /// For the app: up between sessions, a session attaches to it.
    public convenience init(queue: DispatchQueue) { self.init(queue: queue, outbox: nil) }

    /// The recordings folder, for the phone's video picker between sessions too (the app's; the tool uses its outbox's)
    public var libraryRoot: URL?
    private var library: URL? { libraryRoot ?? outbox?.root }

    var phones: [String] { peers.values.filter { !$0.isControl }.compactMap(\.name) }
    /// A phone is downloading a clip
    var busy: Bool { peers.values.contains { $0.isStreaming } }
    private var clipPeers: [Peer] { peers.values.filter { $0.greeted && !$0.isControl } }
    private var controlPeer: Peer?
    /// Other phones on their race screen while one has the cockpit, oldest first: each takes over, with its latest
    /// state, once the ones before it left. Kicking the cockpit phone instead made the two reconnect in turn, and the
    /// cockpit flicker between their screens.
    private var standby: [Peer] = []
    private var clock = ClockSync()
    private var pinger: DispatchSourceTimer?
    /// Seconds between two pings to the cockpit phone
    static let pingEvery = 0.5

    /// A session starts: its clips go to the phones from now on (on `queue`).
    func attach(outbox: ClipOutbox, state: @escaping () -> RecorderState, onRaceEnded: @escaping (String) -> Void,
                onCockpit: @escaping (CockpitState, ClockSync.Estimate?) -> Void = { _, _ in }, log: @escaping (String) -> Void) {
        self.outbox = outbox; self.state = state; self.onRaceEnded = onRaceEnded; self.onSessionCockpit = onCockpit; self.log = log
        for p in clipPeers { for info in outbox.waiting where p.version >= info.since { p.send(.clipReady(info)) } }
        stateChanged(force: true)
    }

    /// The session ended (on `queue`).
    func detach() {
        outbox = nil; state = Self.off; onRaceEnded = { _ in }; onSessionCockpit = { _, _ in }; log = baseLog
        stateChanged(force: true)
    }

    /// A command from the Mac's cockpit to the phone on the control connection (on `queue`). False: no phone there, or one
    /// too old for it (it would drop the connection on a command it can't decode).
    @discardableResult public func send(_ command: CockpitCommand) -> Bool {
        guard let p = controlPeer, p.version >= command.since else { return false }
        p.send(.command(command))
        return true
    }

    public func start() {
        let p = RecorderClient.parameters      // peer to peer, keepalive: a phone gone without a word is dropped
        do {
            let l = try NWListener(using: p)
            l.service = NWListener.Service(name: serviceName ?? Host.current().localizedName ?? "OverLap Recorder", type: RecorderWire.service)
            l.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready: self.log("phone link: listening on port \(l.port?.rawValue ?? 0) (\(RecorderWire.service))")
                case .failed(let e):
                    self.log("phone link failed: \(e), again in 5 s")
                    l.cancel(); self.listener = nil
                    self.queue.asyncAfter(deadline: .now() + 5) { self.start() }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            listener = l
            l.start(queue: queue)
        } catch {
            log("phone link: can't listen (\(error))")
        }
    }

    /// A clip was cut: tell every connected phone.
    func announce(_ info: RecorderClipInfo) {
        for p in clipPeers where p.version >= info.since { p.send(.clipReady(info)) }
        stateChanged(force: true)
    }

    /// Sends the state when it changed (the SNR at most every 2 s).
    func stateChanged(force: Bool = false) {
        guard !clipPeers.isEmpty else { return }
        let s = state()
        let now = RecorderClock.now()
        guard force || s != lastState else { return }
        var quiet = s; quiet.snr = lastState?.snr
        if !force, quiet == lastState, now - lastStateSent < 2 { return }
        lastState = s; lastStateSent = now
        for p in clipPeers { p.send(.state(s)) }
    }

    private func accept(_ c: NWConnection) {
        let peer = Peer(connection: c, server: self)
        let id = ObjectIdentifier(peer)
        peers[id] = peer
        c.stateUpdateHandler = { [weak self, weak peer] s in
            guard let self, let peer else { return }
            switch s {
            case .ready:
                peer.receive()      // the phone speaks first: its hello says which connection this is
            case .failed, .cancelled:
                if let n = peer.name { self.log("phone link: \(n) left\(peer.isControl ? " (cockpit)" : "")") }
                self.peers[id] = nil
                self.standby.removeAll { $0 === peer }
                if self.controlPeer === peer { self.controlPeer = nil; self.stopPinging(); self.promoteStandby() }
            default: break
            }
        }
        c.start(queue: queue)
    }

    fileprivate func handle(_ m: RecorderMessage, from peer: Peer) {
        switch m {
        case .hello(let role, let version, let name):
            peer.name = name
            peer.version = version
            peer.greeted = true
            peer.send(.hello(role: "recorder", version: RecorderWire.version, name: Host.current().localizedName ?? "Mac"))
            if role == RecorderWire.controlRole {
                peer.isControl = true
                if let old = controlPeer, old !== peer {
                    // the same phone again (its old connection not dropped yet) takes over; another one waits its turn
                    guard old.name == name else {
                        standby.append(peer)
                        log("phone link: \(name) waits for the cockpit (\(old.name ?? "another phone") has it)")
                        return
                    }
                    old.connection.cancel()
                }
                takeCockpit(peer)
                return
            }
            peer.send(.state(state()))
            let waiting = (outbox?.waiting ?? []).filter { version >= $0.since }
            for info in waiting { peer.send(.clipReady(info)) }
            log("phone link: \(name) connected, \(waiting.count) clip(s) waiting")
        case .cockpit(let s):
            peer.lastCockpit = s
            guard peer === controlPeer else { return }
            onCockpit(s, peer.name)
            onSessionCockpit(s, clock.estimate)
        case .getClip(let id):
            // a clip waiting for a phone, else any clip of the library (the phone's video picker); sticks alone have no clip
            guard outbox?.isSticksOnly(id) != true, let url = outbox?.file(id) ?? library.flatMap({ ClipCatalog.file(id, root: $0) }) else {
                peer.send(.clipMissing(id: id)); return
            }
            peer.stream(id: id, file: url)
        case .getSticks(let id):
            // none any more: an empty file
            let sticks = outbox?.sticksFile(id) ?? library.flatMap { ClipCatalog.file(id, root: $0) }.map(StickSidecar.url(beside:))
            guard let url = sticks, FileManager.default.fileExists(atPath: url.path) else { peer.send(.sticksData(id: id, size: 0)); return }
            peer.stream(id: id, file: url, sticks: true)
        case .listClips:
            let clips = library.map { ClipCatalog.codeless(root: $0) } ?? []
            log("phone link: \(peer.name ?? "the phone") lists the clips with no code (\(clips.count))")
            peer.send(.clipList(clips))
        case .ack(let id):
            if outbox?.delivered(id) == true { log("phone link: \(id) delivered to \(peer.name ?? "the phone")") }
            stateChanged(force: true)
        case .raceEnded(let code):
            onRaceEnded(code)
        case .pong(let t0, let t1):
            guard peer === controlPeer else { return }
            clock.add(t0: t0, t1: t1, t2: RecorderWire.linkClock())
            onClock(clock.estimate)
        default: break
        }
    }

    private func takeCockpit(_ peer: Peer) {
        controlPeer = peer
        log("phone link: \(peer.name ?? "a phone") connected (cockpit)")
        stopPinging()
        if peer.version >= 4 { startPinging() }
        if let s = peer.lastCockpit { onCockpit(s, peer.name) }
    }

    /// The cockpit phone left: the next one waiting takes over, else no phone
    private func promoteStandby() {
        guard !standby.isEmpty else { onCockpit(nil, nil); return }
        takeCockpit(standby.removeFirst())
    }

    // MARK: clock sync (phase 3)

    private func startPinging() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.pingEvery, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.controlPeer?.send(.ping(t0: RecorderWire.linkClock())) }
        t.resume()
        pinger = t
    }

    private func stopPinging() {
        pinger?.cancel(); pinger = nil
        clock = ClockSync()
        onClock(nil)
    }

    fileprivate final class Peer {
        let connection: NWConnection
        weak var server: RecorderServer?
        var name: String?
        /// Its hello came: it gets announcements and states
        var greeted = false
        /// Its hello's link version
        var version = 0
        /// The cockpit's control connection: no clips, no states
        var isControl = false
        /// Its latest race screen (a phone waiting for the cockpit keeps sending them)
        var lastCockpit: CockpitState?
        private var framer = RecorderFramer()
        private var streaming = false
        var isStreaming: Bool { streaming || !queued.isEmpty }
        private var queued: [(id: String, file: URL, sticks: Bool)] = []
        /// Messages that came up while a clip streamed: the phone reads everything after `clipData` as the file's bytes
        /// until it has `size` of them, so a message sent then would land inside the clip (and shift the rest of it).
        private var held: [RecorderMessage] = []

        init(connection: NWConnection, server: RecorderServer) { self.connection = connection; self.server = server }

        func send(_ m: RecorderMessage) {
            if streaming { held.append(m) } else { write(m) }
        }

        private func write(_ m: RecorderMessage) {
            connection.send(content: RecorderFramer.frame(m), completion: .contentProcessed { _ in })
        }

        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data, !data.isEmpty {
                    do { for case .message(let m) in try self.framer.push(data) { self.server?.handle(m, from: self) } } catch {
                        self.server?.log("phone link: bad message from \(self.name ?? "a phone") (\(error)), closing")
                        self.connection.cancel(); return
                    }
                }
                if complete || error != nil { self.connection.cancel() } else { self.receive() }
            }
        }

        /// `clipData` (`sticksData` for its sticks) then the file in chunks, each sent once the previous one left (no more
        /// than one chunk in flight).
        func stream(id: String, file: URL, sticks: Bool = false) {
            guard !streaming else { queued.append((id, file, sticks)); return }
            guard let h = try? FileHandle(forReadingFrom: file),
                  let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value else {
                send(sticks ? .sticksData(id: id, size: 0) : .clipMissing(id: id)); return
            }
            streaming = true
            if sticks {
                write(.sticksData(id: id, size: size))
            } else {
                server?.log("phone link: sending \(id) (\(size / 1_000_000) MB) to \(name ?? "the phone")")
                write(.clipData(id: id, size: size))
            }
            var left = size
            func next() {
                guard left > 0, let d = try? h.read(upToCount: Int(min(Int64(RecorderServer.chunk), left))), !d.isEmpty else {
                    try? h.close()
                    streaming = false
                    if left > 0 { connection.cancel(); return }     // file shrank: the phone can't resync, start over
                    let later = held; held = []
                    for m in later { write(m) }
                    if !queued.isEmpty { let n = queued.removeFirst(); stream(id: n.id, file: n.file, sticks: n.sticks) }
                    return
                }
                left -= Int64(d.count)
                connection.send(content: d, completion: .contentProcessed { [weak self] e in
                    guard self != nil else { return }
                    if e != nil { try? h.close(); self?.streaming = false; return }
                    next()
                })
            }
            next()
        }
    }
}
