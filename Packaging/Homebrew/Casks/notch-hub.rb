cask "notch-hub" do
  arch arm: "arm64"

  version "0.1.0"
  # Updated automatically by Scripts/update_cask.py during stable releases.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/p4cino/cmw-ai-apple/releases/download/v#{version}/NotchHub-#{version}-#{arch}.dmg"
  name "Notch Hub"
  desc "Open-source macOS notch hub with Live Activities and plugins"
  homepage "https://github.com/p4cino/cmw-ai-apple"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "NotchHub.app"

  zap trash: [
    "~/Library/Application Support/dev.notchhub.NotchHub",
    "~/Library/Caches/dev.notchhub.NotchHub",
    "~/Library/HTTPStorages/dev.notchhub.NotchHub",
    "~/Library/Preferences/dev.notchhub.NotchHub.plist",
    "~/Library/Saved Application State/dev.notchhub.NotchHub.savedState",
  ]
end
