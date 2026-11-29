#!/usr/bin/env bash
# Backs up Flare's data root to a dated zip. Run it before an engine upgrade or any risky change.
# Usage: Tools/backup-profile.sh [--data-root PATH]
# Env:   FLARE_BACKUP_DIR overrides the archive folder; FLARE_PROCESS_PATTERN overrides the running-app check (tests only).
set -euo pipefail
ROOT="$HOME/Library/Application Support/FlareChromiumPreview"
DEST="${FLARE_BACKUP_DIR:-$HOME/Library/Application Support/Flare Backups}"
PATTERN="${FLARE_PROCESS_PATTERN:-Flare.app/Contents/MacOS/Flare}"
KEEP=5
while [ $# -gt 0 ]; do
  case "$1" in
    --data-root) ROOT="${2:?--data-root needs a path}"; shift 2 ;;
    *) echo "Usage: $0 [--data-root PATH]" >&2; exit 2 ;;
  esac
done
# Match the app's own executable only; helpers live under Contents/Frameworks and have other names.
if pgrep -f "$PATTERN\$" >/dev/null; then
  echo "Flare is running. Quit it (Flare > Quit Flare, or Cmd-Q), then run this again." >&2
  exit 1
fi
[ -d "$ROOT" ] || { echo "No data folder at: $ROOT" >&2; exit 1; }
mkdir -p "$DEST"; chmod 700 "$DEST"
OUT="$DEST/Flare-profile-$(date +%Y%m%d-%H%M%S).zip"
ditto -c -k --sequesterRsrc --keepParent "$ROOT" "$OUT"
chmod 600 "$OUT"
echo "Backup: $OUT ($(du -h "$OUT" | cut -f1))"
# Keep the newest $KEEP archives; delete only our own files in $DEST.
ls -1t "$DEST"/Flare-profile-*.zip 2>/dev/null | tail -n +$((KEEP + 1)) | while IFS= read -r old; do rm -f -- "$old"; done
