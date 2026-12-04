// rec-client: the phone's end of the Recorder link, on the Mac, through the same `RecorderClient` code the app uses.
// Tests delivery without the phone:
//   rec-client [--out DIR] [--codes 4821,1234] [--flights] [--no-ack] [--cockpit] [--cockpit-flight] [--mac NAME]
// Downloads every race clip announced (or only those codes; --flights takes the no-code clips too) into DIR (default
// ./rec-client-clips), acks each one unless --no-ack. Type "end 4821" to send the phone's "race ended". --cockpit plays
// a race screen for the Mac's cockpit (`FakeRace`), --cockpit-flight its free flight screen. --mac connects only to the Recorder of that Bonjour name.
import Foundation
import RecorderCore

setvbuf(stdout, nil, _IOLBF, 0)
var out = URL(fileURLWithPath: "rec-client-clips")
var codes: Set<String>?
var flights = false
var ack = true
var cockpit = false
var flight = false
var mac: String?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--out" where !args.isEmpty: out = URL(fileURLWithPath: (args.removeFirst() as NSString).expandingTildeInPath)
    case "--codes" where !args.isEmpty: codes = Set(args.removeFirst().split(separator: ",").map(String.init))
    case "--flights": flights = true
    case "--no-ack": ack = false
    case "--cockpit": cockpit = true
    case "--cockpit-flight": cockpit = true; flight = true
    case "--mac" where !args.isEmpty: mac = args.removeFirst()
    default:
        print("usage: rec-client [--out DIR] [--codes 4821,1234] [--flights] [--no-ack] [--cockpit] [--cockpit-flight] [--mac NAME]")
        exit(2)
    }
}

let client = RecorderClient(folder: out, name: "rec-client")
let race = cockpit ? FakeRace(client: client, flight: flight) : nil
if let mac { client.acceptsService = { $0 == mac } }
client.wants = { info in
    guard let c = info.code else { return flights }
    return codes?.contains(c) ?? true
}
client.onEvent = { e in
    switch e {
    case .searching: print("searching for a Recorder…")
    case .clipList(let l): print("clips with no code: \(l.map(\.id).joined(separator: ", "))")
    case .connected(let n): print("connected to \(n)")
    case .disconnected: print("disconnected")
    case .state(let s):
        let ch = s.sweeping ? "sweeping" : (s.channel ?? "-")
        let rec = s.recording ? (s.code.map { "● race \($0)" } ?? "● flight") : "idle"
        print("state: \(ch) · \(s.locked ? "locked" : "no picture") · SNR \(s.snr.map { String(Int($0)) } ?? "-") · \(rec) · waiting \(s.waiting)")
    case .clipReady(let i):
        let a = i.alignment.map { String(format: ", race start %.2f s (confidence %.2f)", $0.origin, $0.confidence) } ?? ""
        print("clip ready: \(i.id) \(String(format: "%.1f", i.duration)) s \(i.size / 1000) kB\(a)")
    case .downloading(let i, let f): print(String(format: "  %@ %3.0f %%", i.id, f * 100))
    case .downloaded(let i, let url):
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
        print("downloaded \(url.path) (\(size == i.size ? "size ok" : "SIZE \(size) ≠ \(i.size)"))")
        if ack { client.ack(i.id) }
    case .downloadFailed(let i, let why): print("download of \(i.id) failed: \(why)")
    case .command(let c): if let race { race.handle(c) } else { print("command (no --cockpit): \(c)") }
    }
}
client.start()

FileHandle.standardInput.readabilityHandler = { h in
    let d = h.availableData
    guard !d.isEmpty else { h.readabilityHandler = nil; return }
    for line in String(decoding: d, as: UTF8.self).split(separator: "\n") {
        let w = line.split(separator: " ")
        if w.count == 2, w[0] == "end" { client.raceEnded(String(w[1])); print("sent: race \(w[1]) ended") }
    }
}
dispatchMain()
