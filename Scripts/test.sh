#!/usr/bin/env bash
#
# Runs the unit tests (Swift Testing).
#
# With full Xcode this is just `swift test`. With only the Command Line Tools
# installed, Swift Testing needs to be told where its framework and macro
# plugin live, so the flags are added here. (That configuration prints one
# linker warning about macOS 13 vs 14; it is harmless.)
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
DEV_DIR="${DEVELOPER_DIR:-$DEV_DIR}"

if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
  FRAMEWORKS="$DEV_DIR/Library/Developer/Frameworks"
  exec swift test \
    -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
    -Xswiftc -plugin-path -Xswiftc "$DEV_DIR/usr/lib/swift/host/plugins/testing" \
    -Xlinker -F -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$DEV_DIR/Library/Developer/usr/lib" \
    "$@"
else
  exec swift test "$@"
fi
