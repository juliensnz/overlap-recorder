import Foundation
import Network
import Testing
import RecorderCore
@testable import RecorderEngine

/// The cockpit's control connection over loopback: the race screen comes up, commands go down, and it gets no clips.
@Suite struct RecorderServerCockpitTests {
    @Test(.timeLimit(.minutes(1))) func controlConnectionCarriesTheRaceScreenAndCommands() async throws {
        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q)      // the app's: no session, no outbox
        let port = AsyncStream<UInt16> { cont in
            server.baseLog = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        let states = AsyncStream<CockpitState?> { cont in server.onCockpit = { s, _ in cont.yield(s) } }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        let race = { var r = CockpitState(); r.phase = .ready; r.canStart = true; return r }()
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
        let received = AsyncStream<RecorderMessage> { cont in
            var framer = RecorderFramer()
            func receive() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                    for case .message(let m) in (data.flatMap { try? framer.push($0) }) ?? [] { cont.yield(m) }
                    if done || error != nil { cont.finish() } else { receive() }
                }
            }
            c.stateUpdateHandler = { if case .ready = $0 {
                c.send(content: RecorderFramer.frame(.hello(role: RecorderWire.controlRole, version: RecorderWire.version, name: "phone"))
                       + RecorderFramer.frame(.cockpit(race)), completion: .idempotent)
                receive()
            } }
            c.start(queue: DispatchQueue(label: "phone"))
        }
        var s = states.makeAsyncIterator()
        #expect(try #require(await s.next()) == race)

        q.sync { _ = server.send(.start) }
        var messages: [RecorderMessage] = []
        for await m in received {
            messages.append(m)
            if case .command = m { break }
        }
        #expect(messages.first.map { if case .hello(let role, let v, _) = $0 { role == "recorder" && v >= 2 } else { false } } == true)
        #expect(messages.last == .command(.start))
        // no clip traffic on the control connection
        #expect(!messages.contains { if case .state = $0 { true } else if case .clipReady = $0 { true } else { false } })

        c.cancel()
        #expect(await s.next() == .some(nil))      // the phone left: the cockpit hears it
    }

    /// A version 4 phone answers the Mac's pings: same machine, same clock, so the offset is about 0
    @Test(.timeLimit(.minutes(1))) func pingsMeasureThePhonesClock() async throws {
        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q)
        let port = AsyncStream<UInt16> { cont in
            server.baseLog = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        let clocks = AsyncStream<ClockSync.Estimate?> { cont in server.onClock = { cont.yield($0) } }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
        var framer = RecorderFramer()
        func receive() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                for case .message(.ping(let t0)) in (data.flatMap { try? framer.push($0) }) ?? [] {
                    c.send(content: RecorderFramer.frame(.pong(t0: t0, t1: RecorderWire.linkClock())), completion: .idempotent)
                }
                if !done && error == nil { receive() }
            }
        }
        c.stateUpdateHandler = { if case .ready = $0 {
            c.send(content: RecorderFramer.frame(.hello(role: RecorderWire.controlRole, version: 4, name: "phone")), completion: .idempotent)
            receive()
        } }
        c.start(queue: DispatchQueue(label: "phone"))

        var e: ClockSync.Estimate?
        for await x in clocks { if let x { e = x; break } }
        let est = try #require(e)
        #expect(abs(est.offset) < 0.005)
        #expect(est.isPrecise)
        c.cancel()
    }

    @Test func theAppsLinkStartsWithoutASession() {
        let server = RecorderServer(queue: DispatchQueue(label: "s"))
        #expect(server.outbox == nil)
        #expect(server.phones.isEmpty)
        #expect(server.send(.start) == false)
    }
}
