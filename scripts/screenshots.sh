#!/bin/zsh
# Screenshots every `-screen` preview on one simulator, for layout review and regression diffs.
# Usage: scripts/screenshots.sh <simulator-udid> <out-dir> [derived-data-path] [extra launch args...]
# Builds the app for the simulator unless SKIP_BUILD=1. Uses fake devices (always on in the simulator).
# Run `xcodegen generate` first. BUNDLE_ID=<id> if you changed it in Config/Local.xcconfig.
# SHOT_DELAY=<seconds> waits longer before each screenshot (default 3; raise it on a busy machine).
set -euo pipefail
UDID=$1; OUT=$2; DD=${3:-build/dd-shots-$UDID}; shift $(( $# < 3 ? $# : 3 ))
ROOT=${0:A:h:h}
BUNDLE_ID=${BUNDLE_ID:-com.example.photobooth}
cd "$ROOT"
mkdir -p "$OUT"
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
  xcodebuild build -project PhotoboothPOC.xcodeproj -scheme PhotoboothPOC \
    -destination "id=$UDID" -derivedDataPath "$DD" -quiet
fi
APP="$DD/Build/Products/Debug-iphonesimulator/PhotoboothPOC.app"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
SCREENS=(${(f)"$(sed -n '/^enum ScreenPreview/,/^}/p' PhotoboothPOC/Kiosk/App/KioskLaunch.swift \
  | grep -E '^[[:space:]]+case ' | sed -E 's/^[[:space:]]*case //' | tr ',' '\n' | tr -d ' ')"})
# ONLY="a b c" limits the run to those screens.
[[ -n ${ONLY:-} ]] && SCREENS=(${=ONLY})
for s in $SCREENS; do
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -screen "$s" "$@" >/dev/null
  sleep ${SHOT_DELAY:-3}
  xcrun simctl io "$UDID" screenshot "$OUT/$s.png" >/dev/null 2>&1
  echo "$s"
done
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
