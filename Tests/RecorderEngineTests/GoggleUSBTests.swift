import CastCore
import Foundation
import RecorderCore
import Testing
@testable import RecorderEngine

@Suite(.serialized) struct GoggleUSBTests {
    private func bridge() throws -> FakeBridge {
        let f = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/test-640x360.h264")
        let b = FakeBridge(annexB: try Data(contentsOf: f), fps: 30, width: 640, height: 360)
        b.startUs = 7_000_000_000
        _ = try b.start()
        return b
    }

    /// The bytes tinkerglass' own client (ts-proto) writes for these messages, checked against it
    @Test func messages() throws {
        #expect(GoggleControl.frame(Data([1, 2]), channel: 7) == Data([0x54, 1, 7, 0, 2, 0, 0, 0, 1, 2]))
        #expect(GoggleControl.hello(2) == Data([0x0A, 22, 0x08, 2, 0x10, 2, 0x1A, 16]) + Data("OverLap Recorder".utf8))
        #expect(GoggleControl.openStream(id: 3, pid: 300) ==
                Data([0x12, 20, 0x08, 3, 0xAA, 0x02, 15, 0x0A, 10]) + Data("screencast".utf8) + Data([0x10, 0xAC, 0x02]))
        #expect(GoggleControl.launch(id: 1, readyMs: 15000) ==
                Data([0x12, 21, 0x08, 1, 0x12, 17, 0x0A, 10]) + Data("screencast".utf8) + Data([0x18, 1, 0x20, 0x98, 0x75]))
        #expect(GoggleControl.closeStream(id: 4, channel: 7) == Data([0x12, 7, 0x08, 4, 0xB2, 0x02, 2, 0x08, 7]))
        #expect(GoggleControl.Reply(Data([0x1A, 6, 0x3A, 4, 0x08, 5, 0x12, 0])) == .streamClosed(channel: 5, reason: ""))
        // unknown fields are skipped, garbage isn't a message
        #expect(GoggleControl.Reply(Data([0x0A, 6, 0x08, 2, 0x4D, 1, 2, 3])) == .other)
        #expect(GoggleControl.Reply(Data([0x0A, 7, 0x08, 2, 0x4D, 1, 2, 3, 4])) == .welcome(protocol: 2, version: ""))
    }

    @Test func framesAcrossTransfers() {
        let two = GoggleControl.frame(Data(repeating: 9, count: 700), channel: 3) + GoggleControl.frame(Data([1]))
        var r = GoggleControl.FrameReader()
        var got: [(channel: UInt8, payload: Data)] = []
        for i in stride(from: 0, to: two.count, by: 512) { got += r.push(Data(two[i..<min(two.count, i + 512)])) }
        #expect(got.map(\.channel) == [3, 0])
        #expect(got.map(\.payload.count) == [700, 1])
        #expect(r.push(Data("junk of another program".utf8)).isEmpty)
        #expect(r.push(GoggleControl.frame(Data([5]))).map(\.payload) == [Data([5])])
    }

    @Test(arguments: [FakeGoggleUSB.Kind.release040, .streams])
    func recordsOverTheCable(_ kind: FakeGoggleUSB.Kind) async throws {
        let b = try bridge()
        defer { b.stop() }
        let g = FakeGoggleUSB(kind, bridgePort: b.port)
        let q = DispatchQueue(label: "test")
        let source = GoggleSource(queue: q) { GoggleUSBTransport(port: g) }
        let seen = Frames()
        source.events.frame = { f, _ in seen.add(f.time) }
        q.async { source.start() }
        try await until { seen.times.count >= 45 }
        var s = RecorderSnapshot()
        q.sync { source.tick(RecorderClock.now(), recording: false); source.fill(&s, now: RecorderClock.now()) }
        #expect(s.ready && s.locked && s.goggles?.usb == true)
        #expect(s.goggles?.width == 640)
        // on the Mac's clock, 30 a second
        let t = seen.times
        #expect(abs(t.last! + GoggleClock.pipelineDelay - RecorderClock.now()) < 0.5)
        #expect(abs((t.last! - t[0]) / Double(t.count - 1) - 1.0 / 30) < 0.004)
        // the web app's first interface is left alone
        #expect(g.claims == (kind == .release040 ? [2, 1] : [1]))
        #expect(g.requests == (kind == .release040 ? ["hello 1", "launch screencast 1"]
                               : ["hello 2", "launch screencast 1", "open screencast 4242"]))
        #expect(g.stillHeld == (kind == .release040 ? [2] : [1]), "the control interface goes back once the bridge runs")
        q.sync { source.stop() }
        try await until { g.stillHeld.isEmpty }
        if kind == .streams { #expect(g.requests.last == "close 7") }
    }

    @Test func saysWhyAndTriesAgain() async throws {
        let b = try bridge()
        defer { b.stop() }
        let g = FakeGoggleUSB(.streams, bridgePort: b.port)
        g.plugged = false
        let q = DispatchQueue(label: "test")
        let source = GoggleSource(queue: q) { GoggleUSBTransport(port: g) }
        func problem() -> String? { var s = RecorderSnapshot(); q.sync { source.fill(&s, now: 0) }; return s.goggles?.problem }
        q.async { source.start() }
        try await until { problem() == "no goggles on USB" }
        g.busy = [0, 1]; g.plugged = true
        try await until { problem() == "in use" }
        g.refusal = "no such app"; g.busy = []
        try await until { problem() == "starting Screen Cast: no such app" }
        #expect(g.stillHeld.isEmpty, "a failed start gives the interface back")
        g.refusal = nil; g.mute = true
        try await until { problem() == "connecting: the goggles did not answer" }
        g.mute = false
        try await until { var s = RecorderSnapshot(); q.sync { source.fill(&s, now: 0) }; return s.goggles?.link == .live }
        q.sync { source.stop() }
        try await until { g.stillHeld.isEmpty }
    }

    @Test func anotherProtocolIsRefused() async throws {
        // two link interfaces whose server speaks protocol 1
        final class Odd: GoggleUSBPort { let g: FakeGoggleUSB; init(_ g: FakeGoggleUSB) { self.g = g }
            func interfaces() throws -> [UInt8] { [1, 1] }
            func open(_ i: Int) throws -> GoggleUSBPipe { try g.open(i) } }
        let old = FakeGoggleUSB(.release040, bridgePort: 1)
        let t = GoggleUSBTransport(port: Odd(old))
        let why: String = await withCheckedContinuation { c in
            t.open(queue: .global(), onReady: {}, onData: { _ in }, onEnd: { c.resume(returning: $0) })
        }
        #expect(why.contains("protocol 1"))
        t.close()
        try await until { old.stillHeld.isEmpty }
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<150 { if done() { return }; try await Task.sleep(for: .milliseconds(50)) }
        Issue.record("timed out")
        throw CancellationError()
    }
}

private final class Frames: @unchecked Sendable {
    private let lock = NSLock()
    private var t: [Double] = []
    var times: [Double] { lock.withLock { t } }
    func add(_ x: Double) { lock.withLock { t.append(x) } }
}
