#!/usr/bin/env bash
# Sync, build for the simulator, launch with arguments and bring a screenshot back.
#   tools/sim.sh shot-name [launch arguments...]     SMALL=1 uses the small phone, WAIT=seconds before the shot, NOBUILD=1 skips the build
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="$1"; shift
[ -n "${NOBUILD:-}" ] || bash tools/sync.sh
ARGS=""; for a in "$@"; do ARGS="$ARGS $(printf '%q' "$a")"; done
ssh -T -o BatchMode=yes mac-mini "SMALL='${SMALL:-}' NOBUILD='${NOBUILD:-}' WAIT='${WAIT:-4}' bash ~/dev/pi5-companion/tools/sim-run.sh '$NAME'$ARGS"
mkdir -p artifacts/sim
scp -q -o BatchMode=yes "mac-mini:dev/pi5-companion/artifacts/sim/$NAME.png" "artifacts/sim/$NAME.png"
