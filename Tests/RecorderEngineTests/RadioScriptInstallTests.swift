import Foundation
@testable import RecorderEngine
import Testing

@Suite struct RadioScriptInstallTests {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func write(_ s: String, _ u: URL) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
    }

    @Test func installsOnAnSDCard() throws {
        let app = try folder(), sd = try folder(), other = try folder()
        defer { [app, sd, other].forEach { try? FileManager.default.removeItem(at: $0) } }
        let scripts = app.appendingPathComponent("SCRIPTS")
        try write("a", scripts.appendingPathComponent("OLAP/radio.lua"))
        try write("b", scripts.appendingPathComponent("TELEMETRY/olap.lua"))
        try FileManager.default.createDirectory(at: sd.appendingPathComponent("MODELS"), withIntermediateDirectories: true)
        try write("AIR75", sd.appendingPathComponent("SCRIPTS/OLAP/names.txt"))

        #expect(RadioScriptInstall.cards(in: [sd, other]) == [sd])
        let i = RadioScriptInstall(source: scripts)
        #expect(i.files() == ["SCRIPTS/OLAP/radio.lua", "SCRIPTS/TELEMETRY/olap.lua"])
        #expect(i.state(on: sd) == .missing)
        try i.install(on: sd)
        #expect(i.state(on: sd) == .current)
        #expect(try String(contentsOf: sd.appendingPathComponent("SCRIPTS/OLAP/names.txt"), encoding: .utf8) == "AIR75")

        try write("old", sd.appendingPathComponent("SCRIPTS/OLAP/radio.lua"))
        #expect(i.state(on: sd) == .outdated)
        try i.install(on: sd)
        #expect(i.state(on: sd) == .current)
    }
}
