#!/bin/bash
# Runs on the Mac. Use through tools/shots.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"
mkdir -p artifacts/sim
BUNDLE=com.josecarter.pi5companion
APP="$PWD/.build/sim/Build/Products/Debug-iphonesimulator/PiCompanion.app"
if [ -n "${SMALL:-}" ]; then SIMS=($(cat .simulator-small-udid)); else SIMS=($(cat .simulator-udid .simulator-more 2>/dev/null)); fi
SPECS=(); while IFS= read -r line; do [ -n "$line" ] && SPECS+=("$line"); done
if [ -z "${NOBUILD:-}" ]; then
  xcodegen generate --quiet
  xcodebuild -project PiCompanion.xcodeproj -scheme PiCompanion -configuration Debug -destination "generic/platform=iOS Simulator" ARCHS=arm64 \
    -derivedDataPath "$PWD/.build/sim" build > artifacts/sim-build.log 2>&1 || { grep -E "error:|BUILD FAILED" artifacts/sim-build.log | sort -u | head -40; exit 1; }
fi
work() { # simulator, then every nth spec
  local sim=$1 first=$2 i
  xcrun simctl bootstatus "$sim" -b > /dev/null 2>&1 || true
  xcrun simctl install "$sim" "$APP"
  for ((i = first; i < ${#SPECS[@]}; i += ${#SIMS[@]})); do
    set -- ${SPECS[$i]}; local name=$1; shift
    xcrun simctl terminate "$sim" $BUNDLE > /dev/null 2>&1 || true
    xcrun simctl launch "$sim" $BUNDLE "$@" > /dev/null
    sleep "${WAIT:-3}"
    xcrun simctl io "$sim" screenshot "artifacts/sim/$name.png" > /dev/null 2>&1
  done
  xcrun simctl terminate "$sim" $BUNDLE > /dev/null 2>&1 || true   # three drawings at once would keep the GPU busy for nothing
}
for n in "${!SIMS[@]}"; do work "${SIMS[$n]}" "$n" & done
wait
