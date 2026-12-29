import Foundation
import RecorderCore
import RecorderEngine

enum Options {
    static let usage = """
    usage: overlap-rec [--channel R8|5917] [--out DIR] [--kp PATH] [--usbmode PATH] [--segment SECONDS] [--bitrate BPS]
                       [--no-phone] [--goggles [HOST] | --goggles-usb]

    Records the analog feed for the whole session and cuts one clip per race code into DIR/<session>/.
    Without --channel it sweeps R1–R8 and picks the strongest locked channel.
    Clips go to the OverLap app on a phone that connects (peer-to-peer Wi-Fi works with no network); clips not
    acknowledged yet are kept in DIR/outbox.json for the next session. --no-phone turns the link off.
    --goggles records DJI Goggles 3 over Wi-Fi (tinkerglass with the Network and Screen Cast mods) instead of the
    dongle; HOST (192.168.4.1, or host:port) skips the search for them.
    --goggles-usb does it over the USB cable (tinkerglass' USB mode with the mods running).
    Commands on stdin: "end <code>" (the phone's race ended, until phase 2), "ch R5", "stop". Ctrl-C stops too.
    Defaults: --out ~/Movies/OverLap Recorder, kp_live and wsdr_usbmode from receiver/.work (build.sh).
    """

    static func parse(_ args: [String]) -> RecorderOptions? {
        let work = findWork()
        var o = RecorderOptions(kp: work?.appendingPathComponent("build/kp_live") ?? URL(fileURLWithPath: "kp_live"),
                                usbmode: work?.appendingPathComponent("wsdr/wsdr_usbmode"), out: RecorderOptions.defaultOut)
        var i = 0
        func next() -> String? { i += 1; return i < args.count ? args[i] : nil }
        while i < args.count {
            switch args[i] {
            case "--channel": guard let v = next(), let mhz = Raceband.parse(v) else { return nil }; o.channel = mhz
            case "--out": guard let v = next() else { return nil }; o.out = URL(fileURLWithPath: (v as NSString).expandingTildeInPath)
            case "--kp": guard let v = next() else { return nil }; o.kp = URL(fileURLWithPath: v)
            case "--usbmode": guard let v = next() else { return nil }; o.usbmode = URL(fileURLWithPath: v)
            case "--segment": guard let v = next(), let s = Double(v), s >= 2 else { return nil }; o.segmentLength = s
            case "--bitrate": guard let v = next(), let b = Int(v), b > 100_000 else { return nil }; o.bitrate = b
            case "--goggles":
                let host = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? next() : nil
                o.source = .goggles(host: host)
            case "--goggles-usb": o.source = .goggleUSB
            case "--no-phone": o.phoneLink = false
            default: return nil
            }
            i += 1
        }
        return o
    }

    /// receiver/.work, from the current folder or one of its parents
    static func findWork() -> URL? {
        var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for _ in 0..<6 {
            let w = dir.appendingPathComponent("receiver/.work")
            if FileManager.default.fileExists(atPath: w.path) { return w }
            dir.deleteLastPathComponent()
        }
        return nil
    }
}
