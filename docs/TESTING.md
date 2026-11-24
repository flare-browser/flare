# Testing

Run checks from the repository root on macOS with Command Line Tools installed.

| Command | Coverage |
|---|---|
| `Tools/test-core.sh` | Engine-neutral domain rules, persistence, and pure logic for the Core and Engine files the Chromium app compiles (Sources/Core, Sources/Engine, Tests); headless, no browser engine |
| `Tools/test-chromium-layout.sh` | Shell layout bridge and shell tests (`shell/Tests`), headless |
| `Tools/test-chromium-nested-layout.sh` | Nested split engine model and ABI against a patched source tree |
| `Tools/chromium-smoke.mjs` | Windowed runtime smoke suite for the packaged shell (opens the app) |

`Tools/test-core.sh` passes 1,535 checks after the WebKit-era sources and the tests that only exercised them were removed.
The removed WebKit-backed integration tests (tabs, splits, Peek, logins, autofill, native extensions, downloads) have no replacement in the core suite; the Chromium shell and engine suites above cover the shell.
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
Recent verification ran on macOS 27; older supported systems and Intel runtime behavior remain unverified.
Named persistent Profiles require macOS 14. Page translation requires macOS 15.
Unpacked extension loading requires macOS 15.4. Extension action popover presentation and third-party extension compatibility remain unverified.

## Live window checks (2026-10-26)

A scratch copy of the app (`FLARE_DATA_DIR` isolated, pages on a loopback server) was driven with real HID events:

- Sidebar tab drag starts, previews an insertion line or a split, reorders, and joins a split.
  An `onDrop` delegate on the row had stopped every drag from starting; rows now use `dropDestination`.
- The interface accent follows the Space theme in the window and in Settings.
- Settings ▸ Powerups: clicking a row toggles it; clicking its switch toggles once.
- ⌘⇧2 capture: the selection follows the drag and the card shows exactly the selected area (single pane, unscaled window).
- Full screen, and immersive full screen with the sidebar hidden; the corner button appears on hover.
- Media (a generated 20 s H.264/AAC clip on the loopback server): playback shows the speaker in the sidebar row;
  leaving the tab starts automatic Picture in Picture and shows the sidebar mini player. The mini player's title had been
  squeezed to "V…" beside five controls; it now uses two rows.
- Real streaming site (YouTube, Big Buck Bunny, signed out): playback is detected after the player starts (about 12 s from load),
  the tab row shows the speaker, leaving the tab opens automatic Picture in Picture, and the sidebar mini player shows the title
  with pause, mute, Picture in Picture and AirPlay controls.
- Dragging the sidebar edge resizes it and saves the width.
- Mini player: Pause shows "Paused" and a play button; Mute switches both the player and the sidebar row to the muted speaker.
- ⌘⇧2 across a four-pane split: the card holds exactly the selected area, spanning two panes.
- Sidebar density at 2×: rows are 36 pt on a 41 pt pitch, with 14 pt regular titles, bare 16 pt site icons and
  10 pt corners; Favorite tiles are 47 pt with 8 pt gaps. The earlier 34/37 pt rows, 13 pt medium titles and tiled 18 pt
  icons were replaced.
- Window chrome at 2× (2026-10-28): the page card sits 10 pt from the window's top, right and bottom edges with
  corners of about 6 pt (it was 8 pt and 9 pt); a pixel scan of the window confirms the 10 pt inset. In an inactive window
  both keep their theme colours and grey the window controls.
- Motion (screen recordings timed per frame, 2026-10-28): the sidebar toggle completes in about 0.10–0.17 s. The
  sidebar spring reached position at about 0.18 s but kept redrawing for 0.5 s; the chrome animation is now
  a 0.18 s ease-out and a re-recording shows hide and show each finishing in 0.18 s.

Not yet checked live: Space swipes on a trackpad, AirPlay (needs a receiver), light-mode materials, and
motion for Peek, splits and Space swipes.

## Optional local framework probes

`Tools/hotkey-smoke`, `Tools/powerups-live`, and `Tools/translation-live` contain optional probe entry points.
They are not part of the default self-test.
Local model probes need an already installed model and a running loopback server.
The translation probe uses an installed language pair and never requests a download.

Use an isolated `FLARE_DATA_DIR` for visible app tests. Never store personal browser data in this repository.
