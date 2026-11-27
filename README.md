# Flare

A native macOS browser with Spaces, pinned tabs, split views, and optional AI Powerups you connect to your own model or API key.
Flare's shell is Swift, AppKit and Objective-C++ on the Chromium Embedded Framework (CEF) with a small
patch series (`engine/`). This is an early, source-only preview: expect rough edges, and there is no binary release yet.

Flare's shared Swift lives in
`Sources/Core`, `Sources/Engine` and the shared part of `Sources/App`.

[License](LICENSE) · [Contributing](CONTRIBUTING.md) · [Testing](docs/TESTING.md) · [Roadmap](docs/ROADMAP.md) · [Shell notes](shell/README.md)

## Layout

| Directory | Contents |
|---|---|
| `engine/` | CEF patch series (`cef-patches/`), CEF and extension-fixture lock files, engine tests |
| `shell/` | Native Chromium shell: Swift and Objective-C++ host, panels, CMake project, shell tests |
| `Sources/` | Shared Swift: `Core` (domain rules), `Engine` (models and workflows), `App` (shared UI pieces) |
| `Tests/` | Core test suite |
| `Tools/` | Build, test, package and smoke scripts |
| `docs/` | Public documentation |

## Install

Flare requires an Apple Silicon Mac with macOS 13 or later. You need access to the GitHub repository to download a private release.

1. Download the macOS arm64 ZIP and its matching `.sha256` file from [Releases](https://github.com/flare-browser/flare/releases).
2. In the download directory, verify the ZIP with `shasum -a 256 -c Flare-1.0.0-macOS-arm64.zip.sha256`. Use the checksum filename for your release. Continue only if the ZIP reports `OK`.
3. Unzip it, move `Flare.app` to Applications, and try opening it.

Flare is ad-hoc signed and has not been notarized by Apple. If macOS blocks the app and you trust the release, go to **System Settings → Privacy & Security → Open Anyway**, then confirm. See [Apple’s instructions](https://support.apple.com/en-us/102445).

If you have [GitHub CLI](https://cli.github.com/) and have signed in to an account with release access, you can install from a Flare source checkout:

```sh
./Tools/install-release.sh v1.0.0
```

The script checks the ZIP against GitHub’s release digest and verifies the app bundle’s code signature. It leaves existing installations and macOS security settings untouched. Pass an existing writable directory as a second argument to install somewhere other than `/Applications`.

## Build

Use an Apple Silicon Mac with macOS 13 or later, Apple's Command Line Tools, CMake 3.21 or newer, Python 3 and ripgrep.
The scripts do not install or upgrade these tools. Building the patched engine takes hours and a lot of disk;
see [shell/README.md](shell/README.md#build) for the stock-CEF and patched-CEF builds.

```sh
./Tools/fetch-chromium.sh                 # stock CEF distribution into build/dependencies
CEF_ROOT=<CEF distribution> ./Tools/build-chromium.sh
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
- **Extensions:** compatible unpacked WebExtensions on macOS 15.4 or later, with permission review and separate Profile ownership.
  Chrome Web Store installation and full Chrome API compatibility remain unsupported.
- **Import:** supported bookmark and history data from Safari, Firefox, and Chromium-family browsers.
  Chrome and Brave offer named source Profiles; bookmark HTML/JSON/plist files can also be selected.
  Passwords, cookies, and extensions are not imported.
- **Saved forms:** manual login save/fill through macOS Keychain, plus Profile-owned contact addresses.
  Use File → Saved Logins or Saved Addresses on a loaded HTTPS page.
  Filling is explicit, does not submit, and supports only eligible top-level forms.

No Flare account or Flare-hosted service is required.
Device synchronization, full Chrome extension compatibility, passkeys, automatic credential filling, and production updates remain unfinished.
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

## Data and privacy

Flare stores its documents in `~/Library/Application Support/Flare/`.
Use `FLARE_DATA_DIR` for an isolated development profile:

```sh
FLARE_DATA_DIR=/tmp/flare-development "build/Flare.app/Contents/MacOS/FlareChromium"
```

Browsing, search, enabled suggestions, and linked-page previews can make network requests.
Powerups send text only to the model or provider you configured, and only when an enabled Powerup runs.
Flare does not download models or start a persistent model service.
System translation can ask to download languages.

Exports contain browsing data in plain text. They exclude cookies, passwords, and website storage.
[Data storage and migration](docs/DATA.md) describes preservation, limits, and ownership.

## Test

```sh
./Tools/test-core.sh                  # Sources/Core + Sources/Engine + Tests, headless
./Tools/test-chromium-layout.sh       # shell layout bridge and shell tests, headless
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
