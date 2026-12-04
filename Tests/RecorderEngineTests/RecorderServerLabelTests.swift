import Foundation
import Network
import Testing
import RecorderCore
@testable import RecorderEngine

/// Pack labels read by the Mac's camera (link version 5) and the track change (version 7) go only to a phone that decodes
/// them: an older one would drop the control connection on an unknown command.
@Suite struct RecorderServerLabelTests {
    @Test(.timeLimit(.minutes(1)), arguments: [4, 5]) func packLabelOnlyGoesToAPhoneThatKnowsIt(version: Int) async throws {
        try await commandOnlyGoesToAPhoneThatKnowsIt(.packLabel(payload: "PK3-AB12"), version: version)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [6, 7]) func trackOnlyGoesToAPhoneThatKnowsIt(version: Int) async throws {
        try await commandOnlyGoesToAPhoneThatKnowsIt(.track(id: "1764151200000", sameGate: false), version: version)
    }

    private func commandOnlyGoesToAPhoneThatKnowsIt(_ command: CockpitCommand, version: Int) async throws {
        let q = DispatchQueue(label: "server")
        let server = RecorderServer(queue: q)
        let port = AsyncStream<UInt16> { cont in
            server.baseLog = { line in
                if let r = line.range(of: "port "), let p = UInt16(line[r.upperBound...].prefix { $0.isNumber }) { cont.yield(p) }
            }
        }
        let states = AsyncStream<CockpitState?> { cont in server.onCockpit = { s, _ in cont.yield(s) } }
        q.sync { server.start() }
        var it = port.makeAsyncIterator()
        let p = try #require(await it.next())

        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!, using: .tcp)
        let commands = AsyncStream<CockpitCommand> { cont in
            var framer = RecorderFramer()
            func receive() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                    for case .message(.command(let cmd)) in (data.flatMap { try? framer.push($0) }) ?? [] { cont.yield(cmd) }
                    if done || error != nil { cont.finish() } else { receive() }
                }
            }
            c.stateUpdateHandler = { if case .ready = $0 {
                c.send(content: RecorderFramer.frame(.hello(role: RecorderWire.controlRole, version: version, name: "phone"))
                       + RecorderFramer.frame(.cockpit(CockpitState())), completion: .idempotent)
                receive()
            } }
            c.start(queue: DispatchQueue(label: "phone"))
        }
        var s = states.makeAsyncIterator()
        _ = await s.next()

        let sent = q.sync { server.send(command) }
        #expect(sent == (version >= command.since))
        q.sync { _ = server.send(.start) }
        var got: [CockpitCommand] = []
        for await cmd in commands {
            got.append(cmd)
            if cmd == .start { break }
        }
        #expect(got == (version >= command.since ? [command, .start] : [.start]))
        c.cancel()
    }

    @Test func labelsParse() {
        #expect(CockpitPackLabel.parse("PK12-AB3F")! == (12, "AB3F"))
        #expect(CockpitPackLabel.parse("4821") == nil)          // a sync code
        #expect(CockpitPackLabel.parse("PK12-AB3") == nil)
        #expect(CockpitPackLabel.parse("PKx-AB3F") == nil)
    }

    /// A state from a version 4 phone has neither field: it still decodes
    @Test func olderStatesDecode() throws {
        let old = #"{"phase":"ready","countdown":0,"track":"","laps":[],"landCall":false,"autoEnded":false,"format":{"kind":"free","duration":180,"lapCount":5},"canChangeFormat":false,"packs":[],"canPickPack":false,"canStart":true,"canEnd":false,"canSave":false,"canResume":false,"flightsToday":0}"#
        let s = try JSONDecoder().decode(CockpitState.self, from: Data(old.utf8))
        #expect(s.takesLabels == nil && s.refusedLabel == nil && s.canStart)
        #expect(s.tracks == nil && s.trackID == nil && !s.canSwitchTrack && s.zoneToCheck == nil)
    }

    @Test func tracksRoundTrip() throws {
        var s = CockpitState()
        s.trackID = "1"
        s.tracks = [CockpitTrack(id: "1", name: "Backyard", races: 86, best: 7.12, lastFlown: Date(timeIntervalSince1970: 1_764_000_000)),
                    CockpitTrack(id: "2", name: "Park", races: 0)]
        s.zoneToCheck = true
        let back = try JSONDecoder().decode(CockpitState.self, from: JSONEncoder().encode(s))
        #expect(back == s && back.canSwitchTrack)
        let c = CockpitCommand.track(id: "2", sameGate: true)
        #expect(try JSONDecoder().decode(CockpitCommand.self, from: JSONEncoder().encode(c)) == c)
    }
}
