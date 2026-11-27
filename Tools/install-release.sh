#!/usr/bin/env bash
# Install an exact release using the caller's authenticated GitHub CLI.
set -euo pipefail

fail() { printf '%s\n' "$*" >&2; exit 1; }
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || [[ ! "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  fail "Usage: $0 vMAJOR.MINOR.PATCH [existing applications directory]"
fi

[ "$(uname -s)" = Darwin ] || fail "Flare requires macOS."
[ "$(uname -m)" = arm64 ] || fail "Flare requires Apple Silicon and a native arm64 Terminal."
system_version="$(/usr/bin/sw_vers -productVersion)"
[ "${system_version%%.*}" -ge 13 ] || fail "Flare requires macOS 13 or later."
command -v gh >/dev/null || fail "Install the GitHub CLI and sign in with an account that can access the Flare release."

repo=flare-browser/flare
tag="$1"
asset="Flare-${tag#v}-macOS-arm64.zip"
install_dir="${2:-/Applications}"
[ -d "$install_dir" ] && [ -w "$install_dir" ] || fail "Choose an existing, writable applications directory."
install_dir="$(cd "$install_dir" && pwd -P)"
target="$install_dir/Flare.app"
[ ! -e "$target" ] && [ ! -L "$target" ] || fail "$target already exists. Move it aside before reinstalling."

digest="$(gh release view "$tag" --repo "$repo" --json isDraft,assets \
  --jq "select(.isDraft == false) | .assets[] | select(.name == \"$asset\" and .state == \"uploaded\") | .digest")"
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "GitHub did not return a SHA-256 digest for $asset."

stage="$(mktemp -d "$install_dir/.flare-install.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
gh release download "$tag" --repo "$repo" --pattern "$asset" --dir "$stage"
actual="$(/usr/bin/shasum -a 256 < "$stage/$asset")"
[ "${actual%% *}" = "${digest#sha256:}" ] || fail "SHA-256 mismatch. Flare was not installed."

/usr/bin/ditto -x -k "$stage/$asset" "$stage/unpacked"
app="$stage/unpacked/Flare.app"
[ -d "$app" ] && [ ! -L "$app" ] || fail "The archive did not contain Flare.app."
/usr/bin/codesign --verify --deep --strict "$app"
[ ! -e "$target" ] && [ ! -L "$target" ] || fail "$target appeared during installation."
# macOS mv -n refuses replacement; check that it actually moved the staged bundle.
# Pass the parent directory so mv never treats an existing Flare.app as the destination directory.
/bin/mv -n "$app" "$install_dir/"
[ ! -e "$app" ] || fail "$target appeared during installation."
printf 'Installed %s\n' "$target"
printf '%s\n' "If macOS blocks the first launch, use System Settings → Privacy & Security → Open Anyway."
