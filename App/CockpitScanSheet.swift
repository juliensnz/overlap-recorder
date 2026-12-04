import AVFoundation
import RecorderCore
import SwiftUI

/// "Scan label" on the cockpit's pack card (docs/mac-cockpit-plan.md, phase 4): a pack label held up to the Mac's camera
/// goes to the phone, which picks that pack or says why not (another phone's label, a retired pack). Closes once picked.
struct CockpitScanSheet: View {
    let cockpit: CockpitModel
    @Environment(\.dismiss) private var dismiss
    @State private var camera = PackLabelCamera()
    @State private var problem: PackLabelCamera.Problem?
    /// The label sent and the phone's refusal count then: the next state answers it
    @State private var sent: (payload: String, refusals: Int)?
    @State private var refused: CockpitRefusedLabel?
    @State private var picked: Int?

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
                RoundedRectangle(cornerRadius: 24).strokeBorder(frameColor, lineWidth: 3).frame(width: 220, height: 220)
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
        .onChange(of: cockpit.state) { _, s in answer(s) }
        .task(id: refused?.id) {
            guard refused != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            refused = nil
            sent = nil       // the same label may be tried again
        }
    }

    private var frameColor: Color { picked != nil ? Theme.success : refused != nil ? Theme.warning : .white }

    @ViewBuilder private var message: some View {
        if let picked {
            Text("Pack #\(picked) picked", comment: "Cockpit, pack label camera: the phone took the pack whose label was read")
                .foregroundStyle(Theme.success)
        } else if let refused {
            Group {
                switch refused.reason {
                case .notYours: Text("This label isn’t one of your packs", comment: "Pack scan: the code read is a pack label made on another phone or an old install")
                case .retired: Text("This pack is retired", comment: "Cockpit, pack label camera: the label read is a retired pack's")
                }
            }
            .foregroundStyle(Theme.warning)
        } else {
            Text("Hold a pack label up to the camera", comment: "Cockpit, pack label camera: under the picture").foregroundStyle(.secondary)
        }
    }

    private func read(_ payload: String) {
        guard picked == nil, sent == nil, let s = cockpit.state, s.canPickPack else { return }
        sent = (payload, s.refusedLabel?.id ?? 0)
        cockpit.send(.packLabel(payload: payload))
    }

    /// The phone's next state after a label: picked, refused, or the setup is over (Start from the phone)
    private func answer(_ s: CockpitState?) {
        guard let s, s.canPickPack else { dismiss(); return }
        guard let (payload, before) = sent, picked == nil else { return }
        if let r = s.refusedLabel, r.id > before, r.payload == payload {
            refused = r
        } else if let n = CockpitPackLabel.parse(payload)?.number, s.pack == n {
            picked = n
            Task { try? await Task.sleep(for: .seconds(0.8)); dismiss() }
        }
    }
}

/// The camera's picture, mirrored like a mirror (a label held up reads the right way round)
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspectFill
        v.layer = l
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Opens the pack label camera; only with a phone that takes labels (link version 5) while the pack can be picked
struct ScanLabelButton: View {
    let cockpit: CockpitModel
    let s: CockpitState
    @State private var scanning = false

    var body: some View {
        if s.takesLabels == true {
            Button { scanning = true } label: {
                Label { Text("Scan label", comment: "Cockpit button: reads a pack label with the Mac's camera") } icon: { Image(systemName: "qrcode.viewfinder") }
                    .font(.system(size: 12, weight: .semibold))
            }
            .disabled(!s.canPickPack)
            .keyboardShortcut("l", modifiers: [])
            .sheet(isPresented: $scanning) { CockpitScanSheet(cockpit: cockpit) }
        }
    }
}

/// Why the pack label camera shows no picture
struct CameraProblemText: View {
    let problem: PackLabelCamera.Problem

    var body: some View {
        Group {
            switch problem {
            case .denied: Text("OverLap Recorder can’t use the camera. Allow it in System Settings › Privacy & Security › Camera.",
                               comment: "Cockpit, pack label camera: camera access refused")
            case .noCamera: Text("No camera found. Connect one, or use your iPhone as a Continuity Camera.",
                                 comment: "Cockpit, pack label camera: the Mac has no camera")
            }
        }
        .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
}
