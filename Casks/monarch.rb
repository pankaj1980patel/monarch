cask "monarch" do
  version "0.1.0"
  sha256 "21a8bc61afe2593246297096a180ac9d58ec979fcc7b1ee66c2560e7fc1deebc"

  url "https://github.com/pankaj1980patel/monarch/releases/download/v#{version}/Monarch-#{version}.zip"
  name "Monarch"
  desc "Lightweight window manager with screenshots and display brightness"
  homepage "https://github.com/pankaj1980patel/monarch"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sequoia"

  app "Monarch.app"
  # `monarch <action>` in a terminal, Raycast, Alfred or Shortcuts (the app's own binary, run with a command).
  binary "#{appdir}/Monarch.app/Contents/MacOS/Monarch", target: "monarch"

  uninstall quit:      "dev.monarch.Monarch",
            launchctl: "dev.monarch.Monarch.agent"

  zap trash: "~/Library/Application Support/Monarch"

  caveats <<~EOS
    Monarch isn't notarized yet. If macOS refuses to open it, run:
      xattr -dr com.apple.quarantine "#{appdir}/Monarch.app"

    Then allow Monarch in System Settings → Privacy & Security → Accessibility.
  EOS
end
