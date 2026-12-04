#!/usr/bin/env bash
# Puts the GPL helpers in the app: kp_live and wsdr_usbmode (built by receiver/build.sh, once for every checkout)
# and the libusb they link, in Contents/Helpers, with the licences and the kepyur patch in Contents/Resources/Licenses.
# Builds them first when they're missing or stale, and fails the build if that fails: an app without them can't record.
# Signs the helpers (SIGN_ID: a Developer ID for a release, ad hoc "-" by default) before Xcode signs the app around them.
#   scripts/bundle-helpers.sh path/to/OverLap\ Recorder.app
set -euo pipefail
APP=$1
HERE=$(cd "$(dirname "$0")/.." && pwd)
BUILD=$HERE/receiver/build.sh
SIGN_ID=${SIGN_ID:--}
HELPERS=$APP/Contents/Helpers
if ! WORK=$("$BUILD" --check); then
  echo "note: building kp_live and wsdr_usbmode in $WORK (once for every checkout, a few minutes)"
  mkdir -p "$WORK"
  # two checkouts building at once: the second waits, then finds them built
  if ! lockf "$WORK.lock" bash -c '"$1" --check >/dev/null || "$1"' _ "$BUILD"; then
    echo "error: couldn't build the receiver helpers (receiver/build.sh; needs brew install cmake ninja pkg-config libusb mipsel-linux-gnu-binutils)"
    exit 1
  fi
fi
mkdir -p "$HELPERS"
cp -f "$WORK/build/kp_live" "$WORK/wsdr/wsdr_usbmode" "$HELPERS/"
LIBUSB=$(otool -L "$HELPERS/kp_live" | awk '/libusb/ {print $1}')
cp -f "$(realpath "$LIBUSB")" "$HELPERS/libusb-1.0.0.dylib"
chmod u+w "$HELPERS/libusb-1.0.0.dylib"
install_name_tool -id @loader_path/libusb-1.0.0.dylib "$HELPERS/libusb-1.0.0.dylib"
for exe in kp_live wsdr_usbmode; do
  OLD=$(otool -L "$HELPERS/$exe" | awk '/libusb/ {print $1}')
  install_name_tool -change "$OLD" @loader_path/libusb-1.0.0.dylib "$HELPERS/$exe"
done
LIC=$APP/Contents/Resources/Licenses
mkdir -p "$LIC"
cp -f "$HERE/receiver/kepyur-macos.patch" "$LIC/"
# a release: hardened runtime and a timestamp (notarization needs both; one team, so library validation passes).
# Ad hoc: no hardened runtime, or library validation refuses the separately signed libusb ("different Team IDs").
FLAGS=()
[ "$SIGN_ID" != "-" ] && FLAGS=(--options runtime --timestamp)
codesign --force ${FLAGS[@]+"${FLAGS[@]}"} --sign "$SIGN_ID" "$HELPERS/libusb-1.0.0.dylib"
codesign --force ${FLAGS[@]+"${FLAGS[@]}"} --sign "$SIGN_ID" "$HELPERS/kp_live" "$HELPERS/wsdr_usbmode"
echo "helpers bundled in $HELPERS"
