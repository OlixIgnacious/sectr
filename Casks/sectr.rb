cask "sectr" do
  version "1.0.0"
  sha256 :no_check

  url "https://github.com/OlixIgnacious/sectr/releases/download/v#{version}/Sectr-macOS-v#{version}.zip"
  name "Sectr"
  desc "Fast native APFS disk analyzer, growth tracker, and menu bar utility"
  homepage "https://github.com/OlixIgnacious/sectr"

  auto_updates true
  depends_on macos: ">= :sequoia"

  app "Sectr.app"

  zap trash: [
    "~/Library/Application Support/Sectr",
    "~/Library/Preferences/com.sectr.app.plist",
  ]
end
