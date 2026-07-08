#!/usr/bin/env bash
# test.sh -- run the Swift Testing suite under Command Line Tools (no full Xcode installed).
#
# Why this wrapper exists: XCTest is not in the macOS 26 SDK when you only have the Command Line
# Tools. Swift Testing *is* shipped with CLT (Testing.framework + lib_TestingInterop.dylib), but
# SwiftPM does not add their search/rpath entries automatically, so `swift test` fails with
# "no such module 'Testing'" and then a dlopen error. We pass the paths explicitly. Derived from
# `xcode-select -p` so it keeps working when the CLT version bumps.
set -euo pipefail

DEVDIR="$(xcode-select -p)"                         # e.g. /Library/Developer/CommandLineTools
FW="$DEVDIR/Library/Developer/Frameworks"           # Testing.framework
LIB="$DEVDIR/Library/Developer/usr/lib"             # lib_TestingInterop.dylib

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

exec swift test \
  -Xswiftc -F -Xswiftc "$FW" \
  -Xlinker -F -Xlinker "$FW" \
  -Xlinker -rpath -Xlinker "$FW" \
  -Xlinker -rpath -Xlinker "$LIB" \
  "$@"
