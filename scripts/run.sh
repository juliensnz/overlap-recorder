#!/usr/bin/env bash
# Builds OverLap Recorder (Debug, ad hoc signature) from this checkout and opens it, quitting a running copy first.
#   scripts/run.sh             build and open
#   scripts/run.sh --release   Release configuration
#   scripts/run.sh --no-open   build only, print the app's path
# The receiver helpers come from receiver/.work (built there the first time, a few minutes).
# Output: build/dev-dd (derived data, ignored by git)
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
CONFIG=Debug
OPEN=1
for arg in "$@"; do
  case $arg in
    --release) CONFIG=Release ;;
    --no-open) OPEN=0 ;;
    *) echo "usage: scripts/run.sh [--release] [--no-open]"; exit 2 ;;
  esac
done
command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
xcodegen generate --spec project.yml >/dev/null
xcodebuild build -project OverLapRecorder.xcodeproj -scheme OverLapRecorder -configuration "$CONFIG" \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/dev-dd -quiet
APP="$PWD/build/dev-dd/Build/Products/$CONFIG/OverLap Recorder.app"
[ $OPEN = 0 ] && { echo "$APP"; exit 0; }
# one Recorder at a time: the dongle and the Bonjour name can't be shared
if pgrep -xq "OverLap Recorder"; then
  osascript -e 'tell application id "fr.nchez.fpvtimer.recorder" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 20); do pgrep -xq "OverLap Recorder" || break; sleep 0.25; done
  pkill -x "OverLap Recorder" 2>/dev/null || true
fi
open "$APP"
echo "opened $APP"
