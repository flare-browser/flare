cask "flare" do
  version "1.0.0"
  sha256 "067d4d2246319c3752eb9927b3831d0a3eda21c633cede3f99544f0054d3fd7a"

  url "https://github.com/flare-browser/flare/releases/download/v#{version}/Flare-#{version}-macOS-arm64.zip",
      verified: "github.com/flare-browser/flare/"
  name "Flare"
  desc "Browser with Spaces, split view and Peek"
  homepage "https://flare-browser.github.io/flare/"

  livecheck do
    url "https://flare-browser.github.io/flare/downloads/release.json"
    strategy :json do |json|
      json["version"]
    end
  end

  # Flare ▸ Check for Updates installs signed releases itself.
  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "Flare.app"

  # The preview is ad-hoc signed, not notarized. Homebrew marks downloads as quarantined, which makes macOS refuse
  # the first launch; the checksum above has already been verified, so the flag is removed.
  postflight do
    system_command "/usr/bin/xattr",
                   args:         ["-dr", "com.apple.quarantine", "#{appdir}/Flare.app"],
                   must_succeed: false
  end

  zap trash: [
    "~/Library/Application Support/FlareChromiumPreview",
    "~/Library/Caches/FlareChromiumPreview",
    "~/Library/Preferences/local.flare.chromium-preview.plist",
    "~/Library/Saved Application State/local.flare.chromium-preview.savedState",
  ]
end
