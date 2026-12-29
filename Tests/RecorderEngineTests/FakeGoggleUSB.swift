import CastCore
import Foundation
@testable import RecorderEngine

/// Goggles on USB for the tests: tinkerglass' control server (either protocol) in front of the spike's fake bridge.
final class FakeGoggleUSB: GoggleUSBPort, @unchecked Sendable {
    enum Kind { case release040, streams }
    let kind: Kind
    private let bridgePort: UInt16
    /// Interfaces other programs hold
    var busy: Set<Int> = []
    var plugged = true
    var refusal: String?
    var mute = false
    private let lock = NSLock()
    private var held: [Int: FakePipe] = [:]
    private var opened: [Int] = [], asked: [String] = []
    /// What was claimed and what was asked, in order
    var claims: [Int] { lock.withLock { opened } }
    var requests: [String] { lock.withLock { asked } }
    var stillHeld: [Int] { lock.withLock { held.keys.sorted() } }
    static let pid: UInt64 = 4242, channel: UInt8 = 7

    init(_ kind: Kind, bridgePort: UInt16) { self.kind = kind; self.bridgePort = bridgePort }

    func interfaces() throws -> [UInt8] {
        guard plugged else { throw GoggleUSBError("no goggles on USB") }
        return kind == .release040 ? [1, 2, 3] : [1, 1]
    }

    func open(_ index: Int) throws -> GoggleUSBPipe {
        try lock.withLock {
            guard !busy.contains(index), held[index] == nil else { throw GoggleUSBError("in use") }
            let p = FakePipe(self, index)
            held[index] = p
            opened.append(index)
            return p
        }
    }

    fileprivate func gave(back i: Int) { lock.withLock { held[i] = nil } }
    private func note(_ s: String) { lock.withLock { asked.append(s) } }
    private var videoPipe: FakePipe? { lock.withLock { held[2] } }

    fileprivate func received(_ d: Data, on p: FakePipe) {
        if kind == .release040, p.index == 2 { p.tcp?.send(d, sent: nil); return }
        for f in p.frames.push(d) {
            if f.channel == Self.channel { p.tcp?.send(f.payload, sent: nil); continue }
            guard !mute, f.channel == 0, let m = GoggleControl.Message(f.payload) else { continue }
            if let h = m.message(1) {
                note("hello \(h.number(2))")
                // an answer to an earlier program first
                p.answer(response(99) { _ in })
                var w = GoggleControl.Fields(), s = GoggleControl.Fields()
                w.put(1, kind == .release040 ? 1 : 2); w.put(2, "test"); s.put(1, w.data)
                p.answer(s.data)
            } else if let r = m.message(2) {
                let id = r.number(1)
                if let l = r.message(2) {
                    note("launch \(l.string(1)) \(l.number(3))")
                    if let refusal { p.answer(response(id, code: 6, refusal) { _ in }); continue }
                    p.answer(response(id) { var x = GoggleControl.Fields(); x.put(1, Self.pid); $0.put(4, x.data) })
                    if kind == .release040, let v = videoPipe { bridge(v, channel: 0) }
                } else if let o = r.message(37) {
                    note("open \(o.string(1)) \(o.number(2))")
                    bridge(p, channel: Self.channel)
                    p.answer(response(id) { var x = GoggleControl.Fields(); x.put(1, UInt64(Self.channel)); $0.put(20, x.data) })
                } else if let c = r.message(38) { note("close \(c.number(1))") }
            }
        }
    }

    private func response(_ id: UInt64, code: UInt64 = 0, _ message: String = "", _ body: (inout GoggleControl.Fields) -> Void) -> Data {
        var r = GoggleControl.Fields(), s = GoggleControl.Fields()
        r.put(1, id); r.put(2, code); r.put(3, message)
        body(&r)
        s.put(2, r.data)
        return s.data
    }

    private func bridge(_ p: FakePipe, channel: UInt8) {
        let t = CastTCP(host: "127.0.0.1", port: bridgePort)
        p.tcp = t
        t.open(queue: DispatchQueue(label: "fake-usb"), onReady: {}, onData: { d in
            // cut as the goggles do, transfers of at most a stream frame
            var rest = d[...]
            while !rest.isEmpty {
                let piece = Data(rest.prefix(GoggleControl.maxPayload))
                p.give(channel == 0 ? piece : GoggleControl.frame(piece, channel: channel))
                rest = rest.dropFirst(piece.count)
            }
        }, onEnd: { _ in })
    }
}

final class FakePipe: GoggleUSBPipe, @unchecked Sendable {
    let index: Int
    private let goggles: FakeGoggleUSB
    private let cond = NSCondition()
    private var transfers: [Data] = []
    private var closed = false
    var frames = GoggleControl.FrameReader()
    var tcp: CastTCP?

    init(_ g: FakeGoggleUSB, _ i: Int) { goggles = g; index = i }

    func give(_ d: Data) { cond.withLock { transfers.append(d); cond.signal() } }
    func answer(_ d: Data) { give(GoggleControl.frame(d)) }

    func read(timeout: Double) throws -> Data {
        cond.lock(); defer { cond.unlock() }
        let end = timeout > 0 ? Date().addingTimeInterval(timeout) : .distantFuture
        while transfers.isEmpty, !closed { if !cond.wait(until: end) { throw GoggleUSBError("timed out") } }
        if closed { throw GoggleUSBError("aborted") }
        return transfers.removeFirst()
    }

    func write(_ d: Data) throws {
        if cond.withLock({ closed }) { throw GoggleUSBError("closed") }
        // the bridge writes back at once: not on the writer's thread
        goggles.received(d, on: self)
    }

    func close() {
        cond.withLock { closed = true; cond.broadcast() }
        tcp?.close()
        goggles.gave(back: index)
    }
}
