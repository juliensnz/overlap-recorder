import RecorderCore
import RecorderEngine
import SwiftUI

/// No phone on its race screen: how to connect one, and a free flight flown from this Mac alone. The Mac shows the
/// flight's code, records the picture and the radio's sticks from Start flight to Landed, and the phone makes it a free
/// flight the next time it opens a race or a free flight screen near this Mac.
struct CockpitNoPhone: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            CockpitHeader(kicker: Text("COCKPIT · NO PHONE", comment: "Cockpit kicker, uppercase"),
                          title: String(localized: "No phone connected", comment: "Cockpit title: no phone on its race screen; races on the left, a free flight from the Mac on the right"),
                          line: nil) {
                EmptyView()
            }
            HStack(alignment: .top, spacing: 16) {
                RaceWithPhoneCard()
                MacFlightCard(model: model)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

/// Left: races need the phone at the gate, and how it finds this Mac
private struct RaceWithPhoneCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MonoLabel(Text("RACE", comment: "Cockpit kicker, uppercase"))
            Text("Open the race screen or a free flight on the phone", comment: "Cockpit title: no phone connected")
                .font(.system(size: 24, weight: .bold)).lineLimit(2...)
            Text("Place the phone at the gate and set its zone there once. Then start, end and save every race from here, and change the pack or the format between races.",
                 comment: "Cockpit: no phone connected").font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(3...)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                MacFlightRow(ok: false, text: Text("Not connected", comment: "Sidebar: no phone on its race screen"))
                Text("The phone finds this Mac by itself, over Wi-Fi or directly. OverLap Recorder only has to be open.",
                     comment: "Cockpit: no phone connected").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2...)
            }
            .padding(.top, 16)
            .overlay(alignment: .top) { Rectangle().fill(Theme.separator).frame(height: 1) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// Right: Start flight with no phone, what will be recorded, and the last flight landed
private struct MacFlightCard: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MonoLabel(Text("FREE FLIGHT ON THIS MAC", comment: "Cockpit kicker, uppercase: a free flight with no phone"))
            Text("Free flight", comment: "Cockpit title: a free flight in the air").font(.system(size: 24, weight: .bold))
            Text("No phone with you? Fly from here: the Mac records the picture and the sticks, and the flight goes to the phone the next time it connects.",
                 comment: "Cockpit: free flight with no phone, what it does")
                .font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(3...)
            MacPackSection(model: model)
            MacDroneSection(model: model)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                MacFlightRow(ok: model.canRecord && model.snapshot.locked, text: pictureLine)
                MacFlightRow(ok: model.snapshot.sticks != nil, text: sticksLine)
                if let l = model.landedFlight {
                    Text("Last flight: air time \(LapText.clock(l.airTime.rounded(.down))), code \(l.code). It goes to the phone when it opens a race or a free flight.",
                         comment: "Cockpit: the free flight just landed on the Mac (air time, code)")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2...)
                }
            }
            .padding(.top, 16)
            .overlay(alignment: .top) { Rectangle().fill(Theme.separator).frame(height: 1) }
            BigButton(title: Text("Start flight", comment: "Cockpit button: starts a free flight"), key: "SPACE") { model.startFreeFlight() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.canRecord)
                .opacity(model.canRecord ? 1 : 0.4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
    }

    private var pictureLine: Text {
        if model.phase != .running { return Text("The receiver is stopped: start it in Live", comment: "Cockpit: free flight with no phone, receiver off") }
        if !model.canRecord { return Text("No picture yet: Start flight waits for the receiver", comment: "Cockpit: free flight with no phone, no feed") }
        if let c = model.snapshot.channel {
            return Text("Picture on \(Raceband.name(c)), recorded", comment: "Cockpit: free flight with no phone, the channel (e.g. R8)")
        }
        return Text("Picture recorded", comment: "Cockpit: free flight with no phone")
    }

    private var sticksLine: Text {
        if let name = model.snapshot.sticks { return Text("Sticks from \(name), recorded", comment: "Cockpit: free flight with no phone, the radio's name") }
        return Text("No radio plugged in: the flight is saved without its sticks", comment: "Cockpit: free flight with no phone, no USB joystick")
    }
}

private struct MacFlightRow: View {
    let ok: Bool
    let text: Text

    var body: some View {
        Label { text } icon: { Circle().fill(ok ? Theme.success : Color.secondary).frame(width: 8, height: 8) }
            .font(.system(size: 14))
    }
}

/// A free flight started on this Mac, in the air: its code, the air time, the sticks, Landed
struct CockpitMacFlying: View {
    let model: RecorderModel
    let flight: RecorderSnapshot.FreeFlight

    var body: some View {
        HStack(alignment: .center, spacing: 48) {
            CockpitCodeView(code: flight.code, start: flight.since, seen: model.cockpit.seen(flight.code),
                            label: Text("Flight sync code \(flight.code)", comment: "Cockpit: accessibility label of the free flight's code"))
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 560, maxHeight: 560)
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Tag(text: Text("FLIGHT", comment: "Cockpit tag, uppercase"), fill: Theme.gray4, ink: .white)
                        Text("On this Mac · code \(flight.code)", comment: "Cockpit: a free flight with no phone (its 4-digit code)")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                        if let d = model.droneName(flight.drone) {
                            Text(verbatim: "· \(d)").font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                        if let p = flight.pack {
                            Text(verbatim: "· " + String(localized: "Pack \(model.packName(p))", comment: "Cockpit: the Mac free flight's pack (e.g. Pack #3 · 4S 850)")).font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                    }
                    Text("Free flight", comment: "Cockpit title: a free flight in the air").font(.system(size: 34, weight: .bold))
                    Text("Recording the picture and the sticks. The phone gets the flight the next time it connects.",
                         comment: "Cockpit: free flight with no phone, in the air")
                        .font(.system(size: 15)).foregroundStyle(.secondary).lineLimit(2...)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Air time", comment: "Cockpit: the free flight's timer").font(.system(size: 13)).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: flight.since, by: 1)) { ctx in
                        Text(verbatim: LapText.clock(max(0, ctx.date.timeIntervalSince(flight.since)).rounded(.down)))
                            .font(.system(size: 96, weight: .semibold)).monospacedDigit().tracking(-3)
                            .lineLimit(1).minimumScaleFactor(0.5)
                    }
                }
                SticksCard(model: model)
                HStack(spacing: 10) {
                    BigButton(title: Text("Landed", comment: "Cockpit button: stops the free flight's timer"), key: "SPACE") { model.landFreeFlight() }
                        .keyboardShortcut(.space, modifiers: [])
                    BigButton(title: Text("Didn’t take off", comment: "Cockpit button: cancels the free flight, it never happened"), primary: false) {
                        model.cancelFreeFlight()
                    }
                }
            }
            .frame(minWidth: 300, maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
