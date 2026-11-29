# Security

Security fixes go into the latest release only. Flare checks for updates against a signed feed: the app verifies
the feed's Ed25519 signature and the download's SHA-256 before installing anything. The app is signed ad hoc and
not notarized yet.

Flare's engine is a pinned, patched CEF build, so it follows Chromium's stable releases with a delay. The Engine
watch workflow keeps an `engine-update` issue open while a newer stable Chromium is available.

## Reporting a vulnerability

Report it privately at <https://github.com/flare-browser/flare/security/advisories/new>. Please don't open a
public issue or post exploit details anywhere public before a fix ships.

Include the Flare version (Flare ▸ About Flare), macOS version, expected and actual behavior, and minimal steps
to reproduce. Use synthetic pages or a throwaway profile (`--flare-data-root`) where you can. Never include
passwords, tokens, browsing history or personal screenshots.

If the issue is in Chromium itself rather than in Flare's code, report it to the Chromium project as well.
