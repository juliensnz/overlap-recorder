import Foundation
import Network

/// The phone end of the Recorder link (`RecorderProtocol`): finds a Recorder over Bonjour (peer-to-peer Wi-Fi included),
/// stays connected, downloads the clips `wants` accepts one at a time into `folder`, and sends "race ended". With a Mac
/// that speaks version 2 it also opens the cockpit's control connection: the race screen goes up it, commands come down.
/// Reconnects by itself. Everything, callbacks included, runs on `queue`.
/// Shared with the Mac's test client (`rec-client`) through a symlink: Foundation and Network only.
public final class RecorderClient: @unchecked Sendable {
    public enum Event {
        case searching
        case connected(name: String)
        case disconnected
        case state(RecorderState)
        case clipReady(RecorderClipInfo)
        case downloading(RecorderClipInfo, fraction: Double)
        /// The clip's file in `folder`, now the receiver's: it's never touched again. Its sticks, when the Mac had some,
        /// are beside it (`RecorderWire.sticksFile(beside:)`), the receiver's too. Sticks alone (`sticksOnly`): no file at
        /// that URL, the sticks beside it (none when the Mac had lost them).
        case downloaded(RecorderClipInfo, URL)
        case downloadFailed(RecorderClipInfo, String)
        /// From the Mac's cockpit, on the control connection
        case command(CockpitCommand)
        /// Version 9: the Mac's clips with no code, for the video picker (`listClips`)
        case clipList([RecorderClipInfo])
    }

    public let queue: DispatchQueue
    public let folder: URL
    public let name: String
    public var onEvent: (Event) -> Void = { _ in }
    /// Which announced clips to fetch at once. The app says no to all and decides on the main actor (`fetch`).
    public var wants: (RecorderClipInfo) -> Bool = { _ in true }
    /// Which Recorders (by Bonjour name) to connect to: all of them by default, one in a test with several Macs around
    public var acceptsService: (String) -> Bool = { _ in true }

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var ready = false
    private var framer = RecorderFramer()
    private var toFetch: [RecorderClipInfo] = []
    private var requested: RecorderClipInfo?
    private var download: (file: FileHandle, url: URL, got: Int64, reported: Double)?
    /// The clip is in, its sticks are coming: it's reported once they are
    private var sticksFor: (info: RecorderClipInfo, url: URL, data: Data)?
    private var pendingEnds: [(code: String, at: Date)] = []
    private var running = false
    private var endpoint: NWEndpoint?
    /// The Mac's hello version (0: not greeted yet). From 2 the control connection is worth opening
    private var macVersion = 0
    private var control: NWConnection?
    private var controlReady = false
    private var controlFramer = RecorderFramer()
    /// The latest race screen, sent again whenever the control connection comes up
    private var cockpitState: CockpitState?

    /// "Race ended" not delivered within this long is dropped: the Mac's other rules have closed the clip by then
    static let endKeptFor = 120.0

    public init(folder: URL, name: String, queue: DispatchQueue = DispatchQueue(label: "recorder-client")) {
        self.folder = folder; self.name = name; self.queue = queue
    }

    /// TCP for the link, both ends (the Mac's listener too). Keepalive: a peer that vanished without closing (the Mac app
    /// quit over AWDL, the phone out of range) is noticed in about 10 s instead of never, so the link searches again.
    public static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 4
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let p = NWParameters(tls: nil, tcp: tcp)
        p.includePeerToPeer = true     // AWDL: a field with no router and no hotspot
        return p
    }

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            browse()
        }
    }

    public func stop() {
        queue.async { [self] in
            running = false
            browser?.cancel(); browser = nil
            connection?.cancel()
            drop()
        }
    }

    /// Downloads an announced clip (after the ones already asked for).
    public func fetch(_ info: RecorderClipInfo) {
        queue.async { [self] in
            guard ready, requested?.id != info.id, sticksFor?.info.id != info.id, !toFetch.contains(where: { $0.id == info.id }) else { return }
            toFetch.append(info)
            next()
        }
    }

    /// The video picker: the Mac's clips with no code come back as `clipList` (a Mac older than version 9: nothing comes).
    public func listClips() {
        queue.async { [self] in
            guard ready, macVersion >= 9 else { return }
            send(.listClips)
        }
    }

    /// The phone linked the clip: the Mac can forget it.
    public func ack(_ id: String) { queue.async { [self] in send(.ack(id: id)) } }

    /// The race screen for the Mac's cockpit: sent at once when the control connection is up, else when it comes up.
    public func cockpit(_ s: CockpitState) {
        queue.async { [self] in
            guard s != cockpitState else { return }
            cockpitState = s
            sendCockpit()
        }
    }

    /// The race or free flight screen closed but the link stays up: the Mac's cockpit drops that screen (the control
    /// connection is opened again, with no screen until the next `cockpit`).
    public func leaveCockpit() {
        queue.async { [self] in
            guard cockpitState != nil else { return }
            cockpitState = nil
            control?.cancel()
        }
    }

    public func raceEnded(_ code: String) {
        queue.async { [self] in
            if ready { send(.raceEnded(code: code)) } else { pendingEnds.append((code, Date())) }
        }
    }

    // MARK: finding and connecting

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: RecorderWire.service, domain: nil), using: Self.parameters)
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.found(results) }
        b.stateUpdateHandler = { [weak self] state in
            guard let self, case .failed = state else { return }
            self.browser?.cancel(); self.browser = nil
            self.queue.asyncAfter(deadline: .now() + 3) { if self.running, self.browser == nil { self.browse() } }
        }
        browser = b
        b.start(queue: queue)
        onEvent(.searching)
    }

    private func found(_ results: Set<NWBrowser.Result>) {
        let ok = results.first { r in
            if case .service(let n, _, _, _) = r.endpoint { return acceptsService(n) }
            return true
        }
        guard running, connection == nil, let r = ok else { return }
        connect(r.endpoint)
    }

    private func connect(_ endpoint: NWEndpoint) {
        let c = NWConnection(to: endpoint, using: Self.parameters)
        connection = c
        self.endpoint = endpoint
        var label = "Recorder"
        if case .service(let n, _, _, _) = endpoint { label = n }
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c else { return }
            switch state {
            case .ready:
                self.ready = true
                self.send(.hello(role: "phone", version: RecorderWire.version, name: self.name))
                let ends = self.pendingEnds.filter { -$0.at.timeIntervalSinceNow < Self.endKeptFor }
                self.pendingEnds = []
                for e in ends { self.send(.raceEnded(code: e.code)) }
                self.onEvent(.connected(name: label))
                self.receive(c)
            case .waiting:
                // no route yet (Wi-Fi off, Mac gone): try the browser's results again shortly
                self.queue.asyncAfter(deadline: .now() + 3) { if self.connection === c, !self.ready { c.cancel() } }
            case .failed, .cancelled:
                self.drop()
                self.retry()
            default: break
            }
        }
        c.start(queue: queue)
    }

    /// A fresh search, not the old results: they may name a Recorder that quit, and the one that replaced it advertises
    /// under the same name (an app relaunched, another build), which the old browser doesn't always report.
    private func retry() {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running, self.connection == nil else { return }
            self.browser?.cancel(); self.browser = nil
            self.browse()
        }
    }

    private func drop() {
        let wasReady = ready
        if let d = download { try? d.file.close(); try? FileManager.default.removeItem(at: d.url) }
        if let r = requested { onEvent(.downloadFailed(r, "connection lost")) }
        if let s = sticksFor {
            // the clip came: it goes without its sticks (sticks alone: nothing came)
            onEvent(s.info.sticksOnly == true ? .downloadFailed(s.info, "connection lost") : .downloaded(s.info, s.url))
        }
        download = nil; requested = nil; toFetch = []; sticksFor = nil
        connection = nil; ready = false
        macVersion = 0
        dropControl()
        framer = RecorderFramer()
        if wasReady { onEvent(.disconnected) }
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self, self.connection === c else { return }
            if let data, !data.isEmpty {
                do { for e in try self.framer.push(data) { self.handle(e) } } catch { c.cancel(); return }
            }
            if complete || error != nil { c.cancel() } else { self.receive(c) }
        }
    }

    private func send(_ m: RecorderMessage) {
        guard ready, let c = connection else { return }
        c.send(content: RecorderFramer.frame(m), completion: .contentProcessed { _ in })
    }

    // MARK: messages

    private func handle(_ e: RecorderFramer.Event) {
        switch e {
        case .message(.state(let s)): onEvent(.state(s))
        case .message(.clipList(let l)): onEvent(.clipList(l))
        case .message(.clipReady(let info)):
            onEvent(.clipReady(info))
            if wants(info), requested?.id != info.id, !toFetch.contains(where: { $0.id == info.id }) { toFetch.append(info) }
            next()
        case .message(.clipData(let id, _)):
            guard let r = requested, r.id == id else { return }
            let url = folder.appendingPathComponent(id + ".mov.part")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            download = (h, url, 0, 0)
        case .bytes(let d) where sticksFor != nil:
            sticksFor?.data.append(d)
        case .bytes(let d):
            guard var dl = download, let r = requested else { return }
            dl.file.write(d)
            dl.got += Int64(d.count)
            let f = r.size > 0 ? Double(dl.got) / Double(r.size) : 0
            if f - dl.reported >= 0.05 { dl.reported = f; onEvent(.downloading(r, fraction: min(f, 1))) }
            download = dl
        case .clipEnd(let id):
            guard let dl = download, let r = requested, r.id == id else { return }
            try? dl.file.close()
            let dest = folder.appendingPathComponent(id + ".mov")
            try? FileManager.default.removeItem(at: dest)
            download = nil; requested = nil
            do { try FileManager.default.moveItem(at: dl.url, to: dest) } catch {
                onEvent(.downloadFailed(r, error.localizedDescription)); next(); return
            }
            if (r.sticks ?? 0) > 0 {
                sticksFor = (r, dest, Data())
                send(.getSticks(id: id))
            } else {
                onEvent(.downloaded(r, dest))
                next()
            }
        case .message(.sticksData(let id, _)):
            if sticksFor?.info.id == id { sticksFor?.data = Data() }
        case .sticksEnd(let id):
            guard let s = sticksFor, s.info.id == id else { return }
            sticksFor = nil
            let file = RecorderWire.sticksFile(beside: s.url)
            try? FileManager.default.removeItem(at: file)
            if !s.data.isEmpty { try? s.data.write(to: file) }
            onEvent(.downloaded(s.info, s.url))
            next()
        case .message(.clipMissing(let id)):
            guard let r = requested, r.id == id else { return }
            requested = nil
            onEvent(.downloadFailed(r, "not on the Mac any more"))
            next()
        case .message(.hello(_, let version, _)):
            macVersion = version
            if version >= 2 { openControl() }
        case .message: break      // what only the Mac receives, and cockpit messages (control connection only)
        }
    }

    private func next() {
        guard ready, requested == nil, sticksFor == nil, !toFetch.isEmpty else { return }
        let info = toFetch.removeFirst()
        if info.sticksOnly == true {
            // no clip: the sticks come straight, reported beside where the clip would be
            sticksFor = (info, folder.appendingPathComponent(info.id + ".mov"), Data())
            send(.getSticks(id: info.id))
            return
        }
        requested = info
        send(.getClip(id: info.id))
    }

    // MARK: the cockpit's control connection

    private func openControl() {
        guard running, ready, macVersion >= 2, control == nil, let endpoint else { return }
        let c = NWConnection(to: endpoint, using: Self.parameters)
        control = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.control === c else { return }
            switch state {
            case .ready:
                self.controlReady = true
                self.sendControl(.hello(role: RecorderWire.controlRole, version: RecorderWire.version, name: self.name))
                self.sendCockpit()
                self.receiveControl(c)
            case .failed, .cancelled:
                self.dropControl()
                // the clip connection still up: the control one comes back
                self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.openControl() }
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func dropControl() {
        control?.cancel()
        control = nil; controlReady = false
        controlFramer = RecorderFramer()
    }

    /// The latest screen, if the Mac knows its phase (a version 2 Mac never gets a free flight)
    private func sendCockpit() {
        guard let s = cockpitState, s.phase.since <= macVersion else { return }
        sendControl(.cockpit(s))
    }

    private func sendControl(_ m: RecorderMessage) {
        guard controlReady, let c = control else { return }
        c.send(content: RecorderFramer.frame(m), completion: .contentProcessed { _ in })
    }

    private func receiveControl(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            guard let self, self.control === c else { return }
            if let data, !data.isEmpty {
                do {
                    // the Mac greets every connection as it greets the clip one: only commands and pings matter here
                    for case .message(let m) in try self.controlFramer.push(data) {
                        switch m {
                        case .command(let cmd): self.onEvent(.command(cmd))
                        case .ping(let t0): self.sendControl(.pong(t0: t0, t1: RecorderWire.linkClock()))   // at once: the round trip is the error
                        default: break
                        }
                    }
                } catch { c.cancel(); return }
            }
            if complete || error != nil { c.cancel() } else { self.receiveControl(c) }
        }
    }
}
