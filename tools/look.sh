#!/usr/bin/env bash
# Sync, build and render one or more looks, then bring the pictures back.
#   tools/look.sh name "key=value key=value" [name "options"]...
set -euo pipefail
cd "$(dirname "$0")/.."
bash tools/sync.sh
OUT="${LOOK_OUT:-artifacts/look}"; mkdir -p "$OUT"
S="bash ~/dev/pi5-companion/tools/lookdev/build.sh && cd ~/dev/pi5-companion && mkdir -p artifacts/look"
NAMES=()
while [ $# -gt 1 ]; do S="$S && .build/lookdev/lookdev .build/lookdev/Stage.metallib artifacts/look/$1.png $2"; NAMES+=("$1"); shift 2; done
ssh -T -o BatchMode=yes mac-mini "$S"
for n in "${NAMES[@]}"; do scp -q -o BatchMode=yes "mac-mini:dev/pi5-companion/artifacts/look/$n.png" "$OUT/$n.png"; done
