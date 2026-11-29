# Preparing a Flare source release

Use a current Apple toolchain with a macOS 15.4 or newer SDK.
The app deployment target remains macOS 13; feature availability varies by system version.
The GitHub verification workflow runs on the macOS 26 runner with its newest Xcode.

1. Run `Tools/test-core.sh` and `Tools/test-app.sh` after all source changes are complete.
2. Build the shell with `Tools/build-app.sh` and run the windowed smoke suite for affected workflows.
3. Perform visible-window acceptance for changed interactions.
4. Update the README, data documentation, known limitations, and third-party notices.
5. Run `./Tools/source-release.sh`, then `./Tools/check-release.sh`.
6. Review the archive and its checksum before publishing it from the project repository.

`Tools/engine-watch.mjs` (run daily by `.github/workflows/engine-watch.yml`) opens an `engine-update` issue when a newer stable Chromium is available, with a table from `Tools/engine-patch-check.py` of which engine patches still apply. See `docs/ENGINE.md`. Run `Tools/backup-profile.sh` before trying a new engine build.

The package excludes built apps, runtime data, extension packages, local development files, and credentials.
It includes MIT licensing, notices, source, tests, tools, documentation, and CI configuration.
The CI workflow validates contributions and produces a source artifact; it does not publish a release or upload browsing data.
Hosted CI has not run merely because its workflow exists locally.

## App distribution

The default build is ad-hoc signed for local development. It is not a notarized production release.
A distributable app needs a maintainer-controlled Developer ID identity, hardened runtime and entitlement review,
notarization, notarization-ticket validation, and clean-Mac acceptance.
Flare ▸ Check for Updates (`Sources/Core/SoftwareUpdate.swift`, `App/Services/SoftwareUpdater.swift`) reads the website's
`downloads/release.json`. It installs a release only when the manifest's Ed25519 signature verifies against the public
key built into the app, the ZIP matches the signed SHA-256, and the app inside passes `codesign --verify --deep --strict`
with Flare's bundle identifier. The old bundle is restored if the copy fails. There is no rollback to an older version.

No signing credentials, hosted service, or release endpoint is configured in this source distribution.
Keep signing keys and service credentials outside the source tree.

### Public preview release (no Developer ID)

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and `App/mac/app.plist.in`.
2. Run the tests, build with `Tools/build-app.sh`, then
   `python3 Tools/package-app.py --source <build>/Release/Flare.app --destination build/Flare.app`.
3. In the website repository (`flare-browser/flare-browser.github.io`, checked out beside this one as `../flare-website`):
   `npm run package:flare`. It zips this repository's `build/Flare.app` to
   `release/Flare-<version>-macOS-arm64.zip`, writes the signed `public/downloads/release.json` (key:
   `~/.config/flare/update-signing-key.pem`, never committed) and updates the Homebrew cask here.
4. Create the GitHub release `v<version>` on `flare-browser/flare` and upload the ZIP and its `.sha256`.
5. Push the website (it publishes https://flare-browser.github.io/ and the update feed), then push `Packaging/homebrew-flare` to `flare-browser/homebrew-flare`.
6. On a second macOS account: run the curl line, install with Homebrew, try the browser download with Open Anyway,
   and run Check for Updates from the previous version.

Back up the update signing key. If it is lost, installed copies can't verify new releases and people must reinstall
once with the curl line or Homebrew.

### Private ZIP releases

Upload the Apple Silicon ZIP and its matching SHA-256 file to the release. Keep the ZIP name
`Flare-<version>-macOS-arm64.zip` so `Tools/install-release.sh v<version>` can select it.
Test the published ZIP by passing a new writable directory to the installer. Check the written app
and the first-launch guidance on a clean Mac before announcing the release.

A standard public Homebrew cask needs a publicly downloadable artifact. Homebrew applies quarantine
to casks, so a tap would still need the same first-launch guidance for an ad-hoc signed build.
See [Homebrew’s security documentation](https://docs.brew.sh/Supply-Chain-Security).

### Developer ID packaging

Notarisation tooling for the Chromium shell does not exist yet. The earlier WebKit app's
`notarize-app.sh` is archived outside this tree. Signing and notarising a CEF bundle (framework, helpers
and hardened-runtime entitlements) needs its own review before any binary release.

### Crash reports

The build writes dSYMs for Flare and `libFlareLayout.dylib` to `build/app/symbols`. Keep them for every
release, next to the release archive (for example copy them to `build/releases/symbols-<version>/`).
The engine framework is symbolicated from the unstripped CEF download, so keep that too.

Symbolicate a user's `.ips` crash report with:

    Tools/symbolize-crash.py CRASH.ips --symbols build/releases/symbols-<version> --cef-root <cef dir>

Without `--symbols` it searches `build/app/symbols` and `build/releases/symbols-*`.
