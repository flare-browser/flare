#!/usr/bin/env bash
# Packages public source only. Built apps, runtime profiles, and local research are never input roots.
set -euo pipefail
if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
case "$VERSION" in ''|*[!a-zA-Z0-9._-]*) echo "Invalid source version." >&2; exit 1 ;; esac
BUILD_DIR="$PROJECT_ROOT/build"
OUTPUT_DIR="$BUILD_DIR/releases"
mkdir -p "$OUTPUT_DIR"
STAGE="$(mktemp -d "$BUILD_DIR/.source-release.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
PACKAGE="Flare-$VERSION"
mkdir "$STAGE/$PACKAGE"

# New non-source assets need an explicit packaging and provenance decision.
for directory in Sources Tests Tools; do
  unexpected="$(find "$directory" -type f ! -name '*.swift' ! -name '*.sh' ! -name '*.py' ! -name '*.mjs' ! -name '*.c' ! -name '.DS_Store' ! -name '._*' -print -quit)"
  if [ -n "$unexpected" ]; then
    echo "Unexpected file under $directory. Review source packaging before continuing." >&2
    exit 1
  fi
done
unexpected_shell="$(find shell -type f ! -name '*.mm' ! -name '*.cc' ! -name '*.swift' ! -name '*.h' ! -name '*.json' ! -name '*.plist.in' ! -name 'CMakeLists.txt' ! -name 'README.md' ! -name '.DS_Store' ! -name '._*' -print -quit)"
if [ -n "$unexpected_shell" ]; then
  echo "Review new shell source assets before packaging." >&2
  exit 1
fi
unexpected_engine="$(find engine -type f ! -name '*.patch' ! -name '*.cc' ! -name '*.json' ! -path 'engine/licenses/*.txt' ! -name 'README.md' ! -name '.DS_Store' ! -name '._*' -print -quit)"
if [ -n "$unexpected_engine" ]; then
  echo "Review new engine assets before packaging." >&2
  exit 1
fi
unexpected_resource="$(find Resources -type f ! -path 'Resources/Info.plist' ! -path 'Resources/Flare.icns' ! -path 'Resources/FlareOcean.icns' ! -path 'Resources/FlareMonochrome.icns' ! -name '.DS_Store' ! -name '._*' -print -quit)"
if [ -n "$unexpected_resource" ]; then
  echo "Review new resource assets and their provenance before source packaging." >&2
  exit 1
fi
for entry in Sources Tests Tools Resources engine shell docs .github README.md LICENSE THIRD_PARTY_NOTICES.md CONTRIBUTING.md SECURITY.md .gitignore .gitattributes; do
  [ -e "$entry" ] || { echo "Missing release input: $entry" >&2; exit 1; }
  if [ -L "$entry" ] || { [ -d "$entry" ] && [ -n "$(find "$entry" -type l -print -quit)" ]; }; then
    echo "Source packages cannot contain symbolic links." >&2
    exit 1
  fi
  COPYFILE_DISABLE=1 cp -R "$entry" "$STAGE/$PACKAGE/"
done
if [ -n "$(find "$STAGE/$PACKAGE" -type l -print -quit)" ]; then
  echo "Source packages cannot contain symbolic links." >&2
  exit 1
fi
if [ -n "$(find "$STAGE/$PACKAGE" ! -type f ! -type d -print -quit)" ]; then
  echo "Source packages can contain only regular files and directories." >&2
  exit 1
fi
find "$STAGE/$PACKAGE" -type f \( -name '.DS_Store' -o -name '._*' \) -exec rm -f {} +
# Private planning notes never ship.
rm -rf "$STAGE/$PACKAGE/docs/internal"

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
ARCHIVE="Flare-$VERSION-source-$STAMP.tar.gz"
[ ! -e "$OUTPUT_DIR/$ARCHIVE" ] || { echo "A source archive already exists for this timestamp. Try again in a second." >&2; exit 1; }
COPYFILE_DISABLE=1 /usr/bin/tar --format=ustar --uid 0 --gid 0 --uname root --gname wheel \
  --no-xattrs --no-acls --no-mac-metadata -czf "$STAGE/$ARCHIVE" -C "$STAGE" "$PACKAGE"
mv "$STAGE/$ARCHIVE" "$OUTPUT_DIR/$ARCHIVE"
(cd "$OUTPUT_DIR" && /usr/bin/shasum -a 256 "$ARCHIVE" > "$ARCHIVE.sha256")
echo "Source archive: $OUTPUT_DIR/$ARCHIVE"
echo "Checksum: $OUTPUT_DIR/$ARCHIVE.sha256"
