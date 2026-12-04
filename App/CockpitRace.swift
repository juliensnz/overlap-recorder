import RecorderCore
import SwiftUI

/// From Start to the first crossing: the race code, on the Mac's screen too once its clock agrees with the phone's
/// (phase 3), so the pilot hovers in front of the Mac instead of flying to the phone.
struct CockpitCountdown: View {
    let cockpit: CockpitModel
    let s: CockpitState

    var body: some View {
        if cockpit.showsRaceCode, let rc = cockpit.raceCodeStart {
            HStack(alignment: .center, spacing: 48) {
                CockpitCodeView(code: rc.code, start: rc.at, seen: cockpit.seen(rc.code),
                                label: Text("Race sync code \(rc.code)", comment: "Cockpit: accessibility label of the race's code"))
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 560, maxHeight: 560)
                VStack(alignment: .leading, spacing: 24) {
                    CockpitHeader(kicker: Text("COCKPIT · STARTING", comment: "Cockpit kicker, uppercase"), title: s.track,
                                  line: packLine(s)) { EmptyView() }
                    goLine
                    Text("Hover in front of the Mac so the quad’s camera films this code, then fly through the gate. The code hides at the first crossing.",
                         comment: "Cockpit: the race code is on the Mac's screen")
                        .font(.system(size: 15)).foregroundStyle(.secondary).lineLimit(4...)
                    syncLine
                    endButton
                }
                .frame(minWidth: 300, maxWidth: 460)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 24) {
                CockpitHeader(kicker: Text("COCKPIT · STARTING", comment: "Cockpit kicker, uppercase"), title: s.track,
                              line: packLine(s)) { EmptyView() }
                Spacer()
                goLine
                Text("Fly past the phone’s code, then through the gate.", comment: "Cockpit: during the countdown")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                if s.raceCode != nil, let e = cockpit.clock, !e.isPrecise {
                    Text("The link to the phone is too slow to show the code here (\(Self.ms(e.roundTrip)) round trip).",
                         comment: "Cockpit: the race code isn't shown on the Mac, the clock sync isn't precise enough (e.g. 45 ms)")
                        .font(.system(size: 13)).foregroundStyle(Theme.warning)
                }
                Spacer()
                endButton.frame(maxWidth: 320)
            }
        }
    }

    private var goLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(verbatim: s.phase == .armed ? "GO" : "\(s.countdown)")
                .font(.system(size: cockpit.showsRaceCode ? 96 : 168, weight: .semibold)).monospacedDigit().tracking(-4)
            (s.phase == .armed ? Text("Timing starts at the gate", comment: "Cockpit: armed, waiting for the first crossing")
                 : Text("to Go", comment: "Cockpit: after the countdown number"))
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
        }
    }

    private var syncLine: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("In step with the phone’s code · ±\(Self.ms((cockpit.clock?.roundTrip ?? 0) / 2))",
                     comment: "Cockpit: the Mac's code agrees with the phone's to within (e.g. ±3 ms)")
            } icon: { Circle().fill(Theme.success).frame(width: 8, height: 8) }
            Text("Turn the screen’s brightness up so the quad’s camera reads the code.", comment: "Cockpit: free flight, under its code")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 14))
        .padding(.top, 16)
        .overlay(alignment: .top) { Rectangle().fill(Theme.separator).frame(height: 1) }
    }

    private var endButton: some View {
        BigButton(title: Text("End race", comment: "Cockpit button"), key: "SPACE", primary: false) { cockpit.send(.end) }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!s.canEnd)
    }

    /// "4 ms"
    static func ms(_ t: Double) -> String { "\(max(1, Int((t * 1000).rounded()))) ms" }
}

/// Racing, and "End race?" over it once paused. The receiver's picture tops the laps while a dongle streams.
struct CockpitRacing: View {
    let cockpit: CockpitModel
    let s: CockpitState
    /// The receiver, for its live picture above the laps (nil: no dongle streaming)
    var feed: RecorderModel?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                header
                bigLap
                tiles
            }
            VStack(spacing: 12) {
                if let feed { CockpitFeed(model: feed) }
                LapList(laps: s.laps).frame(maxHeight: .infinity)
                BigButton(title: Text("End race", comment: "Cockpit button"), key: "SPACE") { cockpit.send(.end) }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(!s.canEnd || cockpit.waiting)
            }
            .frame(width: 300)
        }
        .opacity(s.phase == .paused ? 0.35 : 1)
        .overlay { if s.phase == .paused { EndRacePanel(cockpit: cockpit, s: s) } }
    }

    private var header: some View {
        HStack {
            Tag(text: Text("RACING", comment: "Cockpit tag, uppercase"), fill: Theme.mint, ink: .black)
            Group { packLine(s) ?? Text(verbatim: s.track) }.font(.system(size: 15)).foregroundStyle(.secondary)
            if s.landCall { Tag(text: Text("LAND", comment: "Cockpit tag, uppercase: the pack's land call was made"), fill: Theme.warning, ink: .black) }
            Spacer()
            if let since = s.racingSince, s.phase == .racing {
                TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                    Text(verbatim: clockText(ctx.date.timeIntervalSince(since)))
                        .font(.system(size: 20, weight: .semibold)).monospacedDigit()
                }
            }
        }
    }

    private func clockText(_ t: Double) -> String {
        s.format.kind == .timed ? LapText.clock(Double(s.format.duration) - t) : LapText.clock(t)
    }

    private var bigLap: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(kicker)
            Text(verbatim: s.laps.last.map(LapText.lap) ?? "–")
                .font(.system(size: 168, weight: .semibold)).monospacedDigit().tracking(-5)
                .lineLimit(1).minimumScaleFactor(0.4)
            if let d = CockpitModel.delta(s.laps) {
                (d <= 0 ? Text("New best by \(LapText.delta(d))", comment: "Cockpit: the last lap beat the race's best (value like −0.12)")
                     : Text("\(LapText.delta(d)) on your best", comment: "Cockpit: the last lap against the race's best (value like +0.17)"))
                    .font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(d <= 0 ? Theme.mint : .secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }

    private var kicker: Text {
        switch s.format.kind {
        case .laps: Text("LAP \(min(s.laps.count + 1, s.format.lapCount)) OF \(s.format.lapCount) · LAST LAP", comment: "Cockpit kicker, uppercase: lap in progress out of the laps to fly")
        default: Text("LAP \(s.laps.count + 1) · LAST LAP", comment: "Cockpit kicker, uppercase: lap in progress")
        }
    }

    private var tiles: some View {
        HStack(spacing: 12) {
            StatTile(title: Text("Best lap", comment: "Cockpit stat"), value: CockpitModel.best(s.laps).map(LapText.lap) ?? "–",
                     color: Theme.mint, size: 34)
            if let n = s.consecutiveLaps {
                StatTile(title: Text("Best \(n) in a row", comment: "Cockpit stat: best total of N consecutive laps"),
                         value: CockpitState.bestRun(s.laps, n: n).map(LapText.lap) ?? "–", size: 34)
            }
            StatTile(title: Text("Laps", comment: "Cockpit stat"), value: "\(s.laps.count)", size: 34)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The laps so far, newest first, a bar each (longer is faster); the best in mint
struct LapList: View {
    let laps: [Double]

    var body: some View {
        let best = laps.min()
        let bars = CockpitState.lapBars(laps)
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(Text("LAPS", comment: "Cockpit kicker, uppercase"))
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(laps.enumerated().reversed()), id: \.offset) { i, t in
                        HStack(spacing: 10) {
                            Text(verbatim: "\(i + 1)").font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().frame(width: 24, alignment: .leading)
                            GeometryReader { g in
                                Capsule().fill(Theme.fill)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(t == best ? Theme.mint : Color.secondary)
                                            .frame(width: g.size.width * bars[i])
                                    }
                            }
                            .frame(height: 6)
                            Text(verbatim: LapText.lap(t)).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(t == best ? Theme.mint : .primary).frame(width: 56, alignment: .trailing)
                        }
                        .frame(height: 34)
                        Divider().overlay(Theme.separator)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// "End race?" (also open on the phone): Save, Discard (after a confirmation) or Keep racing.
struct EndRacePanel: View {
    let cockpit: CockpitModel
    let s: CockpitState
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                MonoLabel(Text("RACE PAUSED · ALSO ASKED ON THE PHONE", comment: "Cockpit kicker, uppercase"))
                (s.autoEnded ? Text("Race finished", comment: "Cockpit: the race ended by itself") : Text("End race?", comment: "Cockpit: the race is paused"))
                    .font(.system(size: 34, weight: .bold))
                Text(summary).font(.system(size: 16, weight: .semibold)).monospacedDigit()
            }
            VStack(spacing: 10) {
                if lapless {
                    // the phone's Leave race would close its race screen (and this link): the race is dropped there instead
                    BigButton(title: Text("End without saving", comment: "Cockpit button: a race with no lap is dropped, the phone stays on its race screen"), key: "RETURN") { cockpit.send(.discard) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(cockpit.waiting)
                } else {
                    BigButton(title: Text("End & save race", comment: "Cockpit button"), key: "RETURN") { cockpit.send(.save) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!s.canSave || cockpit.waiting)
                }
                if s.canDiscard == true, !lapless {
                    BigButton(title: Text("Discard race", comment: "Cockpit button"), key: nil, primary: false) { confirmingDiscard = true }
                        .disabled(cockpit.waiting)
                }
                if s.canResume {
                    BigButton(title: Text("Keep racing", comment: "Cockpit button"), key: "ESC", primary: false) { cockpit.send(.resume) }
                        .keyboardShortcut(.cancelAction)
                        .disabled(cockpit.waiting)
                }
            }
            if s.canDiscard != true {
                Text("Discard the race on the phone if you don’t want it.", comment: "Cockpit: Discard isn't offered on the Mac")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(Text("Discard this race?", comment: "Cockpit: confirmation title"), isPresented: $confirmingDiscard) {
            Button(role: .destructive) { cockpit.send(.discard) } label: { Text("Discard race", comment: "Cockpit button") }
            Button(role: .cancel) {} label: { Text("Cancel", comment: "Cockpit button") }
        } message: {
            Text("\(s.laps.count) laps will be lost.", comment: "Cockpit: confirmation message, laps lost by discarding")
        }
        .padding(28)
        .frame(width: 440)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.separator))
    }

    /// No lap at all, as the phone says (dismissed laps count: the phone would close its screen on them): nothing to save,
    /// nothing to confirm. Any doubt (an older phone) keeps End & save and the confirmed Discard
    private var lapless: Bool { s.canDiscard == true && s.nothingToSave == true }

    private var summary: String {
        let laps = String(localized: "\(s.laps.count) laps", comment: "Cockpit: number of laps in the race")
        guard let best = s.laps.min() else { return laps }
        return String(localized: "\(laps) · best \(LapText.lap(best))", comment: "Cockpit: race summary (laps, then the best lap)")
    }
}

/// "Pack #3 · race 4821"-style line under the header; nil without a pack
func packLine(_ s: CockpitState) -> Text? {
    guard let p = s.pack else { return nil }
    return Text("\(s.track) · pack #\(p)", comment: "Cockpit: track and pack of the race in progress")
}
