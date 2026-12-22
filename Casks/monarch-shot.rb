cask "monarch-shot" do
  version "0.1.0"
  sha256 "0f3d86e18bfbc41b64298d5ce5d75d945833f509b75aeaa84a26156225418d21"

  url "https://github.com/pankaj1980patel/monarch/releases/download/v#{version}/MonarchShot-#{version}.zip"
  name "Monarch Shot"
  desc "Screenshots with annotation, pinning, text selection and scrolling capture"
  homepage "https://github.com/pankaj1980patel/monarch"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sequoia"

  app "Monarch Shot.app"

  uninstall quit: "dev.monarch.Shot"

  # The OCR helper's files are shared with Monarch; it makes them again when needed.
  zap trash: [
    "~/Library/Application Support/Monarch OCR",
    "~/Library/Caches/dev.monarch.OCR",
    "~/Library/Caches/dev.monarch.Shot",
    "~/Library/Logs/Monarch OCR",
    "~/Library/Logs/Monarch Shot",
    "~/Library/Preferences/dev.monarch.Shot.plist",
  ]

  caveats <<~EOS
    Monarch Shot isn't notarized yet. If macOS refuses to open it, run:
      xattr -dr com.apple.quarantine "#{appdir}/Monarch Shot.app"

    Then allow it in System Settings → Privacy & Security → Screen & System Audio Recording.
    If Monarch is installed and running, Monarch Shot stays out of the way and Monarch takes the screenshots.
  EOS
end
