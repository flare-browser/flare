# Data storage

The packaged app keeps everything in `~/Library/Application Support/FlareChromiumPreview/`; development and test launches
name their own folder with `--flare-data-root` (the headless store tests use `FLARE_DATA_DIR`). Files are mode `0600` in a
`0700` folder, written atomically.

- `browser-document.json` (version 1): shared normal-window layout, split trees, and incorporated legacy-window IDs.
- `window-selection.json` (version 1): one window's Space and page selection, without duplicate saved tabs.
- Legacy `session.json` (version 4): workspaces (name, icon, color, selection, pinned folder trees, tabs with last-activity timestamps), archive, favorites and the selected
  workspace. URLs are stored in plain text, including query strings; embedded `user:pass@` credentials are removed.
  Everything is re-validated on save and load: only `http(s)` URLs with a host survive, URLs over 8 KB and control
  characters in titles are dropped, IDs are unique across all workspaces/pins/favorites (a colliding entry keeps its
  page under a new ID rather than being lost), and creation limits apply (16 workspaces, 200 tabs, 50 pins and 50 folders per workspace,
  6 folder levels, 24 favorites). Hitting a limit is refused with a message. Existing oversized lists are retained on load.
  Normalization of current-format files also preserves the original bytes before replacement.
- `history.json` (version 2): Profile-owned visits and separate Legacy History. First save preserves the exact version-1 file.
- `downloads.json` (version 1): the persisted download log.
- `profiles.json` (version 1): Profiles, Space assignments, overrides, and pending website-data deletion UUIDs.
- `boosts.json` and `media.json` (version 1): Site Style CSS and media metadata. Imported files live in `Media/`.
- Legacy `splits.json` (version 2): incorporated into the shared browser document without replacing the source file.
  Standalone sessions still use it. Tabs remain owned by the session layout.
- `sites.json` (version 1): Default's exact-origin permissions, JavaScript, zoom, Picture in Picture, and pending Profile-choice cleanup.
  `profile-settings/<uuid>/sites.json` stores each named Profile's choices.
- `extensions.json` (version 1): per-Profile installation metadata, approved permissions, and package fingerprints.
  Frozen packages live under `Extensions/<uuid>/`; removed packages remain as inactive local backups.
  Chromium manages extension runtime storage separately. None of these are included in Flare data exports.
- `settings.json` (version 1): the preferences above. Missing or unrecognized fields fall back to defaults.
- `login-vaults/<profile>/saved-logins.json`: login metadata, including usernames and exact form actions.
  Passwords stay in macOS Keychain. Default uses the directory name `default`.
  Unreadable metadata blocks changes until recovery. Pending password writes retain their metadata owner for retry.
- `address-books/<profile>/saved-addresses.json`: contact addresses entered explicitly in the address panel.
  Each Profile has an independent address book. Private windows cannot access these panels.
  Logins and address books are excluded from Flare data exports and are removed through Profile cleanup.
  Address files contain plain text with the same file permissions as other Flare documents.
- **Migration from version 2.** Flat pins become top-level pinned pages; activity clocks start at migration time, so
  upgrade does not immediately auto-archive old tabs. The exact source is preserved in `session.v2.backup.json`.
- **Migration from the earlier flat session (version 1).** A valid v1 file is converted in memory into one default
  workspace named "Home", keeping every tab, URL (including queries) and the selected tab. Flare then writes the new file
  immediately, after first copying the original, byte for byte, to `session.v1.backup.json` (a numbered name is used if
  that name is taken; an existing backup is never replaced). If the backup can't be written, nothing is written and the
  v1 file stays as it was. A notice in the sidebar says where the backup is.
- **Unknown versions and malformed files** are never treated as v1. Loading them changes nothing; Flare starts fresh and
  shows a notice. When it next saves, it first copies the unreadable file to `session.preserved-<time>.json` (or
  `settings.preserved-<time>.json`). So the bytes are kept, but the live file is replaced by the new one.
- Save failures appear as a dismissible notice in the sidebar.

## Backing up and restoring a profile

Back up before an engine upgrade or any risky change. Quit Flare first; both scripts refuse to run while it is open.

- `Tools/backup-profile.sh` zips the packaged app's data root (`~/Library/Application Support/FlareChromiumPreview`) into
  `~/Library/Application Support/Flare Backups/` and keeps the newest 5 archives. Use `--data-root PATH` for a development root.
- `Tools/restore-profile.sh <archive>` (or `--latest`) unpacks an archive. It never deletes the current profile: it moves it to
  `<root>.before-restore-<timestamp>` and prints the command to undo.

Saved passwords and cookies are encrypted with the "Flare Safe Storage" Keychain item, which is not in the archive.
A restore works on the same Mac and user account. On another Mac those secrets will not decrypt.
