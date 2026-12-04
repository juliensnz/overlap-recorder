import RecorderCore
import SwiftUI

/// Free flights from the couch (design "Mac Cockpit", Flight board; plan phase 2): the phone on its free flight screen,
/// anywhere; here the pack, Start flight, the flight's code (the quad's camera films the Mac's screen) and Landed.

/// Before a flight, and once landed: the pack and Start flight (Next flight)
struct CockpitFlightReady: View {
    let cockpit: CockpitModel
    let s: CockpitState

    private var landed: Bool { s.phase == .landed }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            CockpitHeader(kicker: landed ? Text("COCKPIT · LANDED", comment: "Cockpit kicker, uppercase: the free flight's timer stopped")
                              : Text("COCKPIT · FREE FLIGHT", comment: "Cockpit kicker, uppercase"),
                          title: title,
                          line: landed ? Text("Saved on the phone", comment: "Cockpit: the free flight just landed was saved")
                              : Text("Its code shows here once it starts", comment: "Cockpit: free flight, before Start")) {
                EmptyView()
            }
            HStack(alignment: .top, spacing: 16) {
                if !s.packs.isEmpty { packCard }
                flightCard
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .background { PackKeys(cockpit: cockpit, enabled: s.canPickPack) }
    }

    private var title: String {
        guard landed, let f = s.flight else {
            return String(localized: "Flight \(s.flightsToday + 1) today", comment: "Cockpit: which free flight of the day comes next (e.g. Flight 3 today)")
        }
        let air = f.airTime.map(LapText.clock) ?? "–"
        return String(localized: "Air time \(air)", comment: "Cockpit: the free flight just landed (e.g. Air time 3:12)")
    }

    private var packCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                MonoLabel(Text("NEXT PACK", comment: "Cockpit kicker, uppercase"))
                Spacer()
                Text("← → to change", comment: "Cockpit: keyboard hint for the pack").font(.system(size: 12)).foregroundStyle(.secondary)
                ScanLabelButton(cockpit: cockpit, s: s)
            }
            PackGrid(packs: s.packs, selected: s.pack, enabled: s.canPickPack) { cockpit.send(.pack(number: $0)) }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }

    private var flightCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            MonoLabel(Text("FLIGHT", comment: "Cockpit kicker, uppercase"))
            if let p = s.pack, let pack = s.packs.first(where: { $0.number == p }) {
                Text("Pack #\(p) · \(pack.name)", comment: "Cockpit: the race's pack (number, type)").font(.system(size: 24, weight: .bold))
            } else if let p = s.pack {
                Text(verbatim: "Pack #\(p)").font(.system(size: 24, weight: .bold))
            } else {
                Text("No pack", comment: "Cockpit: the free flight has no pack").font(.system(size: 24, weight: .bold))
            }
            Text("No gate and no laps: the timer runs from Start to Landed, and the code stays on this screen the whole flight.",
                 comment: "Cockpit: what a free flight is").font(.system(size: 14)).foregroundStyle(.secondary)
                .lineLimit(3...)
            Spacer(minLength: 0)
            BigButton(title: landed ? Text("Next flight", comment: "Cockpit button: starts the next free flight")
                          : Text("Start flight", comment: "Cockpit button: starts a free flight"),
                      key: "SPACE") { cockpit.send(.startFlight) }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!s.canStart || cockpit.waiting)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// In the air: the code as big as the window allows, the air time, Landed
struct CockpitFlying: View {
    let cockpit: CockpitModel
    let s: CockpitState

    var body: some View {
        HStack(alignment: .center, spacing: 48) {
            if let f = s.flight, let start = cockpit.flightStart?.at {
                CockpitCodeView(code: f.code, start: start, seen: cockpit.seen(f.code),
                                label: Text("Flight sync code \(f.code)", comment: "Cockpit: accessibility label of the free flight's code"))
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 560, maxHeight: 560)
            }
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Tag(text: Text("FLIGHT", comment: "Cockpit tag, uppercase"), fill: Theme.gray4, ink: .white)
                        Text(verbatim: kicker).font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    Text("Free flight", comment: "Cockpit title: a free flight in the air").font(.system(size: 34, weight: .bold))
                    Text("Pass in front of the Mac whenever the goggles record: the video finds this flight by itself.",
                         comment: "Cockpit: free flight in the air, next to its code")
                        .font(.system(size: 15)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                airTime
                VStack(alignment: .leading, spacing: 10) {
                    Label { Text("Saved on the phone", comment: "Cockpit: the free flight is saved on the phone already") } icon: {
                        Circle().fill(Theme.success).frame(width: 8, height: 8)
                    }
                    Text("Turn the screen’s brightness up so the quad’s camera reads the code.", comment: "Cockpit: free flight, under its code")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 14))
                .padding(.top, 16)
                .overlay(alignment: .top) { Rectangle().fill(Theme.separator).frame(height: 1) }
                HStack(spacing: 10) {
                    BigButton(title: Text("Landed", comment: "Cockpit button: stops the free flight's timer"), key: "SPACE") { cockpit.send(.landFlight) }
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(!s.canEnd || cockpit.waiting)
                    BigButton(title: Text("Didn’t take off", comment: "Cockpit button: cancels the free flight, it never happened"), primary: false) {
                        cockpit.send(.cancelFlight)
                    }
                    .disabled(!s.canEnd || cockpit.waiting)
                }
            }
            .frame(minWidth: 300, maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "Pack #2 · code 7302"
    private var kicker: String {
        let code = String(localized: "code \(s.flight?.code ?? "")", comment: "Cockpit: the free flight's 4-digit sync code (e.g. code 7302)")
        guard let p = s.pack else { return code }
        return "Pack #\(p) · \(code)"
    }

    private var airTime: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Air time", comment: "Cockpit: the free flight's timer").font(.system(size: 13)).foregroundStyle(.secondary)
            TimelineView(.periodic(from: cockpit.flightStart?.at ?? .now, by: 1)) { ctx in
                let t = ctx.date.timeIntervalSince(cockpit.flightStart?.at ?? ctx.date)
                Text(verbatim: LapText.clock(t.rounded(.down))).font(.system(size: 96, weight: .semibold)).monospacedDigit().tracking(-3)
                    .foregroundStyle(s.flight?.usual.map { t > $0 } == true ? Theme.warning : .primary)
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            if let usual = s.flight?.usual {
                Text("Usual \(LapText.clock(usual))", comment: "Cockpit: the pack's usual air time (e.g. Usual 3:41)")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A sync code on white (a free flight's or a race's), crisp modules, a new value every quarter second from `start`
struct CockpitCodeView: View {
    let code: String
    let start: Date
    /// When the video feed last read this code: it stays recognised from the first read of this display on (reads are rare on a weak picture)
    var seen: Date?
    let label: Text

    private var recognised: Bool { seen.map { $0 >= start } ?? false }

    /// Pure, saturated green: it has to survive the washed-out analog picture in the goggles
    private static let green = Color(red: 0, green: 0.92, blue: 0.2)

    var body: some View {
        TimelineView(.periodic(from: start, by: CockpitCode.step)) { ctx in
            ZStack {
                Color.white
                if let img = CockpitCode.image(code: code, at: ctx.date, since: start) {
                    Image(decorative: img, scale: 1).interpolation(.none).resizable().scaledToFit().padding(40)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            // recognised: the code keeps its white card, a thick green frame and a banner surround it
            .padding(recognised ? EdgeInsets(top: 64, leading: 36, bottom: 36, trailing: 36) : EdgeInsets())
            .background {
                if recognised { RoundedRectangle(cornerRadius: 34).fill(Self.green) }
            }
            .overlay(alignment: .top) {
                if recognised {
                    Label { Text("CODE RECOGNISED", comment: "Cockpit, uppercase: the video feed read the code on screen") } icon: { Image(systemName: "checkmark.circle.fill") }
                        .font(.system(size: 28, weight: .heavy)).foregroundStyle(.black)
                        .padding(.top, 14)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}
