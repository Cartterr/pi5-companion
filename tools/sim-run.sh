#!/bin/bash
# Runs on the Mac. Use through tools/sim.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"
NAME="$1"; shift
SIM=$(cat "${SMALL:+.simulator-small-udid}${SMALL:-.simulator-udid}" 2>/dev/null || cat .simulator-udid)
[ -n "${SMALL:-}" ] && SIM=$(cat .simulator-small-udid)
mkdir -p artifacts/sim
if [ -z "${NOBUILD:-}" ]; then
  xcodegen generate --quiet
  xcodebuild -project PiCompanion.xcodeproj -scheme PiCompanion -configuration Debug -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath "$PWD/.build/sim" build > artifacts/sim-build.log 2>&1 || { grep -E "error:|BUILD FAILED" artifacts/sim-build.log | sort -u | head -40; exit 1; }
fi
xcrun simctl bootstatus "$SIM" -b > /dev/null 2>&1 || xcrun simctl boot "$SIM"
APP="$PWD/.build/sim/Build/Products/Debug-iphonesimulator/PiCompanion.app"
[ -n "${NOBUILD:-}" ] || xcrun simctl install "$SIM" "$APP"
xcrun simctl terminate "$SIM" com.josecarter.pi5companion > /dev/null 2>&1 || true
xcrun simctl launch "$SIM" com.josecarter.pi5companion "$@" > /dev/null
sleep "${WAIT:-4}"
xcrun simctl io "$SIM" screenshot "artifacts/sim/$NAME.png" > /dev/null 2>&1
