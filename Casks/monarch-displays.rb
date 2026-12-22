cask "monarch-displays" do
  version "0.1.0"
  sha256 "86be3cefefc529e2e03a889a8a75766c7d322b590137862a8b9b2698e46ec90b"

  url "https://github.com/pankaj1980patel/monarch/releases/download/v#{version}/MonarchDisplays-#{version}.zip"
  name "Monarch Displays"
  desc "Brightness slider for every display, with Auto Brightness that follows the Mac"
  homepage "https://github.com/pankaj1980patel/monarch"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sequoia"

  app "Monarch Displays.app"

  uninstall quit: "dev.monarch.Displays"

  zap trash: [
    "~/Library/Logs/Monarch Displays",
    "~/Library/Preferences/dev.monarch.Displays.plist",
  ]

  caveats <<~EOS
    Monarch Displays isn't notarized yet. If macOS refuses to open it, run:
      xattr -dr com.apple.quarantine "#{appdir}/Monarch Displays.app"

    If Monarch is installed and running, Monarch Displays stays out of the way and Monarch's brightness controls are used.
  EOS
end
