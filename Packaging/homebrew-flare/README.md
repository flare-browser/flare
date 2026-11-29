# Homebrew tap for Flare

```sh
brew tap flare-browser/flare
brew trust flare-browser/flare   # newer Homebrew asks to trust taps that aren't its own
brew install --cask flare-browser/flare/flare
```

This folder is the content of the `flare-browser/homebrew-flare` repository. Homebrew finds a tap by that name,
so copy `Casks/` there and push it.

`app/scripts/package-flare.mjs` rewrites `version` and `sha256` in `Casks/flare.rb` every time it packages a build.
Push the tap after uploading the release ZIP, never before: the cask's checksum must match it.

Homebrew's main cask list doesn't take apps that aren't notarized, which is why this is a separate tap.
