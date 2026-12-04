import RecorderCore
import SwiftUI

/// "Change track" (design "Mac Cockpit", board 8 `TrackSwitch`; link version 7): the races go to another track from now
/// on. The phone stays where it is: "Same gate" gives the new track the zone in use, "I moved the phone" sends the phone to
/// its zone step with the new track's zone. Board 8's "+ New track through this gate" is not built.
struct CockpitTrackSheet: View {
    let cockpit: CockpitModel
    /// The phone's latest state (read here, so the sheet follows it)
    private var s: CockpitState { cockpit.state ?? CockpitState() }
    @Environment(\.dismiss) private var dismiss
    @State private var picked: String?
    @State private var moved = false
    private static let rowLine = Color(red: 0x2c / 255, green: 0x2c / 255, blue: 0x2e / 255)

    var body: some View {
        let tracks = s.tracks ?? []
        // nothing picked at first: the pilot picks the track
        let choice = picked
        let name = tracks.first { $0.id == choice }?.name
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Change track", comment: "Cockpit sheet title").font(.system(size: 22, weight: .bold))
                Text("The phone stays where it is. Only the track the races are saved to changes.", comment: "Cockpit, Change track sheet")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(tracks) { t in row(t, on: t.id == choice) }
                }
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 10) {
                MonoLabel(Text("THE GATE", comment: "Cockpit, Change track sheet: kicker, uppercase"))
                HStack(spacing: 10) {
                    gateTile(on: !moved, title: Text("Same gate, phone not moved", comment: "Cockpit, Change track sheet: option"),
                             detail: name.map { Text("\($0) takes the zone the phone uses now. Its old zone is replaced.", comment: "Cockpit, Change track sheet: same gate option (the value is the new track)") }
                                ?? Text("The new track takes the zone the phone uses now. Its old zone is replaced.", comment: "Cockpit, Change track sheet: same gate option, no track picked yet")) { moved = false }
                    gateTile(on: moved, title: Text("I moved the phone", comment: "Cockpit, Change track sheet: option"),
                             detail: Text("The phone opens the zone step. Draw it there once, then come back to the Mac.", comment: "Cockpit, Change track sheet: moved option")) { moved = true }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                pill(Text("Cancel", comment: "Cockpit, Change track sheet: button"), primary: false) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                pill(moved ? Text("Switch and draw on the phone", comment: "Cockpit, Change track sheet: confirm, the phone was moved")
                     : name.map { Text("Switch to \($0)", comment: "Cockpit, Change track sheet: confirm (the value is the new track)") }
                        ?? Text("Switch track", comment: "Cockpit, Change track sheet: confirm, no track picked yet (disabled)"), primary: true) {
                    if let choice { cockpit.send(.track(id: choice, sameGate: !moved)) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(choice == nil || choice == s.trackID || !s.canSwitchTrack)
                .opacity(choice == nil ? 0.4 : 1)
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Theme.card)
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.separator, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .presentationBackground(.clear)
        // the phone left the setup meanwhile (a race started from it): nothing to switch any more
        .onChange(of: s.canSwitchTrack) { _, can in if !can { dismiss() } }
    }

    /// A track: name over its races and best, "Current" on the race screen's
    private func row(_ t: CockpitTrack, on: Bool) -> some View {
        Button { picked = t.id } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: t.name).font(.system(size: 16, weight: .semibold))
                    detail(t).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                if t.id == s.trackID {
                    Text("Current", comment: "Cockpit, Change track sheet: tag on the race screen's track").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                } else if on {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.mint)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 60)
            .overlay(alignment: .bottom) { Self.rowLine.frame(height: 1) }
            // picked: outlined in white like the gate tiles and the pack grid (a grey fill read as the window's own grey)
            .background(on ? Theme.gray4 : Color.clear)
            .overlay { if on { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white, lineWidth: 2).padding(2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(t.id == s.trackID)
    }

    private func detail(_ t: CockpitTrack) -> Text {
        if let best = t.best { return Text("\(t.races) races · best \(LapText.lap(best))", comment: "Cockpit, Change track sheet: under a track (races, best lap)") }
        return Text("No race yet", comment: "Cockpit, Change track sheet: under a track never raced")
    }

    private func gateTile(on: Bool, title: Text, detail: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                title.font(.system(size: 15, weight: .semibold))
                detail.font(.system(size: 13)).lineSpacing(2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Color.white : Color.clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Board 8's buttons: 44 pt capsules, white (confirm) or grey (Cancel)
    private func pill(_ title: Text, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title.font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 18).frame(height: 44)
                .background(primary ? Color.white : Theme.fill, in: Capsule())
                .foregroundStyle(primary ? Color.black : .white)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Board 1's "Change track ⌄" pill beside the track name (key T), shown only with a phone that can switch (link version 7,
/// during the setup)
struct ChangeTrackButton: View {
    let cockpit: CockpitModel
    let s: CockpitState
    @State private var open = false

    var body: some View {
        if s.canSwitchTrack {
            Button { open = true } label: {
                HStack(spacing: 6) {
                    Text("Change track", comment: "Cockpit button: opens the track picker")
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 32)
                .background(Theme.fill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("t", modifiers: [])
            .sheet(isPresented: $open) { CockpitTrackSheet(cockpit: cockpit) }
        }
    }
}
