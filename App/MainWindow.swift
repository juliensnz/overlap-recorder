import RecorderCore
import SwiftUI

/// The window: Cockpit (the phone's race screen), Live (the picture, the channel, Record) and Clips (the library), in a sidebar.
struct MainWindow: View {
    static let id = "main"
    enum Section: String, Hashable { case cockpit, live, clips }

    let model: RecorderModel
    let library: ClipLibrary
    @SceneStorage("section") private var section = Section.cockpit

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { section }, set: { if let s = $0 { section = s } })) {
                Label {
                    HStack {
                        Text("Cockpit", comment: "Sidebar: the phone's race screen, driven from the Mac")
                        Spacer()
                        if model.cockpit.state?.isLive == true {
                            Circle().fill(Theme.mint).frame(width: 8, height: 8)
                                .accessibilityLabel(Text("Racing", comment: "Sidebar: a race is on"))
                        }
                    }
                } icon: { Image(systemName: "gauge.with.dots.needle.67percent") }
                .tag(Section.cockpit)
                Label {
                    HStack {
                        Text("Live", comment: "Sidebar: the live picture")
                        Spacer()
                        if model.isRecordingByHand || model.snapshot.recording {
                            Circle().fill(Theme.danger).frame(width: 8, height: 8)
                                .accessibilityLabel(Text("Recording", comment: "Sidebar: a clip is being recorded"))
                        }
                    }
                } icon: { Image(systemName: "video") }
                .tag(Section.live)
                Label {
                    HStack {
                        Text("Clips", comment: "Sidebar: the recorded clips")
                        Spacer()
                        Text(library.clips.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                    }
                } icon: { Image(systemName: "film.stack") }
                .tag(Section.clips)
            }
            .safeAreaInset(edge: .bottom) { SidebarStatus(model: model) }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            switch section {
            case .cockpit: CockpitView(model: model)
            case .live: LiveView(model: model)
            case .clips: ClipsView(model: model, library: library)
            }
        }
        .task(id: model.clipsVersion) { library.reload(root: model.out) }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-showClips") { section = .clips } }   // to test without clicking
        #endif
    }
}

/// Receiver and disk, at the bottom of the sidebar.
struct SidebarStatus: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(Text("PHONE", comment: "Sidebar kicker, uppercase"))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(model.cockpit.connected ? Theme.success : Color.secondary).frame(width: 8, height: 8)
                    Text(verbatim: model.cockpit.phone ?? String(localized: "Not connected", comment: "Sidebar: no phone on its race screen"))
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                Text(phoneDetail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            MonoLabel(Text("RECEIVER", comment: "Sidebar kicker, uppercase"))
            VStack(alignment: .leading, spacing: 2) {
                Text(receiverTitle).font(.system(size: 13, weight: .semibold))
                Text(receiverDetail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            MonoLabel(Text("DISK", comment: "Sidebar kicker, uppercase"))
            VStack(alignment: .leading, spacing: 2) {
                if let free = model.freeBytes {
                    Text("\(free.formatted(.byteCount(style: .file))) free", comment: "Sidebar: free disk space")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text("Footage kept \(model.keepDays) days", comment: "Sidebar: old footage is deleted after N days")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var receiverTitle: String {
        if model.usesGoggles && model.phase != .idle { return "DJI Goggles 3" }
        return switch (model.phase, model.snapshot.dongle) {
        case (.idle, _): String(localized: "Off", comment: "Sidebar: the receiver isn't running")
        case (_, .missing): String(localized: "Not plugged in", comment: "Sidebar: no dongle")
        default: "T3U Plus"
        }
    }

    private var phoneDetail: String {
        guard let s = model.cockpit.state else {
            return String(localized: "Open the race screen or a free flight on the phone", comment: "Sidebar: no phone connected")
        }
        let screen = s.phase.isFlight ? String(localized: "Free flight", comment: "Sidebar: the phone shows its free flight screen")
            : String(localized: "Race screen", comment: "Sidebar: the phone shows its race screen")
        guard let b = s.battery else { return screen }
        return String(localized: "\(screen) · battery \(Int((b * 100).rounded())) %", comment: "Sidebar: phone on its race screen, its battery level")
    }

    private var receiverDetail: String {
        let s = model.snapshot
        if model.usesGoggles {
            guard model.phase != .idle, s.goggles != nil, s.ready else {
                if model.source == .goggleUSB { return String(localized: "Their picture over USB", comment: "Sidebar: what the goggles source is, on a cable, not connected yet") }
                return String(localized: "Their picture over Wi-Fi", comment: "Sidebar: what the goggles source is, not connected yet")
            }
            guard s.locked else { return String(localized: "No picture", comment: "Cockpit: the receiver's picture beside the laps has no video") }
            return "\(model.source == .goggleUSB ? "USB" : "Wi-Fi") · \(Int(s.fps.rounded())) fps"
        }
        switch (model.phase, s.dongle) {
        case (.idle, _), (_, .missing): return String(localized: "Wi-Fi dongle as analog receiver", comment: "Sidebar: what the receiver is")
        case (_, .usb2): return String(localized: "Switching to USB 3", comment: "Sidebar")
        case (_, .ready):
            guard s.locked else { return String(localized: "USB 3 · no picture", comment: "Sidebar: dongle ready, no video") }
            return "USB 3 · \(s.std) · \(Int(s.fps.rounded())) fps"
        }
    }
}

/// The design system's colours, dark (the app is always dark, like the phone's race screens).
enum Theme {
    static let card = Color(red: 0x1c / 255, green: 0x1c / 255, blue: 0x1e / 255)
    static let fill = Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255).opacity(0.24)
    static let separator = Color(red: 0x38 / 255, green: 0x38 / 255, blue: 0x3b / 255)
    static let mint = Color(red: 0x71 / 255, green: 0xf3 / 255, blue: 0xc1 / 255)
    static let danger = Color(red: 1, green: 0x42 / 255, blue: 0x45 / 255)
    static let warning = Color(red: 1, green: 0x92 / 255, blue: 0x30 / 255)
    static let success = Color(red: 0x30 / 255, green: 0xd1 / 255, blue: 0x58 / 255)
    static let gray4 = Color(red: 0x3a / 255, green: 0x3a / 255, blue: 0x3c / 255)
    static let videoGround = Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x10 / 255)
}

/// Uppercase kicker (mono-label)
struct MonoLabel: View {
    let text: Text
    init(_ text: Text) { self.text = text }
    var body: some View {
        text.font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1.6).foregroundStyle(.secondary)
    }
}

/// RACE, FLIGHT, BY HAND (mono-badge)
struct Tag: View {
    let text: Text
    let fill: Color
    let ink: Color
    var body: some View {
        text.font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(fill, in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(ink)
    }
}

/// A card: the design system's `card` surface, 18 pt corners
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

extension ClipItem {
    var tag: Tag {
        switch kind {
        case .race: Tag(text: Text("RACE", comment: "Clip tag, uppercase"), fill: Theme.mint, ink: .black)
        case .flight: Tag(text: Text("FLIGHT", comment: "Clip tag, uppercase: footage with no race code"), fill: Theme.gray4, ink: .white)
        case .manual: Tag(text: Text("BY HAND", comment: "Clip tag, uppercase: recorded with the Record button"), fill: .white, ink: .black)
        case .freeFlight: Tag(text: Text("FLIGHT", comment: "Cockpit tag, uppercase"), fill: Theme.mint, ink: .black)
        }
    }

    var title: String {
        switch kind {
        case .race: String(localized: "Race \(code ?? "")", comment: "Clip title: race and its 4-digit code")
        case .flight: String(localized: "Flight with no code", comment: "Clip title: footage with no race code")
        case .freeFlight: String(localized: "Free flight \(code ?? "")", comment: "Clip title: a free flight flown from the Mac's cockpit and its 4-digit code")
        case .manual:
            "\(startDate.formatted(date: .omitted, time: .shortened)) – \(startDate.addingTimeInterval(duration).formatted(date: .omitted, time: .shortened))"
        }
    }
}
