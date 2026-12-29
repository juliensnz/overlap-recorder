import AppKit
import RecorderEngine
import SwiftUI

/// A step's mark: its number (mint while it's the step being done), a check once done, a warning when stuck.
struct StepMark: View {
    let number: Int
    let state: RadioSetupSheet.StepState

    var body: some View {
        Group {
            switch state {
            case .done:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.black, Theme.success)
            case .problem:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 20)).foregroundStyle(.black, Theme.warning)
            case .doing, .waiting:
                Text(verbatim: "\(number)").font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(state == .doing ? Color.black : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(state == .doing ? Theme.mint : .clear))
                    .overlay(Circle().stroke(state == .doing ? .clear : Theme.gray4, lineWidth: 2))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// An EdgeTX menu path: SYS › Hardware › USB-VCP › LUA (the radio's own words, not translated)
struct MenuPath: View {
    let items: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if i > 0 { Text(verbatim: "›") }
                Text(verbatim: item).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .monospaced))
        .foregroundStyle(.secondary)
    }
}

/// Step 5 stuck: the radio reaches the quad, which never answered MSP. The Betaflight fix, ready to paste.
struct QuadNotAnswering: View {
    private static let cli = "feature TELEMETRY\nsave"
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The radio reaches the quad, but the quad doesn’t answer. Betaflight’s telemetry is off, or its TX pad isn’t wired to the receiver’s RX.",
                 comment: "Radio setup step detail: MSP over CRSF got no reply")
                .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("BETAFLIGHT CLI", comment: "Radio setup: kicker of the commands to paste in Betaflight, uppercase")
                    .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6).foregroundStyle(.secondary)
                HStack(alignment: .bottom, spacing: 12) {
                    Text(verbatim: Self.cli).font(.system(size: 13, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.cli + "\n", forType: .string)
                        copied = true
                    } label: {
                        (copied ? Text("Copied", comment: "Radio setup: the Betaflight commands were copied")
                            : Text("Copy", comment: "Radio setup: copies the Betaflight commands"))
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.fill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(.black, in: RoundedRectangle(cornerRadius: 10))
            Text("Then on the radio, discover the sensors once:", comment: "Radio setup step detail, before the EdgeTX menu path")
                .font(.system(size: 13)).foregroundStyle(.secondary)
            MenuPath(items: ["MDL", "TELEMETRY", "Discover new"])
            Text("Power the quad again after the fix: the radio asks once more.", comment: "Radio setup step detail: the radio retries when the link comes back")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

/// Every step done: what the goggles show, the quad and the sticks, and the checks that passed.
struct RadioSetupDone: View {
    let status: RadioSerial.Status
    let lap: String
    let card: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your laps are on the OSD", comment: "Radio setup sheet title, every step done").font(.system(size: 22, weight: .bold))
                Text("After each lap the goggles show it, and it stays there between races. On a track with laps in a row, they show the last ones together instead: “3L 22.40”. The quad’s name comes back when the Recorder quits.",
                     comment: "Radio setup sheet, every step done")
                    .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            goggles
            HStack(spacing: 10) {
                tile(Text("QUAD", comment: "Radio setup summary tile kicker, uppercase"), Text(verbatim: ownName), quadLine)
                tile(Text("STICKS", comment: "Live kicker, uppercase: the radio's sticks"),
                     Text("50 a second", comment: "Radio setup summary: the radio sends its sticks 50 times a second"),
                     Text("Saved with each clip", comment: "Radio setup summary: the sticks"))
            }
            VStack(spacing: 0) {
                check(Text("Script on the radio", comment: "Radio setup summary row"), card.map { String(localized: "On \($0)", comment: "Radio setup: the SD card the script is on (the value is its name)") })
                Divider().overlay(Theme.separator).padding(.leading, 32)
                check(Text("Radio on USB Serial", comment: "Radio setup summary row"),
                      status.port.map(RadioSetupSheet.portName))
                Divider().overlay(Theme.separator).padding(.leading, 32)
                check(Text("Quad answers", comment: "Radio setup summary row"),
                      String(localized: "Craft name read", comment: "Radio setup summary: the quad's craft name was read"))
                Divider().overlay(Theme.separator).padding(.leading, 32)
                check(Text("First lap shown", comment: "Radio setup summary row"), lap)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(Theme.fill.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            Text("Not tried armed yet? Check once with the props off: Betaflight may refuse the name while armed.",
                 comment: "Radio setup summary: footer")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ownName: String {
        if case .ok(let own) = status.name { return own }
        return "—"
    }

    private var quadLine: Text {
        switch status.armed {
        case true?: Text("Linked · armed", comment: "Radio setup summary: the quad")
        case false?: Text("Linked · disarmed", comment: "Radio setup summary: the quad")
        case nil: Text("Linked", comment: "Radio setup summary: the quad, armed state unknown")
        }
    }

    /// A sketch of the goggle view: the lap where the craft name sits
    private var goggles: some View {
        ZStack {
            Theme.videoGround
            VStack { Spacer(); Color(red: 0x14 / 255, green: 0x1a / 255, blue: 0x14 / 255).frame(height: 80) }
            Circle().stroke(.white.opacity(0.7), lineWidth: 2).frame(width: 22, height: 22)
            VStack {
                Text(verbatim: lap).font(.system(size: 22, weight: .bold, design: .monospaced)).tracking(2)
                    .shadow(color: .black, radius: 1).padding(.top, 22)
                Spacer()
            }
            VStack {
                HStack {
                    Text("IN THE GOGGLES", comment: "Radio setup summary: tag on the goggle view sketch, uppercase")
                        .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Theme.mint, in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(.black)
                    Spacer()
                }
                Spacer()
            }
            .padding(12)
        }
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.separator, lineWidth: 1))
    }

    private func tile(_ kicker: Text, _ value: Text, _ line: Text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MonoLabel(kicker)
            value.font(.system(size: 15, weight: .semibold))
            line.font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private func check(_ title: Text, _ value: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.black, Theme.success)
            title.font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
            if let value { Text(verbatim: value).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 10)
    }
}
