import RecorderCore
import RecorderEngine
import SwiftUI

/// Beside the picture: the radio's sticks, live, when it's plugged in as a USB joystick (they're saved with each clip).
struct SticksCard: View {
    let model: RecorderModel

    var body: some View {
        Card {
            MonoLabel(Text("STICKS", comment: "Live kicker, uppercase: the radio's sticks"))
            if let name = model.snapshot.sticks, let reader = model.sticks {
                // 30 a second, read straight from the joystick: the rest of the window doesn't redraw
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
                    let s = reader.latest.map { Sticks($0) } ?? Sticks()
                    HStack(spacing: 14) {
                        Gimbal(x: s.yaw, y: s.throttle)
                        Gimbal(x: s.roll, y: s.pitch)
                    }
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
