import Foundation
import Testing
@testable import RecorderCore

struct PhoneLinkTests {
    let info = RecorderClipInfo(id: "race-4821-20261123-213000", code: "4821", startDate: Date(timeIntervalSince1970: 1_795_000_000),
                                duration: 92.5, size: 10, alignment: .init(origin: 5.2, qrStart: 5, qrEnd: 12, read: 30, agree: 30,
                                                                           precision: 0.016, confidence: 1))

    @Test func messagesAndClipBytesSurviveAnySplit() throws {
        let bytes = Data((0..<10).map { UInt8($0) })
        let stream = RecorderFramer.frame(.hello(role: "recorder", version: 1, name: "Mac")) + RecorderFramer.frame(.clipReady(info))
            + RecorderFramer.frame(.clipData(id: info.id, size: 10)) + bytes + RecorderFramer.frame(.ack(id: info.id))
        for chunk in [1, 3, 7, 64, stream.count] {
            var f = RecorderFramer()
            var events: [RecorderFramer.Event] = []
            var i = 0
            while i < stream.count { events += try f.push(stream.subdata(in: i..<min(i + chunk, stream.count))); i += chunk }
            let messages = events.compactMap { if case .message(let m) = $0 { m } else { nil } }
            #expect(messages == [.hello(role: "recorder", version: 1, name: "Mac"), .clipReady(info), .clipData(id: info.id, size: 10), .ack(id: info.id)])
            let got = events.reduce(Data()) { if case .bytes(let d) = $1 { $0 + d } else { $0 } }
            #expect(got == bytes)
            #expect(events.contains(.clipEnd(id: info.id)))
        }
    }

    @Test func emptyClipEndsAtOnce() throws {
        var f = RecorderFramer()
        let e = try f.push(RecorderFramer.frame(.clipData(id: "x", size: 0)) + RecorderFramer.frame(.state(.init(channel: "R8", sweeping: false, locked: true, snr: 30, recording: false, code: nil, waiting: 0))))
        #expect(e.count == 3)
        #expect(e[1] == .clipEnd(id: "x"))
    }

    @Test func sticksBytesFollowTheClip() throws {
        let clip = Data(repeating: 7, count: 5), sticks = Data("{\"rows\":[]}".utf8)
        var f = RecorderFramer()
        let e = try f.push(RecorderFramer.frame(.clipData(id: "x", size: 5)) + clip
                           + RecorderFramer.frame(.sticksData(id: "x", size: Int64(sticks.count))) + sticks
                           + RecorderFramer.frame(.sticksData(id: "y", size: 0)))
        #expect(e == [.message(.clipData(id: "x", size: 5)), .bytes(clip), .clipEnd(id: "x"),
                      .message(.sticksData(id: "x", size: Int64(sticks.count))), .bytes(sticks), .sticksEnd(id: "x"),
                      .message(.sticksData(id: "y", size: 0)), .sticksEnd(id: "y")])
    }

    @Test func announcementWithoutSticksDecodesAsBefore() throws {
        // what an older Mac sends: no `sticks`
        var old = try JSONSerialization.jsonObject(with: JSONEncoder.recorder.encode(info)) as! [String: Any]
        old["sticks"] = nil
        let back = try JSONDecoder.recorder.decode(RecorderClipInfo.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(back.sticks == nil)
        var withSticks = info; withSticks.sticks = 1234
        #expect(try JSONDecoder.recorder.decode(RecorderClipInfo.self, from: JSONEncoder.recorder.encode(withSticks)).sticks == 1234)
    }

    @Test func rejectsGarbage() {
        var f = RecorderFramer()
        #expect(throws: RecorderFramer.Failure.self) { try f.push(Data([0xFF, 0xFF, 0xFF, 0xFF])) }
        var g = RecorderFramer()
        #expect(throws: RecorderFramer.Failure.self) { try g.push(Data([0, 0, 0, 2]) + Data("{}".utf8)) }
    }

    /// A message added after this build (a newer Mac or phone) is skipped; the stream carries on.
    @Test func skipsMessagesFromANewerPeer() throws {
        var f = RecorderFramer()
        let newer = Data(#"{"somethingNew":{"x":1}}"#.utf8)
        var len = UInt32(newer.count).bigEndian
        let events = try f.push(Data(bytes: &len, count: 4) + newer + RecorderFramer.frame(.ack(id: "a")))
        #expect(events == [.message(.ack(id: "a"))])
        // a known message that doesn't decode is still an error
        var g = RecorderFramer()
        let bad = Data(#"{"ack":{"nope":1}}"#.utf8)
        var n = UInt32(bad.count).bigEndian
        #expect(throws: RecorderFramer.Failure.self) { try g.push(Data(bytes: &n, count: 4) + bad) }
    }

    @Test func cockpitMessagesRoundTrip() throws {
        var s = CockpitState()
        s.phase = .racing; s.laps = [7.4]; s.format = CockpitFormat(kind: .laps, lapCount: 5)
        var f = RecorderFramer()
        let events = try f.push(RecorderFramer.frame(.cockpit(s)) + RecorderFramer.frame(.command(.format(s.format))))
        #expect(events == [.message(.cockpit(s)), .message(.command(.format(s.format)))])
    }

    @Test func outboxKeepsClipsUntilAcked() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("session-1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(info.id + ".mov")
        try Data(count: 10).write(to: file)
        let box = ClipOutbox(root: root)
        box.add(info, file: file)
        #expect(box.entries.first?.path == "session-1/\(info.id).mov")
        // a new session reads what's left
        let again = ClipOutbox(root: root)
        #expect(again.waiting == [info])
        #expect(again.file(info.id) == file)
        #expect(again.delivered(info.id))
        #expect(!again.delivered(info.id))
        #expect(ClipOutbox(root: root).waiting.isEmpty)
        // Send to phone again
        #expect(again.resend(info.id) == info)
        #expect(ClipOutbox(root: root).waiting == [info])
        again.delivered(info.id)
        // a clip whose file was deleted isn't announced
        let other = RecorderClipInfo(id: "flight-x", code: nil, startDate: Date(), duration: 1, size: 1, alignment: nil)
        again.add(other, file: folder.appendingPathComponent("gone.mov"))
        #expect(again.waiting.isEmpty)
    }

    @Test func announcementCarriesTheCodeWindow() {
        let s = ClipSidecar(kind: "race", code: "4821", startDate: Date(), duration: 60, endReason: .raceEnded, channelMHz: 5917,
                            alignment: SyncAlignment(origin: 4.9, precision: 0.02, confidence: 1, read: 3, agree: 3),
                            samples: [SyncSample(time: 5, tick: 0, step: 0.25), SyncSample(time: 6, tick: 4, step: 0.25), SyncSample(time: 12.4, tick: 30, step: 0.25)])
        let i = ClipOutbox.info(id: "race-4821", sidecar: s, size: 99)
        #expect(i.alignment?.qrStart == 5)
        #expect(i.alignment?.qrEnd == 12.4)
        #expect(i.alignment?.origin == 4.9)
        #expect(i.size == 99)
        #expect(i.sticks == nil)
        #expect(ClipOutbox.info(id: "race-4821", sidecar: s, size: 99, sticks: 512).sticks == 512)
    }
}
