# Engine

Flare renders pages with Chromium, embedded through CEF and built from source with Flare's patches
(`Chromium/cef-patches/`, pinned in `Chromium/cef.lock.json`). This page records why, what it costs, and when to
reconsider. Decided 29 November 2026.

## Why Chromium through CEF

| | Chromium via CEF (chosen) | Chromium fork | WebKit (system) | Gecko |
|---|---|---|---|---|
| Sites | Same as Chrome | Same as Chrome | Most; some "works best in Chrome" breakage | Most |
| Chrome extensions | Partly, growing | All | None | Firefox add-ons only |
| Security updates | Rebuild per release | Rebase a large fork per release | Free, through macOS | Rebuild per release |
| Engine changes | Patches on CEF | Anything | None: the system WebKit cannot be patched | Anything |
| Maintenance | Medium | Heavy | Lightest | Heavy |

Site compatibility and Chrome extensions decide whether people stay with a browser, and only Chromium offers both.
CEF gives a supported embedding API, so Flare's own window, sidebar and Spaces stay in Swift and AppKit, and most
engine work is additive. WebKit would give the lightest battery and memory use and free security updates, at the cost
of extensions and engine control: a different product. Servo and Ladybird are not ready for daily use.

Measured on the same Mac (`docs/benchmarks/`): with one page open Flare used 307 MB to Chrome's 416 MB; Chrome
launched faster. The engine choice is not what limits Flare today; update speed, signing and extensions are.

## Patches

25 patches, 6,115 lines. They fall into three groups by how often an engine update breaks them:

| Group | Patches | Breaks when |
|---|---|---|
| Chromium patches, added to CEF's `patch/patch.cfg` | 0002, 0004, 0006, 0007, 0011, 0012, 0013, 0015, 0021, 0022, 0023, 0024 | Chromium changes the lines they touch (most likely) |
| Edits to CEF's own files | 0001, 0003, 0009, 0016, 0018, 0019, 0020, 0023, 0025 | CEF changes those files |
| New files exporting `flare_*` functions | 0005, 0008, 0010, 0014, 0017 (and parts of 0004, 0015, 0020) | A Chromium API they call changes; shows up only when compiling |

`0007-flare-nested-live-splits` is 2,178 lines, over a third of the total, and most of the Chromium 158 port's
changes. It carries Flare's nested splits (more than two panes), which Chromium does not have.

Already tried and documented in `Chromium/cef-patches/README.md`, so not candidates for removal: DevTools
`Page.addScriptToEvaluateOnNewDocument` in place of 0017/0020 (runs before the document element exists), and
`CefBrowserSettings.minimum_font_size` in place of 0016 (ignored).

Worth doing when next touching them:

- Merge patches that change the same code: 0011, 0013 and 0024 (split-view chrome); 0017 and 0020 (document-start
  scripts); 0018 and 0019 (resumable downloads). Fewer, larger patches are not less work to port, but each port
  rewrites one patch instead of three.
- On Chromium 158, check whether 0021 is still needed: Chromium removed the `DCHECK` it replaced.
- 0025 fixes a CEF 158 bug (Find never scrolled to matches); report it to CEF and drop it when fixed there.
- 0003 and 0009 fix CEF behaviour in tabbed Chrome-style views and could be proposed to CEF.

## Updating the engine

1. `.github/workflows/engine-watch.yml` runs daily. When a newer stable CEF exists it opens an `engine-update`
   issue, and `Tools/engine-patch-check.py` adds a table of which patches still apply to it.
2. Run the check locally too: `Tools/engine-patch-check.py [CEF version]` (about a minute, no Chromium checkout).
   It applies the series to CEF and the Chromium patches to the Chromium files they touch, fetched one by one. It
   checks text only; changed APIs appear in the build.
3. Port any failing patch, then build: `Tools/build-patched-cef.sh` with a new `FLARE_CEF_BUILD_DIR` (about four
   hours, 90 GB free). Prefer updates within the same Chromium branch (for example 156.0.26 to 156.0.32): they carry
   the security fixes and usually need no porting.

CEF adds its own entries to the end of `patch/patch.cfg` in most releases, where Flare's patches register theirs.
`apply_patch` in `Tools/cef_patch_series.py` handles that: when only that hunk fails, it adds Flare's entries itself.

## When to reconsider

Move from CEF to a Chromium fork if any of these becomes true:

- A major update takes more than two working days to port.
- The Chromium-patch group grows past 20 patches.
- A feature people need (the Chrome Web Store, a complete extension API) cannot be reached through CEF.

A fork removes CEF's limits but makes every update a rebase of Flare's changes onto Chromium.
