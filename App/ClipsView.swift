import AVKit
import RecorderCore
import SwiftUI

/// Clips: the list by day on the left, the selected clip's player and details on the right.
struct ClipsView: View {
    let model: RecorderModel
    @Bindable var library: ClipLibrary

    var body: some View {
        HSplitView {
            list.frame(minWidth: 320, idealWidth: 380, maxWidth: 460)
            Group {
                if let c = library.selected { ClipDetail(model: model, clip: c) } else { empty }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker(selection: $library.filter) {
                    Text("All", comment: "Clips filter").tag(ClipLibrary.Filter.all)
                    Text("Waiting for the phone", comment: "Clips filter").tag(ClipLibrary.Filter.waiting)
                    Text("Races", comment: "Clips filter").tag(ClipLibrary.Filter.races)
                    Text("Flights and by hand", comment: "Clips filter").tag(ClipLibrary.Filter.other)
                } label: { Text("Show", comment: "Clips filter label") }
                .pickerStyle(.segmented)
            }
        }
    }

    private var list: some View {
        List(selection: $library.selection) {
            ForEach(library.days, id: \.day) { day in
                Section {
                    ForEach(day.clips) { ClipRow(clip: $0, library: library).tag($0.id) }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(dayTitle(day.day)).font(.system(size: 20, weight: .semibold)).foregroundStyle(.primary)
                        Spacer()
                        Text("\(day.clips.count) clips", comment: "Clips: day header, number of clips").font(.system(size: 12))
                    }
                    .textCase(nil)
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if library.shown.isEmpty {
                Text("No clips yet", comment: "Clips: empty list").foregroundStyle(.secondary)
            }
        }
    }

    private var empty: some View {
        Text("Select a clip", comment: "Clips: nothing selected").foregroundStyle(.secondary)
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return String(localized: "Today", comment: "Clips: day header") }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday", comment: "Clips: day header") }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

struct ClipRow: View {
    let clip: ClipItem
    let library: ClipLibrary
    @State private var thumb: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Theme.videoGround
                if let thumb { Image(nsImage: thumb).resizable() }
            }
            .frame(width: 84, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    clip.tag
                    Text(clip.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                Text(clip.detailLine).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                clip.deliveryText.font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(.vertical, 4)
        .task(id: clip.id) { thumb = await library.thumbnail(clip) }
    }
}

extension ClipItem {
    var detailLine: String {
        "\(startDate.formatted(date: .omitted, time: .shortened)) · \(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond))) · \(size.formatted(.byteCount(style: .file)))"
    }

    var deliveryText: Text {
        switch delivery {
        case .onPhone: Text("On the phone", comment: "Clip: a phone linked it to its race").foregroundStyle(Theme.success)
        case .waiting: Text("Waiting for the phone", comment: "Clip: no phone took it yet").foregroundStyle(Theme.warning)
        case .staysOnMac: Text("Stays on the Mac", comment: "Clip: not a race clip, never sent").foregroundStyle(.secondary)
        }
    }
}

/// The selected clip: actions, player, what's known about it.
struct ClipDetail: View {
    let model: RecorderModel
    let clip: ClipItem
    @State private var player: AVPlayer?
    @State private var confirmDelete = false
    @State private var sendingAsFlight = false

    var body: some View {
        ScrollView { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(clip.title).font(.system(size: 24, weight: .bold)).lineLimit(1)
                    .sheet(isPresented: $sendingAsFlight) { SendAsFlightSheet(model: model, clip: clip) }
                Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary)
                Spacer()
                pill(Text("Show in Finder", comment: "Clip action")) { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) }
                if clip.kind == .flight || clip.kind == .manual {
                    pill(Text("Send as a free flight", comment: "Clip action: send a clip with no code to the phone as a free flight")) { sendingAsFlight = true }
                }
                if clip.kind.goesToPhone {
                    pill(Text("Send to phone again", comment: "Clip action: announce the clip to the phone again")) { model.resend(clip.id) }
                        .disabled(clip.delivery == .waiting)
                }
                Button { confirmDelete = true } label: {
                    Image(systemName: "trash").foregroundStyle(Theme.danger).frame(width: 32, height: 32).background(Theme.fill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Delete clip", comment: "Clip action"))
            }
            ClipPlayer(player: player)
                .aspectRatio(4 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            HStack(alignment: .top, spacing: 12) {
                Card {
                    MonoLabel(Text("ON THE PHONE", comment: "Clip card kicker, uppercase"))
                    switch clip.delivery {
                    case .onPhone(let at):
                        if clip.kind == .freeFlight {
                            Text("Saved as a free flight", comment: "Clip card: the phone made the Mac's free flight one of its flights").font(.system(size: 15, weight: .semibold))
                        } else {
                            Text("Linked to race \(clip.code ?? "")", comment: "Clip card").font(.system(size: 15, weight: .semibold))
                        }
                        Text("Taken at \(at.formatted(date: .abbreviated, time: .shortened))", comment: "Clip card: when the phone took it")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    case .waiting:
                        Text("Waiting for the phone", comment: "Clip: no phone took it yet").font(.system(size: 15, weight: .semibold))
                        Text("Sent when OverLap opens the race screen nearby.", comment: "Clip card").font(.system(size: 13)).foregroundStyle(.secondary)
                    case .staysOnMac:
                        Text("Stays on the Mac", comment: "Clip: not a race clip, never sent").font(.system(size: 15, weight: .semibold))
                        Text("Only race clips go to the phone: it needs the code to find the race.", comment: "Clip card")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                if clip.kind == .race {
                    Card {
                        MonoLabel(Text("LINED UP", comment: "Clip card kicker, uppercase: aligned with the race clock"))
                        if let z = clip.raceZero {
                            Text("Race clock at \(Duration.seconds(z).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1))))",
                                 comment: "Clip card: where the race clock reads 0 in the clip").font(.system(size: 15, weight: .semibold))
                        } else {
                            Text("Not lined up", comment: "Clip card: the clock couldn't be pinned").font(.system(size: 15, weight: .semibold))
                        }
                        Text("Code read \(clip.reads) times", comment: "Clip card").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                Card {
                    MonoLabel(Text("PICTURE", comment: "Clip card kicker, uppercase"))
                    Text(clip.channelMHz.map { "\(Raceband.name($0)) · \($0) MHz" } ?? "–").font(.system(size: 15, weight: .semibold))
                    Text(clip.detailLine).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: clip.id) { player = AVPlayer(url: clip.url) }
        .confirmationDialog(Text("Delete this clip?", comment: "Clip delete confirmation title"), isPresented: $confirmDelete) {
            Button(role: .destructive) { player = nil; model.delete(clip) } label: { Text("Delete", comment: "Clip delete confirmation") }
        } message: {
            Text("It’s removed from the Mac. A copy already on the phone stays.", comment: "Clip delete confirmation")
        }
    }

    private var subtitle: String {
        let when = clip.startDate.formatted(date: .abbreviated, time: .shortened)
        return clip.channelMHz.map { "\(when) · \(Raceband.name($0))" } ?? when
    }

    private func pill(_ label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).frame(height: 32).background(Theme.fill, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// AVKit's player view. SwiftUI's `VideoPlayer` crashed the app here (its AVPlayerView superclass wasn't loaded).
struct ClipPlayer: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.videoGravity = .resize      // analog pixels aren't square: the frame is 4:3
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}
