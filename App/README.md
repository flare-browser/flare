# Flare app

This is the macOS browser app: a Swift, AppKit and Objective-C++ layer over
[CEF](https://bitbucket.org/chromiumembedded/cef) (Chromium Embedded Framework). It lives in `App/` and
builds from the scripts in `Tools/`. The engine patch series is in [Chromium/cef-patches](../Chromium/cef-patches/README.md).

The app is a preview. It is signed with an ad-hoc signature, is not notarized, and has not been checked for
sandbox enforcement or production readiness. Passkeys, device sync, automatic credential filling and full Chrome
extension compatibility are not implemented.

## Build

Requirements: Apple Silicon, the macOS SDK and Command Line Tools, CMake 3.21 or newer, Python 3 and ripgrep.
The scripts do not install or upgrade these tools. Set `CMAKE` to a CMake executable that is not on `PATH`.

### Stock CEF

```sh
./Tools/fetch-chromium.sh
export CEF_ROOT="$PWD/build/dependencies/cef_binary_156.0.26+g8ea0c73+chromium-156.0.8078.88_macosarm64"
./Tools/build-app.sh
```

The fetch script checks the archive size and SHA-256 against [cef.lock.json](../Chromium/cef.lock.json) before
extracting. You can instead set `CEF_ROOT` to an existing distribution of the locked version.

Stock CEF keeps Chrome's own toolbar and tab strip, which own extension popups and native browser commands.
Flare's sidebar is attached beside the content. Flare's single-window layout needs the patched engine.

### Patched CEF

The patched engine gives Flare its own single window, no split-view footer chips, a white first document paint
and the engine exports from patches 0014 to 0020. Build the patched distribution with
`Tools/build-patched-cef.sh`, then point the shell at the distribution it produces:

```sh
CEF_ROOT="<CEF build dir>/distributions/<distribution>/cef_binary_<version>_macosarm64" \
FLARE_BUILD_DIR="$PWD/build/chromium-apis" Tools/build-app.sh
```

The shell finds each patched export with `dlsym` and keeps its earlier behavior when an export is missing, so the
older distributions (patches 0001-0018 or 0001-0013) still build. Stock
CEF has none of the exports. Patch details are in [cef-patches/README.md](../Chromium/cef-patches/README.md).

The build bundles sandbox-enabled helpers and signs the app ad hoc. No existing browser binary or proprietary
source is used.

## Run

```sh
build/app/Release/Flare.app/Contents/MacOS/Flare --flare-data-root=/tmp/flare-development --flare-url=https://example.com
```

`--flare-data-root=PATH` selects the data directory. A development build needs one; only the packaged app
(`FlareUseDefaultProfile`) opens `~/Library/Application Support/FlareChromiumPreview/` by default, and on that profile it
refuses `--remote-debugging-port`, `--remote-debugging-pipe` and `--load-extension`. The directory must be empty on first use. The app writes an ownership marker, uses its own Chromium profile and
refuses a nonempty directory it does not own. It never reads or changes other browser profiles, and cookies and
sign-ins do not transfer from other browsers.

Switches:

| Switch | Effect |
| --- | --- |
| `--flare-url=URL` | Open this address instead of restoring the previous selection |
| `--flare-native-sidebar` | Use the native sidebar host (stock CEF) |
| `--flare-no-tabbed-views` | Use the Chrome-window layout instead of Flare's own window (patched CEF) |
| `--flare-no-nested-splits` | Turn off the nested split model |
| `--flare-no-search-suggestions` | Do not request search suggestions |
| `--flare-test-controls` | Enable test-only hooks used by the runtime checks |

With the patched engine, Flare opens its own window by default: no title bar, the Space's theme, Flare's sidebar
and page bar, and the command bar for the address, ⌘L and ⌘T. New tabs open the command bar; there is no start
page. Reader Mode is disabled.

## Tests

```sh
./Tools/test-core.sh              # Sources/Core, Sources/Models and Tests; headless
./Tools/test-app.sh   # shell layout bridge and Tests/App; headless, no Chromium
```

Both suites create no windows and touch no user profile. `Tools/smoke.mjs` drives a built app (Node.js
22 or newer) with a temporary profile and a mock Keychain; run it with `--native`, `--menu-quit` and the
suite flags described in its header. Real-extension runs need `./Tools/fetch-extension-fixtures.sh`, which
downloads a vendor extension separately and never bundles it.

## Architecture

```
Sources/Core      domain rules and documents (no UI, no engine-facing state)
Sources/Models    observable models over Core
Sources/UI        shared SwiftUI components (motion, sidebar rows, find bar, theme)
App/Host          Objective-C++ CEF glue: Main.mm, NativeShell.mm and its helpers
App/Bridge        the Swift layout owner (LayoutBridge) and the C headers between it and Host
App/<area>        SwiftUI and AppKit UI by area: Sidebar, TopStrip, Library, Settings, Panels, Boosts, Spaces, Pages
App/Services      engine-facing Swift services: downloads, find, media, notifications, translation, updates
Chromium/         CEF lock file and patch series
```

- **`Sources/Core`** holds the document models and pure rules: `BrowserModel`, `SharedBrowserDocument`,
  `SessionStore`, `Boosts`, `Powerups`, `Assistant`, `PeekRules` and others. `Sources/Models` holds the
  observable models built on them. Both are compiled by `Tools/test-core.sh`.
- **`Host/Main.mm`** is the CEF application and client. It creates browsers, implements the CEF handlers
  (downloads, permissions, find, context menus, keyboard) and the application menu, and parses the switches.
- **`NativeShell.mm`** is the native window layer. It builds each window, hosts the SwiftUI views in AppKit,
  binds each live CEF browser to a stable Flare record UUID, and loads the layout library with a C call.
  `ViewsHost.mm`, `Peek.mm`, `QuickWindow.mm`, `PanelFind.mm`, `BeforeUnload.mm`, `NativeSplitBridge.mm` and
  `NestedSplitBridge.mm` are its helpers; `EngineExports.mm` resolves the patched engine exports.
- **`LayoutBridge.swift`** is the layout owner, built as `libFlareLayout.dylib` from the files in
  [layout-sources.json](layout-sources.json). Its C interface (`LayoutBridge.h`) has `FlareLayoutCreate` and
  `FlareLayoutExecute`: the shell sends a UTF-8 JSON request (at most 1 MiB) that names an operation and a
  window UUID, and gets a JSON response, or `{"ok":false,"error":{"code","message"}}`. No CEF or Swift types
  cross the boundary. Connections for one data directory share one owner. State is saved under
  `<data dir>/FlareLayout/`: `browser-document.json` for shared layout and `windows/<window UUID>/` for each
  window's selection. A failed shared save keeps the previous document in memory; an unreadable document blocks
  edits and keeps its original bytes. Private windows never register shared selections.
- **`SidebarView.swift` and `TopStripView.swift`** are SwiftUI views hosted in AppKit views over the window. The
  sidebar renders a snapshot of the current Space and reports typed actions through one native callback
  (`SidebarBridge.h`, `TopStripBridge.h`). The top strip reads the same snapshot through its own model. Other
  Spaces contribute names and marks only.

Typical flow: a click in `SidebarView` calls the native callback; `NativeShell.mm` forwards it to
`FlareLayoutExecute`; the owner updates and saves the document; the shell then selects, creates or navigates the
matching CEF browser through `engine.mm`.

## Features

Each paragraph names where the code lives.

**Splits.** Tabs can be shown side by side in a nested split tree with a draggable divider and saved weights.
Nested splits are the default in Flare's own window. Rules are in `Sources/Core/SplitDocument.swift`,
`SplitPlacement.swift` and `SplitExpansion.swift`; the native views are `NestedSplitBridge.mm` and
`NativeSplitBridge.mm`; the model is `Sources/Models/SplitModel.swift`.

**Spaces and windows.** Spaces hold pinned pages, favorites and ordinary tabs, with a theme each, and can be
swiped between. Several normal windows share the saved records but keep their own selection; private windows
share nothing. Closed tabs go to an archive and Reopen Closed Tab restores the original record. Idle pages can
be unloaded and are shown as placeholders until selected. Code: `Sources/Core/BrowserModel*.swift`,
`Windows.swift`, `App/Services/WindowsPlan.swift`, `TabUnloading.swift`, `WorkspaceAppearance.swift`.

**Library.** A window over the content area with sections for Media, Downloads, Spaces, Site Styles and Archived
Tabs. Code: `LibraryPanel.swift` and the `Library*Page.swift` files.

**Site Styles.** Per-site CSS, with optional JavaScript, kept in `FlareLayout/boosts.json`. A Site Style can be written,
edited, switched on or off, deleted or imported from a `.flareboost` file. CSS is applied when a matching page
finishes loading; JavaScript runs at document start in every frame when the patched engine exports are present
(patches 0017 and 0020). Code: `Sources/Core/Boosts.swift`, `BoostsPanel.swift`, `BoostVisualEditor.swift`,
`BoostDocumentStart.swift`.

**Peek.** A web link opened with Shift-click, or a pinned page's link that leaves its site, opens in a panel over
the window that shares the source page's cookies and sign-ins. Open as Tab moves it into a normal tab. The
decision is `Sources/Core/PeekRules.swift`; the panel is `Peek.mm`.

**Powerups.** Ask on Page, Link Summaries, Shift-Click Peek and Peek Links from Pinned Tabs, each switched on or
off in Tools. Ask on Page and Link Summaries are off by default and send text only to the provider you
configure, when a Powerup runs. Providers: local Ollama (loopback only, default `http://127.0.0.1:11434`), Groq,
OpenAI, OpenRouter, or any custom OpenAI-compatible `https` endpoint. The API key is stored in the macOS Keychain
and bound to its host. Code: `Sources/Core/Assistant.swift`, `Powerups.swift`, `LinkSummary.swift`,
`App/Panels/AssistantPanels.swift`. The page text is read with CEF's own text reader; no script runs in the page.

**Profiles.** A Space can use its own profile with separate cookies, sign-ins, cache and site storage. A window
belongs to one profile; selecting a Space of another profile shows it in a window of that profile. Per-profile
settings (download folder, search engine and suggestions) are in `App/Services/ChromiumProfileSettings.swift`,
`ProfileSettingsPanel.swift` and `Sources/Core/Profiles.swift`.

**Downloads.** CEF reports each download; `ChromiumDownloads.swift` keeps the ledger and asks the layout owner
for a destination plan using the shared `DownloadDestination` rules (a free name, never replacing a file,
fallback to the default folder). Tools has Download Location and Ask Where to Save Each File. With no Flare
choice set, Chrome's own destination applies. Panel: `DownloadsPanel.swift`.

**Extensions.** Flare uses Chromium's own extension manager (Tools, Manage Extensions) for unpacked and Store
extensions. Extensions need macOS 15.4 or later. Unpacked extensions stay in their folder; Flare does not
copy them. With the patched engine, Page Tools offers Install This Store Extension, which shows Chromium's
permission dialog, and extension actions appear as buttons in the page bar. Extension compatibility is partial.
Code: `ExtensionCommands.swift`, `WebStoreBridge.mm`, `Sources/Core/ExtensionCatalog.swift`.

**Find.** In Flare's window ⌘F opens Flare's find bar instead of Chrome's: ⏎ or ⌘G next, ⇧⏎ or ⇧⌘G previous,
⌘E uses the selection, Esc closes. Counts come from Chromium (`CefBrowserHost::Find`). The bar also appears in
Peek and Quick Window. Code: `ChromiumFind.swift`, `PanelFind.swift`, `Sources/UI/FindBar.swift`.

**Import.** File, Import from Another Browser reads bookmarks from HTML, Chromium Bookmarks JSON, and Safari plist, and adds them as Spaces; Export Bookmarks writes Netscape HTML with credentials removed.
Both are disabled in private windows. History, passwords, cookies and extensions are not imported. Imported
pages stay unloaded until selected. Code: `App/Services/BrowserTransfer.swift`, `Sources/Core/BrowserImport*.swift`,
`BrowserExport.swift`, `BookmarksHTML.swift`.

**Site permissions.** Page, Site Settings edits camera, microphone and notifications for the page's origin,
per profile; a private window keeps answers in memory. Unanswered requests show Flare's own sheet. Requests
that are unclear fail closed, and location and screen capture are always refused. Code:
`App/Services/SitePermissions.swift`, `SiteSettingsPanel.swift`, `Sources/Models/SitePreferencesModel.swift`.

## Limits

- Cookies, passwords and extension installs are not imported from other browsers.
- Physical drag, VoiceOver and animation smoothness have not been verified by automated runs.
- The extension popup anchor, automatic extension updates and Chrome Web Store installation across all
  extensions are unverified.
- Simulated or headless suites do not show behavior in a real user profile.
