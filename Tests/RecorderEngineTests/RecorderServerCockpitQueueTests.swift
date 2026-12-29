import Foundation
import Network
import Testing
import RecorderCore
@testable import RecorderEngine

/// Two phones on their race screen: the first keeps the cockpit, the second waits (no kick, so no reconnecting in turn
/// and no flicker between their screens) and takes over when the first leaves.
@Suite struct RecorderServerCockpitQueueTests {
    @Test(.timeLimit(.minutes(1))) func aSecondPhoneWaitsForTheCockpit() async throws {
        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q)
        let port = AsyncStream<UInt16> { cont in
            server.baseLog = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        let states = AsyncStream<(CockpitState?, String?)> { cont in server.onCockpit = { s, n in cont.yield((s, n)) } }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())
        var s = states.makeAsyncIterator()

        let saved = { var r = CockpitState(); r.phase = .saved; return r }()
        let ready = { var r = CockpitState(); r.phase = .ready; return r }()
        let a = phone(port: p, name: "A", state: saved)
        let first = try #require(await s.next())
        #expect(first.0 == saved && first.1 == "A")

        let b = phone(port: p, name: "B", state: ready)
        // B is connected and sending: give it time, A must stay on screen and keep its connection
        try await Task.sleep(for: .milliseconds(400))
        q.sync { _ = server.send(.start) }       // reaches A, the one shown
        a.connection.send(content: RecorderFramer.frame(.cockpit(saved)), completion: .idempotent)
        let still = try #require(await s.next())
        #expect(still.0 == saved && still.1 == "A")

        a.connection.cancel()
        let next = try #require(await s.next())
        #expect(next.0 == ready && next.1 == "B")      // B's latest state, without waiting for its next one
        b.connection.cancel()
        #expect(await s.next()?.0 == nil)
    }

    private struct Phone { let connection: NWConnection }

    private func phone(port: UInt16, name: String, state: CockpitState) -> Phone {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        c.stateUpdateHandler = { if case .ready = $0 {
            c.send(content: RecorderFramer.frame(.hello(role: RecorderWire.controlRole, version: RecorderWire.version, name: name))
                   + RecorderFramer.frame(.cockpit(state)), completion: .idempotent)
            func drain() { c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, done, e in if !done && e == nil { drain() } } }
            drain()
        } }
        c.start(queue: DispatchQueue(label: "phone-\(name)"))
        return Phone(connection: c)
    }
}
