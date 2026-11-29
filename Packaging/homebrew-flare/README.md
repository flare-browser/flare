# Homebrew tap for Flare

The Homebrew cask for [Flare](https://github.com/flare-browser/flare), a browser for the Mac.

```sh
brew trust flare-browser/flare && brew install --cask flare-browser/flare/flare
```

Homebrew refuses to load a third-party tap until you trust it, which is what `brew trust` does; `brew install`
then adds the tap itself, so there's no separate `brew tap`. Flare needs an Apple silicon Mac running macOS 13 or later.

## Updates

Flare updates itself from **Flare ▸ Check for Updates…**, so the cask sets `auto_updates true` and
`brew upgrade` skips it. To have Homebrew reinstall the latest version anyway:

```sh
brew upgrade --cask --greedy flare-browser/flare/flare
```

## Why a separate tap

Homebrew's main cask repository only accepts notarized apps. Flare is ad-hoc signed and not notarized yet. The
cask checks the download against its SHA-256 and then clears the quarantine flag so macOS doesn't block the first
launch.

## Uninstall

```sh
brew uninstall --cask flare-browser/flare/flare
brew uninstall --zap --cask flare-browser/flare/flare   # also deletes profiles, history and settings
```

## For maintainers

`scripts/package-flare.mjs` in [flare-browser.github.io](https://github.com/flare-browser/flare-browser.github.io)
rewrites the cask's `version` and `sha256` in `Packaging/homebrew-flare/` of the flare repository each time it
packages a release. Copy `Casks/flare.rb` from there to this repository. Upload the ZIP to the GitHub release
first and push this tap after, because the cask's checksum has to match the uploaded file.

Problems with the app itself go to [flare's issues](https://github.com/flare-browser/flare/issues). Open an issue
here only for problems with the cask.
