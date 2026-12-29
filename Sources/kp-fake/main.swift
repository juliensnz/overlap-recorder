// kp-fake: stands in for `kp_live --watch MHZ --rate 2 --frames --framed --control`, playing a scripted session, so
// overlap-rec runs end to end without the dongle:
//   KPFAKE_SCRIPT="on=40:code=4821@5,off=15,on=40:code=1234@5" KPFAKE_VTX=R8 overlap-rec --kp .build/debug/kp-fake
// Steps: on=S (picture for S seconds; code=XXXX@T shows the race code from T s for 8 s, counting from 0;
// snr=N), weak=S (picture with SNR 8, the far end of the track), off=S (no picture). After the last step: off.
// KPFAKE_VIDEO=<movie> shows that movie's frames (looped) as the picture instead of the grey test scene: real goggle
// footage for screenshots of the app.
// Picture only when the watched frequency is the VTX's (KPFAKE_VTX, default R8), so the sweep has something to find.
import AVFoundation
import CoreImage
import Foundation
import RecorderCore

setvbuf(stderr, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

struct Step { var seconds: Double; var on: Bool; var snr: Double; var code: (String, Double)? }

func parseScript(_ s: String) -> [Step] {
    s.split(separator: ",").compactMap { part in
        var step = Step(seconds: 0, on: true, snr: 35, code: nil)
        for field in part.split(separator: ":") {
            let kv = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "on": step.seconds = Double(kv[1]) ?? 0
            case "weak": step.seconds = Double(kv[1]) ?? 0; step.snr = 8
            case "off": step.seconds = Double(kv[1]) ?? 0; step.on = false
            case "snr": step.snr = Double(kv[1]) ?? 35
            case "code":
                let c = kv[1].split(separator: "@").map(String.init)
                step.code = (c[0], c.count > 1 ? Double(c[1]) ?? 0 : 0)
            default: break
            }
        }
        return step.seconds > 0 ? step : nil
    }
}

let env = ProcessInfo.processInfo.environment
let steps = parseScript(env["KPFAKE_SCRIPT"] ?? "on=30:code=4821@5,off=15,on=30:code=1234@5")
let vtx = Raceband.parse(env["KPFAKE_VTX"] ?? "R8") ?? 5917
let fps = Double(env["KPFAKE_FPS"] ?? "30") ?? 30
var watched = 5658
var args = Array(CommandLine.arguments.dropFirst())
if let i = args.firstIndex(of: "--watch"), i + 1 < args.count, let f = Int(args[i + 1]) { watched = f }

let lock = NSLock()
func setWatched(_ v: Int) { lock.lock(); watched = v; lock.unlock() }
func getWatched() -> Int { lock.lock(); defer { lock.unlock() }; return watched }

// --control: "watch MHZ" lines on stdin; stdin closed means the recorder is gone
Thread.detachNewThread {
    while let line = readLine() {
        let w = line.split(separator: " ")
        if w.count == 2, w[0] == "watch", let f = Double(w[1]) { setWatched(Int(f)) }
        if line.hasPrefix("quit") { exit(0) }
    }
    exit(0)
}

FileHandle.standardError.write(Data("[info] USB adapter 0-1 locked for exclusive access\n".utf8))
FileHandle.standardError.write(Data("[info] radio: RTL8822B, USB 3, fastest continuous rate 40.0 MS/s (kp-fake)\n".utf8))

/// What the script shows at `t` seconds: nil when dark
func scene(_ t: Double) -> (snr: Double, code: (String, Int)?)? {
    var start = 0.0
    for s in steps {
        if t < start + s.seconds {
            guard s.on else { return nil }
            var code: (String, Int)?
            if let (c, at) = s.code, t - start >= at, t - start < at + 8 { code = (c, Int(((t - start - at) / 0.25).rounded(.down))) }
            return (s.snr, code)
        }
        start += s.seconds
    }
    return nil
}

/// KPFAKE_VIDEO's frames, read one at a time and started over at the end
final class Footage {
    let url: URL
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private let context = CIContext()
    init(url: URL) { self.url = url }

    func next() -> CGImage? {
        if let image = read() { return image }
        open()
        return read()
    }

    private func read() -> CGImage? {
        guard let output, let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(ci, from: ci.extent)
    }

    private func open() {
        reader?.cancelReading()
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { reader = nil; output = nil; return }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        r.add(o)
        r.startReading()
        reader = r; output = o
    }
}
let footage = env["KPFAKE_VIDEO"].map { Footage(url: URL(fileURLWithPath: $0)) }

let t0 = RecorderClock.now()
var seq: UInt32 = 0
var nextStatus = t0 + 1
var shownFrames = 0
var lastLocked = false
let out = FileHandle.standardOutput
while true {
    let now = RecorderClock.now()
    let t = now - t0
    let sc = getWatched() == vtx ? scene(t) : nil
    if let sc {
        let rgb0 = FrameSynth.frame(index: Int(seq), code: sc.code, background: footage?.next())
        do { try out.write(contentsOf: FrameStream.header(width: 720, height: 480, seq: seq, time: now) + rgb0) } catch { exit(0) }
        shownFrames += 1
    }
    seq &+= 1
    lastLocked = sc != nil
    if now >= nextStatus {
        nextStatus += 1
        let snr = sc.map { String(format: ",\"snr_db\":%.1f", $0.snr) } ?? ",\"snr_db\":3.0"
        let w = getWatched()
        let line = #"{"open":true,"usb3":true,"chip":"RTL8822B","rx_state":"streaming","rx_error":"","last_fault":"","mode":"watch","freq_hz":\#(w)000000,"watch_hz":\#(w)000000,"fs":20000000,"banks":0,"dropped":0,"decode_dropped":0,"restarts":0,"dsp_load":0.1,"decode_load":0.1,"watch_msps":20,"fallback":false\#(snr),"video":{"locked":\#(lastLocked),"lock":\#(lastLocked ? 0.95 : 0),"std":"\#(lastLocked ? "NTSC" : "")","fps":\#(shownFrames),"acquisitions":1,"losses":0,"rephases":0,"colour":true},"test":null,"pilots":[]}"#
        FileHandle.standardError.write(Data((line + "\n").utf8))
        shownFrames = 0
    }
    let next = t0 + Double(seq) / fps
    let wait = next - RecorderClock.now()
    if wait > 0 { usleep(useconds_t(wait * 1e6)) }
}
