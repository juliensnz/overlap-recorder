import RecorderCore
import SwiftUI

/// The race just saved: its best lap, its numbers, its laps; Race again with the next pack.
struct CockpitSaved: View {
    let cockpit: CockpitModel
    let s: CockpitState

    var body: some View {
        let laps = s.result?.laps ?? []
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    MonoLabel(Text("RACE SAVED", comment: "Cockpit kicker, uppercase"))
                    HStack(spacing: 14) {
                        Text(verbatim: laps.min().map(LapText.lap) ?? "–")
                            .font(.system(size: 44, weight: .bold)).monospacedDigit().tracking(-1).foregroundStyle(Theme.mint)
                        if s.result?.newPersonalBest == true {
                            Tag(text: Text("NEW PB", comment: "Cockpit tag, uppercase: the race beat the pilot's best on the track"), fill: Theme.mint, ink: .black)
                        }
                    }
                    Group {
                        if let p = s.result?.pack {
                            Text("Best lap · \(s.track) · pack #\(p)", comment: "Cockpit: under the saved race's best lap")
                        } else {
                            Text("Best lap · \(s.track)", comment: "Cockpit: under the saved race's best lap, no pack")
                        }
                    }
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 12) {
                StatTile(title: Text("Laps", comment: "Cockpit stat"), value: "\(laps.count)")
                if let n = s.consecutiveLaps {
                    StatTile(title: Text("Best \(n) in a row", comment: "Cockpit stat: best total of N consecutive laps"),
                             value: CockpitState.bestRun(laps, n: n).map(LapText.lap) ?? "–")
                }
                StatTile(title: Text("Average", comment: "Cockpit stat: mean lap"), value: laps.isEmpty ? "–" : LapText.lap(laps.reduce(0, +) / Double(laps.count)))
                StatTile(title: Text("Total", comment: "Cockpit stat: all laps added up"), value: LapText.lap(laps.reduce(0, +)))
            }
            .fixedSize(horizontal: false, vertical: true)
            LapBars(laps: laps).frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                BigButton(title: Text("Race again", comment: "Cockpit button"), key: "SPACE") { cockpit.choosingPack = true }
                    .keyboardShortcut(.space, modifiers: [])
                    .frame(maxWidth: 260)
                    .disabled(!s.canStart || cockpit.waiting)
                if !s.packs.isEmpty {
                    Picker(selection: Binding(get: { s.pack ?? -1 }, set: { cockpit.send(.pack(number: $0)) })) {
                        ForEach(s.packs) { p in Text(verbatim: "#\(p.number) · \(p.name)").tag(p.number) }
                    } label: { Text("Next pack", comment: "Cockpit: pack picker under a saved race") }
                    .frame(maxWidth: 260)
                    .disabled(!s.canPickPack)
                }
                Spacer()
                FormatControl(format: s.format, enabled: s.canChangeFormat) { cockpit.send(.format($0)) }.frame(maxWidth: 360)
            }
        }
        .background { PackKeys(cockpit: cockpit, enabled: s.canPickPack) }
    }
}

/// One bar per lap, taller is slower; the best in mint
struct LapBars: View {
    let laps: [Double]

    var body: some View {
        let best = laps.min() ?? 0
        let bars = CockpitState.lapBars(laps)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                MonoLabel(Text("LAPS", comment: "Cockpit kicker, uppercase"))
                Spacer()
                Text("Lower is faster", comment: "Cockpit: lap chart legend").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(Array(laps.enumerated()), id: \.offset) { i, t in
                        VStack(spacing: 6) {
                            Text(verbatim: LapText.lap(t)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(t == best ? Theme.mint : .primary).lineLimit(1).minimumScaleFactor(0.6)
                            RoundedRectangle(cornerRadius: 2).fill(t == best ? Theme.mint : Color.secondary.opacity(0.55))
                                .frame(height: max(g.size.height - 44, 20) * (0.33 + 0.67 * CGFloat((1 - bars[i]) / 0.92)))   // the best a third, the slowest all
                            Text(verbatim: "\(i + 1)").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }
}
