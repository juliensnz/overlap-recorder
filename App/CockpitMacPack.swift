import RecorderCore
import SwiftUI

/// The pack of a free flight flown from the Mac: picked among the packs the phone last sent (← / →), or read off its
/// label with the Mac's camera (key L). The phone applies it when the flight reaches it.
struct MacPackSection: View {
    let model: RecorderModel
    @State private var scanning = false

    private var packs: [CockpitPack] { model.cockpit.knownPacks }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                MonoLabel(Text("NEXT PACK", comment: "Cockpit kicker, uppercase"))
                Spacer()
                if !packs.isEmpty {
                    Text("← → to change", comment: "Cockpit: keyboard hint for the pack").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Button { scanning = true } label: {
                    Label { Text("Scan label", comment: "Cockpit button: reads a pack label with the Mac's camera") } icon: { Image(systemName: "qrcode.viewfinder") }
                        .font(.system(size: 12, weight: .semibold))
                }
                .keyboardShortcut("l", modifiers: [])
            }
            if packs.isEmpty {
                Text(model.flightPack.map { String(localized: "Pack \(model.packName($0.number))", comment: "Cockpit: the Mac free flight's pack (e.g. Pack #3 · 4S 850)") } ?? String(localized: "No pack", comment: "Cockpit: the free flight has no pack"))
                    .font(.system(size: 17, weight: .semibold))
                Text("Scan the pack’s label, or open the race screen on the phone once: this Mac then keeps its list of packs.",
                     comment: "Cockpit: free flight with no phone, the Mac doesn't know the phone's packs yet")
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2...)
            } else {
                PackGrid(packs: packs, selected: model.flightPack?.number, enabled: true) { model.pickFlightPack($0) }
            }
        }
        .background { keys }
        .sheet(isPresented: $scanning) { MacPackScanSheet(model: model) }
    }

    /// ← and → step the pack (invisible buttons: their shortcuts work wherever the focus is)
    private var keys: some View {
        HStack {
            Button("") { model.stepFlightPack(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { model.stepFlightPack(1) }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .disabled(packs.isEmpty)
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

/// The pack label camera for a Mac free flight: the label's pack number is picked here, the phone checks the label later
private struct MacPackScanSheet: View {
    let model: RecorderModel
    @Environment(\.dismiss) private var dismiss
    @State private var camera = PackLabelCamera()
    @State private var problem: PackLabelCamera.Problem?
    @State private var picked: Int?
    @State private var refusedAt: Date?

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                MonoLabel(Text("SCAN PACK LABEL", comment: "Cockpit kicker, uppercase: the camera sheet reading a pack label"))
                Spacer()
                Button { dismiss() } label: { Text("Cancel", comment: "Cockpit: closes the pack label camera") }
                    .keyboardShortcut(.cancelAction)
            }
            ZStack {
                CameraPreview(session: camera.session)
                RoundedRectangle(cornerRadius: 24).strokeBorder(picked != nil ? Theme.success : refusedAt != nil ? Theme.warning : .white, lineWidth: 3)
                    .frame(width: 220, height: 220)
                if let problem { CameraProblemText(problem: problem).padding(30).background(Color.black) }
            }
            .frame(width: 480, height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            message.font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center).frame(height: 40)
        }
        .padding(24)
        .background(Theme.card)
        .task {
            camera.onLabel = { read($0) }
            problem = await camera.start()
        }
        .onDisappear { camera.stop() }
        .task(id: refusedAt) {
            guard refusedAt != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            refusedAt = nil
        }
    }

    @ViewBuilder private var message: some View {
        if let picked {
            Text("Pack #\(picked) picked", comment: "Cockpit, pack label camera: the phone took the pack whose label was read")
                .foregroundStyle(Theme.success)
        } else if refusedAt != nil {
            Text("This label isn’t one of your packs", comment: "Pack scan: the code read is a pack label made on another phone or an old install")
                .foregroundStyle(Theme.warning)
        } else {
            Text("Hold a pack label up to the camera", comment: "Cockpit, pack label camera: under the picture").foregroundStyle(.secondary)
        }
    }

    private func read(_ payload: String) {
        guard picked == nil, refusedAt == nil else { return }
        if model.scannedFlightPack(payload) {
            picked = model.flightPack?.number
            Task { try? await Task.sleep(for: .seconds(0.8)); dismiss() }
        } else {
            refusedAt = Date()
        }
    }
}

/// The drone of a free flight flown from the Mac, among the phone's drones: "From the pack" leaves it to the phone, which
/// proposes one as its race screen does. Hidden while the Mac doesn't know any drone.
struct MacDroneSection: View {
    let model: RecorderModel
    /// nil: the Cockpit's next free flight (`flightDrone`)
    var selection: Binding<String?>?

    private var picked: Binding<String?> {
        selection ?? Binding(get: { model.flightDrone }, set: { model.flightDrone = $0 })
    }

    var body: some View {
        let drones = model.cockpit.knownDrones
        if !drones.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                MonoLabel(Text("DRONE", comment: "Cockpit kicker, uppercase: the Mac free flight's drone"))
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        chip(Text("From the pack", comment: "Cockpit, Mac free flight drone: the phone proposes the drone from the pack"),
                             selected: model.droneName(picked.wrappedValue) == nil) { picked.wrappedValue = nil }
                        ForEach(drones) { d in
                            chip(Text(verbatim: d.name), selected: picked.wrappedValue == d.id) { picked.wrappedValue = d.id }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func chip(_ title: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title.font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Color.black, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.white : .clear, lineWidth: 2))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
