import RecorderCore
import SwiftUI

/// Send as a free flight (Clips): a clip with no code goes to the phone as a free flight, with a pack and a drone picked
/// here among the phone's last lists, and its sticks.
struct SendAsFlightSheet: View {
    let model: RecorderModel
    let clip: ClipItem
    @Environment(\.dismiss) private var dismiss
    @State private var pack: Int?
    @State private var drone: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                MonoLabel(Text("SEND AS A FREE FLIGHT", comment: "Clips, sheet kicker, uppercase: send a clip with no code to the phone as a free flight"))
                Spacer()
                Button { dismiss() } label: { Text("Cancel", comment: "Cockpit: closes the pack label camera") }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: "\(clip.startDate.formatted(date: .abbreviated, time: .shortened)) · \(LapText.clock(clip.duration.rounded(.down)))")
                .font(.system(size: 22, weight: .bold))
            Text("The phone saves it as a free flight, with this video, its sticks, and the pack and drone below. It goes the next time the phone connects.",
                 comment: "Clips, Send as a free flight: what happens")
                .font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(2...)
            if !model.cockpit.knownPacks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        MonoLabel(Text("PACK", comment: "Clips, Send as a free flight: kicker of the pack grid, uppercase"))
                        Spacer()
                        Button { pack = nil } label: { Text("No pack", comment: "Cockpit: the free flight has no pack") }.disabled(pack == nil)
                    }
                    PackGrid(packs: model.cockpit.knownPacks, selected: pack, enabled: true) { pack = $0 }
                        .frame(height: 220)
                }
            }
            MacDroneSection(model: model, selection: $drone)
            BigButton(title: Text("Send to the phone", comment: "Clips, Send as a free flight: the button"), key: "↩") {
                model.sendAsFreeFlight(clip, pack: pack, drone: drone)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.card)
        .onAppear { pack = model.flightPack?.number; drone = model.flightDrone }
    }
}
