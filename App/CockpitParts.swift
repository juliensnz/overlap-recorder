import RecorderCore
import SwiftUI

/// The cockpit's building blocks: big capsule buttons with their key, stat tiles, the pack grid, the format control.

/// The one main action: white capsule, black text, its key on the right
struct BigButton: View {
    let title: Text
    var key: String?
    var tall = true
    var primary = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                title
                if let key {
                    Text(verbatim: key).font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background((primary ? Color.black : Color.white).opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(primary ? Color.black.opacity(0.6) : .secondary)
                }
            }
            .font(.system(size: tall ? 17 : 15, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: tall ? 56 : 44)
            .background(primary ? Color.white : Theme.fill, in: Capsule())
            .foregroundStyle(primary ? Color.black : .white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A number on a card: title over value
struct StatTile: View {
    let title: Text
    let value: String
    var color: Color = .primary
    var size: CGFloat = 24
    var ground = Theme.card

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            title.font(.system(size: 13)).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: size, weight: .bold)).monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ground, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// The packs to fly next, three a row; the race's is outlined. Scrolls inside its card: a fleet of packs never makes the
/// cockpit taller than the window
struct PackGrid: View {
    let packs: [CockpitPack]
    let selected: Int?
    let enabled: Bool
    let pick: (Int) -> Void

    var body: some View {
        ScrollView {
            grid
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(packs) { p in
                Button { pick(p.number) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "#\(p.number)").font(.system(size: 24, weight: .bold)).monospacedDigit()
                        Text(verbatim: p.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(p.cycles) cycles", comment: "Cockpit pack tile: the pack's charge cycles")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(p.number == selected ? Color.white : .clear, lineWidth: 2))
                    .contentShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityAddTraits(p.number == selected ? .isSelected : [])
            }
        }
    }
}

/// Free / Timed / Laps, and the minutes or the laps under it
struct FormatControl: View {
    let format: CockpitFormat
    let enabled: Bool
    let change: (CockpitFormat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(selection: Binding(get: { format.kind }, set: { var f = format; f.kind = $0; change(f) })) {
                Text("Free", comment: "Cockpit race format").tag(CockpitFormat.Kind.free)
                Text("Timed", comment: "Cockpit race format").tag(CockpitFormat.Kind.timed)
                Text("Laps", comment: "Cockpit race format").tag(CockpitFormat.Kind.laps)
            } label: { Text("Format", comment: "Cockpit: race format picker") }
            .pickerStyle(.segmented).labelsHidden()
            HStack {
                Text(line).font(.system(size: 14)).foregroundStyle(.secondary)
                Spacer()
                if format.kind != .free {
                    Stepper(value: Binding(get: { stepperValue }, set: { set($0) }), in: range, step: format.kind == .timed ? 30 : 1) {
                        Text(valueText).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                    }
                }
            }
            .frame(minHeight: 28)
        }
        .disabled(!enabled)
    }

    private var line: String {
        switch format.kind {
        case .free: String(localized: "Lap after lap until you end it", comment: "Cockpit: what a Free race is")
        case .timed: String(localized: "Fly until the time runs out, then finish your lap", comment: "Cockpit: what a Timed race is")
        case .laps: String(localized: "Ends by itself after the last lap", comment: "Cockpit: what a Laps race is")
        }
    }

    private var stepperValue: Int { format.kind == .timed ? format.duration : format.lapCount }
    private var range: ClosedRange<Int> { format.kind == .timed ? 30...900 : 1...20 }
    private func set(_ v: Int) { var f = format; if f.kind == .timed { f.duration = v } else { f.lapCount = v }; change(f) }
    private var valueText: String {
        format.kind == .timed ? Duration.seconds(format.duration).formatted(.time(pattern: .minuteSecond))
            : String(localized: "\(format.lapCount) laps", comment: "Cockpit: laps to fly in a Laps race")
    }
}

enum LapText {
    /// 7.31, 1:02.40
    static func lap(_ t: Double) -> String {
        t < 60 ? String(format: "%.2f", t) : String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    static func delta(_ d: Double) -> String { (d >= 0 ? "+" : "−") + String(format: "%.2f", abs(d)) }

    static func clock(_ t: Double) -> String { Duration.seconds(max(0, t)).formatted(.time(pattern: .minuteSecond)) }
}
