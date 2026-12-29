import SwiftUI

/// Settings: what gets recorded, how the app runs, where the footage goes.
struct SettingsView: View {
    @Bindable var model: RecorderModel

    var body: some View {
        TabView {
            Tab { recording } label: { Label { Text("Recording", comment: "Settings tab") } icon: { Image(systemName: "record.circle") } }
            Tab { general } label: { Label { Text("General", comment: "Settings tab") } icon: { Image(systemName: "gearshape") } }
            Tab { storage } label: { Label { Text("Storage", comment: "Settings tab") } icon: { Image(systemName: "folder") } }
        }
        .frame(width: 560)
        .toggleStyle(.switch)
    }

    private var recording: some View {
        Form {
            Toggle(isOn: $model.racesByCode) {
                Text("Record races by their code", comment: "Live and Settings switch")
                Text("One clip per race, from 5 s before the code shows to when the phone ends it.", comment: "Settings detail")
            }
            Toggle(isOn: $model.keepFlights) {
                Text("Keep flights with no code", comment: "Settings switch")
                Text("Practice packs longer than 10 s become clips too.", comment: "Settings detail")
                if model.usesGoggles {
                    Text("Not from the goggles: their picture never stops, so there is no flight to find.", comment: "Settings detail under Keep flights with no code, only with the goggles as the source")
                }
            }
            Picker(selection: $model.saveLastSeconds) {
                Text("30 seconds", comment: "Settings: Save last duration").tag(30)
                Text("1 minute", comment: "Settings: Save last duration").tag(60)
                Text("2 minutes", comment: "Settings: Save last duration").tag(120)
            } label: {
                Text("“Save last” keeps", comment: "Settings picker: how far back the Save last button reaches")
                Text("How far back the button reaches.", comment: "Settings detail")
            }
        }
        .formStyle(.grouped)
    }

    private var general: some View {
        Form {
            Toggle(isOn: $model.startOnLaunch) { Text("Start the receiver when the app opens", comment: "Settings switch") }
            Toggle(isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })) {
                Text("Open at login", comment: "Settings toggle: the app opens when the Mac starts")
            }
            Picker(selection: $model.stickMode) {
                ForEach(1...4, id: \.self) { m in Text("Mode \(m)", comment: "Settings: a radio stick mode (1 to 4)").tag(m) }
            } label: {
                Text("Radio stick mode", comment: "Settings picker: the radio's stick mode")
                Text("As set on the radio (SYS › Radio setup › Mode). The sticks need it when the radio is plugged in as USB Serial.", comment: "Settings detail")
            }
            Toggle(isOn: $model.runInBackground) {
                Text("Keep recording with the window closed", comment: "Settings switch")
                Text("A small icon in the menu bar shows it is still recording.", comment: "Settings detail")
            }
            Section {
                Text("The Mac stays awake while the receiver runs.", comment: "Settings footnote").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var storage: some View {
        Form {
            LabeledContent {
                Button { model.chooseFolder() } label: { Text(verbatim: model.out.lastPathComponent) }
                    .disabled(model.phase != .idle)
            } label: {
                Text("Recordings", comment: "Settings row: the folder sessions and clips go to")
                Text(verbatim: model.out.path)
            }
            Stepper(value: $model.keepDays, in: 1...90) {
                Text("Delete sent clips and raw footage after \(model.keepDays) days", comment: "Settings: clips the phone took and the session's raw segments are deleted after this many days; clips not sent are kept")
            }
            Section {
                HStack {
                    Button { model.openFolder() } label: { Text("Open folder", comment: "Button: shows the recordings in Finder") }
                    Spacer()
                    Button { model.openLicenses() } label: { Text("Licences", comment: "Button: opens the third-party licences (GPL helpers, libusb)") }
                        .buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
    }
}
