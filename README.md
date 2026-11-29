# Flare

A native macOS browser with Spaces, pinned tabs, split views, and optional AI Powerups you connect to your own model or API key.
Flare is Swift, AppKit and Objective-C++ on the Chromium Embedded Framework (CEF) with a small
patch series (`Chromium/`).

[License](LICENSE) · [Contributing](CONTRIBUTING.md) · [Testing](docs/TESTING.md) · [Roadmap](docs/ROADMAP.md) · [App notes](App/README.md)

## Layout

| Directory | Contents |
|---|---|
| `App/` | The macOS app: CMake project, Objective-C++ host (`Host/`), the Swift layout bridge (`Bridge/`), and the UI by area (`Sidebar/`, `TopStrip/`, `Library/`, `Settings/`, `Panels/`, `Boosts/`, `Spaces/`, `Pages/`, `Services/`) |
| `Sources/` | Shared Swift: `Core` (domain rules and documents), `Models` (observable models and workflows), `UI` (shared SwiftUI pieces) |
| `Chromium/` | CEF patch series (`cef-patches/`), CEF and extension-fixture lock files, engine tests, licenses |
| `Tests/` | `Core` (headless domain suite, `Tools/test-core.sh`) and `App` (layout bridge and app suite, `Tools/test-app.sh`) |
| `Tools/` | Build, test, package and smoke scripts |
| `docs/` | Public documentation |

## Install

Flare requires an Apple Silicon Mac with macOS 13 or later. The easiest way, with no macOS warning:

```sh
curl -fsSL https://flare-browser.github.io/install.sh | sh
```

The script reads the website's `release.json` ([flare-browser.github.io](https://flare-browser.github.io/), source in
[flare-browser/flare-browser.github.io](https://github.com/flare-browser/flare-browser.github.io)), downloads the ZIP, checks its SHA-256 and the app's code signature,
copies `Flare.app` to Applications and opens it. Files fetched by curl aren't quarantined, so macOS doesn't block the
first launch. With Homebrew, one line (Homebrew asks you to trust a tap that isn't its own, and `brew install` adds the
tap itself): `brew trust flare-browser/flare && brew install --cask flare-browser/flare/flare`.

If you download the ZIP in a browser instead, macOS blocks the first launch because Flare is ad-hoc signed and not
notarized. Click **Done**, then go to **System Settings → Privacy & Security → Open Anyway**. See
[Apple’s instructions](https://support.apple.com/en-us/102445).

Later versions install from **Flare ▸ Check for Updates…**. Flare installs a release only if its Ed25519 signature
verifies against the key built into the app (`Sources/Core/SoftwareUpdate.swift`), the ZIP matches the signed
checksum, and the app inside passes `codesign --verify`. Checking contacts the website only when you choose it.

With the GitHub CLI installed you can also install a release from a source checkout:
`./Tools/install-release.sh v1.1.0`.

## Build

Use an Apple Silicon Mac with macOS 13 or later, Apple's Command Line Tools, CMake 3.21 or newer, Python 3 and ripgrep.
The scripts do not install or upgrade these tools. Building the patched engine takes hours and a lot of disk;
see [App/README.md](App/README.md#build) for the stock-CEF and patched-CEF builds.

```sh
./Tools/fetch-chromium.sh                 # stock CEF distribution into build/dependencies
CEF_ROOT=<CEF distribution> ./Tools/build-app.sh
```

The app is signed locally with an ad-hoc signature. It is not notarized.

## Features

- **Spaces:** separate tabs and Favorites, pinned folders, custom themes, symbols, and sidebar swipe navigation.
- **Split views:** drag a tab onto another tab's center to split them side by side. Row edges reorder tabs.
  Page edges choose the split direction. Up to four live panes can share a layout.
- **Windows and Profiles:** normal windows share saved Spaces, with independent selection and live pages.
  Named Profiles have separate website stores, history, and site settings on macOS 14 or later.
- **Library:** downloads, history, archived tabs, media, Spaces, and Site Styles.
- **Site Styles:** site-specific appearance changes, CSS, opt-in JavaScript, and an element picker.
- **Navigation:** command bar, search, find, live favicons, tab switcher, link Peek, and Quick Windows.
- **Powerups:** optional page questions, summaries, link previews, and tab tidying. Connect a local Ollama model
  or your own API key for Groq, OpenAI, OpenRouter, or any OpenAI-compatible https endpoint. Keys stay in the macOS Keychain.
- **Translation:** page translation and Restore Original on macOS 15 or later. Selection translation needs macOS 14.4 or later.
- **Local transfer:** Space files, browser-data export, checksums, and restore into a separate folder.
- **Extensions:** on macOS 15.4 or later, compatible unpacked WebExtensions and extensions from the Chrome Web Store:
  open the extension's store page, then Page Tools ▸ Install This Store Extension. Permission review and separate
  Profile ownership apply. Some Chrome APIs are missing, and automatic updates of store extensions are untested.
- **Import:** bookmarks from Safari, Firefox, and Chromium-family browsers.
  Chrome and Brave offer named source Profiles; bookmark HTML/JSON/plist files can also be selected.
  History, passwords, cookies, and extensions are not imported.
- **Saved forms:** manual login save/fill through macOS Keychain, plus Profile-owned contact addresses.
  Use File → Saved Logins or Saved Addresses on a loaded HTTPS page.
  Filling is explicit, does not submit, and supports only eligible top-level forms.

No Flare account or Flare-hosted service is required.
Device synchronization, full Chrome extension compatibility, passkeys, and automatic credential filling remain unfinished.
See [extensions and browser transfer](docs/BROWSER-COMPATIBILITY.md) and the [roadmap](docs/ROADMAP.md) for current limits.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌘T | Search or open a new tab |
| ⌘L | Open location in the current tab |
| ⌘W / ⇧⌘T | Close / reopen a tab |
| ⌃⇥ | Switch recent tabs |
| ⌘S | Toggle the sidebar |
| ⌘, | Open Settings |
| ⌥⌘N | Open Quick Window |
| ⌘Q | Quit immediately by default |

Settings provides editable menu shortcuts and a custom global Quick Window shortcut.

## Performance

On a MacBook Air (M3), Flare 1.1.0 shows its window 0.38 s after launch and uses 255 MB with one page open; Chrome 158 used
414 MB and Brave 212 MB. With ten sites open Flare used the most of the three (medians;
[method and every reading](docs/benchmarks/README.md)). Measure your own build with `swift Tools/bench.swift --app build/Flare.app`.

## Data and privacy

The packaged app keeps everything in `~/Library/Application Support/FlareChromiumPreview/` (the name dates from
the preview and is kept so existing profiles carry over). Use `--flare-data-root` for an isolated development profile:

```sh
"build/Flare.app/Contents/MacOS/Flare" --flare-data-root=/tmp/flare-development
```

Browsing, search, enabled suggestions, and linked-page previews can make network requests.
Powerups send text only to the model or provider you configured, and only when an enabled Powerup runs.
Flare does not download models or start a persistent model service.
System translation can ask to download languages.

Exports contain browsing data in plain text. They exclude cookies, passwords, and website storage.
[Data storage and migration](docs/DATA.md) describes preservation, limits, and ownership.

## Test

```sh
./Tools/test-core.sh                  # Sources/Core + Sources/Models + Tests, headless
./Tools/test-app.sh       # shell layout bridge and shell tests, headless
```

Tests use temporary data and loopback fixtures. They do not establish complete native or website compatibility.
See [testing and verification limits](docs/TESTING.md).

## Source release

```sh
./Tools/source-release.sh
```

This creates a source archive and checksum under `build/releases/`.
The archive includes code, tests, tools, public documentation, the license, and third-party notices.
It excludes built apps, local browsing data, and development logs.

## License

Flare's project-owned code is available under the [MIT License](LICENSE).
[Third-party notices](THIRD_PARTY_NOTICES.md) describe system dependencies and imported content.
Third-party names and trademarks belong to their respective owners.
