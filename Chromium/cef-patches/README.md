# Flare's CEF patches

The lock now selects CEF 158.0.6 / Chromium 158.0.8127.89 (commit `23f1736`). All 24 Flare patches apply in order to a clean CEF checkout at that revision, and CEF's own `tools/patcher.py` applied the full list (129 patches: CEF's and Flare's) to the matching Chromium tree with none failing. Only 0021 needed a code change: Chromium 158 no longer has the `DCHECK(!caller_origin.opaque())` it replaced, so the patch now returns early for an opaque origin in `GetWebAuthnRequestProxyIfActive`; the rest moved only by line offsets. This is source-level validation only, not a compiled or runtime-tested engine.

Before that, the lock selected CEF 156.0.26 / Chromium 156.0.8078.88 (commit `8ea0c73`), checked the same way on 2026-11-08.

A separate stock 156.0.26 preview compiled and passed the 16-check `--native --views-only` smoke test on retry. The first attempt timed out waiting for page width after showing the sidebar again, after 11 checks passed; the cause is unconfirmed. The stock build, smoke and retry-smoke logs were kept locally under `build/`. The stock test does not cover patched tab behavior.

The existing patched build and the runtime checks below used CEF 156.0.7 (commit `47dbc1d`). Updating the lock does not update an existing executable. The new patched engine still needs a source build and the single-window regression checks before it can replace that build.

For an upgrade, select an upstream stable standard distribution, download it and verify its index size and SHA-1, compute SHA-256, and update `../cef.lock.json`. Check all patches on a disposable CEF checkout and the embedded patches against the matching Chromium revision. Use a new build directory outside Flare for `FLARE_CEF_BUILD_DIR` and run `Tools/build-patched-cef.sh`. The script reads both branch and CEF revision from the lock, refuses an unfamiliar or mismatched checkout, and applies patches only to a clean checkout; a fully patched checkout can be verified on rerun. It never resets modified files. If interrupted with a partial patch series or sync, inspect and preserve it, then use a fresh build directory or repair it deliberately. Do not point an upgrade at the old patched checkout. Build Flare against the resulting standard distribution in a separate `FLARE_BUILD_DIR`, then rerun the smoke checks below. Retain the old app until the new build passes.

## 0001-flare-tabbed-views

Goal: Flare's own single window, with Flare's SwiftUI interface, hosting real Chrome-style tabs (extensions, Chrome's
password manager and settings) instead of Chrome's window with Flare's sidebar attached beside it.

What stops that in upstream CEF (read from the source at `47dbc1d`):

- A page inside an app's own `NSView` is always Alloy style on macOS: `MaybeSetWindowInfo` refuses Chrome style
  with a native parent ("not supported with native parent on MacOS", CEF issue #3294). Fixing that would mean
  hosting a Views widget, which is its own `NSWindow` on macOS, inside a foreign view: a large change.
- A Chrome-style `CefBrowserView` can live in a CEF Views window (`CefWindow`), and that window is an ordinary
  `NSWindow` where Flare's AppKit views can be added (the engine lab's `views` mode did this). But
  `ChromeBrowserHostImpl::CreateBrowser` forces every Views-hosted Chrome browser to `TYPE_POPUP` ("Don't show
  most controls"), and a popup Browser has no tabs: the lab saw new tabs leave for another, non-Views window.
- Only one Chrome-style `CefBrowserView` is allowed per window (`browser_view_impl.cc`, "Cannot add multiple
  Chrome style BrowserViews").

The patch, behind the browser-process switch `--flare-tabbed-views` (without it CEF is unchanged):

1. Views-hosted Chrome browsers stay `TYPE_NORMAL`, so the Browser keeps a tab strip model: new tabs, extension
   tabs and Chrome's split view stay in the Flare window.
2. `ChromeBrowserDelegate::SupportsWindowFeature` (CEF's existing hook into Chrome's `WindowFeatureController`)
   hides Chrome's tab strip, toolbar, location bar and bookmark bar for those browsers; Flare draws its own.
3. Only the first tab is bound to the `CefBrowserView`. Later tabs get a CEF host without a BrowserView or
   window info, as tabs of a Chrome window do (`CefBrowserPlatformDelegate::Create` with the view cleared).

## 0002-flare-toolbar-display-mode

Found by running 0001: with the tab strip feature off, Chrome gives the toolbar its "location" mode, but a
`TYPE_NORMAL` Browser uses the tabbed layout, which requires the normal toolbar's background and stops the process
(`Check failed: toolbar_background` in `browser_view_tabbed_layout_impl.cc`). This patch adds a Chromium patch to
CEF's set (`patch/patches/flare_toolbar_display_mode.patch`, listed last in `patch/patch.cfg`): with
`--flare-tabbed-views`, normal Browsers keep the normal toolbar mode; the toolbar stays hidden because the toolbar
feature is off. It reads the switch through `base::CommandLine`, which the file already includes, so it does not
touch the lines around CEF's own `chrome_runtime_views` hunks; CEF's patcher checks each patch by reversing it,
and a Flare line inside CEF's context made reruns of the build fail.

## 0003-flare-keep-active-tab-view

Found by closing the first tab, which owns the window's `CefBrowserView`: the remaining tab stayed blank. When a
page's WebContents goes away, `CefBrowserViewImpl::WebContentsDestroyed` clears `web_view()`, and with Chrome style
that is the window's active contents view, which Chrome has already pointed at the next tab. With
`--flare-tabbed-views` the view is cleared only while it still shows the closing page.

## 0004-flare-extension-actions

Chrome anchors an extension action's popup to its toolbar, which Flare's window hides, so the action failed
(`chrome.action.openPopup`: "Browser window has no toolbar"). Flare draws the buttons itself instead. The patch adds
`libcef/browser/chrome/flare_extension_actions.cc` to the CEF framework, exporting three C functions that Flare finds
with `dlsym` (a stock framework lacks them and Flare shows no buttons): `flare_extension_actions` lists the actions of a
page's window (id, name, title, enabled, pinned, a 32-pixel PNG icon) from Chrome's toolbar model;
`flare_extension_action_run` runs one, as a click on Chrome's button would, after recording the screen rectangle of
Flare's button; `flare_extension_free` frees the list. A Chromium patch in CEF's set
(`patch/patches/flare_extension_popup_anchor.patch`) lets `ExtensionPopup` take that rectangle as its anchor when
it was recorded less than 5 seconds before the popup shows.

In the page bar, pinned actions are buttons and the rest are in a menu behind one button; a popup hangs from the
button that opened it.

## 0005-flare-native-splits

Exports a versioned native join operation for two existing Chrome-style pages in Flare's tabbed window.
It validates browser identity, window and Profile ownership, split membership, pin/group compatibility and direction.
Right, left, top and bottom refer to physical screen positions, including horizontal RTL layout.
The operation retains both existing WebContents; it does not create, reload or transfer pages.
The app resolves the optional export through `NativeSplitBridge`, and reports unsupported engines explicitly.

Validation: patches 0001–0005 applied to a clean CEF `8ea0c73` checkout. The bridge compiled in the stock
156.0.26 app build. Producer syntax passed against the older generated Chromium headers; full compilation against
the new revision and live join/identity checks remain pending. Chromium's native split still supports two panes.
Nested four-pane layouts and saved split restoration remain unfinished.

## Flare's side

[`../../App/Host/ViewsHost.mm`](../../App/Host/ViewsHost.mm), behind the same switch, `--flare-tabbed-views`. Each window (first window and
profile windows) is a `CefWindow` with a horizontal box layout: a 240-point `CefPanel` that only reserves room,
then a Chrome-style `CefBrowserView` whose delegate returns `CEF_CTT_NONE`. The native shell embeds Flare's SwiftUI
sidebar in that window's content view, over the panel, instead of attaching a side panel. Hiding the sidebar hides
the panel and the window keeps its frame. Selecting a page needs no new code: Flare focuses the page's browser, and
CEF selects that tab in the window's Browser.

The window looks like Flare.app's: no title bar (CEF `IsFrameless` with the standard window buttons, centred on the
sidebar's top row), the Space's theme (its own, or the one it inherits, as in Flare.app) around a page card inset 10
points with 6-point corners, and Flare's page bar on the card (back, forward, reload or stop, the address, Page Tools).
The SwiftUI view covering the window sits in the window's frame view, above Chromium's content view: views placed
inside Chromium's content view were hidden by its page layer. The page shows through a hole in that view, which
also passes clicks in the hole to the page. Typed addresses are resolved by Flare's `AddressResolver` with the
user's search engine and site searches.

Checks, `node Tools/smoke.mjs --native --views-only` (16 checks; stock CEF and the patched build) and,
on the patched build only, `--patched-cef` (31 in all): a page opened from Flare's sidebar stays a tab in Flare's
window; selecting either page shows it; closing the first page keeps the window and shows the remaining page; the
command bar opens addresses here and in new tabs; an extension's new tab joins the window; Chrome's split view lays
out in it; the fixture extension's page bar button opens its popup, which talks to its worker and hangs below the
button; DevTools opens. The button press goes through Flare's SwiftUI button action (a test hook), not a real
mouse click. On stock CEF the page is still forced to a popup, so further tabs open in Chrome's own windows.

The patched build is not an official build, so DCHECKs are on. They found one Flare bug: the profile request
contexts were kept past `CefShutdown` (`DCHECK failed: all_.empty()` in `browser_context.cc`); Flare now releases
them in `FlareNativeShutdown`. The build also sets `disable_fieldtrial_testing_config=true`, as CEF's official
builds do; without it Chromium tries separate "Aperitif" helper apps that Flare's bundle does not contain.

Building Flare against it: `CEF_ROOT=<the non-minimal binary_distrib folder> FLARE_BUILD_DIR=build/app-patched
./build.sh chromium`, and `FLARE_BUILD_DIR=build/app-patched node Tools/smoke.mjs …` to test it.
Build notes from the first run: Chromium's checkout needs `git-lfs`; Xcode 27 needs its Metal toolchain
(`xcodebuild -downloadComponent MetalToolchain`); with `--no-chromium-history`, CEF's script does not re-sync
dependencies after a failed first sync (run `gclient sync --nohooks --no-history` and `gclient runhooks` in
`chromium/`). The build folder came to 44 GB.

Not checked: Picture in Picture from extra tabs, and an extension calling `chrome.action.openPopup` itself in
Flare's window.

## Selected series and nested split integration

`series.json` is the ordered build input. Patch files outside that list do not enter a build.
Use `python3 Tools/apply-cef-patches.py --list` to inspect the selection.

Patches 0006 and 0007 add a validated nested layout tree, recursive Views layout,
TabStripModel membership and a versioned native bridge. The runtime API requires both
Flare tabbed Views and `--flare-nested-split-prototype`. Normal Chromium split commands keep
their two-page limit. Flare owns saved layout identity; CEF browser IDs remain session-only.
Patch 0008 supplies explicit Web Store installation through Chromium's permission flow.

On November 8, the eight-patch series applied cleanly to an isolated locked CEF checkout.
Six affected Chromium/CEF objects compiled with the target's generated build flags.
The isolated lifecycle harness passed 77 prune, binding and wire checks. These checks do
not establish a linked four-pane browser, pointer behavior or saved-layout restoration.
The incremental framework build is underway; runtime acceptance remains required.

Run both engine model suites against the patched source with:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  Tools/test-nested-layout.sh /path/to/chromium/src
```

This builds with AddressSanitizer and UndefinedBehaviorSanitizer. The November 8 run
passed 12,808 model/geometry checks and 77 lifecycle/wire checks. Artifacts remain in
the printed temporary directory. Browser runtime acceptance is a separate check.

The first linked nested-layout run exposed binary-only Chromium accessibility
and toolbar consumers. Patch 0007 now gives nested groups a generic toolbar
state and ordered pane labels. Chrome's binary swap/duplicate controls do not
operate on Flare trees. Flare keeps these trees out of Chrome's binary restore
records, which cannot preserve their saved identities. Nested divider dragging
and weight persistence remain unfinished.

The native runtime suite accepts the experimental switch with:

```sh
FLARE_BUILD_DIR=build/app-patched node Tools/smoke.mjs \
  --native --views-only --patched-cef --nested-splits
```

The November 8 packaged preview passed 67 runtime checks with this command.
Coverage includes three/four live panes, retained documents, branch collapse,
unloaded source creation, three-pane restart restoration and Separate keeping
pages. The default mode passed 46 checks. Physical pointer dragging, nested
resize, RTL placement and moving panes between native groups remain unverified
or unfinished. These results do not establish full feature coverage.

## 0010-flare-extension-commands

Adds `libcef/browser/chrome/flare_extension_commands.cc`, plain `extern "C"` exports like 0004 (no C API change; use `dlsym`, free with `flare_extension_free`): `char* flare_extension_commands(int browser)` (JSON `[{id, extName, command, description, shortcut, active, global}]`, action commands included), `int flare_extension_command_set(int browser, const char* id, const char* command, const char* keystroke)` (empty keystroke clears; returns 0 for unknown extension/command, unparsable keystroke, or a keystroke already bound to another extension command, leaving both unchanged), `int flare_extension_command_run(int browser, const char* id, const char* command)` (dispatches `commands.onCommand` through `EventRouter` with activeTab granted, because Chrome's keybinding registry belongs to its browser window; returns 0 for `_execute_*` commands, which the app runs with `flare_extension_action_run`). Compiled and exercised inside the app: the extension-command suites call these exports through test hooks, and a shortcut was set with them and pressed with real keys. A real key press runs the command only through Flare's app-side key handler (`FlareNativeInstallExtensionKeys`), which calls `flare_extension_command_run`; the patch does not register the key itself, because Chrome's registry belongs to its browser window.

## 0011-flare-hide-split-mini-toolbar

Chrome's split view draws a `MultiContentsViewMiniToolbar` (favicon, domain, close) over each pane's bottom corner; Flare draws its own split controls. A Chromium patch in CEF's set (`patch/patches/flare_hide_split_mini_toolbar.patch`, last in `patch/patch.cfg`) makes `MultiContentsViewMiniToolbar::UpdateState`, the only place that shows it, keep the view invisible when `--flare-tabbed-views` is present. A non-visible Views view neither paints nor hit-tests, and every split state change (active pane, resize, swap) goes through `UpdateState`. No new switch: the app already passes `--flare-tabbed-views`.

## 0012-flare-first-document-background

Source-derived, not reproduced at runtime. CEF calls `ContentsWebView::SetBackgroundVisible(false)` for a Chrome-style `CefBrowserView`, and `ContentsWebView::UpdateBackgroundColor` then forces `RenderWidgetHostView::SetBackgroundColor(SK_ColorTRANSPARENT)`. That function also re-runs on theme change, letterboxing, `RenderViewReady` and `SetWebContents`, so re-applying CEF's colour once after `SetBackgroundVisible(false)` (the CEF-only option) would not hold; the override can win again for the same view. The patch (`patch/patches/flare_first_document_background.patch`, last in `patch/patch.cfg`) makes `UpdateBackgroundColor` return before touching the host view while `background_visible_` is false, except for transparent Document PiP, which still needs transparent. Normal Chrome windows never set it false (the only other path is that PiP case), so they are unchanged. The layer colour is still set. No switch. Proven in a real window (fresh launch and restored session both white; a `color-scheme: dark` page still dark); the app's former `RepaintFirstDocument` reload was removed.

## 0013-flare-split-no-notch

Seen in the app in real-window testing (split panes without the notch). After 0011 hides the split mini toolbar, `ContentsContainerOutline::OnPaint` (`chrome/browser/ui/views/frame/contents_container_outline.cc`) still passed `mini_toolbar_->size()` to `GetPath` whenever the pane was not active-and-highlighted, so each pane's outline kept the rounded cut-out at the bottom-right corner. The patch (`patch/patches/flare_split_no_notch.patch`, last in `patch/patch.cfg`) uses the mini toolbar size only while the toolbar is visible, the same rule `ContentsCaptureBorderView` already applies. Stock Chrome never hides it while the outline shows, so normal windows are unchanged. The contents view clip uses plain rounded corners and was not changed. No switch.

## Engine APIs, patches 0014–0018 (compiled only, not run)

All five add plain `extern "C"` exports found with `dlsym` (no CEF header; free JSON results with `flare_extension_free`; call on the browser-process UI thread). Source-checked with `Tools/apply-cef-patches.py`; the incremental `autoninja -C out/Release_GN_arm64 cef` build linked and `nm -gU` lists every symbol below. No function was called: no Flare launch, no app test. Behaviour statements are source-derived. Adopt the resulting distribution with `CEF_ROOT=<CEF build dir>/distributions/<distribution>/cef_binary_<version>_macosarm64` and `FLARE_CEF_PATCHES` listing 0001–0018.

### 0014-flare-http-cache-clear-origin

`libcef/browser/chrome/flare_http_cache.cc`.
`int flare_http_cache_clear_origin(int browser_id, const char* url, int whole_site, void (*done)(void* context, int success), void* context)`.
Sends `NetworkContext::ClearHttpCache(null, null, ClearDataFilter{DELETE_MATCHES, origins=[origin] | domains=[registrable domain]})` on the default storage partition of the browser's Profile. The filter matches the cache entry's resource URL, in every top-frame partition. `whole_site` 0 = that origin only, nonzero = the registrable domain with all subdomains (host as is for IPs and internal names). Returns 1 when sent (then `done` runs once on the UI thread; `success` 0 if the network service disconnected first), 0 without calling `done` for an unknown browser or a non-http(s) URL. App side: call it from the per-site "clear cache" action with the page's URL; keep the whole-profile DevTools clear for the all-sites button.

### 0015-flare-extension-open-popup-anchor

`libcef/browser/chrome/flare_extension_popup.cc` plus Chromium patch `patch/patches/flare_extension_open_popup.patch` (`extension_action_api.cc`).
`int flare_extension_popup_anchor_set(int browser_id, int x, int y, int width, int height)`: registers the screen rectangle (top-left origin, DIP, same as `flare_extension_action_run`) for the browser's window; width or height <= 0 clears it. Returns 1 when the window was found, 0 otherwise or without `--flare-tabbed-views`.
Effect: `OpenPopupInBrowser` (used by `chrome.action.openPopup` and `chrome.browserAction.openPopup`) no longer fails with "Browser window has no toolbar." for a window with a registered anchor, and the popup is placed at it through patch 0004's `ExtensionPopup::SetFlareAnchorRect`. Without a registered anchor Chrome's error is unchanged. The anchor is keyed by window address and stays until replaced or cleared: re-send it when the button moves, clear it when the window closes. Guesses: that the popup anchors correctly to a hidden toolbar button view once the check is skipped (the toolbar-button path of 0004 does, so likely), and that `IsActive()` holds when an extension calls it.

### 0016-flare-minimum-font-size-override

`libcef/browser/chrome/flare_minimum_font.{cc,h}`, hook in `ChromeContentBrowserClientCef::OverrideWebPreferences`.
`int flare_browser_minimum_font_size_set(int browser_id, int px)` (0 clears, clamped to 72; stores the value on the WebContents, applies it last in `OverrideWebPreferences` and calls `NotifyPreferencesChanged()`; returns 1 when the browser exists) and `int flare_browser_minimum_font_size(int browser_id)` (browser-side `WebPreferences.minimum_font_size` last sent to the page, -1 for an unknown browser).
Cause of the ignored `CefBrowserSettings.minimum_font_size`: not found. Reading the source, `SetCefPrefs` copies it into `WebPreferences` after Chrome's profile pref, `InitializeBrowser` recomputes the preferences once the browser is attached, Blink's `ApplyWebPreferences` and `GetComputedSizeFromSpecifiedSize` honour it, and no clamp exists. So this patch is a belt-and-braces override plus a readback, not a confirmed fix. App side: call `flare_browser_minimum_font_size_set` from `OnAfterCreated` (before navigating the hidden page) and compare `flare_browser_minimum_font_size` with the requested value; if the readback is right and the page still ignores it, the loss is renderer-side or in the test page, and the readback says so.

### 0017-flare-document-start-scripts-all-frames

`libcef/browser/chrome/flare_frame_scripts.cc`.
`int flare_add_document_start_script_for_all_frames(int browser_id, const char* script, const char* world_name)` returns a script id > 0 (0 for an unknown browser, empty script, or no free world); `int flare_remove_document_start_script(int browser_id, int id)`.
A `WebContentsObserver` on the page runs each script with `RenderFrameHost::ExecuteJavaScriptInIsolatedWorld` from `DidFinishNavigation` for every committed, cross-document, non-error navigation to an http, https or file URL, in the main frame and in same-site and cross-site subframes (out-of-process frames included, since the browser sees all of them; no `Target.setAutoAttach`). **This is not a document-start guarantee**: it runs right after the commit, so inline scripts at the top of the document may already have run. `ReadyToCommitNavigation` is earlier but its frame still holds the initial empty document, which the commit replaces, so a script sent there would be lost. A true document-start hook for every process needs a renderer-side `RenderFrameObserver` plus a browser-to-renderer script channel (not done). Limits: isolated worlds only (browser-side injection cannot use the main world); six named worlds per process (ids 6-11, the range content allows minus Chrome's own 2-5); frames that already exist are not touched; `world_name` null or empty means "flare". App side: keep the DevTools `addScriptToEvaluateOnNewDocument` for the main frame (a real document-start) and use this only for frames the main-frame hook cannot reach; make Site Style scripts idempotent since both may run.

### 0018-flare-resumable-downloads-after-restart

`libcef/browser/chrome/flare_downloads.cc` plus a hunk in `libcef/browser/download_manager_delegate_impl.cc`.
Why it did not work: Chrome's `DownloadHistory` does restore interrupted downloads from the Profile history at launch, but `CefDownloadManagerDelegateImpl::OnDownloadCreated` cancels every item without a `CefBrowser`, which discards the partial file and resumption data. The hunk now keeps an item that is `INTERRUPTED`, has a current path, was not cancelled by the user and `CanResume()`. Everything else is cancelled as before.
Exports: `char* flare_download_resumable(int browser_id)` (JSON `[{guid,id,url,path,targetPath,mime,state,paused,canResume,received,total,reason,startTime}]` of interrupted or paused resumable downloads of that Profile's manager; `guid` is stable across restarts); `char* flare_download_status(int browser_id, const char* guid)` (one object or `null`; poll it for progress, because restored items have no browser and `CefDownloadHandler::OnDownloadUpdated` is not called for them); `int flare_download_resume(int browser_id, const char* guid)` (1 when `Resume(true)` was requested). App side: after relaunch, once a browser of the Profile exists, poll `flare_download_resumable` for a few seconds (history loads asynchronously); show the entries as "Interrupted, Resume" and call `flare_download_resume`; keep Retry for entries it does not return. Guesses: that downloads running or paused at quit are written to history before shutdown (Chrome does this, but Flare's immediate-quit path is untested); that `Resume` works for a restored item without a WebContents (Chrome's downloads page does it); that this holds for the Profile of each Flare profile window. Status: feasible, implemented, compiled, not exercised.

## Engine APIs, patches 0019–0020

Built with the incremental `autoninja -C out/Release_GN_arm64 cef`; `Tools/apply-cef-patches.py` verifies the 0001–0020 series. Engine testing found two engine bugs at runtime (a fatal `AssertBlockingAllowed` in `flare_download_resume_info`; document-start scripts that ran in no frame). The follow-up fix edited 0019 and 0020 in place (they were not released) and ran both fixes in the app. Adopt the resulting distribution with `CEF_ROOT=<CEF build dir>/distributions/<distribution>/cef_binary_<version>_macosarm64`; `FLARE_CEF_PATCHES` lists 0001–0020. Distributions built before these fixes carry both bugs.

### 0019-flare-download-resume-keeps-target-and-partial

`libcef/browser/download_manager_delegate_impl.cc` (`DetermineDownloadTarget`) and `libcef/browser/chrome/flare_downloads.cc`.

Cause of "completed in the real Downloads folder" (read from source): every resume re-runs target determination (`DownloadItemImpl::Start` -> `DetermineDownloadTarget`, `download_item_impl.cc`). A resumed item has no `CefBrowser` (resumption deliberately avoids the WebContents), so `CefDownloadManagerDelegateImpl::DetermineDownloadTarget` returned false and Chrome's `DownloadTargetDeterminer` took over. In `DoGenerateTargetPath` (`download_target_determiner.cc`) the saved target is reused only when `HasPromptedForPath()`, i.e. the item's disposition is `TARGET_DISPOSITION_PROMPT`; an app path chosen through `OnBeforeDownload(..., show_dialog=false)` is `OVERWRITE`, so the else-branch rebuilds `download_prefs_->DownloadPath()` (the default Downloads folder) plus a generated name and renames the partial file there. The patch answers that case itself: a no-browser item with an interrupt reason, a saved target path, not transient and not dangerous keeps its saved `target_path`, `target_disposition`, danger and insecure status, and continues in its existing intermediate file (the saved current path when it is in the target's directory, otherwise the target path, which is what CEF's own `OnBeforeDownload` path uses).

Cause of "restarted from byte 0": not confirmed; the source offers one likely mechanism and two others. `DownloadItemImpl::GetResumeMode` (`download_item_impl.cc`) requires `HasStrongValidators()` (ETag or Last-Modified) unless `kAllowDownloadResumptionWithoutStrongValidators` is enabled, which it is not on desktop (`download_features.cc`). Without a validator the mode is a restart: `ResumeInterruptedDownload` zeroes `received_bytes`, clears the validators, hash and slices and re-requests from offset 0 over the same file path (it logs `Download full path should be empty before resumption`), so the partial file is overwritten. Other ways to restart: the partial file is gone (a clean quit goes through `DownloadManagerImpl::Shutdown` -> `Cancel(false)` -> `USER_SHUTDOWN`, which deletes the partial file and clears the current path, so only a crash or kill leaves a resumable partial), or the file is shorter than the history's `received_bytes` (`FILE_TOO_SHORT`, restart). A server that answers the range request with 200 also restarts (`SERVER_NO_RANGE`). Which of these happened in the app is a guess until `flare_download_resume_info` is read for that download. Progress after a true continuation starts at the saved `received_bytes` because the item keeps its restored byte count.

Exports (not 0018's; free the strings with `flare_extension_free`). Bug found in testing (seen): `flare_download_resume_info` stat-ed the partial file on the browser UI thread (`base::PathExists`/`GetFileInfo`), which aborts the process with `base::AssertBlockingAllowed` (blocking is disallowed on the UI thread). Fix: the file is examined on a `base::ThreadPool` `MayBlock` task and the answer is delivered back on the UI thread.
- `void flare_download_resume_info_async(int browser_id, const char* guid, void (*done)(void* ctx, char* json), void* ctx)`: calls `done(ctx, json)` exactly once, on the UI thread (also for an unknown browser: the text `null`). The item's facts (state, paths, byte counts, validators, resumability) are copied on the UI thread, the stat runs on the worker, and the reason is derived on the UI thread from the copy, so a download that disappeared in between is harmless. `json` is malloc'ed (free with `flare_extension_free`): `{target_path, path, received_bytes, total_bytes, file_bytes, can_resume, reason_if_not}`. `file_bytes` is the partial file's size on disk (-1 absent); `can_resume` is true only for a real byte-range continuation (resumable state, partial file at least `received_bytes` long, an ETag or Last-Modified validator); otherwise `reason_if_not` is one of `unknown_download`, `not_interrupted`, `not_resumable:<interrupt reason>`, `no_target_path`, `no_partial_file`, `partial_file_missing`, `partial_file_too_short`, `nothing_received`, `no_validators`. When `can_resume` is false the app keeps Retry: `flare_download_resume` would still return 1 for a `no_validators` item but restart from byte 0.
- `char* flare_download_resume_info(int browser_id, const char* guid)` (kept so nothing that linked it breaks): the same JSON without any file I/O, so it cannot abort: `file_bytes` is -2 ("not checked") and `can_resume` is never true (an item that would otherwise qualify gets `reason_if_not` `file_not_checked`). `null` for an unknown browser. The app does not call it.
Enabling `--enable-features=AllowDownloadResumptionWithoutStrongValidators` (command line, app side) would make Chromium continue after validating the tail of the file instead; guess, untested on desktop. Remaining risk: if another file already occupies the saved target path, completion overwrites it, as in CEF's normal download path.

Seen in a later test (raw `Flare`, temp data root and temp download folder, local server with Range support): SIGKILL at 8.65 MB of 16 MB, relaunch in default mode (no test-only switch): the engine answered `can_resume=true, file_bytes=8650752, received_bytes=6094848`, the layout offered "Interrupted — Resume", Resume sent `Range: bytes=6094848-` with `If-Range` "docstart-v1", the download finished at 16777216 bytes in the temp folder, SHA-256 matches, the process stayed alive. Relaunch with another test folder: Retry, `target_outside_download_folder`, nothing written there. A server without validators: Retry, `no_validators`. A clean quit: the partial file is gone, Retry. No `AssertBlockingAllowed` anywhere.

### 0020-flare-document-start-scripts-renderer

`libcef/browser/chrome/flare_frame_scripts.{cc,h}`, `cef.mojom` (`BrowserManager.GetDocumentStartScripts`, `[Sync]`), `browser_manager.{h,cc}`, `libcef/renderer/render_manager.{h,cc}` (`CefRenderManager::RunDocumentStartScripts`), `libcef/renderer/chrome/chrome_content_renderer_client_cef.{h,cc}` (`RunScriptsAtDocumentStart`). Replaces 0017's browser-side injection; the 0017 exports keep their signatures: `int flare_add_document_start_script_for_all_frames(int browser_id, const char* script, const char* world_name)` and `int flare_remove_document_start_script(int browser_id, int id)`.

Mechanism: registrations live in the browser process (a lock-guarded store keyed by browser id, dropped with the WebContents). In every renderer process that hosts a frame of the browser (cross-site subframes included), Blink's HTML parser calls `ContentRendererClient::RunScriptsAtDocumentStart` as soon as it inserted the `<html>` element (`HTMLHtmlElement::InsertedByParser` -> `FrameLoader::RunScriptsAtDocumentElementAvailable`): the document element exists, no other node and no script of the document does, and running JavaScript is allowed. `ChromeContentRendererClientCef` overrides it (Chrome-style is the only renderer client in this CEF; the observer is created for every frame in `RenderFrameCreated`), runs `CefRenderManager::RunDocumentStartScripts` first and then the base class (which may invalidate the frame). For a document whose URL is http, https or file it finds the browser through `GetBrowserForMainFrame(frame->Top())`, asks the browser process for that browser's scripts with one synchronous Mojo call (served on the IO thread) and runs each with `WebLocalFrame::ExecuteScriptInIsolatedWorld`.

Root cause of "ran in no frame" (first version), found later with logging and confirmed (seen): the first version ran the scripts from `CefRenderFrameObserver::DidCreateDocumentElement`. That notification is dispatched inside a `ScriptForbiddenScope` (`FrameLoader::DispatchDocumentElementAvailable`; the header says it "may not ... execute JavaScript code"), where, as far as the effect shows (guess at the mechanism: observed with the old hook, the engine-only route and no DevTools route: no attribute, no network hit, no console error), the isolated-world script does not run, although everything before it worked: the observer was called in the main frame, the same-site frame and the cross-site frame's process (stderr: `DidCreateDocumentElement url=...`), the Mojo call arrived and found the browser id (`browser 1 has 2 scripts`), the world was accepted (world 6) and `ExecuteScriptInIsolatedWorld` was called. `RunScriptsAtDocumentStart` is the hook that exists for this (it is what extension `document_start` scripts use). The browser-id lookup, the world name and the observer creation for Chrome-style browsers were not the problem. Moving the call fixed it: marker attribute set by the engine script was seen by the page's first inline script (readyState `loading`) in the main frame, a same-site iframe and a cross-site iframe (localhost vs 127.0.0.1), once per frame, and the pages finished loading.

Not guaranteed or not done: isolated worlds only (no main world), six named worlds, documents that already exist are not touched, about:blank/srcdoc/blob/data subframes and error pages are skipped (scheme filter), bfcache restores reuse the earlier run, and the lookup trusts the browser id a renderer sends (the same trust as `GetNewBrowserInfo`; scripts are the app's own Site Style code). Source-derived: `RunScriptsAtDocumentStart` is called once per parser-inserted document element; its header says it may be called more than once for a document, so a script should be idempotent (Flare's Site Style scripts are). Cost: one synchronous Mojo round trip per document in a CEF browser, unmeasured. Debugging: with the environment variable `FLARE_DOCSTART_DEBUG` set (the helper processes inherit it) registrations, requests and runs are logged to stderr as `Flare docstart: ...`.

DevTools `Page.addScriptToEvaluateOnNewDocument` note (app side, seen): it does fire on a fresh navigation in the main frame and in same-site frames (no error was logged for the cross-site frame, so it probably did not reach it; not verified), but it runs before the document element exists, so a script that writes `document.documentElement.setAttribute(...)` throws `Cannot read properties of null` there; the earlier harness result "did not fire" was a marker problem, not a missing route. In the docstart app the throw came after the shared performance mark was set, which made the engine route skip the document; the app now sets the mark only after the Site Style script finished.

## Stock Chrome windows (0022–0023)

After a relaunch a full stock Chrome window (tab strip, omnibox,
profile and menu buttons) opened beside Flare's window. Cause, read from source and the profile's
the saved window identity file: Flare's own window session reopens extra
windows with Chrome's `IDC_NEW_WINDOW` (`RestoreAdditionalWindows`, `NativeShell.mm`), and File ▸ New Window (⌘N) sends
the same command. Chrome's `chrome::NewWindow` -> `NewEmptyWindow` -> `OpenEmptyWindow` creates a `TYPE_NORMAL`
Browser that is not a Views window, i.e. a stock Chrome window, which then registered with Flare and loaded its saved
page. Shell fix: `OnChromeCommand` answers `IDC_NEW_WINDOW` with `FlareNativeNewWindow` (a Flare Views window in the source
page's profile) in Flare's own window mode. The two patches below make sure no other path shows such a window.

Paths that create a Chrome window outside Flare's Views windows (CEF 156.0.26 source): CEF bypasses
`StartupBrowserCreator` (no startup restore, no crash bubble; `SessionCrashedBubble` is only shown from there and on
ChromeOS) and Chrome's `AppController` (no Dock reopen window, no AppController session restore; Flare's NSWindows have
no `restorationClass`, so macOS state restoration recreates nothing). Still live: `SessionService::WindowOpened` and
`NewEmptyWindow` -> `RestoreIfNecessary` (restores when the startup pref is "continue where you left off", which a
field trial can make the default via `kSetDefaultToContinueSession`, or after `--restore-last-session`/a restart);
`IDC_NEW_WINDOW`; navigations with a `NEW_WINDOW` disposition that Flare does not take (Flare takes user-gesture ones for
Peek), `OFF_THE_RECORD` ("Open link in incognito window", Chrome's own incognito Profile), extension
`chrome.windows.create({type: "normal"})`, tab restore of a closed window, Move Tab to New Window, and a navigation
for a Profile with no window. Popups (`TYPE_POPUP`, window.open with features, extension popup windows), DevTools,
picture-in-picture and app windows are other Browser types and are left as they were.

### 0022-flare-no-chrome-session-restore

Chromium patch `patch/patches/flare_no_session_restore.patch`. With `--flare-tabbed-views`:
`SessionService::ShouldRestore` returns false (no restore from the first window, New Window, a restart, a crash or the
startup pref) and `SessionServiceBase::ShouldTrackBrowser` returns false, so Chrome's session files record no windows
(the service itself stays, because `SessionDataService`'s clear-on-exit cleanup starts from it). Flare keeps its own
window session. Tab restore (⌘⇧T) is a different service and is unchanged.

### 0023-flare-adopt-stray-browser-windows

`libcef/browser/chrome/chrome_browser_delegate.{h,cc}`, `browser_delegate.h`, Chromium patch
`patch/patches/flare_hold_stray_window.patch` (`BrowserView::Show`, `ShowInactive`, `Activate`, `Minimize`). With
`--flare-tabbed-views`, a `TYPE_NORMAL` Browser that is not Views-hosted (a "stray" window) is never shown: the BrowserView
calls `cef::BrowserDelegate::FlareHoldsWindow`, which returns true and posts `AdoptFlareStray`. A new tab of a stray window
gets no CEF host there (`SetAsDelegate`), so Flare's client never sees the stray window. `AdoptFlareStray` finds the
Profile's most recently active Flare Views window and moves every tab into it with `chrome::MoveTabsToExistingWindow`; each
tab gets its CEF host from that window's delegate as it is inserted (as Flare's later tabs do, patch 0001), so Flare sees
it in its own window and shows it in the sidebar; the emptied stray Browser closes itself. A tab that already had a
host (moved out of a Flare window) moves back. When no Flare window of that Profile exists (Chrome's own incognito Profile),
the stray window keeps its pages and is shown, but without Chrome's tab strip, toolbar, location bar and bookmark bar:
`SupportsWindowFeature` now hides them for every normal Browser under the switch, not only Views-hosted ones.
Log lines: `Flare: moving N tab(s) of a Chrome window into Flare's window`, `Flare: no Flare window for a Chrome window's
Profile`. Compiled; not run in a window yet.

## Split panes (0024)

### 0024-flare-thin-split

Chromium patch `patch/patches/flare_thin_split.patch`. Flare's page card already sits 5 pt inside the window with a 10 pt
radius, so Chromium's split margins doubled it: an 8 px inset around the panes, 4 px padding inside each pane's outline
and a 16 px divider (4 px handle, 6 px each side). Split panes now fill the card: `kSplitViewContentInset` 0,
`kSplitViewContentPadding` 0, a 2 px divider (`kHandleResizeAxisSize` 2, `kHandleResizeAxisPadding` 0), the outline's
corner radius 10 to match the card (content corners 9 inside its 1 px stroke), and the focused pane's outline 1 px
instead of 3, so the two panes differ by colour, not weight.

Files added by these patches use the CEF/Chromium BSD-style license; the texts are in `Chromium/licenses/`.
