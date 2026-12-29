# OverLap Recorder

A macOS companion to [OverLap](https://overlapfpv.com), the FPV lap timer. It turns a 15 € **TP-Link Archer T3U Plus**
Wi-Fi dongle into a 5.8 GHz **analog** video receiver and records your drone's feed on the Mac for a whole session:

- finds your channel (Raceband R1–R8, or pick one) and records continuously, recovering from stream drops;
- cuts **one clip per race** by reading the race sync code OverLap shows before lap 1, already lined up on the race clock;
- sends each clip to OverLap on your iPhone over peer-to-peer Wi-Fi right after the race (no router needed);
- with the radio on USB, keeps your sticks and the quad's rates with each clip, and shows your lap times on the quad's OSD;
- keeps flights with no code too, saves the last 30 s on demand, and cleans up old sessions.

Analog video only (no DJI, HDZero or Walksnail), one dongle per pilot, Apple silicon Macs with macOS 15 or later.

## Install

Download `OverLapRecorder-<version>.dmg` from [Releases](../../releases) and drag the app to Applications.

The app is **not signed or notarized**, so macOS blocks it the first time. Either:
- open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**; or
- run `xattr -dr com.apple.quarantine "/Applications/OverLap Recorder.app"` in Terminal.

Plug the T3U Plus in a **USB 3** port. The app switches the dongle to USB 3 mode by itself after each plug-in.

## Radio (optional)

With an EdgeTX radio (ExpressLRS or Crossfire) and Betaflight, the Recorder reads your sticks and the quad's rates over
USB, and writes your last lap on the OSD (the **Craft name** element). The app walks you through it: click **Lap times on the
OSD** in the Sticks card, and it copies its script (in `RadioScript/`) to the radio.

## Build from source

```bash
brew install xcodegen cmake ninja pkg-config libusb mipsel-linux-gnu-binutils
swift test                       # the engine's tests
receiver/build.sh                # builds kp_live and wsdr_usbmode into receiver/.work (a few minutes, once)
xcodegen generate --spec project.yml && open OverLapRecorder.xcodeproj
scripts/release.sh --dry         # unsigned DMG in build/release/
```

Command-line recorder: `swift build -c release && .build/release/overlap-rec --channel R8` (or no `--channel` to sweep).
Without a dongle, `kp-fake` stands in for the receiver: see `Sources/kp-fake/main.swift`.

## How it works

```
T3U Plus --USB 3--> kp_live (kepyur, GPL-2.0, separate process) --frames + status--> OverLap Recorder
                                                                                      HEVC segments, sync code reader,
                                                                                      one clip per race --> iPhone
```

The receiver is [kepyur](https://github.com/gilankpam/kepyur) by gilankpam, which runs a small program on the
dongle's chip to stream raw samples and decodes the NTSC/PAL picture. `receiver/kepyur-macos.patch` makes it build on
macOS and adds framed output and live retuning. The sync code reader and the phone link protocol are shared with the
OverLap iOS app.

## Licence

OverLap Recorder is GPL-3.0 (`LICENSE`). The bundled helpers `kp_live` and `wsdr_usbmode` are GPL-2.0 and libusb is
LGPL-2.1: see `Licenses/NOTICE.md` for their sources and the patch.
