#!/usr/bin/env bash
# Builds and runs the headless core test suite (Sources/Core + Sources/Models + Tests). Creates no windows.
#   Tools/test-core.sh
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${ARCH:-$(uname -m)}"
MIN_MACOS="${MIN_MACOS:-13.0}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
BUILD="$PWD/build"
mkdir -p "$BUILD"
swiftc -swift-version 5 -O -sdk "$SDK" -target "$ARCH-apple-macos$MIN_MACOS" \
  Sources/Core/*.swift Sources/Models/*.swift Tests/Core/*.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Resources/Info.plist \
  -o "$BUILD/core-tests"
"$BUILD/core-tests"
