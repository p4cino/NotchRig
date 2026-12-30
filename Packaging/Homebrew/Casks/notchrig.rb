cask "notchrig" do
  arch arm: "arm64"

  version "0.1.0"
  # Updated automatically by Scripts/update_cask.py during stable releases.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/p4cino/NotchRig/releases/download/v#{version}/NotchRig-#{version}-#{arch}.dmg"
  name "NotchRig"
  desc "Open-source macOS notch utility rig with Live Activities and plugins"
  homepage "https://github.com/p4cino/NotchRig"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "NotchRig.app"

  zap trash: [
    "~/Library/Application Support/NotchRig",
    "~/Library/Application Support/dev.notchrig.NotchRig",
    "~/Library/Caches/NotchRig",
    "~/Library/Caches/dev.notchrig.NotchRig",
    "~/Library/HTTPStorages/dev.notchrig.NotchRig",
    "~/Library/Preferences/dev.notchrig.NotchRig.plist",
    "~/Library/Saved Application State/dev.notchrig.NotchRig.savedState",
  ]
end
