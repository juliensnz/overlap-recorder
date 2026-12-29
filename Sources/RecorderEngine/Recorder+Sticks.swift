import Foundation
import RecorderCore

/// The radio's sticks over a race or flight the Mac has no picture of (no dongle, no signal): they go to the phone alone
/// (`RecorderClipInfo.sticksOnly`, link version 10), on the code's clock, for the phone to lay them over the goggle video
/// the race gets later. Everything runs on the Recorder's queue.
extension Recorder {
    /// The phone ended the race or flight with `code`: with no clip of it on the Mac, its sticks go alone once the
    /// race's tail is over (`tail`), from `preRoll` before the code first showed.
    func sticksAlone(ended code: String, tail: Double, preRoll: Double) {
        guard let c = phoneCodes.ended(code) else { return }
        if pictured.contains(code) { return }     // its clip carries them
        let end = RecorderClock.now() + tail
        q.asyncAfter(deadline: .now() + tail) { [self] in
            exportSticks(code: code, origin: c.zero, from: min(c.since, c.zero) - preRoll, to: end, freeFlight: nil)
        }
    }

    /// Writes `sticks-<code>-<date>.sticks.json` in the session folder, times from `origin`, and announces it.
    /// `freeFlight`: a Mac free flight's pack and drone (the phone makes the flight from it).
    func exportSticks(code: String, origin: Double, from: Double, to: Double,
                      freeFlight: (pack: RecorderClipInfo.FlightPack?, drone: String?)?) {
        let samples = sticks.slice(from: from, to: to)
        guard samples.count > 1 else { say("\(code): no picture and no sticks, nothing for the phone"); return }
        let side = StickSidecar(samples, origin: origin, device: sticks.device, rates: sticks.rates(from: origin, to: to))
        let start = date(origin)
        let name = Self.sticksName(code: code, startDate: start)
        let url = session.appendingPathComponent(name + ".sticks.json")
        do { try JSONEncoder().encode(side).write(to: url) } catch {
            say("\(name): can't save the sticks (\(error))"); return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let info = RecorderClipInfo(id: name, code: code, startDate: start, duration: max(0, to - origin), size: 0, alignment: nil,
                                    sticks: size, freeFlight: freeFlight == nil ? nil : true, pack: freeFlight?.pack,
                                    drone: freeFlight?.drone, sticksOnly: true)
        outbox.add(info, file: url)
        server?.announce(info)
        say("\(name): no picture, the sticks alone go to the phone (\(samples.count) samples)")
    }

    /// `sticks-4821-20261213-153000`
    static func sticksName(code: String, startDate: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return "sticks-\(code)-\(f.string(from: startDate))"
    }
}
