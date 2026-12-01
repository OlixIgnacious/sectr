cask "sectr" do
  version "1.0.0"
  sha256 "6452e7ef406565d3be6464350e143428dc9e641c5abfe65ab8aa5e7d3a4a5cd0"

  url "https://github.com/OlixIgnacious/sectr/releases/download/v#{version}/Sectr-macOS-v#{version}.zip"
  name "Sectr"
  desc "Fast native APFS disk analyzer, growth tracker, and menu bar utility"
  homepage "https://github.com/OlixIgnacious/sectr"

  depends_on macos: ">= :sequoia"

  app "Sectr.app"

  zap trash: [
    "~/Library/Application Support/Sectr",
    "~/Library/Preferences/com.olixstudios.Sectr.plist",
  ]
end
