import RecorderCore
import RecorderEngine
import SwiftUI

/// Beside the picture with the goggles as the source: how the Wi-Fi link does.
struct GoggleCard: View {
    let goggles: RecorderSnapshot.Goggles
    let fps: Double
    let locked: Bool

    var body: some View {
        Card {
            MonoLabel(Text("GOGGLES", comment: "Live kicker, uppercase: the goggles' link"))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: locked ? "\(Int(fps.rounded()))" : "–").font(.system(size: 34, weight: .bold)).monospacedDigit()
                Text("frames a second", comment: "Live: after the number of frames a second received from the goggles")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
            }
            Text(verbatim: "\(goggles.width)×\(goggles.height) · \(Int(goggles.mbps.rounded())) Mbit/s")
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary)
            if !goggles.usb { Text("Keep the goggles within Wi-Fi range: under 30 frames a second, the video skips.", comment: "Live: under the goggles' frame rate")
                .font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
}

/// The goggles aren't streaming yet, in the picture's place: what to switch on.
struct GoggleSteps: View {
    let model: RecorderModel

    var body: some View {
        let g = model.snapshot.goggles
        VStack(alignment: .leading, spacing: 20) {
            MonoLabel(Text("NO GOGGLES", comment: "Live kicker, uppercase: the goggles aren't found yet"))
            Text("Connect the goggles", comment: "Live title: goggles as the source, not found yet").font(.system(size: 34, weight: .bold))
            Group {
                if model.source == .goggleUSB {
                    Text("OverLap Recorder records what DJI Goggles 3 show, over a USB cable. They need tinkerglass with its Screen Cast mod.",
                         comment: "Live: goggles as the source, on a cable. tinkerglass and Screen Cast are names")
                } else {
                    Text("OverLap Recorder records what DJI Goggles 3 show, over Wi-Fi. They need tinkerglass with its Network and Screen Cast mods.",
                         comment: "Live: goggles as the source. tinkerglass, Network and Screen Cast are names")
                }
            }
            .font(.system(size: 15)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                if model.source == .goggleUSB { usbSteps } else { wifiSteps }
                Divider().overlay(Theme.separator)
                SetupSteps.step(.doing, linkTitle(g),
                     Text("The picture shows here as soon as they answer.", comment: "Goggles setup step detail"))
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
            if let p = g?.problem {
                Text("Last try: \(p)", comment: "Live: why the goggles' connection failed, a technical reason in English")
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var wifiSteps: some View {
        SetupSteps.step(.waiting,
             Text("Put the goggles and the Mac on the same Wi-Fi", comment: "Goggles setup step"),
             Text("In the goggles, Mods › Network: join your Wi-Fi, or start their hotspot and join it from the Mac.", comment: "Goggles setup step detail. Mods and Network are menu names in the goggles"))
        Divider().overlay(Theme.separator)
        SetupSteps.step(.waiting,
             Text("Turn on Screen Cast in the goggles", comment: "Goggles setup step"),
             Text("Mods › Screen Cast. One viewer at a time: close its page in the browser, and turn off the goggles’ recording on the phone.", comment: "Goggles setup step detail"))
    }

    /// The Mac starts Screen Cast by itself over the cable
    @ViewBuilder private var usbSteps: some View {
        SetupSteps.step(.waiting,
             Text("Plug the goggles into the Mac", comment: "Goggles setup step, USB"),
             Text("With a USB cable that carries data, tinkerglass running on the goggles.", comment: "Goggles setup step detail, USB"))
        Divider().overlay(Theme.separator)
        SetupSteps.step(.waiting,
             Text("Close what else watches them", comment: "Goggles setup step, USB: other programs"),
             Text("Screen Cast has one viewer at a time: the tinkerglass page, tg screencast, or the goggles’ recording on the phone.", comment: "Goggles setup step detail, USB. tg screencast is a command"))
    }

    private func linkTitle(_ g: RecorderSnapshot.Goggles?) -> Text {
        if let g, g.link == .connecting, let host = g.host {
            return Text("Connecting to \(host)…", comment: "Goggles setup step: the goggles' address")
        }
        return Text("Looking for the goggles…", comment: "Goggles setup step: searching the Wi-Fi")
    }
}
