import Foundation
import Network
import Testing
import RecorderCore
@testable import RecorderEngine

/// The phone link over loopback: a clip's sticks come after it when the phone asks.
@Suite struct RecorderServerSticksTests {
    @Test(.timeLimit(.minutes(1))) func sticksComeWhenAsked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-sticks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = Data(repeating: 3, count: 1000)
        let file = root.appendingPathComponent("race-4257.mov")
        try clip.write(to: file)
        let sc = StickSidecar([StickSample(time: 10, channels: [0, 0, -1000, 0]), StickSample(time: 10.5, channels: [500, 0, 0, 0])],
                              origin: 10, device: "Pocket")
        let sticks = try JSONEncoder().encode(sc)
        try sticks.write(to: StickSidecar.url(beside: file))
        let info = RecorderClipInfo(id: "race-4257", code: "4257", startDate: Date(), duration: 30, size: Int64(clip.count),
                                    alignment: nil, sticks: Int64(sticks.count))
        let outbox = ClipOutbox(root: root)
        outbox.add(info, file: file)
        #expect(outbox.sticksFile(info.id) == StickSidecar.url(beside: file))

        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q, outbox: outbox)
        let port = AsyncStream<UInt16> { cont in
            server.log = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        // the phone: asks for the clip, then its sticks, then the sticks of a clip the Mac doesn't have
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
        let result = AsyncStream<(Data, Data, Bool)> { cont in
            var framer = RecorderFramer()
            var gotClip = Data(), gotSticks = Data(), inSticks = false, asked = false
            func send(_ m: RecorderMessage) { c.send(content: RecorderFramer.frame(m), completion: .idempotent) }
            func receive() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                    for e in data.map({ (try? framer.push($0)) ?? [] }) ?? [] {
                        switch e {
                        case .message(.clipReady(let i)) where !asked:
                            asked = true
                            #expect(i.sticks == Int64(sticks.count))
                            send(.getClip(id: info.id))
                        case .message(.sticksData): inSticks = true
                        case .bytes(let d): if inSticks { gotSticks.append(d) } else { gotClip.append(d) }
                        case .clipEnd: send(.getSticks(id: info.id))
                        case .sticksEnd(let id) where id == info.id:
                            inSticks = false
                            send(.getSticks(id: "gone"))
                        case .sticksEnd(let id):
                            cont.yield((gotClip, gotSticks, id == "gone")); cont.finish(); c.cancel(); return
                        default: break
                        }
                    }
                    if done || error != nil { cont.yield((gotClip, gotSticks, false)); cont.finish() } else { receive() }
                }
            }
            c.stateUpdateHandler = { if case .ready = $0 {
                send(.hello(role: "phone", version: RecorderWire.version, name: "test"))
                receive()
            } }
            c.start(queue: DispatchQueue(label: "phone"))
        }
        var r = result.makeAsyncIterator()
        let (gotClip, gotSticks, missingAnswered) = try #require(await r.next())
        #expect(gotClip == clip)
        #expect(gotSticks == sticks)
        #expect(try JSONDecoder().decode(StickSidecar.self, from: gotSticks) == sc)
        #expect(missingAnswered)
    }

    /// Sticks alone (version 10): announced to a phone that knows them only, streamed on `getSticks`, never as a clip.
    @Test(.timeLimit(.minutes(1))) func sticksAloneGoOnlyToANewEnoughPhone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-sticks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sc = StickSidecar([StickSample(time: 9, channels: [0, 0, -1000, 0]), StickSample(time: 12, channels: [500, 0, 0, 0])],
                              origin: 10, device: "Pocket")
        let sticks = try JSONEncoder().encode(sc)
        let file = root.appendingPathComponent("sticks-4821-20261213-150000.sticks.json")
        try sticks.write(to: file)
        let info = RecorderClipInfo(id: "sticks-4821-20261213-150000", code: "4821", startDate: Date(), duration: 30, size: 0,
                                    alignment: nil, sticks: Int64(sticks.count), sticksOnly: true)
        let outbox = ClipOutbox(root: root)
        outbox.add(info, file: file)
        #expect(outbox.isSticksOnly(info.id))
        #expect(outbox.sticksFile(info.id) == file)
        #expect(outbox.waiting == [info])

        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q, outbox: outbox)
        let port = AsyncStream<UInt16> { cont in
            server.log = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        /// A phone of `version`: what it was announced, then (asking for the sticks, then for a clip by that id) what came
        func phone(version: Int) async throws -> (announced: [String], sticks: Data, clipMissing: Bool) {
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
            let result = AsyncStream<([String], Data, Bool)> { cont in
                var framer = RecorderFramer()
                var announced: [String] = [], got = Data(), missing = false
                func send(_ m: RecorderMessage) { c.send(content: RecorderFramer.frame(m), completion: .idempotent) }
                func receive() {
                    c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                        for e in data.map({ (try? framer.push($0)) ?? [] }) ?? [] {
                            switch e {
                            case .message(.clipReady(let i)): announced.append(i.id)
                            case .message(.state):
                                // the hello's answers are in: ask for the sticks
                                send(.getSticks(id: info.id))
                            case .bytes(let d): got.append(d)
                            case .sticksEnd: send(.getClip(id: info.id))
                            case .message(.clipMissing):
                                missing = true
                                cont.yield((announced, got, missing)); cont.finish(); c.cancel(); return
                            default: break
                            }
                        }
                        if done || error != nil { cont.yield((announced, got, missing)); cont.finish() } else { receive() }
                    }
                }
                c.stateUpdateHandler = { if case .ready = $0 {
                    send(.hello(role: "phone", version: version, name: "v\(version)"))
                    receive()
                } }
                c.start(queue: DispatchQueue(label: "phone"))
            }
            var r = result.makeAsyncIterator()
            let out = try #require(await r.next())
            return (out.0, out.1, out.2)
        }

        let old = try await phone(version: 9)
        #expect(old.announced.isEmpty, "a version 9 phone would fetch it as a clip")
        let new = try await phone(version: 10)
        #expect(new.announced == [info.id])
        #expect(new.sticks == sticks)
        #expect(new.clipMissing, "no clip: getClip says it's missing instead of sending the sticks as one")
    }
}
