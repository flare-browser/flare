#!/usr/bin/env bash
# Read-only toolchain check. Does not select Xcode, accept licenses, install
# software, start a checkout or write configuration.
set -euo pipefail
developer_path="$(xcode-select -p)"
if [ -n "${DEVELOPER_DIR:-}" ]; then developer_path="$DEVELOPER_DIR"; fi
case "$developer_path" in
  */CommandLineTools|*/CommandLineTools/)
    echo 'Full Xcode is not selected. Install Xcode from Apple and open it once to finish setup.' >&2
    echo 'If Xcode is elsewhere, set DEVELOPER_DIR to its Contents/Developer directory for this command.' >&2
    exit 2 ;;
esac
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
xcrun --find clang
xcrun --find ibtool
echo 'Host architecture:'
uname -m
echo 'Available checkout/build storage (planning information, not a capacity guarantee):'
df -h "$(dirname "$0")/.."
echo 'Toolchain preflight passed. A Chromium checkout, dependency sync and source build have not run.'
