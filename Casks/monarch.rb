cask "monarch" do
  version "0.1.0"
  sha256 "3e6f4048d98aa9eb87d792edaa21efd821605afdb6b7b996a693519110e9b093"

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

  # The OCR helper's files are shared with Monarch Shot; it makes them again when needed.
  zap trash: [
    "~/Library/Application Support/Monarch",
    "~/Library/Application Support/Monarch OCR",
    "~/Library/Caches/dev.monarch.Monarch",
    "~/Library/Caches/dev.monarch.OCR",
    "~/Library/Logs/Monarch",
    "~/Library/Logs/Monarch OCR",
  ]

  caveats <<~EOS
    Monarch isn't notarized yet. If macOS refuses to open it, run:
      xattr -dr com.apple.quarantine "#{appdir}/Monarch.app"

    Then allow Monarch in System Settings → Privacy & Security → Accessibility.
  EOS
end
