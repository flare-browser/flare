# Testing

Run checks from the repository root on macOS with Command Line Tools installed.

| Command | Coverage |
|---|---|
| `Tools/test-core.sh` | Engine-neutral domain rules, persistence, and pure logic for the Core and Engine files the Chromium app compiles (Sources/Core, Sources/Models, Tests); headless, no browser engine |
| `Tools/test-app.sh` | Shell layout bridge and shell tests (`Tests/App`), headless |
| `Tools/test-nested-layout.sh` | Nested split engine model and ABI against a patched source tree |
| `Tools/smoke.mjs` | Windowed runtime smoke suite for the packaged shell (opens the app) |
| `Tools/bench.swift` | Launch time and memory against other Chromium browsers (opens windows); method and results in `docs/benchmarks/` |

`Tools/test-core.sh` runs 1,272 checks. Tabs, splits, Peek, logins, autofill, extensions and downloads are covered by the shell and engine suites, not the core suite.
The compatibility checks cover extension package fingerprints, WAL history reads, and bookmark round trips.
The sidebar destination check passed 13 assertions; the split-view check passed 49.
Current generated logs belong under `build/` and are excluded from source releases.

## Verification limits

Callback fixtures do not simulate a physical mouse or trackpad.
Synthetic `NSApp.postEvent` drags never start a SwiftUI drag offscreen, so drag sources need a visible-window check.
Offscreen renderers can omit native controls. Screenshots do not establish keyboard focus or animation quality.
Native media, VoiceOver, long sessions, authenticated integrations, and broad website compatibility need more coverage.
Saved-form and address autofill behavior is not covered by the core suite; it needs checks against the Chromium shell.

The arm64 development build runs with a macOS 13 deployment target.
Testing so far has been on recent macOS; older supported versions have had less coverage. Intel Macs aren't supported.
Named persistent Profiles require macOS 14. Page translation requires macOS 15.
Unpacked extension loading requires macOS 15.4. Extension action popover presentation and third-party extension compatibility remain unverified.

## Checked by hand

Some behavior only shows with a real mouse, trackpad or screen: sidebar drags, full screen, Picture in Picture and the
mini player, sidebar resizing and animation timing. Check these in a visible window with its own `--flare-data-root`,
using the [smoke checklist](SMOKE-CHECKLIST.md). Space swipes on a trackpad, AirPlay and light-mode materials need the
same treatment.

## Optional local framework probes

`Tools/hotkey-smoke`, `Tools/powerups-live`, and `Tools/translation-live` contain optional probe entry points.
They are not part of the default self-test.
Local model probes need an already installed model and a running loopback server.
The translation probe uses an installed language pair and never requests a download.

Use an isolated `--flare-data-root` for visible app tests. Never store personal browser data in this repository.
