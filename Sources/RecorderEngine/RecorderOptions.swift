import Foundation
import RecorderCore

/// How a Recorder session runs: the helpers, where it writes, the channel.
public struct RecorderOptions: Sendable {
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
        switch dongle {
        case .missing: parts.append("no dongle stream")
        case .usb2: parts.append("USB 2")
        case .ready:
            parts.append(locked ? "locked \(std) \(Int(fps)) fps" : "no picture")
            if let snr { parts.append("SNR \(Int(snr)) dB") }
            parts.append("restarts \(restarts)")
        }
        if let code { parts.append("● race \(code)") } else if recording { parts.append("● flight") }
        parts.append("clips \(clips)")
        if waiting > 0 { parts.append("waiting \(waiting)") }
        parts.append(phones.isEmpty ? "no phone" : "phone: " + phones.joined(separator: ", "))
        if dropped > 0 { parts.append("dropped \(dropped)") }
        return parts.joined(separator: " · ")
    }
}
