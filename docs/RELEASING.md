# Preparing a Flare source release

Use a current Apple toolchain with a macOS 15.4 or newer SDK.
The app deployment target remains macOS 13; feature availability varies by system version.
The GitHub verification workflow selects Xcode 16.4 on the macOS 15 runner.

1. Run `Tools/test-core.sh` and `Tools/test-chromium-layout.sh` after all source changes are complete.
2. Build the shell with `Tools/build-chromium.sh` and run the windowed smoke suite for affected workflows.
3. Perform visible-window acceptance for changed interactions.
4. Update the README, data documentation, known limitations, and third-party notices.
5. Run `./Tools/source-release.sh`, then `./Tools/check-release.sh`.
6. Review the archive and its checksum before publishing it from the project repository.

The package excludes built apps, runtime data, extension packages, local development files, and credentials.
It includes MIT licensing, notices, source, tests, tools, documentation, and CI configuration.
The CI workflow validates contributions and produces a source artifact; it does not publish a release or upload browsing data.
Hosted CI has not run merely because its workflow exists locally.

## App distribution

The default build is ad-hoc signed for local development. It is not a notarized production release.
A distributable app needs a maintainer-controlled Developer ID identity, hardened runtime and entitlement review,
notarization, notarization-ticket validation, and clean-Mac acceptance.
Automatic updates additionally need a selected update transport, authenticated release metadata, rollback behavior,
and ownership of engine and security updates. A download link or SHA-256 file is not an authenticated updater.

No signing credentials, hosted service, or release endpoint is configured in this source distribution.
Keep signing keys and service credentials outside the source tree.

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
