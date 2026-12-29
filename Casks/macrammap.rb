cask "macrammap" do
  version "1.5.0"
  sha256 "5bcac2969fdc41198abddda9e01dd0b578928cf98611929af30ac57df29c45ac"

  url "https://github.com/DevK4z/MacRAMMap/releases/download/v#{version}/MacRAMMap-#{version}-universal.dmg"
  name "MacRAMMap"
  desc "RAM monitor with per-app history, leak detection and a command-line tool"
  homepage "https://github.com/DevK4z/MacRAMMap"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "MacRAMMap.app"
  binary "#{appdir}/MacRAMMap.app/Contents/Helpers/macrammap"

  uninstall quit: "com.macrammap.app"

  zap delete: "/private/etc/sudoers.d/macrammap-*",
      trash:  [
        "~/Library/Application Support/com.macrammap.app",
        "~/Library/Preferences/com.macrammap.app.plist",
      ]

  caveats <<~EOS
    MacRAMMap is not notarized by Apple, so macOS blocks it the first time.
    Allow it in System Settings > Privacy & Security, or run:
      xattr -dr com.apple.quarantine "#{appdir}/MacRAMMap.app"
  EOS
end
