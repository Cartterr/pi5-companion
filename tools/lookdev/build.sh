#!/bin/bash
# Compiles the renderer for macOS. Runs on the Mac.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/lookdev
cp Stage/silk.png .build/lookdev/
xcrun -sdk macosx metal -O2 -std=metal3.2 -I Stage Stage/Stage.metal -o .build/lookdev/Stage.metallib &
A=$!
swiftc ${LOOK_OPT:--Onone} -swift-version 5 -import-objc-header Stage/StageShared.h Stage/*.swift tools/lookdev/main.swift -o .build/lookdev/lookdev -suppress-warnings &
B=$!
wait $A; wait $B
