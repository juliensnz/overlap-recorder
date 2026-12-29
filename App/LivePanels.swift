import RecorderCore
import SwiftUI

/// Beside the picture: the signal over the last minute and the race code (only with a picture to read them from), the
/// sticks, the session.
struct LiveSidePanel: View {
    let model: RecorderModel

    var body: some View {
        let s = model.snapshot
        VStack(spacing: 12) {
            if model.phase == .running && s.ready {
                if let g = s.goggles { GoggleCard(goggles: g, fps: s.fps, locked: s.locked) } else { Card {
                    MonoLabel(Text("SIGNAL", comment: "Live kicker, uppercase"))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(s.snr.map { "\(Int($0.rounded()))" } ?? "–").font(.system(size: 34, weight: .bold)).monospacedDigit()
                        Text(s.locked ? String(localized: "dB SNR · locked", comment: "Live: signal to noise ratio, picture locked")
                             : String(localized: "dB SNR · no picture", comment: "Live: signal to noise ratio, no picture"))
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    SignalBars(history: model.snrHistory).frame(height: 40)
                    Text("Last minute · weak below 15 dB", comment: "Live: under the signal chart").font(.system(size: 12)).foregroundStyle(.secondary)
                } }
                Card {
                    MonoLabel(Text("RACE CODE", comment: "Live kicker, uppercase"))
                    if !model.racesByCode {
                        Text("Not used", comment: "Live: race codes are ignored").font(.system(size: 15, weight: .semibold))
                        Text("Turn on “Record races by their code” to cut a clip per race.", comment: "Live: race code card")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    } else if let code = s.code {
                        Text("Race \(code)", comment: "Live: race code card title").font(.system(size: 15, weight: .semibold))
                        Text("Read \(s.codeReads) times", comment: "Live: how many times the race code was read in the picture")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    } else {
                        Text("None in the picture", comment: "Live: no race code seen").font(.system(size: 15, weight: .semibold))
                        Text("Start a race on the phone with the code on screen: its clip starts by itself.", comment: "Live: race code card")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
            }
            SticksCard(model: model)
            VStack(spacing: 0) {
                row(Text("Clips this session", comment: "Live: session card row"), "\(s.clips)")
                Divider().overlay(Theme.separator)
                row(Text("Waiting for the phone", comment: "Live: session card row"), "\(s.waiting)", color: s.waiting > 0 ? Theme.warning : nil)
                Divider().overlay(Theme.separator)
                row(Text("Phone", comment: "Live: session card row, the linked phone"),
                    s.phones.first ?? String(localized: "None", comment: "Live: no phone linked"))
                Divider().overlay(Theme.separator)
                row(Text("Dropped frames", comment: "Live: session card row"), "\(s.dropped)")
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private func row(_ title: Text, _ value: String, color: Color? = nil) -> some View {
        HStack {
            title
            Spacer()
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(color ?? .primary).lineLimit(1)
        }
        .font(.system(size: 14))
        .padding(.vertical, 10)
    }
}

/// SNR once a second: mint, orange when weak, nothing when no picture.
struct SignalBars: View {
    let history: [Double?]

    var body: some View {
        GeometryReader { g in
            let n = 60
            let w = g.size.width / CGFloat(n)
            let pad = Array(repeating: Double?.none, count: max(0, n - history.count)) + history.suffix(n)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(pad.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(v.map { $0 < 15 ? Theme.warning : Theme.mint } ?? .clear)
                        .frame(width: max(1, w - 1), height: max(2, g.size.height * CGFloat(min(max(v ?? 0, 0), 35) / 35)))
                        .frame(width: w)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The receiver isn't running: in the picture's place.
struct ReceiverOff: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MonoLabel(Text("RECEIVER OFF", comment: "Live kicker, uppercase"))
            Text("The receiver is off", comment: "Live title").font(.system(size: 34, weight: .bold))
            Text("Start it to see the drone’s picture and record. Clips waiting for the phone are sent while it runs.",
                 comment: "Live: receiver off").font(.system(size: 15)).foregroundStyle(.secondary)
            if let p = model.problem { Text(p).font(.system(size: 13)).foregroundStyle(Theme.danger) }
            Button { model.start() } label: {
                Text("Start receiver", comment: "Live: start button").font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 22).frame(height: 44).background(.white, in: Capsule()).foregroundStyle(.black)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// No dongle streaming yet, in the picture's place: plug it in, it switches to USB 3, power the drone on.
struct SetupSteps: View {
    let model: RecorderModel

    enum StepState { case waiting, doing, done }

    var body: some View {
        let d = model.snapshot.dongle
        VStack(alignment: .leading, spacing: 20) {
            MonoLabel(Text("NO RECEIVER", comment: "Live kicker, uppercase"))
            Text("Plug in the receiver", comment: "Live title: no dongle").font(.system(size: 34, weight: .bold))
            Text("OverLap Recorder turns a T3U Plus Wi-Fi dongle into an analog video receiver. The picture shows here as soon as it finds your drone.",
                 comment: "Live: no dongle").font(.system(size: 15)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                Self.step(d == .missing ? .doing : .done,
                     Text("Plug the dongle into a USB 3 port", comment: "Setup step"),
                     Text("Straight into the Mac or a powered hub. A USB 2 hub is too slow for the picture.", comment: "Setup step detail"))
                Divider().overlay(Theme.separator)
                Self.step(d == .usb2 ? .doing : d == .ready ? .done : .waiting,
                     Text("It switches to USB 3 by itself", comment: "Setup step"),
                     Text("The dongle starts in USB 2 mode. It disconnects once and comes back faster.", comment: "Setup step detail"))
                Divider().overlay(Theme.separator)
                Self.step(.waiting,
                     Text("Power the drone on", comment: "Setup step"),
                     Text("Its raceband channel is found in a few seconds, or pick it in Channel.", comment: "Setup step detail"))
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
            if model.snapshot.waiting > 0 {
                Text("Clips waiting for the phone are still sent without the receiver.", comment: "Live: no dongle")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func step(_ state: StepState, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                case .doing: ProgressView().controlSize(.small)
                case .waiting: Circle().stroke(Theme.gray4, lineWidth: 2)
                }
            }
            .font(.system(size: 22))
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.system(size: 15, weight: .semibold)).foregroundStyle(state == .waiting ? .secondary : .primary)
                detail.font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
    }
}
