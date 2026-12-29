import AVFoundation
import CastCore
import Foundation
import RecorderCore
import Testing
@testable import RecorderEngine

/// The goggles as the source, against the spike's fake bridge replaying a real x264 stream over loopback.
@Suite struct GoggleSourceTests {
    /// 3 s of 640×360 at 30 fps, a key frame every 30 frames
    private func fixture() throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return try Data(contentsOf: folder.appendingPathComponent("Fixtures/test-640x360.h264"))
    }

    @Test func hostAndPort() {
        #expect(GoggleSource.parse("192.168.4.1") == ("192.168.4.1", 47800))
        #expect(GoggleSource.parse("127.0.0.1:5000") == ("127.0.0.1", 5000))
    }

    @Test func clockSettlesThenOnlyDrifts() throws {
        var c = GoggleClock()
        #expect(c.time(ptsUs: 1_000_000, sleepGap: 0) == nil)
        for _ in 0..<8 { c.pong(offsetUs: 5_000_000) }
        c.pong(offsetUs: 5_040_000)      // another round trip became the best: 40 ms off
        #expect(c.offsetUs == 5_001_000)
        c.pong(offsetUs: 5_000_500)
        #expect(c.offsetUs == 5_000_500)
        let t = try #require(c.time(ptsUs: 15_000_500, sleepGap: 100))
        #expect(abs(t - (110 - GoggleClock.pipelineDelay)) < 1e-6)
    }

    @Test func decoderWaitsForAKeyFrame() throws {
        let units = FakeBridge.accessUnits(try fixture())
        let d = GoggleDecoder()
        #expect(d.decode(units[1], ptsUs: 0) == nil)
        for (i, u) in units.enumerated() {
            let pb = try #require(d.decode(u, ptsUs: UInt64(i) * 33_333), "frame \(i)")
            #expect(CVPixelBufferGetWidth(pb) == 640 && CVPixelBufferGetHeight(pb) == 360)
        }
        #expect(d.failures == 0)
    }

    @Test func rulesForAPictureThatIsAlwaysThere() {
        var r = ClipRules()
        GoggleSource(host: "127.0.0.1", queue: .main).adjust(&r)
        var p = ClipPlanner(rules: r)
        _ = p.code(at: 100, CodeRead(code: "4821", tick: 0))
        _ = p.code(at: 100.25, CodeRead(code: "4821", tick: 1))
        _ = p.frame(at: 101)
        // the link drops for 30 s: the race goes on
        #expect(p.tick(at: 130).isEmpty)
        #expect(p.recordingCode == "4821")
        #expect(p.frame(at: 131).isEmpty)
        #expect(p.raceEnded(at: 140, code: "4821").isEmpty)
        _ = p.frame(at: 142.9)
        #expect(p.frame(at: 143).map(\.code) == ["4821"])
        // what follows has no code: never a clip
        for t in stride(from: 143.1, to: 300, by: 1) { #expect(p.frame(at: t).isEmpty) }
        #expect(p.stop(at: 300).isEmpty)
    }

    /// A whole session: found, recorded by hand across a lost connection, the clip on real time at the goggles' size.
    @Test func recordsAcrossALostConnection() async throws {
        let bridge = FakeBridge(annexB: try fixture(), fps: 30, width: 640, height: 360)
        bridge.startUs = 7_000_000_000      // not our clock
        let port = try bridge.start()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("goggles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        var o = RecorderOptions(kp: URL(fileURLWithPath: "/nonexistent"), usbmode: nil, out: out)
        o.source = .goggles(host: "127.0.0.1:\(port)")
        o.phoneLink = false
        o.sticks = false
        let r = try Recorder(o)
        let seen = Seen()
        r.onLog = { _ in }
        r.onSnapshot = { seen.set($0) }
        r.start()
        try await seen.wait { $0.goggles?.link == .live && $0.locked && $0.fps > 20 }
        #expect(seen.last.ready)
        #expect(!seen.last.recording, "a picture with no code is not a flight")
        #expect(seen.last.goggles?.width == 640)
        r.startManual()
        try await Task.sleep(for: .seconds(1.5))
        bridge.stop()
        try await seen.wait { $0.goggles?.link != .live }
        let again = FakeBridge(annexB: try fixture(), fps: 30, width: 640, height: 360)
        again.startUs = 7_000_000_000
        _ = try again.start(port: port)
        defer { again.stop() }
        try await seen.wait { $0.goggles?.link == .live && $0.locked }
        try await Task.sleep(for: .seconds(1))
        let since = try #require(seen.last.manualSince)
        r.stopManual()
        let length = Date().timeIntervalSince(since)
        try await seen.wait { $0.clips == 1 }
        await withCheckedContinuation { c in r.onFinished = { c.resume() }; r.stop() }

        let files = try FileManager.default.contentsOfDirectory(at: r.session, includingPropertiesForKeys: nil)
        let clip = AVURLAsset(url: try #require(files.first { $0.pathExtension == "mov" }))
        let track = try #require(try await clip.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 360))
        // the gap stays in the clip
        #expect(abs(try await clip.load(.duration).seconds - length) < 0.6)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var s = RecorderSnapshot()
    var last: RecorderSnapshot { lock.withLock { s } }
    func set(_ new: RecorderSnapshot) { lock.withLock { s = new } }
    struct Timeout: Error { let last: String }
    func wait(_ until: (RecorderSnapshot) -> Bool) async throws {
        for _ in 0..<150 {
            if until(last) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Timeout(last: last.line)
    }
}
