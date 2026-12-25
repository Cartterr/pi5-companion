#!/usr/bin/env bash
# Mirror this working tree to the Mac mini. This one is the source of truth, the Mac only builds.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST='~/dev/pi5-companion'
{ git ls-files -co --exclude-standard -z; for f in Local.xcconfig .phone-udid; do [ ! -e $f ] || printf '%s\0' $f; done; } | sort -z > /tmp/pi5c.list
tar --null -T /tmp/pi5c.list -cf - 2>/dev/null | ssh -T -o BatchMode=yes mac-mini "mkdir -p $DEST && tar xf - -C $DEST"
# Remove files deleted here, but never build output or anything ignored.
tr '\0' '\n' < /tmp/pi5c.list | ssh -T -o BatchMode=yes mac-mini "cat > $DEST/.build-manifest && cd $DEST && find App Stage Server tools docs Widgets Tests -type f 2>/dev/null | grep -vE '__pycache__|\\.DS_Store|App/Info.plist|Widgets/Info.plist' | sort > /tmp/pi5c.have && sort .build-manifest > /tmp/pi5c.want && comm -23 /tmp/pi5c.have /tmp/pi5c.want | while read -r f; do rm -f \"\$f\"; done"
