#!/usr/bin/env bash
# Sends steps to tools/drive.py on the Mac and brings the pictures back.   tools/drive.sh "launch=-demo charging" shot=a "drag=300,500,100,500" shot=b
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${NOSYNC:-}" ] || bash tools/sync.sh
where=sim; for s in "$@"; do [ "$s" = "--phone" ] && where=phone; done
ssh -T -o BatchMode=yes mac-mini "cd ~/dev/pi5-companion && python3 tools/drive.py $(printf '%q ' "$@")"
mkdir -p artifacts/$where
list=(); prev=""; for s in "$@"; do
  case "$s" in
    shot=*) list+=("${s#shot=}.png");;
    peek=*) n="${s#peek=}"; list+=("${n%%,*}.png");;
  esac
  [ "$prev" = "--film" ] && list+=("$s.mp4"); prev="$s"
done
[ ${#list[@]} = 0 ] || ssh -T -o BatchMode=yes mac-mini "cd dev/pi5-companion/artifacts/$where && tar --no-xattrs -cf - ${list[*]}" | tar xf - -C artifacts/$where
