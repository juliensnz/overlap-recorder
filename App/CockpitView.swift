import RecorderCore
import SwiftUI

/// The Cockpit section: the phone's race screen from the couch (design "Mac Cockpit"). The phone stays at the gate;
/// here the pack, the format, Start, End, Save and Race again. What the phone can't do from here (placing it, the
/// zone, Discard) stays on the phone.
struct CockpitView: View {
    let model: RecorderModel
    private var cockpit: CockpitModel { model.cockpit }

    var body: some View {
        Group {
            if let f = model.freeFlight {
                // a free flight started here goes on even if a phone connects meanwhile
                CockpitMacFlying(model: model, flight: f)
            } else if let s = cockpit.state {
                switch s.phase {
                case .placing, .ready: CockpitReady(cockpit: cockpit, s: s, live: CockpitLiveRow.available(model) ? model : nil)
                case .countdown, .armed: CockpitCountdown(cockpit: cockpit, s: s)
                case .racing, .paused: CockpitRacing(cockpit: cockpit, s: s, feed: CockpitFeed.available(model) ? model : nil)
                case .saved:
                    if cockpit.choosingPack { CockpitReady(cockpit: cockpit, s: s, live: CockpitLiveRow.available(model) ? model : nil) } else { CockpitSaved(cockpit: cockpit, s: s) }
                case .flightReady, .landed: CockpitFlightReady(cockpit: cockpit, s: s)
                case .flying: CockpitFlying(cockpit: cockpit, s: s)
                }
            } else {
                CockpitNoPhone(model: model)
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black)
    }
}

/// Kicker, title and a line, over every cockpit screen
struct CockpitHeader<Trailing: View>: View {
    let kicker: Text
    let title: String
    let line: Text?
    /// Beside the title (board 1: Change track)
    var accessory: AnyView?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                MonoLabel(kicker)
                HStack(spacing: 14) {
                    Text(verbatim: title).font(.system(size: 34, weight: .bold)).lineLimit(1)
                    accessory
                }
                if let line { line.font(.system(size: 15)).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
    }
}

/// Before a race: pack, format, Start. Placing: the same, Start waits for the phone's setup.
struct CockpitReady: View {
    let cockpit: CockpitModel
    let s: CockpitState
    /// The receiver and the radio, for their live picture and sticks under the format (nil: neither is there)
    var live: RecorderModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            CockpitHeader(kicker: s.phase != .placing ? Text("COCKPIT · READY", comment: "Cockpit kicker, uppercase")
                          : Text("COCKPIT · SETTING UP", comment: "Cockpit kicker, uppercase: the phone isn't placed yet"),
                          title: s.track,
                          line: s.zoneToCheck == true ? Text("Check the zone on the phone, then start from here", comment: "Cockpit: under the track name, after a track change with the phone moved")
                              : s.phase != .placing ? Text("Phone at the gate · zone set", comment: "Cockpit: under the track name")
                              : Text("Finish placing the phone and its zone on the phone", comment: "Cockpit: under the track name, setup step 1"),
                          accessory: AnyView(ChangeTrackButton(cockpit: cockpit, s: s))) {
                EmptyView()
            }
            HStack(alignment: .top, spacing: 16) {
                if !s.packs.isEmpty { packCard }
                raceCard
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .background { PackKeys(cockpit: cockpit, enabled: s.canPickPack) }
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

    private var raceCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            MonoLabel(Text("RACE", comment: "Cockpit kicker, uppercase"))
            if let p = s.pack, let pack = s.packs.first(where: { $0.number == p }) {
                Text("Pack #\(p) · \(pack.name)", comment: "Cockpit: the race's pack (number, type)").font(.system(size: 24, weight: .bold))
            }
            FormatControl(format: s.format, enabled: s.canChangeFormat) { cockpit.send(.format($0)) }
            if let live { CockpitLiveRow(model: live).padding(.top, 8) }
            Spacer(minLength: 0)
            if s.phase == .placing, s.canContinue != true {
                Text("Start works once the phone is at the gate.", comment: "Cockpit: Start disabled during the phone's setup")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            let canGo = s.canStart || s.canContinue == true
            BigButton(title: Text("Start race", comment: "Cockpit button"), key: "SPACE") { cockpit.startRace() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!canGo || cockpit.waiting)
                .opacity(canGo ? 1 : 0.4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// ← and → step the pack (invisible buttons: their shortcuts work wherever the focus is)
struct PackKeys: View {
    let cockpit: CockpitModel
    let enabled: Bool

    var body: some View {
        HStack {
            Button("") { if let n = cockpit.packStep(-1) { cockpit.send(.pack(number: n)) } }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { if let n = cockpit.packStep(1) { cockpit.send(.pack(number: n)) } }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .disabled(!enabled)
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}
