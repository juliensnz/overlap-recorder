import AppKit
import RecorderEngine
import SwiftUI

/// Set up the radio (Sticks card): the steps to get the OverLap radio script running, from the SD card to a lap on the
/// quad's OSD. Each step ticks itself off when the app can see it done; the radio's own menus can't be seen, so those
/// steps tick off once the script talks over USB. The step being done is open, the ones done fold to a line, and once
/// a lap shows on the OSD the sheet turns into a summary (`RadioSetupDone`).
struct RadioSetupSheet: View {
    let model: RecorderModel
    @Environment(\.dismiss) private var dismiss
    @State private var card: URL?
    @State private var cardState: RadioScriptInstall.State?
    @State private var copyError: String?
    /// A lap showed on the OSD while the sheet was open (stays done)
    @State private var lapSeen: String?
    /// The SD card the script was last seen up to date on: step 1 stays done once the card is ejected
    /// Steps the app can't see (the radio's menus), ticked off by hand with Next
    @State private var ticked: Set<Int> = []
    @AppStorage("radioScriptCard") private var scriptCard = ""

    static let install = Bundle.main.url(forResource: "SCRIPTS", withExtension: nil, subdirectory: "RadioScript")
        .map(RadioScriptInstall.init(source:))

    enum StepState { case waiting, doing, done, problem }

    var body: some View {
        let s = model.radioStatus
        let states = stepStates(s)
        let current = states.firstIndex { $0 != .done }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                MonoLabel(current.map { Text("SET UP THE RADIO · \($0 + 1) OF 6", comment: "Radio setup sheet kicker, uppercase (the value is the current step)") }
                    ?? Text("SET UP THE RADIO · ALL SET", comment: "Radio setup sheet kicker, uppercase, every step done"))
                Spacer()
                Button { dismiss() } label: {
                    Text("Done", comment: "Radio setup sheet: closes it").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(current == nil ? Color.white : Theme.fill, in: Capsule())
                        .foregroundStyle(current == nil ? Color.black : Color.white)
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            if let lapSeen, current == nil {
                RadioSetupDone(status: s, lap: lapSeen, card: card?.lastPathComponent ?? (scriptCard.isEmpty ? nil : scriptCard))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Lap times on the quad’s OSD", comment: "Radio setup sheet title").font(.system(size: 22, weight: .bold))
                    Text("With the OverLap script on an EdgeTX radio, the goggles show your last lap during a race, and the sticks are saved with each clip. ExpressLRS or Crossfire, Betaflight.",
                         comment: "Radio setup sheet: what it does")
                        .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                steps(states, current: current, s)
                Text("Each step ticks itself off when the Recorder sees it done.", comment: "Radio setup sheet: footer")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Theme.card)
        .task {
            while !Task.isCancelled {
                findCard()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: s.shown) { _, shown in
            if let shown, isLap(shown, s) { lapSeen = shown }
        }
    }

    // MARK: the steps

    private func stepStates(_ s: RadioSerial.Status) -> [StepState] {
        let talking = s.port != nil
        let quad: StepState = {
            switch s.name {
            case .ok: return s.link ? .done : .doing
            case .failed: return .problem
            default: return .doing
            }
        }()
        let copied = cardState == .current || (card == nil && !scriptCard.isEmpty)
        return [talking || copied ? .done : .doing,
                talking || ticked.contains(1) ? .done : .doing, talking || ticked.contains(2) ? .done : .doing,
                talking ? .done : .doing,
                quad, lapSeen != nil ? .done : .doing]
    }

    private func steps(_ states: [StepState], current: Int?, _ s: RadioSerial.Status) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { i in
                if i > 0 { Divider().overlay(Theme.separator).padding(.leading, 38) }
                step(i, states[i] == .done ? .done : i == current ? states[i] : .waiting, open: i == current, s)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Theme.fill.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private func title(_ i: Int) -> Text {
        switch i {
        case 0: Text("Copy the script to the radio", comment: "Radio setup step")
        case 1: Text("Let the script use the USB port", comment: "Radio setup step")
        case 2: Text("Add it as a telemetry screen", comment: "Radio setup step")
        case 3: Text("Plug it back in as “USB Serial (VCP)”", comment: "Radio setup step")
        case 4: Text("Power the quad", comment: "Radio setup step")
        default: Text("Fly a race", comment: "Radio setup step")
        }
    }

    /// What a folded step says on its right
    private func status(_ i: Int, _ s: RadioSerial.Status) -> String? {
        switch i {
        case 0:
            let name = card?.lastPathComponent ?? (scriptCard.isEmpty ? nil : scriptCard)
            return name.map { String(localized: "On \($0)", comment: "Radio setup: the SD card the script is on (the value is its name)") }
        case 3: return s.port.map(Self.portName)
        case 4: if case .ok(let own) = s.name { return own } else { return nil }
        default: return nil
        }
    }

    /// /dev/cu.usbmodem0x1 → usbmodem0x1
    static func portName(_ path: String) -> String {
        (path as NSString).lastPathComponent.replacingOccurrences(of: "cu.", with: "")
    }

    private func step(_ i: Int, _ state: StepState, open: Bool, _ s: RadioSerial.Status) -> some View {
        HStack(alignment: open ? .top : .center, spacing: 14) {
            StepMark(number: i + 1, state: state)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    title(i).font(.system(size: 15, weight: .semibold))
                    openContent(i, state, s)
                }
            } else {
                title(i).font(.system(size: 15, weight: .semibold)).foregroundStyle(state == .waiting ? .secondary : .primary)
            }
            Spacer(minLength: 0)
            if !open, state == .done, let text = status(i, s) {
                Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, open ? 14 : 12)
    }

    @ViewBuilder private func openContent(_ i: Int, _ state: StepState, _ s: RadioSerial.Status) -> some View {
        switch i {
        case 0:
            detail(Text("Plug the radio in by USB and pick “USB Storage (SD)” on it.", comment: "Radio setup step detail"))
            cardTile
        case 1:
            detail(Text("Unplug the radio first, then on it:", comment: "Radio setup step detail, before the EdgeTX menu path"))
            MenuPath(items: ["SYS", "Hardware", "USB-VCP", "LUA"])
            nextButton(1)
        case 2:
            MenuPath(items: ["MDL", "DISPLAY", "Screen 1", "Script", "olap"])
            detail(Text("It runs in the background. TELE shows it.", comment: "Radio setup step detail, after the EdgeTX menu path"))
            nextButton(2)
        case 3:
            detail(Text("Plug the radio into the Mac again and pick “USB Serial (VCP)” on it. Its sticks then show in the Sticks card. Quit any other app using the radio’s port.",
                        comment: "Radio setup step detail"))
        case 4:
            if state == .problem {
                QuadNotAnswering()
            } else if case .ok = s.name {
                detail(Text("No link to the quad: power it and check it’s bound to the radio.", comment: "Radio setup step detail: the quad's name was read, then the link dropped"))
            } else {
                detail(Text("Turn on the Craft name element in Betaflight’s OSD. The radio reads the quad’s name in a few seconds.",
                            comment: "Radio setup step detail: waiting for the quad's craft name"))
            }
        default:
            detail(Text("Start a race on the phone linked to this Mac: after each lap the goggles show it, like “L3 32.41”, and it stays until the next lap.",
                        comment: "Radio setup step detail"))
        }
    }

    /// For the steps done in the radio's menus, which the app can't see
    private func nextButton(_ i: Int) -> some View {
        Button { ticked.insert(i) } label: {
            Text("Done, next step", comment: "Radio setup: button, ticks off a step done on the radio")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(.white, in: Capsule()).foregroundStyle(.black)
        }
        .buttonStyle(.plain).padding(.top, 2)
    }

    private func detail(_ t: Text) -> some View {
        t.font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: the SD card

    @ViewBuilder private var cardTile: some View {
        if let install = Self.install {
            if let card {
                HStack(spacing: 12) {
                    Image(systemName: "sdcard").font(.system(size: 22)).foregroundStyle(.secondary).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: card.lastPathComponent).font(.system(size: 14, weight: .semibold))
                        (cardState == .outdated
                            ? Text("EdgeTX SD card · an older OverLap script", comment: "Radio setup: SD card tile, the script on it is older than the app's")
                            : Text("EdgeTX SD card · no OverLap script yet", comment: "Radio setup: SD card tile, no script on it"))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { copy(install, to: card) } label: {
                        (cardState == .outdated ? Text("Update the script", comment: "Radio setup: button, replaces an older script on the SD card")
                            : Text("Copy the script", comment: "Radio setup: button, copies the script to the SD card"))
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            }
            if let copyError {
                Text(verbatim: copyError).font(.system(size: 12)).foregroundStyle(Theme.danger)
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([install.source]) } label: {
                Text("Show the script’s files", comment: "Radio setup: reveals the bundled SCRIPTS folder in Finder, to copy by hand")
            }
            .buttonStyle(.link).font(.system(size: 12))
        }
    }

    private func findCard() {
        guard let install = Self.install else { return }
        let c = RadioScriptInstall.cards().first
        card = c
        cardState = c.map { install.state(on: $0) }
        if let c, cardState == .current { scriptCard = c.lastPathComponent }
    }

    private func copy(_ install: RadioScriptInstall, to card: URL) {
        do {
            try install.install(on: card)
            copyError = nil
        } catch {
            copyError = error.localizedDescription
        }
        findCard()
    }

    private func isLap(_ shown: String, _ s: RadioSerial.Status) -> Bool {
        if case .ok(let own) = s.name { return shown != own }
        return true
    }
}
