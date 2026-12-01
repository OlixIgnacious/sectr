cask "sectr" do
  version "1.0.0"
  sha256 "5ed6250a1a38226abd30aed3cbf237081f3c4d627bd0657da94a7493e57c6209"

  url "https://github.com/OlixIgnacious/sectr/releases/download/v#{version}/Sectr-macOS-v#{version}.zip"
  name "Sectr"
  desc "Fast native APFS disk analyzer, growth tracker, and menu bar utility"
  homepage "https://github.com/OlixIgnacious/sectr"

  depends_on macos: ">= :sequoia"

  app "Sectr.app"

  zap trash: [
    "~/Library/Application Support/Sectr",
    "~/Library/Preferences/com.sectr.app.plist",
  ]
end
