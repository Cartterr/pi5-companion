#!/usr/bin/env bash
# Builds once, then photographs many states side by side on several simulators.
#   tools/shots.sh "name -demo charging -tab power" "other -demo hot" ...      NOBUILD=1 skips the build, SMALL=1 uses the small phone, WAIT=seconds
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${NOBUILD:-}" ] || bash tools/sync.sh
{ printf '%s\n' "$@"; } | ssh -T -o BatchMode=yes mac-mini "SMALL='${SMALL:-}' NOBUILD='${NOBUILD:-}' WAIT='${WAIT:-3}' bash ~/dev/pi5-companion/tools/shots-run.sh"
mkdir -p artifacts/sim
ssh -T -o BatchMode=yes mac-mini "cd dev/pi5-companion/artifacts/sim && tar --no-xattrs -cf - $(for s in "$@"; do printf '%s.png ' "${s%% *}"; done)" | tar xf - -C artifacts/sim
