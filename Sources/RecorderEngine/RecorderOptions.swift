import Foundation
import RecorderCore

/// Where the video comes from
public enum VideoSource: Equatable, Sendable {
    /// Analog, through the Wi-Fi dongle
    case dongle
    /// DJI Goggles 3 with tinkerglass' Screen Cast, over Wi-Fi; `host` ("192.168.4.1", with ":port" if it isn't 47800)
    /// skips the search for them
    case goggles(host: String?)
    /// The same goggles on a USB cable
    case goggleUSB
}

/// How a Recorder session runs: the source, the helpers, where it writes, the channel.
public struct RecorderOptions: Sendable {
    public var source = VideoSource.dongle
    /// kp_live (bundled in the app's Contents/Helpers, or built by receiver/build.sh)
    public var kp: URL
    /// wsdr_usbmode: switches the dongle to USB 3
    public var usbmode: URL?
    public var out: URL
    /// nil: sweep the raceband
    public var channel: Int?
    public var segmentLength = 60.0
    public var bitrate = 4_000_000
    /// Bonjour service for the phone (phase 2)
    public var phoneLink = true
    /// One clip per race code (the planner's rules), and flights with no code
    public var racesByCode = true
    public var keepFlights = true
    /// Record the radio's sticks when it's plugged in as a USB joystick
    public var sticks = true

    public init(kp: URL, usbmode: URL?, out: URL, channel: Int? = nil) {
        self.kp = kp; self.usbmode = usbmode; self.out = out; self.channel = channel
    }

    public static var defaultOut: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/OverLap Recorder")
    }
}

/// What the Recorder is doing, once a second (the app's window, the CLI's status line).
public struct RecorderSnapshot: Equatable, Sendable {
    public enum Dongle: Equatable, Sendable {
        /// kp_live isn't streaming: not plugged in, starting, or held by another program
        case missing
        /// Plugged in on USB 2, being switched to USB 3
        case usb2
        case ready
    }
    public var dongle = Dongle.missing
    /// The goggles as the source (`VideoSource.goggles`); nil with the dongle
    public struct Goggles: Equatable, Sendable {
        public enum Link: Equatable, Sendable { case looking, connecting, live }
        public var link = Link.looking
        /// On the USB cable, not Wi-Fi
        public var usb = false
        /// Their address on Wi-Fi, once found
        public var host: String?
        public var width = 0, height = 0
        /// Megabits a second over the last second
        public var mbps = 0.0
        /// Why the last connection ended, until the picture is back
        public var problem: String?
        public init() {}
    }
    public var goggles: Goggles?
    /// The source streams: there is a picture to show and record
    public var ready: Bool { goggles.map { $0.link == .live } ?? (dongle == .ready) }
    public var channel: Int?
    /// The channel being tried while sweeping
    public var sweepingChannel: Int?
    public var locked = false
    public var std = ""
    public var fps = 0.0
    public var snr: Double?
    public var restarts = 0
    public var recording = false
    public var code: String?
    public var clips = 0
    public var waiting = 0
    public var phones: [String] = []
    public var dropped = 0
    public var stopping = false
    /// Recording by hand since (Record in the app)
    public var manualSince: Date?
    /// A free flight started on the Mac, being recorded
    public struct FreeFlight: Equatable, Sendable {
        public var code: String
        public var since: Date
        /// Its pack's number on the phone
        public var pack: Int?
        /// Its drone's uid on the phone
        public var drone: String?
        public init(code: String, since: Date, pack: Int? = nil, drone: String? = nil) {
            self.code = code; self.since = since; self.pack = pack; self.drone = drone
        }
    }
    public var freeFlight: FreeFlight?
    /// Code reads in the race being recorded
    public var codeReads = 0
    /// The last thing said in the log, for the window
    public var lastMessage = ""
    /// The radio plugged in as a joystick (its name), nil when none
    public var sticks: String?

    public init() {}

    public var line: String {
        var parts: [String] = []
        if let c = sweepingChannel { parts.append("sweeping \(Raceband.name(c))") } else if let c = channel { parts.append(Raceband.name(c)) }
        if let g = goggles {
            switch g.link {
            case .looking: parts.append("looking for the goggles")
            case .connecting: parts.append("connecting to \(g.usb ? "the goggles over USB" : g.host ?? "the goggles")")
            case .live: parts.append("goggles \(g.usb ? "USB" : g.host ?? "") · " + (locked ? "\(g.width)×\(g.height) \(Int(fps.rounded())) fps \(Int(g.mbps.rounded())) Mbit/s" : "no picture"))
            }
        } else { switch dongle {
        case .missing: parts.append("no dongle stream")
        case .usb2: parts.append("USB 2")
        case .ready:
            parts.append(locked ? "locked \(std) \(Int(fps)) fps" : "no picture")
            if let snr { parts.append("SNR \(Int(snr)) dB") }
            parts.append("restarts \(restarts)")
        } }
        if let code { parts.append("● race \(code)") } else if recording { parts.append("● flight") }
        parts.append("clips \(clips)")
        if waiting > 0 { parts.append("waiting \(waiting)") }
        parts.append(phones.isEmpty ? "no phone" : "phone: " + phones.joined(separator: ", "))
        if dropped > 0 { parts.append("dropped \(dropped)") }
        return parts.joined(separator: " · ")
    }
}
