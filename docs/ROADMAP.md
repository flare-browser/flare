# Roadmap

Flare is an early preview built on CEF (Chromium). It is not a production-certified browser distribution.

## Before a first public binary

| Area | Work |
|---|---|
| Distribution | Developer ID signing, notarization and signed auto-updates. Today's builds are ad-hoc signed, so macOS asks for the Keychain password again after each rebuild. |
| Engine | Publish a reproducible way to build the patched CEF (`Chromium/cef-patches`) or a prebuilt engine download. |
| Reliability | Pass the [manual smoke checklist](SMOKE-CHECKLIST.md) (new tab, search, close/reopen, Spaces, split, find, downloads, sign-in) on every build. |
| First run | One-step import from Chrome and Safari. |

## Later

| Area | Work |
|---|---|
| Reader view | Chromium's Reading Mode is disabled because it crashes inside Flare's window; a Flare-native reader is planned. |
| Credentials | Passkeys, automatic fill suggestions, payment autofill and password import. Manual Keychain login save/fill exists. |
| Synchronization | Multi-device sync with defined conflict and deletion rules. File export is not sync. |
| Extensions | Chrome Web Store installation and broader Chrome API coverage. Unpacked extensions work on macOS 15.4+. |
| Developer tools | DevTools docked inside the window, and real device emulation. |
| Content blocking | Built-in ad and tracker blocking. |
| Accessibility | Full VoiceOver, keyboard and trackpad acceptance passes. |

No Flare account or hosted service is required, and none is planned for the current scope.
