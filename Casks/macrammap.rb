cask "macrammap" do
  version "1.4.0"
  sha256 "6ff8dc702a293332fa276713e29efe0dd963363d3b1510c0f0114d0b6b702804"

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
