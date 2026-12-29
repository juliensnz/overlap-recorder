import RecorderCore
import RecorderEngine
import SwiftUI

/// Beside the picture: the radio's sticks, live, when it's plugged in as a USB joystick or as a serial port with the
/// OverLap radio script (they're saved with each clip), and what the quad's OSD shows in serial mode.
struct SticksCard: View {
    let model: RecorderModel
    @State private var settingUp = false

    var body: some View {
        Card {
            MonoLabel(Text("STICKS", comment: "Live kicker, uppercase: the radio's sticks"))
            if let name = model.snapshot.sticks, let reader = model.sticks {
                // 30 a second, read straight from the joystick: the rest of the window doesn't redraw
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
                    let s = reader.latest.map { Sticks($0) } ?? Sticks()
                    GimbalPair(sticks: s, spacing: 14)
                        .frame(maxWidth: .infinity)
                }
                .frame(height: 96)
                Text("\(name) · saved with each clip", comment: "Live: sticks card, the radio's name")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                Text("No radio", comment: "Live: sticks card, no radio plugged in").font(.system(size: 15, weight: .semibold))
                Text("Plug the radio in by USB and pick “USB Joystick (HID)” on it: its sticks are saved with each clip.",
                     comment: "Live: sticks card, how to plug the radio in").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            if model.radioStatus.port != nil {
                OSDLine(status: model.radioStatus)
            }
            Button { settingUp = true } label: {
                HStack(spacing: 12) {
                    Text(verbatim: "L3").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Theme.mint)
                        .frame(width: 34, height: 34).background(.black, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lap times on the OSD", comment: "Live: sticks card, row opening the radio setup guide")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Set up the radio in 6 steps", comment: "Live: sticks card, under the radio setup row")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.top, 4)
        }
        .sheet(isPresented: $settingUp) { RadioSetupSheet(model: model) }
    }
}

/// The quad's OSD, through the radio's serial port: what it shows, or why it can't.
struct OSDLine: View {
    let status: RadioSerial.Status

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            MonoLabel(Text("OSD", comment: "Live kicker, uppercase: the quad's on-screen display"))
            Text(message).font(.system(size: 13)).foregroundStyle(ok ? .primary : .secondary)
        }
    }

    private var ok: Bool {
        if case .ok = status.name { return status.link }
        return false
    }

    private var message: String {
        switch status.name {
        case .ok(let own):
            guard status.link else {
                return String(localized: "No link to the quad", comment: "Live: OSD line, the radio doesn't reach the quad")
            }
            if let shown = status.shown, shown != own {
                return String(localized: "Shows “\(shown)”", comment: "Live: OSD line, the text the quad shows (a lap time)")
            }
            return String(localized: "Shows its name “\(own)”: your last lap appears during a race",
                          comment: "Live: OSD line, the quad shows its own craft name until a lap is timed")
        case .failed:
            return String(localized: "The quad doesn’t answer: turn on Telemetry in Betaflight",
                          comment: "Live: OSD line, the quad never answered the radio (MSP over CRSF needs telemetry)")
        case .reading, nil:
            return String(localized: "Reading the quad’s name…", comment: "Live: OSD line, waiting for the quad's craft name")
        }
    }
}

/// The two sticks where they sit on the radio: the samples keep them in Mode 2's places whatever the radio's mode
/// (`StickSample.init(time:roll:pitch:yaw:throttle:aux:mode:)`), so the left gimbal is always the left stick.
struct GimbalPair: View {
    let sticks: Sticks
    var spacing: CGFloat = 10

    var body: some View {
        HStack(spacing: spacing) {
            Gimbal(x: sticks.yaw, y: sticks.throttle)
            Gimbal(x: sticks.roll, y: sticks.pitch)
        }
    }
}

/// One stick: a square, the centre lines and a dot. `x`, `y`: −1…1, up is +1.
struct Gimbal: View {
    let x: Double
    let y: Double

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let r = side / 2 - 8
            ZStack {
                RoundedRectangle(cornerRadius: 12).stroke(Theme.separator, lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x: side / 2, y: 8)); p.addLine(to: CGPoint(x: side / 2, y: side - 8))
                    p.move(to: CGPoint(x: 8, y: side / 2)); p.addLine(to: CGPoint(x: side - 8, y: side / 2))
                }
                .stroke(Theme.separator, lineWidth: 1)
                Circle().fill(Theme.mint).frame(width: 14, height: 14)
                    .position(x: side / 2 + r * CGFloat(min(max(x, -1), 1)), y: side / 2 - r * CGFloat(min(max(y, -1), 1)))
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
