import RecorderCore
import SwiftUI

/// Live: the channel, the picture, Record and Save last, and the signal and session beside them. The setup steps
/// instead while no dongle streams.
struct LiveView: View {
    let model: RecorderModel

    var body: some View {
        Group {
            switch model.phase {
            case .idle: ReceiverOff(model: model)
            case .stopping: stopping
            case .running:
                if model.snapshot.dongle == .ready { live } else { SetupSteps(model: model) }
            }
        }
        .background(.black)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.phase != .idle {
                    Button { model.stop() } label: {
                        Label(String(localized: "Stop Receiver", comment: "Recording menu"), systemImage: "power")
                    }
                    .help(Text("Stops the receiver. Clips being recorded are saved.", comment: "Live toolbar tooltip"))
                    .disabled(model.phase == .stopping)
                }
            }
        }
    }

    private var stopping: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Saving the last clips…", comment: "Live: the receiver is stopping").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 14) {
            ChannelBar(model: model)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    LivePicture(model: model)
                    RecordBar(model: model)
                }
                .frame(maxWidth: .infinity)
                LiveSidePanel(model: model).frame(width: 290)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }
}

/// The channel picker and the race code switch.
struct ChannelBar: View {
    @Bindable var model: RecorderModel

    var body: some View {
        HStack(spacing: 12) {
            MonoLabel(Text("CHANNEL", comment: "Live kicker, uppercase"))
            Picker(selection: $model.channel) {
                Text("Auto", comment: "Channel picker: find the drone's channel by itself").tag(0)
                ForEach(Raceband.mhz, id: \.self) { Text(Raceband.name($0)).tag($0) }
            } label: { Text("Channel", comment: "Live: channel picker") }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Text(channelLine).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Toggle(isOn: $model.racesByCode) { Text("Record races by their code", comment: "Live and Settings switch") }
                .toggleStyle(.checkbox)
        }
    }

    private var channelLine: String {
        let s = model.snapshot
        if let c = s.sweepingChannel { return String(localized: "Looking on \(Raceband.name(c))…", comment: "Live: sweeping the raceband, trying this channel") }
        guard let c = s.channel else { return "" }
        let line = "\(Raceband.name(c)) · \(c) MHz"
        return model.channel == 0 ? String(localized: "Found \(line)", comment: "Live: the sweep found the drone on this channel") : line
    }
}

/// The picture, with the channel, the race code and REC drawn over it.
struct LivePicture: View {
    let model: RecorderModel

    var body: some View {
        let s = model.snapshot
        PreviewView(sink: model.preview)
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxHeight: 560)
            .background(Theme.videoGround)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(white: 0.17)))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8) {
                    if let c = s.sweepingChannel ?? s.channel {
                        Text("\(Raceband.name(c)) · \(c) MHz").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.6), in: Capsule())
                    }
                    if let code = s.code {
                        Tag(text: Text("RACE \(code)", comment: "Live picture: race code being recorded, uppercase"), fill: Theme.mint, ink: .black)
                    }
                }
                .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                if let since = s.manualSince {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        HStack(spacing: 8) {
                            Circle().fill(Theme.danger).frame(width: 8, height: 8)
                            Text("REC", comment: "Live picture: recording by hand, uppercase")
                                .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                            Text(Duration.seconds(max(0, ctx.date.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))
                                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.6), in: Capsule())
                    }
                    .padding(12)
                }
            }
            .overlay {
                if s.sweepingChannel != nil || !s.locked {
                    Text(s.sweepingChannel != nil ? String(localized: "Looking for the drone…", comment: "Live picture: sweeping")
                         : String(localized: "No picture. Is the drone on?", comment: "Live picture: no video on this channel"))
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.6), in: Capsule())
                }
            }
            .accessibilityLabel(Text("Live picture from the drone’s camera", comment: "Accessibility: the live preview"))
    }
}

/// Record, Save last, and what's happening.
struct RecordBar: View {
    let model: RecorderModel

    var body: some View {
        HStack(spacing: 12) {
            Button { model.toggleRecord() } label: {
                HStack(spacing: 10) {
                    if model.isRecordingByHand {
                        RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 12, height: 12)
                    } else {
                        Circle().fill(Theme.danger).frame(width: 12, height: 12)
                    }
                    Text(model.isRecordingByHand ? String(localized: "Stop and save", comment: "Live: stop recording by hand")
                         : String(localized: "Record", comment: "Live: start recording by hand"))
                }
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 22).frame(height: 44)
                .background(model.isRecordingByHand ? Theme.danger : .white, in: Capsule())
                .foregroundStyle(model.isRecordingByHand ? .white : .black)
            }
            .buttonStyle(.plain)
            .disabled(!model.canRecord && !model.isRecordingByHand)
            .opacity(!model.canRecord && !model.isRecordingByHand ? 0.4 : 1)

            Button { model.saveLast() } label: {
                Text("Save last \(model.saveLastSeconds) s", comment: "Live: save the last N seconds as a clip")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 18).frame(height: 44)
                    .background(Theme.fill, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!model.canRecord)
            .opacity(model.canRecord ? 1 : 0.4)

            Text(model.recordLine).font(.system(size: 14)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension RecorderModel {
    /// Under the picture
    var recordLine: String {
        let s = snapshot
        if let since = s.manualSince {
            return String(localized: "Recording by hand since \(since.formatted(date: .omitted, time: .standard)). Stop saves the clip to Clips.",
                          comment: "Live: under the picture while recording by hand")
        }
        if let code = s.code {
            return String(localized: "Race \(code) is being recorded. It stops when the phone ends the race.", comment: "Live: under the picture")
        }
        if s.recording { return String(localized: "Recording a flight with no race code.", comment: "Live: under the picture") }
        if !racesByCode && !keepFlights {
            return String(localized: "Nothing is recorded until you press Record.", comment: "Live: automatic recording is off")
        }
        return String(localized: "Waiting for the drone’s picture.", comment: "Live: under the picture")
    }

    /// The menu bar icon's first line
    var statusLine: String {
        guard phase == .running else { return String(localized: "Receiver off", comment: "Menu bar icon menu") }
        if isRecordingByHand { return String(localized: "Recording by hand", comment: "Menu bar icon menu") }
        if let code = snapshot.code { return String(localized: "Recording race \(code)", comment: "Menu bar icon menu") }
        if snapshot.dongle != .ready { return String(localized: "No receiver", comment: "Menu bar icon menu: the dongle isn't plugged in") }
        return String(localized: "Receiver on", comment: "Menu bar icon menu")
    }
}
