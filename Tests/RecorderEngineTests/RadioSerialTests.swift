import Darwin
import Foundation
import RecorderCore
@testable import RecorderEngine
import Testing

/// The radio's serial port played by a pseudo-terminal: the test writes the script's lines on the master side.
@Suite struct RadioSerialTests {
    final class Collected: @unchecked Sendable {
        let lock = NSLock()
        var samples: [StickSample] = []
        var statuses: [RadioSerial.Status] = []
        var last: RadioSerial.Status? { lock.withLock { statuses.last } }
    }

    private func pty() throws -> (master: Int32, path: String) {
        var m: Int32 = 0, s: Int32 = 0
        var name = [CChar](repeating: 0, count: 128)
        #expect(openpty(&m, &s, &name, nil, nil) == 0)
        var t = termios()
        tcgetattr(m, &t); cfmakeraw(&t); tcsetattr(m, TCSANOW, &t)
        // keep the slave open so the master doesn't see a hang-up between opens
        return (m, String(cString: name))
    }

    private func write(_ fd: Int32, _ s: String) { _ = s.withCString { Darwin.write(fd, $0, strlen($0)) } }

    private func readAll(_ fd: Int32) -> String {
        var out = ""
        var buf = [UInt8](repeating: 0, count: 1024)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            out += String(decoding: buf[0..<n], as: UTF8.self)
        }
        return out
    }

    private func wait(_ what: () -> Bool) async throws {
        var ok = false
        for _ in 0..<60 {
            if what() { ok = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ok)
    }

    @Test(.timeLimit(.minutes(1))) func talksToTheRadio() async throws {
        let (master, path) = try pty()
        defer { Darwin.close(master) }
        let got = Collected()
        let radio = RadioSerial(ports: { () -> [String] in [path] })
        radio.onSample = { s in got.lock.withLock { got.samples.append(s) } }
        radio.onStatus = { s in got.lock.withLock { got.statuses.append(s) } }
        radio.start()
        defer { radio.stop() }

        // the Mac opens the port and pings with "O"
        try await wait { readAll(master).contains("O\n") }

        write(master, "garbage tail\nN OK AIR75 F\nS 500 1024 0 0 -1024 1000 0 1\n")
        try await wait { got.last?.name == .ok(own: "AIR75 F") && got.last?.link == true }
        #expect(got.last?.port == path)
        #expect(got.last?.armed == false)
        #expect(got.lock.withLock { got.samples.first?.channels } == [1000, 0, -1000, 0, 976])

        radio.setText("L1 31.20")
        try await wait { readAll(master).contains("O L1 31.20\n") }
        write(master, "A L1 31.20\n")
        try await wait { got.last?.shown == "L1 31.20" }
        #expect(got.last?.text == "L1 31.20")

        // the quad's rates, with its craft name, go to the session's sticks too
        let reader = StickReader()
        radio.attach(reader)
        write(master, "R 3 3 38 55 60 32 45 60 22 35 50 45 20 1 80\n")
        try await wait { got.last?.rates?.profile == 3 }
        #expect(got.last?.rates?.craft == "AIR75 F")
        #expect(reader.rates(from: 0, to: .infinity)?.first?.rates.roll == [38, 55, 60])
        write(master, "R OLD\n")
        try await wait { got.last?.ratesUnsupported == true }
        #expect(got.last?.rates == nil)
    }

    @Test(.timeLimit(.minutes(1))) func leavesASilentPort() async throws {
        let (master, path) = try pty()
        defer { Darwin.close(master) }
        let got = Collected()
        let radio = RadioSerial(ports: { () -> [String] in [path] })
        radio.onStatus = { s in got.lock.withLock { got.statuses.append(s) } }
        radio.start()
        defer { radio.stop() }
        try await wait { readAll(master).contains("O\n") }
        // nothing comes back: never taken for the radio
        try await Task.sleep(for: .seconds(1.5))
        #expect(got.last?.port == nil)
    }
}
