import Foundation
import RecorderCore
import RecorderEngine

setvbuf(stdout, nil, _IOLBF, 0)
// overlap-rec --read-codes FILE [SECONDS]
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--read-codes" {
    let path = CommandLine.arguments[2]
    let until = CommandLine.arguments.count > 3 ? Double(CommandLine.arguments[3]) ?? .infinity : .infinity
    Task { do { try await ReadCodes.run(path, until: until) } catch { print(error) }; exit(0) }
    dispatchMain()
}
guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data((Options.usage + "\n").utf8))
    exit(2)
}

let recorder: Recorder
do { recorder = try Recorder(options) } catch {
    FileHandle.standardError.write(Data("can't create the session folder: \(error)\n".utf8))
    exit(1)
}

var lastLine = 0.0
recorder.onSnapshot = { s in
    let now = RecorderClock.now()
    if now - lastLine >= 5 { lastLine = now; print(s.line) }
}
recorder.onFinished = { exit(0) }

// the Mac mustn't sleep while recording
let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                     reason: "Recording the analog feed")
_ = activity

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
signal(SIGPIPE, SIG_IGN)
let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigint.setEventHandler { recorder.stop() }
sigint.resume()
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler { recorder.stop() }
sigterm.resume()

// stdin commands, until phase 2 brings the phone's messages
var pending = ""
FileHandle.standardInput.readabilityHandler = { h in
    let d = h.availableData
    guard !d.isEmpty else { h.readabilityHandler = nil; return }
    pending += String(decoding: d, as: UTF8.self)
    while let nl = pending.firstIndex(of: "\n") {
        let words = pending[..<nl].split(separator: " ").map(String.init)
        pending.removeSubrange(...nl)
        switch words.first {
        case "end": if words.count == 2 { recorder.raceEnded(words[1]) }
        case "ch" where words.count == 2 && words[1] == "auto": recorder.setChannel(nil)
        case "ch": if words.count == 2, let mhz = Raceband.parse(words[1]) { recorder.setChannel(mhz) }
        case "rec": recorder.startManual()
        case "cut": recorder.stopManual()
        case "save": recorder.saveLast(words.count == 2 ? Double(words[1]) ?? 30 : 30)
        case "stop", "q", "quit": recorder.stop()
        default: print("commands: end <code> · ch R5 · ch auto · rec · cut · save [seconds] · stop")
        }
    }
}

recorder.start()
dispatchMain()
