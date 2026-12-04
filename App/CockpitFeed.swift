import RecorderCore
import RecorderEngine
import SwiftUI

/// The receiver's live picture on the cockpit's race screen, small, beside the laps: the quad's camera at a glance
/// without leaving the race. Hidden while no dongle streams (the Live section has the setup).
struct CockpitFeed: View {
    let model: RecorderModel

    /// Shown only with a dongle streaming: without one there is no picture to wait for
    static func available(_ model: RecorderModel) -> Bool { model.phase == .running && model.snapshot.dongle == .ready }

    var body: some View {
        let s = model.snapshot
        PreviewView(sink: model.preview)
            .aspectRatio(4 / 3, contentMode: .fit)
            .background(Theme.videoGround)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(white: 0.17)))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    if s.recording { Circle().fill(Theme.danger).frame(width: 7, height: 7) }
                    if let c = s.sweepingChannel ?? s.channel {
                        Text(verbatim: Raceband.name(c)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.6), in: Capsule())
                .padding(10)
            }
            .overlay {
                if s.sweepingChannel != nil || !s.locked {
                    Text(s.sweepingChannel != nil ? String(localized: "Looking for the drone…", comment: "Live picture: sweeping")
                         : String(localized: "No picture", comment: "Cockpit: the receiver's picture beside the laps has no video"))
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.6), in: Capsule())
                }
            }
            .accessibilityLabel(Text("Live picture from the drone’s camera", comment: "Accessibility: the live preview"))
    }
}

/// Before a race, under the format: the receiver's picture and the radio's sticks, to check the quad and the radio
/// before Start. Each shows only when its device is there (dongle streaming, radio plugged in as a joystick).
struct CockpitLiveRow: View {
    let model: RecorderModel

    static func available(_ model: RecorderModel) -> Bool { CockpitFeed.available(model) || hasSticks(model) }
    static func hasSticks(_ model: RecorderModel) -> Bool { model.snapshot.sticks != nil && model.sticks != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if CockpitFeed.available(model) { CockpitFeed(model: model).frame(maxWidth: 420) }
            if Self.hasSticks(model), let reader = model.sticks {
                VStack(alignment: .leading, spacing: 8) {
                    // 30 a second, read straight from the joystick: the rest of the window doesn't redraw
                    TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
                        let s = reader.latest.map { Sticks($0) } ?? Sticks()
                        HStack(spacing: 10) {
                            Gimbal(x: s.yaw, y: s.throttle)
                            Gimbal(x: s.roll, y: s.pitch)
                        }
                    }
                    .frame(maxWidth: 240)
                    Text(verbatim: model.snapshot.sticks ?? "").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
