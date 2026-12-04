#!/usr/bin/env bash
# Builds kepyur's desktop receiver (kp_live) natively on macOS, with the patch in this folder, and the USB 2 -> 3 tool.
#   receiver/build.sh            -> <main checkout>/receiver/.work/{build/kp_live,wsdr/wsdr_usbmode}
#   receiver/build.sh --check    exit 0 when both are built from this pin and this patch (prints the folder)
# One build for the main checkout and all its worktrees (a worktree's own .work is never filled), so a new worktree's
# app bundles the helpers without building them again. A new pin or patch rebuilds from a fresh clone.
# OVERLAP_HELPERS_WORK=dir puts it elsewhere.
# Needs: brew install cmake ninja pkg-config libusb mipsel-linux-gnu-binutils (ffmpeg to view frames)
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"     # Xcode's build scripts run without Homebrew on the PATH
HERE=$(cd "$(dirname "$0")" && pwd)
# outside a git checkout (a source zip of the public overlap-recorder repo): the folder above this one
MAIN=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || echo "$HERE/../.git")")
WORK=${OVERLAP_HELPERS_WORK:-$MAIN/receiver/.work}
SRC=$WORK/kepyur
PIN=eb0169fdcf73aea1a1363a5a7cc9d9e962942c8c  # kepyur main, 2026-11-18
STAMP="$PIN $(shasum -a 256 "$HERE/kepyur-macos.patch" | cut -d' ' -f1)"

built() { [ -x "$WORK/build/kp_live" ] && [ -x "$WORK/wsdr/wsdr_usbmode" ] && [ "$(cat "$WORK/stamp" 2>/dev/null)" = "$STAMP" ]; }
if [ "${1:-}" = "--check" ]; then echo "$WORK"; built; exit; fi

mkdir -p "$WORK"
if [ -d "$SRC" ] && [ "$(cat "$WORK/stamp" 2>/dev/null)" != "$STAMP" ]; then
  rm -rf "$SRC" "$WORK/build" "$WORK/wsdr" "$WORK/stamp"      # another pin or patch: start over
fi
if [ ! -d "$SRC" ]; then
  git clone -q https://github.com/gilankpam/kepyur.git "$SRC"
  git -C "$SRC" checkout -q "$PIN"
  git -C "$SRC" submodule update --init -q third_party/libusb third_party/wifi-sdr
  git -C "$SRC" -C third_party/wifi-sdr submodule update --init -q external/devourer
  git -C "$SRC" apply "$HERE/kepyur-macos.patch"
fi
cmake -S "$SRC/native" -B "$WORK/build" -G Ninja -DKEPYUR_RADIO=ON >/dev/null
ninja -C "$WORK/build" kp_live kp_replay
# USB 2 -> 3 switch tool (not part of kepyur's build)
cmake -S "$SRC/third_party/wifi-sdr" -B "$WORK/wsdr" -G Ninja -DCMAKE_BUILD_TYPE=Release >/dev/null
ninja -C "$WORK/wsdr" wsdr_usbmode
echo "$STAMP" > "$WORK/stamp"
echo "built $WORK/build/kp_live and $WORK/wsdr/wsdr_usbmode"
