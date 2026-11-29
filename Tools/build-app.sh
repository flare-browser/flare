#!/usr/bin/env bash
# Builds the Flare shell. Never opens existing profiles.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"
: "${CEF_ROOT:?Set CEF_ROOT to the pinned macOS arm64 CEF distribution: the binary_distrib_docstart folder of Flare patched CEF build (patches 0001-0020; binary_distrib_apis, 0001-0018, still builds). See shell/README.md.}"
CMAKE="${CMAKE:-cmake}"
[ "$(uname -m)" = arm64 ] || { echo "The current Chromium lock supports arm64 only." >&2; exit 2; }
CEF_ROOT="$(cd "$CEF_ROOT" && pwd)"
version="$(python3 -c 'import json; print(json.load(open("Chromium/cef.lock.json"))["version"])')"
rg -Fxq "#define CEF_VERSION \"$version\"" "$CEF_ROOT/include/cef_version.h" || {
  echo "CEF version differs from the reviewed lock." >&2; exit 2;
}
# FLARE_BUILD_DIR keeps a build against another CEF (such as Flare's patched one) beside the stock build.
BUILD_DIR="${FLARE_BUILD_DIR:-${FLARE_CHROMIUM_BUILD_DIR:-$PROJECT_ROOT/build/app}}"
mkdir -p "$BUILD_DIR"
# A CEF built by Tools/build-patched-cef.sh carries FLARE_CEF_PATCHES; with it Flare opens its own single window by default
# (--flare-tabbed-views). Stock CEF keeps the Chrome-window layout.
TABBED_DEFAULT=OFF
PATCH_MARK="$CEF_ROOT/FLARE_CEF_PATCHES"
if [ -f "$PATCH_MARK" ]; then TABBED_DEFAULT=ON; echo "Patched CEF (patches: $(tr '\n' ' ' < "$PATCH_MARK" | cut -c1-120)): single-window mode is the default."; fi
"$CMAKE" -S App -B "$BUILD_DIR" -G 'Unix Makefiles' \
  -DCEF_ROOT="$CEF_ROOT" -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release -DFLARE_TABBED_VIEWS_DEFAULT="$TABBED_DEFAULT" -DFLARE_ENGINE_PREFIX="${FLARE_ENGINE_PREFIX:-flare}"
"$CMAKE" --build "$BUILD_DIR" --parallel "${FLARE_BUILD_JOBS:-4}"
APP="$BUILD_DIR/Release/Flare.app"
FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
# The upstream framework-copy macro can create nested symlinks on rebuild.
for stray in "$FW/Versions/A/A" "$FW/Versions/A/Resources/Resources" "$FW/Versions/A/Libraries/Libraries"; do
  if [ -L "$stray" ]; then rm "$stray"; fi
done
mkdir -p "$APP/Contents/Resources"
cp "$CEF_ROOT/LICENSE.txt" "$APP/Contents/Resources/CEF-LICENSE.txt"
cp LICENSE "$APP/Contents/Resources/Flare-LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.txt"
# Keep dSYMs for Flare's own binaries (Tools/symbolize-crash.py). CEF is not dsymutil'd: strip keeps its LC_UUID, so the unstripped framework in $CEF_ROOT symbolicates it.
rm -rf "$BUILD_DIR/symbols"
mkdir -p "$BUILD_DIR/symbols"
dsymutil "$APP/Contents/MacOS/Flare" -o "$BUILD_DIR/symbols/Flare.dSYM"
# swiftc links in one step and deletes its object files, writing the library's dSYM itself when built with -g.
if [ -d "$BUILD_DIR/libFlareLayout.dylib.dSYM" ]; then cp -R "$BUILD_DIR/libFlareLayout.dylib.dSYM" "$BUILD_DIR/symbols/"
else dsymutil "$APP/Contents/Frameworks/libFlareLayout.dylib" -o "$BUILD_DIR/symbols/libFlareLayout.dylib.dSYM"; fi
# Drop local symbols and debug info from the shipped binaries (the engine framework is most of the app's size).
# Stripping before signing; FLARE_KEEP_SYMBOLS=1 keeps them for local crash debugging.
if [ "${FLARE_KEEP_SYMBOLS:-0}" != 1 ]; then
  strip -x -S "$FW/Chromium Embedded Framework" "$APP/Contents/Frameworks/libFlareLayout.dylib"
  # The executable keeps its symbol table; -S drops only the debug map, which names this machine's object files.
  strip -S "$APP/Contents/MacOS/Flare"
fi
for library in "$FW"/Libraries/*.dylib; do codesign --force --sign - "$library"; done
codesign --force --sign - "$FW"
codesign --force --sign - "$APP/Contents/Frameworks/libFlareLayout.dylib"
for helper in "$APP"/Contents/Frameworks/*Helper*.app; do codesign --force --sign - "$helper"; done
# A fixed designated requirement (not the per-build cdhash) keeps the keychain's "Always Allow" valid across rebuilds.
codesign --force --sign - --requirements '=designated => identifier "local.flare.chromium-preview"' "$APP"
codesign --verify --deep --strict "$APP"
echo "Built Flare: $APP"
