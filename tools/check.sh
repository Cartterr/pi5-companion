#!/usr/bin/env bash
# Type checks the app and its widgets on the Mac in a few seconds, without building or launching anything.
set -euo pipefail
cd "$(dirname "$0")/.."
bash tools/sync.sh
ssh -T -o BatchMode=yes mac-mini 'bash -s' <<'END'
cd ~/dev/pi5-companion
flags="-typecheck -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) -target arm64-apple-ios26.0-simulator -swift-version 6 -D DEBUG -j 4"
shared=$(sed -n 's/^ *- path: \(App\/Model\/.*swift\)$/\1/p' project.yml)
a=$(mktemp) b=$(mktemp)
xcrun swiftc $flags -import-objc-header Stage/StageShared.h $(find App Stage -name "*.swift") > "$a" 2>&1 & app=$!
xcrun swiftc $flags -application-extension $shared $(find Widgets -name "*.swift") > "$b" 2>&1 & widgets=$!
bad=0; wait $app || bad=1; wait $widgets || bad=1
cat "$a" "$b" | grep -E "error:|warning:" | grep -v '^ ' | sort -u | head -40; rm -f "$a" "$b"
[ $bad = 0 ] && echo checked || { echo "NOT right"; exit 1; }
END
