#!/usr/bin/env bash
# Checks the sentences and numbers of the app on the Mac, in a few seconds.
set -euo pipefail
cd "$(dirname "$0")/.."
bash tools/sync.sh
ssh -T -o BatchMode=yes mac-mini 'cd ~/dev/pi5-companion && mkdir -p .build && xcrun swiftc -swift-version 6 -parse-as-library tools/words.swift App/Model/Say.swift App/Model/Metric.swift App/Model/Wire.swift -o .build/words && .build/words Server/tests/fixtures/answers && TZ=America/Santiago LANG=en_US .build/words -AppleLocale en_US'
