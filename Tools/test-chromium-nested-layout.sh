#!/bin/zsh
# Check the nested engine model and ABI against an already-patched source tree.
# This does not link CEF or establish browser runtime behavior.
set -euo pipefail
flare=${0:A:h:h}
source=${1:?Usage: test-chromium-nested-layout.sh CHROMIUM_SRC}
source=${source:A}
work=$(mktemp -d "${TMPDIR:-/tmp}/flare-nested-tests.XXXXXX")
print "Nested test artifacts: $work"
for suite in layout lifecycle; do
  xcrun clang++ -std=c++20 -Wall -Wextra -Werror \
    -fsanitize=address,undefined -I"$source" \
    "$flare/engine/engine-tests/flare_nested_${suite}_test.cc" \
    "$source/components/split_tabs/split_tab_visual_data.cc" \
    -o "$work/$suite" > "$work/$suite-compile.log" 2>&1 || {
      cat "$work/$suite-compile.log"
      exit 1
    }
  "$work/$suite" | tee "$work/$suite.log"
done
