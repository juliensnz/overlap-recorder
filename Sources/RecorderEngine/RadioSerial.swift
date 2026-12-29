import Darwin
import Foundation
import RecorderCore

/// The radio plugged in as "USB Serial (VCP)" with the OverLap radio script (`radio/README.md`): finds its port, sends
/// the text for the quad's OSD once a second (the line is the radio's ping too), and reads the sticks and what the
/// quad shows. Runs on its own queue; the callbacks come from it.
public final class RadioSerial: @unchecked Sendable {
    public struct Status: Equatable, Sendable {
        /// The radio's port, once a line of the script came from it
        public var port: String?
        /// The quad's craft name: being read, read, or no answer
        public var name: RadioNameState?
        /// What the quad confirmed showing (nil: its own name)
        public var shown: String?
        public var link = false
        public var armed: Bool?
        /// The text asked for (nil: the quad's own name)
        public var text: String?
        /// The quad's active rate profile and its rates, once read
        public var rates: QuadRates?
        /// The quad's Betaflight is too old for its rates to be read (before 4.2)
        public var ratesUnsupported = false

        public init() {}
    }

    public let queue: DispatchQueue
    /// Samples for the clips, on `queue`
    public var onSample: (StickSample) -> Void = { _ in }
    public var onStatus: (Status) -> Void = { _ in }
    public var onLog: (String) -> Void = { _ in }

    private let candidates: () -> [String]
    private var status = Status()
    private var fd: Int32 = -1
    private var path: String?
    private var source: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var buffer = Data()
    private var openedAt = 0.0
    private var lastLine = 0.0
    /// Ports that opened but never spoke the script's lines, and when: tried again after a while
    private var quiet: [String: Double] = [:]
    private var clock = RadioClock()
    /// The session's stick reader while the receiver runs: the sticks go into the clips through it
    private var sticks: StickReader?
    /// The radio's stick mode (1–4): the script sends the sticks by function, the clips keep them by place
    private var stickMode = 2
    /// The name the clips' sticks carry
    public static let deviceName = "EdgeTX radio (serial)"

    /// How long a port may stay silent before it's closed (a radio sends sticks 20+ times a second)
    static let silence = 3.0
    static let retryQuiet = 20.0

    /// `ports`: the serial ports to try (tests pass a pseudo-terminal)
    public init(queue: DispatchQueue = DispatchQueue(label: "radio"), ports: @escaping () -> [String] = RadioSerial.usbModems) {
        self.queue = queue
        candidates = ports
    }

    /// EdgeTX radios in serial mode: `/dev/cu.usbmodem…`
    public static func usbModems() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { $0.hasPrefix("cu.usbmodem") }.sorted().map { "/dev/" + $0 }
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 1)
            t.setEventHandler { [unowned self] in tick() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            if fd >= 0 { send(RadioLine.show(nil)) }
            close()
        }
    }

    /// The session's stick reader (nil when the receiver stops)
    public func attach(_ reader: StickReader?) {
        queue.async { [self] in
            if reader !== sticks { sticks?.feedEnded() }
            sticks = reader
        }
    }

    /// The radio's stick mode, 1–4 (Settings)
    public func setStickMode(_ mode: Int) {
        queue.async { [self] in stickMode = mode }
    }

    /// The text for the OSD (nil: the quad's own name). Sent right away when it changes.
    public func setText(_ text: String?) {
        queue.async { [self] in
            guard text != status.text else { return }
            status.text = text
            if fd >= 0 { send(RadioLine.show(text)) }
            publish()
        }
    }

    // MARK: on `queue`

    private func tick() {
        let now = RecorderClock.now()
        if fd >= 0 {
            if now - max(openedAt, lastLine) > Self.silence {
                if status.port == nil {
                    quiet[path ?? ""] = now
                } else {
                    onLog("radio: \(path ?? "") went quiet")
                }
                close()
            } else {
                send(RadioLine.show(status.text))
            }
            return
        }
        for p in candidates() where now - (quiet[p] ?? -1e9) > Self.retryQuiet {
            if open(p) { send(RadioLine.show(status.text)); return }
        }
    }

    private func open(_ p: String) -> Bool {
        let f = Darwin.open(p, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard f >= 0 else { return false }
        var t = termios()
        if tcgetattr(f, &t) == 0 {
            cfmakeraw(&t)
            t.c_cflag |= tcflag_t(CLOCAL | CREAD)
            cfsetspeed(&t, speed_t(B115200))   // ignored by USB serial, set anyway
            tcsetattr(f, TCSANOW, &t)
        }
        fd = f
        path = p
        openedAt = RecorderClock.now()
        lastLine = 0
        buffer.removeAll()
        clock = RadioClock()
        let s = DispatchSource.makeReadSource(fileDescriptor: f, queue: queue)
        s.setEventHandler { [unowned self] in read() }
        s.resume()
        source = s
        return true
    }

    private func close() {
        source?.cancel()
        source = nil
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
        path = nil
        sticks?.feedEnded()
        if status.port != nil || status.name != nil {
            let text = status.text
            status = Status()
            status.text = text
            publish()
        }
    }

    private func send(_ line: String) {
        let bytes = Array(line.utf8)
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno != EAGAIN { close() }
    }

    private func read() {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n <= 0 {
            if n == 0 || errno != EAGAIN {
                if status.port != nil { onLog("radio: unplugged") }
                close()
            }
            return
        }
        buffer.append(contentsOf: chunk[0..<n])
        while let nl = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let m = RadioLine.parse(line) { handle(m) }
        }
        if buffer.count > 512 { buffer.removeAll() }
    }

    private func handle(_ m: RadioMessage) {
        let now = RecorderClock.now()
        lastLine = now
        if status.port == nil {
            status.port = path
            onLog("radio: OverLap script on \(path ?? "")")
        }
        switch m {
        case let .sticks(tick, roll, pitch, yaw, throttle, aux, armed, link):
            let sample = StickSample(time: clock.time(tick: tick, arrival: now), roll: roll, pitch: pitch, yaw: yaw,
                                     throttle: throttle, aux: aux, mode: stickMode)
            sticks?.feed(sample, device: Self.deviceName)
            onSample(sample)
            status.armed = armed
            status.link = link
        case .name(let n):
            if n != status.name { onLog("radio: craft name \(n)") }
            status.name = n
        case .shown(let s):
            status.shown = s
        case .rates(var r?):
            if case .ok(let own) = status.name, !own.isEmpty { r.craft = own }
            if r != status.rates { onLog("radio: rate profile \(r.profile), \(r.roll + r.pitch + r.yaw)") }
            status.rates = r
            status.ratesUnsupported = false
            sticks?.feedRates(r, at: now)
        case .rates(nil):
            status.rates = nil
            status.ratesUnsupported = true
        }
        publish()
    }

    private var published: Status?

    private func publish() {
        guard status != published else { return }
        published = status
        onStatus(status)
    }
}
