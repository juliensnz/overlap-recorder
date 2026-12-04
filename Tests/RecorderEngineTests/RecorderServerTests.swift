import Foundation
import Network
import Testing
import RecorderCore
@testable import RecorderEngine

/// The phone link over loopback: what reaches the phone while a clip streams.
@Suite struct RecorderServerTests {
    /// A race starting, or the SNR moving, while a clip streams used to put a state message inside the clip's bytes:
    /// the phone got a shifted file (black video) and lost track of the messages after it.
    @Test(.timeLimit(.minutes(1))) func messagesWaitForTheClipToEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<(3 * 1024 * 1024 + 777)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
        let file = root.appendingPathComponent("race-4257.mov")
        try bytes.write(to: file)
        let info = RecorderClipInfo(id: "race-4257", code: "4257", startDate: Date(), duration: 30, size: Int64(bytes.count), alignment: nil)
        let outbox = ClipOutbox(root: root)
        outbox.add(info, file: file)

        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q, outbox: outbox)
        var snr = 20.0
        server.state = { RecorderState(channel: "R8", sweeping: false, locked: true, snr: snr, recording: true, code: "5883", waiting: 1) }
        let port = AsyncStream<UInt16> { cont in
            server.log = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        // the phone: asks for the clip, collects its bytes and the messages
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
        let result = AsyncStream<(Data, [RecorderMessage])> { cont in
            let cq = DispatchQueue(label: "phone")
            var framer = RecorderFramer()
            var got = Data(), messages: [RecorderMessage] = [], asked = false, ended = false
            func receive() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                    if let data {
                        for e in (try? framer.push(data)) ?? [] {
                            switch e {
                            case .message(let m):
                                messages.append(m)
                                if case .clipReady = m, !asked {
                                    asked = true
                                    c.send(content: RecorderFramer.frame(.getClip(id: info.id)), completion: .idempotent)
                                }
                                // the state messages held during the clip come right after it
                                if ended, case .state = m { cont.yield((got, messages)); cont.finish(); c.cancel(); return }
                            case .bytes(let d):
                                got.append(d)
                                // meanwhile the Mac's state changes, as it did when race 5883 started
                                q.async { snr += 3; server.stateChanged(force: true) }
                            case .clipEnd: ended = true
                            case .sticksEnd: break
                            }
                        }
                    }
                    if done || error != nil { cont.yield((got, messages)); cont.finish() } else { receive() }
                }
            }
            c.stateUpdateHandler = { if case .ready = $0 {
                c.send(content: RecorderFramer.frame(.hello(role: "phone", version: RecorderWire.version, name: "test")), completion: .idempotent)
                receive()
            } }
            c.start(queue: cq)
        }
        var r = result.makeAsyncIterator()
        let (got, messages) = try #require(await r.next())
        #expect(got == bytes)
        #expect(messages.contains { if case .state = $0 { true } else { false } })
    }
}
