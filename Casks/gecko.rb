cask "gecko" do
  version "1.0.0"
  sha256 "0d2949eb26b2cb0b65591e8a99f33f750b220349193d027b70f855319f568fb6"

  url "https://github.com/zoulux/Gecko/releases/download/v#{version}/Gecko-v#{version}-macos-arm64.zip"
  name "Gecko"
  desc "Native Snipaste-style screenshot, pin, scrolling capture, recorder, OCR & translation tool"
  homepage "https://github.com/zoulux/Gecko"

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "Gecko.app"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/Gecko.app"],
                   sudo: false
  end

  zap trash: [
    "~/.gecko",
    "~/Library/Preferences/com.gecko.snipaste.plist",
  ]
end
