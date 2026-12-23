cask "macrammap" do
  version "1.3.0"
  sha256 "eac90a8deaf088c030cd2d85ded50f33af15cc4af9e94fe46275f227ff08228c"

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

  zap trash: [
    "~/Library/Application Support/com.macrammap.app",
    "~/Library/Preferences/com.macrammap.app.plist",
  ]

  caveats <<~EOS
    MacRAMMap is not notarized by Apple, so macOS blocks it the first time.
    Allow it in System Settings > Privacy & Security, or run:
      xattr -dr com.apple.quarantine "#{appdir}/MacRAMMap.app"
  EOS
end
