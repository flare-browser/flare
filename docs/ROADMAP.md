# Roadmap

Flare 1.0 is public. Releases are ad-hoc signed and not notarized, and they update themselves through the signed feed
described in [RELEASING.md](RELEASING.md).

## Next

| Area | Work |
|---|---|
| Engine | Track Chromium stable more closely. The `engine-update` issue opens when Flare falls behind. |
| Distribution | Developer ID signing and notarization, so the first launch needs no workaround. |
| Engine builds | A reproducible way to build the patched CEF (`Chromium/cef-patches`), or a prebuilt engine download. |
| Reliability | The [manual smoke checklist](SMOKE-CHECKLIST.md) on every packaged build. |

## Later

| Area | Work |
|---|---|
| Reader view | Chromium's Reading Mode is disabled because it crashes inside Flare's window; a Flare-native reader is planned. |
| Credentials | Passkeys, automatic fill suggestions, payment autofill and password import. Manual Keychain login save/fill exists. |
| Synchronization | Multi-device sync with defined conflict and deletion rules. File export is not sync. |
| Extensions | Installing with the store's own "Add to Chrome" button, verified automatic updates, and broader Chrome API coverage. Store installs through Page Tools and unpacked extensions work on macOS 15.4+. |
| Developer tools | DevTools docked inside the window, and real device emulation. |
| Content blocking | Built-in ad and tracker blocking. |
| Accessibility | Full VoiceOver, keyboard and trackpad acceptance passes. |

No Flare account or hosted service is planned.
