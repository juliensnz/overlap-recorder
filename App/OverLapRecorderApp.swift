import SwiftUI

/// OverLap Recorder: records the analog feed from the Wi-Fi dongle (or the goggles' own picture), shows it live, and sends each race's clip to the
/// OverLap app on the phone. One window (Live, Clips), Settings, and a menu bar icon while the receiver runs with
/// the window closed. See README.md, phase 3.
@main
struct OverLapRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = RecorderModel.shared
    @State private var library = ClipLibrary()

    var body: some Scene {
        Window("OverLap Recorder", id: MainWindow.id) {
            MainWindow(model: model, library: library)
                .frame(minWidth: 900, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { RecorderCommands(model: model) }

        Settings {
            SettingsView(model: model)
                .preferredColorScheme(.dark)
        }

        MenuBarExtra(isInserted: Binding(get: { model.keepsRunning }, set: { _ in })) {
            MenuBarMenu(model: model)
        } label: {
            Image(systemName: model.isRecordingByHand || model.snapshot.recording ? "record.circle.fill"
                  : "antenna.radiowaves.left.and.right")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !RecorderModel.shared.keepsRunning }
    }

    /// The session's last clips are exported (and offered to the phone) before the app goes.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = RecorderModel.shared
            guard model.phase != .idle else { return .terminateNow }
            model.stopThen { sender.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
    }
}

/// Record and Save last in the menus, with shortcuts.
struct RecorderCommands: Commands {
    let model: RecorderModel

    var body: some Commands {
        CommandMenu(Text("Recording", comment: "Menu bar menu title")) {
            Button(model.isRecordingByHand ? String(localized: "Stop and Save", comment: "Recording menu: stop recording by hand")
                   : String(localized: "Record", comment: "Recording menu: start recording by hand")) { model.toggleRecord() }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!model.canRecord && !model.isRecordingByHand)
            Button(String(localized: "Save Last \(model.saveLastSeconds) Seconds",
                          comment: "Recording menu: save the last N seconds as a clip")) { model.saveLast() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!model.canRecord)
            Divider()
            Button(model.phase == .idle ? String(localized: "Start Receiver", comment: "Recording menu")
                   : String(localized: "Stop Receiver", comment: "Recording menu")) {
                if model.phase == .idle { model.start() } else { model.stop() }
            }
            .disabled(model.phase == .stopping)
        }
    }
}

/// The menu bar icon's menu, while the receiver runs with the window closed.
struct MenuBarMenu: View {
    let model: RecorderModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.statusLine)
        Divider()
        Button(String(localized: "Open OverLap Recorder", comment: "Menu bar icon menu")) {
            openWindow(id: MainWindow.id)
            NSApp.activate()
        }
        Button(model.isRecordingByHand ? String(localized: "Stop and Save", comment: "Recording menu: stop recording by hand")
               : String(localized: "Record", comment: "Recording menu: start recording by hand")) { model.toggleRecord() }
            .disabled(!model.canRecord && !model.isRecordingByHand)
        Button(String(localized: "Stop Receiver", comment: "Recording menu")) { model.stop() }
        Divider()
        Button(String(localized: "Quit OverLap Recorder", comment: "Menu bar icon menu")) { NSApp.terminate(nil) }
    }
}
