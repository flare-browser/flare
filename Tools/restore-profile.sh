#!/usr/bin/env bash
# Restores a Flare data root from an archive made by Tools/backup-profile.sh.
# Usage: Tools/restore-profile.sh (ARCHIVE | --latest) [--data-root PATH]
# Env:   FLARE_BACKUP_DIR overrides the archive folder; FLARE_PROCESS_PATTERN overrides the running-app check (tests only).
#
# The current profile is never deleted: it is moved aside to <root>.before-restore-<timestamp>.
#
# Saved passwords and cookies are encrypted with the "Flare Safe Storage" Keychain item. That item is not in the
# archive, so a restore works on the same Mac and user account. On another Mac those secrets will not decrypt.
set -euo pipefail
ROOT="$HOME/Library/Application Support/FlareChromiumPreview"
DEST="${FLARE_BACKUP_DIR:-$HOME/Library/Application Support/Flare Backups}"
PATTERN="${FLARE_PROCESS_PATTERN:-Flare.app/Contents/MacOS/Flare}"
ARCHIVE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --latest) ARCHIVE="$(ls -1t "$DEST"/Flare-profile-*.zip 2>/dev/null | head -1 || true)"
              [ -n "$ARCHIVE" ] || { echo "No archives in: $DEST" >&2; exit 1; }; shift ;;
    --data-root) ROOT="${2:?--data-root needs a path}"; shift 2 ;;
    -*) echo "Usage: $0 (ARCHIVE | --latest) [--data-root PATH]" >&2; exit 2 ;;
    *) ARCHIVE="$1"; shift ;;
  esac
done
[ -n "$ARCHIVE" ] || { echo "Usage: $0 (ARCHIVE | --latest) [--data-root PATH]" >&2; exit 2; }
[ -f "$ARCHIVE" ] || { echo "No such archive: $ARCHIVE" >&2; exit 1; }
if pgrep -f "$PATTERN\$" >/dev/null; then
  echo "Flare is running. Quit it (Flare > Quit Flare, or Cmd-Q), then run this again." >&2
  exit 1
fi
STAMP="$(date +%Y%m%d-%H%M%S)"
ASIDE="$ROOT.before-restore-$STAMP"
TMP="$(mktemp -d "$(dirname "$ROOT")/.flare-restore.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
# The archive holds one top-level folder (the old root's name); unpack it first so a bad archive changes nothing.
ditto -x -k "$ARCHIVE" "$TMP"
set -- "$TMP"/*
[ $# -eq 1 ] && [ -d "$1" ] || { echo "Unexpected archive layout." >&2; exit 1; }
if [ -e "$ROOT" ]; then mv "$ROOT" "$ASIDE"; fi
mv "$1" "$ROOT"
echo "Restored: $ROOT"
if [ -e "$ASIDE" ]; then
  echo "Previous profile kept at: $ASIDE"
  echo "To undo: quit Flare, then run: mv \"$ROOT\" \"$ROOT.discarded\" && mv \"$ASIDE\" \"$ROOT\""
fi
