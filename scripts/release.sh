#!/usr/bin/env bash
# Builds OverLap Recorder for distribution outside the Mac App Store (the GPL helpers and raw USB rule the store out):
# Developer ID signature with the hardened runtime, notarized and stapled, in a DMG.
#   SIGN_ID="Developer ID Application: Name (TEAMID)" TEAM_ID=TEAMID NOTARY_PROFILE=overlap-notary scripts/release.sh
#   scripts/release.sh --dry      # ad hoc signature, no notarization: checks the build and the DMG only
# NOTARY_PROFILE is a keychain profile made once with `xcrun notarytool store-credentials overlap-notary`.
# Output: build/release/OverLapRecorder-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
DRY=0
[ "${1:-}" = "--dry" ] && DRY=1
if [ $DRY = 0 ]; then
  : "${SIGN_ID:?Developer ID Application identity}" "${TEAM_ID:?team id}" "${NOTARY_PROFILE:?notarytool keychain profile}"
else
  SIGN_ID=-
fi
export SIGN_ID
receiver/build.sh
xcodegen generate --spec project.yml >/dev/null
OUT=build/release
rm -rf "$OUT"; mkdir -p "$OUT"
SIGN_ARGS=(CODE_SIGN_IDENTITY="$SIGN_ID")
[ $DRY = 0 ] && SIGN_ARGS+=(DEVELOPMENT_TEAM="$TEAM_ID" OTHER_CODE_SIGN_FLAGS=--timestamp)
xcodebuild build -project OverLapRecorder.xcodeproj -scheme OverLapRecorder -configuration Release \
  -derivedDataPath build/release-dd "${SIGN_ARGS[@]}" -quiet
APP="$OUT/OverLap Recorder.app"
ditto "build/release-dd/Build/Products/Release/OverLap Recorder.app" "$APP"
[ -x "$APP/Contents/Helpers/kp_live" ] || { echo "kp_live missing from the app"; exit 1; }
codesign --verify --deep --strict --verbose=2 "$APP"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

if [ $DRY = 0 ]; then
  ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
  xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm "$OUT/notarize.zip"
fi

DMG="$OUT/OverLapRecorder-$VERSION.dmg"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/OverLap Recorder.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "OverLap Recorder" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [ $DRY = 0 ]; then
  codesign --sign "$SIGN_ID" --timestamp "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
fi
echo "$DMG"
