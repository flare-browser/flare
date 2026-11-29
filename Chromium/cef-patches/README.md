# Flare's CEF patches

Flare runs on a CEF build with the patches in this folder applied. The pinned CEF and Chromium versions are in
[`../cef.lock.json`](../cef.lock.json). [`series.json`](series.json) lists the patches in the order they are applied
and is the source of truth: a patch file not listed there is not part of a build. Run
`python3 Tools/apply-cef-patches.py --list` to see the series.

Most patches only take effect when the app passes `--flare-tabbed-views`; without it CEF behaves as upstream.
New engine functions are plain `extern "C"` exports in the CEF framework. Flare looks them up with `dlsym`, so an
app built against stock CEF still runs and the features that depend on them are unavailable. JSON strings these
functions return are freed with `flare_extension_free`. Call them on the browser process UI thread.

Files added by these patches use the CEF/Chromium BSD-style license; the texts are in `../licenses/`.

## Building

```sh
FLARE_CEF_BUILD_DIR=$HOME/flare-cef-build Tools/build-patched-cef.sh
```

The script reads the CEF revision and Chromium branch from the lock, checks out CEF and Chromium into
`FLARE_CEF_BUILD_DIR` (outside the Flare folder), applies the series with `Tools/apply-cef-patches.py`, and builds an
arm64 Release distribution. It needs full Xcode, `git-lfs` and about 90 GB of free disk space. On a rerun it verifies
an already patched checkout and never resets modified files.

Build Flare against the result:

```sh
CEF_ROOT=<distribution printed by the script> FLARE_BUILD_DIR=<new build folder> Tools/build-app.sh
```

The distribution carries a `FLARE_CEF_PATCHES` file. When `Tools/build-app.sh` finds it, the app opens its own single
window by default.

## Upgrading CEF

1. Pick an upstream stable standard distribution for macOS arm64. Download it, check its size and SHA-1 against the
   CEF index, compute its SHA-256, and update `../cef.lock.json`.
2. Apply every patch in `series.json` in order to a clean CEF checkout at the new revision, then run CEF's
   `tools/patcher.py` against the matching Chromium tree. Refresh any patch that no longer applies.
3. Build with `Tools/build-patched-cef.sh` into a new, empty `FLARE_CEF_BUILD_DIR`. Do not reuse the previous
   version's checkout.
4. Build Flare against the new distribution in its own `FLARE_BUILD_DIR`, then run `Tools/test-core.sh` and the
   native smoke checks (`node Tools/smoke.mjs --native --views-only --patched-cef`). Keep the previous app build
   until the new one passes.

## Patches

### 0001-flare-tabbed-views

What it changes: Chrome-style browsers hosted in a CEF Views window stay `TYPE_NORMAL` instead of being forced to
`TYPE_POPUP`, Chrome's tab strip, toolbar, location bar and bookmark bar are hidden through
`ChromeBrowserDelegate::SupportsWindowFeature`, and only the first tab is bound to the window's `CefBrowserView`.

Why: Flare draws its own window chrome around real Chrome tabs. A popup Browser has no tab strip, so new tabs,
extension tabs and split views would otherwise leave for a separate Chrome window.

### 0002-flare-toolbar-display-mode

What it changes: with `--flare-tabbed-views`, normal Browsers keep the normal toolbar display mode
(`flare_toolbar_display_mode.patch`). The toolbar itself stays hidden.

Why: with the tab strip off, Chrome switches the toolbar to its "location" mode, but the tabbed layout of a
`TYPE_NORMAL` Browser requires the normal toolbar background and fails a `CHECK` without it.

### 0003-flare-keep-active-tab-view

What it changes: `CefBrowserViewImpl::WebContentsDestroyed` clears the window's web view only while it still shows
the closing page.

Why: closing the first tab, which owns the window's `CefBrowserView`, otherwise left the next tab blank.

### 0004-flare-extension-actions

What it changes: adds `flare_extension_actions` (the toolbar model's actions for a page's window, with icons),
`flare_extension_action_run` and `flare_extension_free`, and lets `ExtensionPopup` anchor to a screen rectangle that
Flare records just before running an action (`flare_extension_popup_anchor.patch`).

Why: Chrome anchors extension popups to its toolbar, which Flare hides. Flare draws the action buttons itself and the
popup hangs from Flare's button.

### 0005-flare-native-splits

What it changes: exports a versioned operation that joins two existing pages of a Flare window into Chrome's native
split view. It checks browser identity, window and Profile ownership, split membership, pin and group state, and the
requested side (in physical screen terms, including right-to-left layouts).

Why: Flare's split commands reuse both existing WebContents; nothing is created, reloaded or moved between processes.

### 0006-flare-nested-layout

What it changes: adds a validated layout tree for more than two panes and a recursive Views layout for it
(`flare_nested_layout.patch`), active only with `--flare-tabbed-views` and `--flare-nested-split-prototype`.

Why: Chromium's split view holds exactly two panes; Flare's splits can nest.

### 0007-flare-nested-live-splits

What it changes: wires the nested tree into `TabStripModel` membership and exports a versioned bridge
(`flare_split_layout_version`, `flare_split_apply_layout_v2`, `flare_split_inspect_layout_v2`,
`flare_split_clear_layout_v2`, `flare_split_observe_resize_v2`). Nested groups get a generic toolbar state and ordered
pane labels for accessibility.

Why: lets Flare create, inspect, resize and dissolve nested splits of live pages. Flare owns the saved layout
identity and keeps these trees out of Chrome's two-pane session records.

### 0008-flare-webstore-install

What it changes: adds `flare_webstore_install`, which installs the item on the current Chrome Web Store detail page
through Chromium's normal metadata fetch and permission dialog, using the real page as the requestor.

Why: CEF cancels downloads that have no `CefBrowser`, which broke `WebstoreInstallWithPrompt`'s placeholder
WebContents. Flare calls it only from a user action.

### 0009-flare-focus-selected-tab

What it changes: focusing a Chrome-style browser first selects its tab, then focuses its contents.

Why: Chrome-style Views resolves the active contents view when focusing, so focus and `OnGotFocus` went to the
previously active tab.

### 0010-flare-extension-commands

What it changes: adds `flare_extension_commands` (JSON list of every extension command and its shortcut),
`flare_extension_command_set` and `flare_extension_command_run`, which dispatches `commands.onCommand` with activeTab
granted.

Why: Chrome's keybinding registry belongs to its own browser window. Flare shows and edits shortcuts in its settings
and handles the key presses itself.

### 0011-flare-hide-split-mini-toolbar

What it changes: `MultiContentsViewMiniToolbar::UpdateState` keeps the split mini toolbar hidden under
`--flare-tabbed-views`.

Why: Flare draws its own split controls; Chrome's favicon, domain and close overlay would sit on top of them.

### 0012-flare-first-document-background

What it changes: `ContentsWebView::UpdateBackgroundColor` no longer forces the render widget's background to
transparent while `background_visible_` is false, except for transparent Document Picture-in-Picture.

Why: CEF hides the background of Chrome-style browser views, and Chrome then forced the page's own background to
transparent, so the first document of a page lost its default white background.

### 0013-flare-split-no-notch

What it changes: `ContentsContainerOutline::OnPaint` leaves room for the mini toolbar only while that toolbar is
visible.

Why: after 0011 hides it, each split pane's outline still had a cut-out at its bottom-right corner.

### 0014-flare-http-cache-clear-origin

What it changes: adds `flare_http_cache_clear_origin`, which clears the HTTP cache for one origin, or a whole
registrable domain, in the browser's Profile, across all top-frame partitions.

Why: backs the per-site "Clear cache" action. Clearing the whole profile's cache is still done for all sites.

### 0015-flare-extension-open-popup-anchor

What it changes: adds `flare_extension_popup_anchor_set`, which registers a screen rectangle for a window, and lets
`chrome.action.openPopup` open at that rectangle (`flare_extension_open_popup.patch`).

Why: without a toolbar, Chrome rejects `openPopup` with "Browser window has no toolbar". Flare keeps the rectangle
of its action button registered.

### 0016-flare-minimum-font-size-override

What it changes: adds `flare_browser_minimum_font_size_set` and `flare_browser_minimum_font_size`. The value is
stored on the WebContents and applied last in `OverrideWebPreferences`.

Why: Flare's minimum font size setting must apply per page and be readable back, independent of Chrome's profile
preference.

### 0017-flare-document-start-scripts-all-frames

What it changes: adds `flare_add_document_start_script_for_all_frames` and `flare_remove_document_start_script`,
which register scripts for a browser in a named isolated world.

Why: Flare's Site Styles need to run in every frame, including cross-site frames that DevTools' main-frame hook
does not reach. 0020 replaces how the scripts are run; the exports stay.

### 0018-flare-resumable-downloads-after-restart

What it changes: CEF's download delegate keeps interrupted, resumable downloads that Chrome restores from history
instead of cancelling them, and adds `flare_download_resumable`, `flare_download_status` and `flare_download_resume`.

Why: CEF cancelled every download without a `CefBrowser`, discarding the partial file. Flare offers "Resume" for
downloads interrupted by a quit or crash.

### 0019-flare-download-resume-keeps-target-and-partial

What it changes: a resumed download without a browser keeps its saved target path and continues in its existing
partial file. Adds `flare_download_resume_info_async`, which reports whether a true byte-range continuation is
possible and, if not, why.

Why: Chrome's target determination moved resumed downloads to the default Downloads folder. When the server sends no
validator, Chromium restarts from byte 0, and Flare shows "Retry" instead of "Resume".

### 0020-flare-document-start-scripts-renderer

What it changes: registered scripts now run in the renderer from `ContentRendererClient::RunScriptsAtDocumentStart`,
fetched from the browser process with one synchronous Mojo call per document. Set `FLARE_DOCSTART_DEBUG` to log
registrations and runs to stderr.

Why: running after commit from the browser process (0017) was too late for a page's first inline script. This is the
hook extension `document_start` scripts use, and it reaches every frame in every process.

### 0021-flare-webauthn-opaque-origin

What it changes: `AuthenticatorCommonImpl::GetWebAuthnRequestProxyIfActive` returns early for an opaque caller origin
(`flare_webauthn_opaque_origin.patch`).

Why: a page with an opaque origin asking whether a platform authenticator is available (IsUVPAA) must get an answer
instead of aborting the browser process.

### 0022-flare-no-chrome-session-restore

What it changes: with `--flare-tabbed-views`, `SessionService::ShouldRestore` and
`SessionServiceBase::ShouldTrackBrowser` return false (`flare_no_session_restore.patch`). Tab restore (⌘⇧T) is
unchanged.

Why: Flare restores its own windows. Chrome's session restore could reopen a stock Chrome window next to Flare's.

### 0023-flare-adopt-stray-browser-windows

What it changes: a normal Browser that is not hosted in a Flare window is never shown
(`flare_hold_stray_window.patch`); its tabs move into the Profile's most recently active Flare window. If that Profile
has no Flare window, the window is shown without Chrome's tab strip, toolbar, location bar and bookmark bar.

Why: paths such as `chrome.windows.create`, Move Tab to New Window and incognito links create stock Chrome windows.

### 0024-flare-thin-split

What it changes: split panes fill the page card: no content inset or padding, a 2 px divider, outline corners that
match the card, and a 1 px focus outline (`flare_thin_split.patch`).

Why: Chromium's split margins doubled the inset Flare's page card already has.

## 0025-flare-find-scrolls-to-match

A fix for CEF 158 itself, not a Flare feature. Chromium 158 added `scroll_to_match` to
`FindTabHelper::StartFinding`, before `run_synchronously_for_testing`. `CefBrowserHostBase::Find` still passes five
arguments, so its `/*run_synchronously_for_testing=*/false` landed in `scroll_to_match`: Find counted and highlighted
matches but never scrolled to them. The patch passes `scroll_to_match` explicitly. Found by the smoke suite's
"⌘G moves to the second match and the page scrolls to it" (scrollY stayed 0). Drop it once CEF passes the argument.

