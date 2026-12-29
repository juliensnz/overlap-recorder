import CastCore
import Foundation

/// Screen Cast over the USB cable, as `tg screencast` does it: asks the goggles (tinkerglass' USB mode, mods running) to
/// start the bridge, then carries its byte stream. Two generations of tinkerglass, told apart by their interfaces:
/// - up to 0.4.0 (control protocol 1): the video has an interface of its own (ff/54/03), claimed before the launch goes
///   through one of the two control interfaces (01, 02);
/// - later (protocol 2): two identical link interfaces (01); the video is a stream on the one we hold. The highest free
///   one is taken: the web app only takes the first.
final class GoggleUSBTransport: CastTransport, @unchecked Sendable {
    static let video: UInt8 = 3
    static let helloTimeout = 2.0
    /// What the goggles may take to start the bridge (its network session may have to end first)
    static let readyMs: UInt64 = 15000

    private let port: GoggleUSBPort
    private let writeQ = DispatchQueue(label: "goggle-usb.write", qos: .userInitiated)
    private let lock = NSLock()
    /// Every pipe claimed and not given back; under `lock`, with `closed`
    private var pipes: [GoggleUSBPipe] = []
    private var closed = false
    /// Where the stream goes once it is up; its channel, 0 on a video interface of its own. Under `lock`
    private var stream: (pipe: GoggleUSBPipe, channel: UInt8)?
    private var nextID: UInt64 = 0

    init(port: GoggleUSBPort = HostUSBPort()) { self.port = port }

    func open(queue: DispatchQueue, onReady: @escaping () -> Void, onData: @escaping (Data) -> Void, onEnd: @escaping (String) -> Void) {
        let t = Thread { [self] in
            do {
                let s = try connect()
                queue.async { if !self.isClosed { onReady() } }
                try pump(s.pipe, s.channel, s.rest) { d in queue.async { if !self.isClosed { onData(d) } } }
            } catch {
                queue.async { if !self.isClosed { onEnd("\(error)") } }
            }
        }
        t.name = "goggle-usb.read"
        t.qualityOfService = .userInitiated
        t.start()
    }

    func send(_ d: Data, sent: (() -> Void)?) {
        writeQ.async { [self] in
            defer { sent?() }
            guard let s = lock.withLock({ closed ? nil : stream }) else { return }
            // a failed write shows as a failed read, or as silence
            try? s.pipe.write(s.channel == 0 ? d : GoggleControl.frame(d, channel: s.channel))
        }
    }

    func close() {
        let (s, all) = lock.withLock { () -> ((pipe: GoggleUSBPipe, channel: UInt8)?, [GoggleUSBPipe]) in
            defer { closed = true; pipes = [] }
            return (stream, pipes)
        }
        // off the caller's queue: the last write may take its timeout
        writeQ.async { [self] in
            if let s, s.channel != 0, all.contains(where: { $0 === s.pipe }) {
                try? s.pipe.write(GoggleControl.frame(GoggleControl.closeStream(id: newID(), channel: s.channel)))
            }
            all.forEach { $0.close() }
        }
    }

    private var isClosed: Bool { lock.withLock { closed } }
    private func newID() -> UInt64 { lock.withLock { nextID += 1; return nextID } }

    // MARK: on the reading thread

    private typealias Up = (pipe: GoggleUSBPipe, channel: UInt8, rest: [Data])

    private func connect() throws -> Up {
        let found = try port.interfaces()
        guard !found.isEmpty else { throw GoggleUSBError("the goggles are on USB, but tinkerglass isn't running") }
        if let v = found.firstIndex(of: Self.video) {
            // claimed first: the launch ends a cast another program watches, not to be done for nothing
            let video = try claim([v])
            let control = try claim(found.indices.reversed().filter { $0 != v })
            var link = Link(pipe: control)
            try hello(&link, GoggleControl.v1)
            _ = try launch(&link)
            release(control)
            lock.withLock { stream = (video, 0) }
            return (video, 0, [])
        }
        var link = Link(pipe: try claim(found.indices.reversed()))
        try hello(&link, GoggleControl.v2)
        let pid = try launch(&link)
        let r = try request(&link, "opening the video", GoggleControl.helloWait) { GoggleControl.openStream(id: $0, pid: pid) }
        guard let channel = UInt8(exactly: r.channel), channel != 0 else { throw GoggleUSBError("the goggles gave no video stream") }
        lock.withLock { stream = (link.pipe, channel) }
        let rest = link.queued.filter { $0.channel == channel }.map(\.payload)
        return (link.pipe, channel, rest)
    }

    private func pump(_ pipe: GoggleUSBPipe, _ channel: UInt8, _ rest: [Data], _ onData: (Data) -> Void) throws {
        rest.forEach(onData)
        var frames = GoggleControl.FrameReader()
        while true {
            try autoreleasepool {
                let d = try pipe.read(timeout: 0)
                guard channel != 0 else { if !d.isEmpty { onData(d) }; return }
                for f in frames.push(d) {
                    if f.channel == channel { onData(f.payload); continue }
                    guard f.channel == 0 else { continue }
                    switch GoggleControl.Reply(f.payload) {
                    case .closing(let why): throw GoggleUSBError(why.isEmpty ? "the goggles closed the link" : why)
                    case .streamClosed(let c, let why) where c == UInt64(channel): throw GoggleUSBError("the video ended: \(why)")
                    default: break
                    }
                }
            }
        }
    }

    /// The first of these interfaces that is free
    private func claim(_ indices: [Int]) throws -> GoggleUSBPipe {
        var last: Error = GoggleUSBError("the goggles have no free USB link")
        for i in indices {
            do {
                let p = try port.open(i)
                let kept = lock.withLock { () -> Bool in if !closed { pipes.append(p) }; return !closed }
                if !kept { p.close(); throw GoggleUSBError("closed") }
                return p
            } catch { last = error; if isClosed { break } }
        }
        throw last
    }

    private func release(_ p: GoggleUSBPipe) {
        lock.withLock { pipes.removeAll { $0 === p } }
        p.close()
    }

    /// The control connection while the stream isn't up
    private struct Link {
        let pipe: GoggleUSBPipe
        var frames = GoggleControl.FrameReader()
        var queued: [(channel: UInt8, payload: Data)] = []
    }

    private func hello(_ l: inout Link, _ version: UInt64) throws {
        do { try l.pipe.write(GoggleControl.frame(GoggleControl.hello(version))) } catch {
            throw GoggleUSBError("the goggles don't answer on USB: are the tinkerglass mods running? (\(error))")
        }
        let end = Date().addingTimeInterval(Self.helloTimeout)
        while true {
            // an answer to an earlier program may still be queued: skipped
            guard case .welcome(let p, let v) = try next(&l, end, "connecting") else { continue }
            guard p == version else {
                throw GoggleUSBError("tinkerglass \(v) on the goggles speaks control protocol \(p), OverLap Recorder \(version): update the older one")
            }
            return
        }
    }

    private func launch(_ l: inout Link) throws -> UInt64 {
        let wait = Double(Self.readyMs) / 1000 + 5
        return try request(&l, "starting Screen Cast", wait) { GoggleControl.launch(id: $0, readyMs: Self.readyMs) }.pid
    }

    private func request(_ l: inout Link, _ what: String, _ timeout: Double, _ make: (UInt64) -> Data) throws -> (pid: UInt64, channel: UInt64) {
        let id = newID()
        try l.pipe.write(GoggleControl.frame(make(id)))
        let end = Date().addingTimeInterval(timeout)
        while true {
            switch try next(&l, end, what) {
            case .response(id, let code, let message, let pid, let channel):
                guard code == 0 else { throw GoggleUSBError("\(what): " + (message.isEmpty ? "refused (code \(code))" : message)) }
                return (pid, channel)
            case .closing(let why): throw GoggleUSBError(why.isEmpty ? "the goggles closed the link" : why)
            default: continue
            }
        }
    }

    /// The next control message; stream frames on the way stay queued
    private func next(_ l: inout Link, _ end: Date, _ what: String) throws -> GoggleControl.Reply {
        while true {
            if let i = l.queued.firstIndex(where: { $0.channel == 0 }) { return .init(l.queued.remove(at: i).payload) }
            let left = end.timeIntervalSinceNow
            guard left > 0 else { throw GoggleUSBError("\(what): the goggles did not answer") }
            do { l.queued += l.frames.push(try l.pipe.read(timeout: left)) } catch {
                throw end.timeIntervalSinceNow <= 0 ? GoggleUSBError("\(what): the goggles did not answer") : error
            }
        }
    }
}

extension GoggleControl {
    /// Answers that take no work on the goggles
    static let helloWait = 5.0
}
