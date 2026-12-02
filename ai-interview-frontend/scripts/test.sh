#!/usr/bin/env bash
# Runs the unit tests. With full Xcode installed, plain `swift test` works.
# With only the Command Line Tools, the swift-testing framework lives outside the default
# search path, so point the compiler and linker at it.
set -euo pipefail
cd "$(dirname "$0")/.."
FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
LIB=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
if xcode-select -p 2>/dev/null | grep -q CommandLineTools && [ -d "$FW/Testing.framework" ]; then
  exec swift test -Xswiftc -F"$FW" -Xlinker -F"$FW" -Xlinker -rpath -Xlinker "$FW" -Xlinker -rpath -Xlinker "$LIB" "$@"
else
  exec swift test "$@"
fi
