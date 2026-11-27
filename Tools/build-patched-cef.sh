#!/bin/zsh
# Builds the locked CEF from source with Flare's patches, for arm64 Release.
# Requires a separate build directory and substantial disk space; installs nothing system-wide.
set -euo pipefail

flare=${0:A:h:h}
cd $flare
build=${FLARE_CEF_BUILD_DIR:-$HOME/flare-cef-build}
min_free_gb=${FLARE_CEF_MIN_FREE_GB:-90}
identity=(${(f)"$(python3 -c 'import json,re; v=json.load(open("engine/cef.lock.json"))["version"]; m=re.fullmatch(r"\d+\.\d+\.\d+\+g([0-9a-f]{7,40})\+chromium-\d+\.\d+\.(\d+)\.\d+",v); assert m, "Invalid CEF lock version"; print(m.group(1)); print(m.group(2))')"})
commit=$identity[1]
branch=$identity[2]

# DEVELOPER_DIR selects Xcode for this build only, without changing the system setting (sudo xcode-select -s).
developer=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}
if [[ $developer != *.app/Contents/Developer ]] || ! xcodebuild -version >/dev/null 2>&1; then
  print -u2 "Full Xcode is required (xcode-select points at '${developer:-nothing}')."
  print -u2 "Install Xcode, then run with DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer"
  exit 2
fi
[[ $build == $flare* ]] && { print -u2 "FLARE_CEF_BUILD_DIR must be outside the Flare folder."; exit 2; }
mkdir -p $build
free_gb=$(df -g $build | awk 'NR==2 {print $4}')
if (( free_gb < min_free_gb )); then
  print -u2 "Only ${free_gb} GB free at $build; ${min_free_gb} GB wanted (set FLARE_CEF_MIN_FREE_GB to change)."
  exit 2
fi

automate=$build/automate-git-$commit.py
cef=$build/chromium/src/cef
if [[ -e $build/chromium ]]; then
  [[ -d $cef/.git ]] || { print -u2 "Incomplete or unfamiliar checkout at $build/chromium; inspect it or choose a new build directory."; exit 2; }
  python3 $flare/Tools/apply-cef-patches.py $cef
fi
[[ -f $automate ]] || curl -fsSL -o $automate \
  "https://raw.githubusercontent.com/chromiumembedded/cef/$commit/tools/automate/automate-git.py"

# --no-chromium-history skips Chromium's git history (about 20 GB). No debug symbols keeps the build output
# near 30 GB instead of 60; set GN_DEFINES yourself to override.
# disable_fieldtrial_testing_config matches CEF's official builds (the stock download Flare uses otherwise); without
# it Chromium turns on experiments such as separate "Aperitif" helper apps that Flare's bundle does not have.
# is_official_build: without it Chromium turns on DCHECKs everywhere and builds V8 with DEBUG, heap verification and
# forced slow paths (build/config/dcheck_always_on.gni); measured on 2026-11-27, Speedometer 3.1 scored 7.8 in that
# build against 51.4 in Chrome. Official builds also use ThinLTO. chrome_pgo_phase=0 because the PGO profiles are only
# downloaded by a fresh checkout with --with-pgo-profiles; drop it when they are present.
export GN_DEFINES=${GN_DEFINES:-"is_official_build=true chrome_pgo_phase=0 symbol_level=0 blink_symbol_level=0 v8_symbol_level=0 disable_fieldtrial_testing_config=true"}
common=(--download-dir=$build --branch=$branch --checkout=$commit --arm64-build --no-debug-build --no-chromium-history)
# Without debug symbols there is nothing for the symbols archive; packaging it would fail.
[[ $GN_DEFINES == *symbol_level=0* ]] && common+=(--no-distrib-symbols)

# Never run the updating fetch over an existing checkout. Resume only after verifying it.
if [[ ! -e $build/chromium ]]; then
  python3 $automate $common --no-build --no-distrib
  python3 $flare/Tools/apply-cef-patches.py $cef
fi

# 3. Build and package without updating (an update would discard the patches).
python3 $automate $common --no-update --force-build --minimal-distrib

version=$(python3 -c 'import json; print(json.load(open("engine/cef.lock.json"))["version"])')
dist=$cef/binary_distrib/cef_binary_${version}_macosarm64_minimal
[[ -d $dist && -d ${dist%_minimal} ]] || { print -u2 "Expected locked distributions not found: $dist"; exit 1; }
grep -Fxq "#define CEF_VERSION \"$version\"" "${dist%_minimal}/include/cef_version.h" || { print -u2 "Built distribution version differs from lock"; exit 1; }
# Marks the distributions as Flare's patched CEF; Tools/build-chromium.sh then makes single-window mode the default.
patches=(${(f)"$(python3 $flare/Tools/apply-cef-patches.py --list)"})
for folder in ${dist%_minimal} $dist; do
  [[ -d $folder ]] && print -l ${patches:t} > $folder/FLARE_CEF_PATCHES
done
print "Patched CEF: $dist"
print "Build Flare with it: CEF_ROOT=\"${dist%_minimal}\" FLARE_CHROMIUM_BUILD_DIR=$flare/build/chromium-patched Tools/build-chromium.sh"
