import Foundation
import RecorderCore

/// kp_live as a child process: frames from stdout, status and log lines from stderr, retune through stdin.
/// Callbacks run on `queue`.
final class KpHelper: @unchecked Sendable {
    let executable: URL
    let queue: DispatchQueue
    var onFrame: (KpFrame) -> Void = { _ in }
    var onStatus: (KpStatus, String) -> Void = { _, _ in }
    var onLog: (String) -> Void = { _ in }
    var onExit: (Int32) -> Void = { _ in }

    private var process: Process?
    private var stdin: FileHandle?
    private var stream = FrameStream()
    private var errBuffer = Data()

    init(executable: URL, queue: DispatchQueue) {
        self.executable = executable; self.queue = queue
    }

    var running: Bool { process?.isRunning == true }

    func start(mhz: Int) throws {
        stop()
        let p = Process()
        p.executableURL = executable
        p.arguments = ["--watch", String(mhz), "--rate", "2", "--frames", "--framed", "--control"]
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        stream = FrameStream()
        errBuffer = Data()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            self?.queue.async { self?.frames(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            self?.queue.async { self?.stderr(d) }
        }
        p.terminationHandler = { [weak self] proc in
            self?.queue.async {
                guard let self, self.process === proc else { return }
                self.process = nil
                self.onExit(proc.terminationStatus)
            }
        }
        try p.run()
        process = p
        stdin = inp.fileHandleForWriting
    }

    /// Retunes without reopening the chip (kp_live `--control`).
    func retune(mhz: Int) {
        try? stdin?.write(contentsOf: Data("watch \(mhz)\n".utf8))
    }

    func stop() {
        guard let p = process else { return }
        process = nil
        try? stdin?.close()
        stdin = nil
        if p.isRunning {
            p.terminate()
            // kp_live stops on SIGTERM within a second; a wedged USB stream may not
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
    }

    private func frames(_ d: Data) {
        do {
            for f in try stream.push(d) { onFrame(f) }
        } catch {
            onLog("recorder: corrupt frame stream (\(error)), restarting kp_live")
            stream = FrameStream()
            stop()
            onExit(-1)
        }
    }

    private func stderr(_ d: Data) {
        errBuffer.append(d)
        while let nl = errBuffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: errBuffer[errBuffer.startIndex..<nl], as: UTF8.self)
            errBuffer.removeSubrange(errBuffer.startIndex...nl)
            if let s = KpStatus.parse(line) { onStatus(s, line) } else if !line.isEmpty { onLog(line) }
        }
    }
}

/// `wsdr_usbmode`: switches the dongle from USB 2 (how it comes up after every plug-in) to USB 3. It re-enumerates
/// the chip in 1–3 s and then hangs (README), so it's killed after `timeout`.
enum UsbSwitch {
    static func run(_ tool: URL, bus: Int, port: Int, timeout: Double = 5, log: @escaping (String) -> Void,
                    done: @escaping () -> Void) {
        let p = Process()
        p.executableURL = tool
        p.arguments = ["--bus", String(bus), "--port", String(port), "--to", "3", "--pid", "0xb812"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { log("recorder: can't run \(tool.path): \(error)"); done(); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                done()
            }
        }
    }
}
