# Homebrew Cask template for AISessionMonitor.
#
# Activation steps (owner, after the first Developer-ID signed and notarized DMG
# is hosted at a stable HTTPS URL):
# 1. Replace `version`, `sha256`, `url`, and `homepage` with the real release values.
# 2. If Sparkle auto-updates are added in v1.0+, add `auto_updates true`.
# 3. Publish in your own tap repository (`Casks/aisessionmonitor.rb`) or submit
#    a PR to `homebrew-cask` once the release meets Homebrew's notability criteria.

cask "aisessionmonitor" do
  version "0.1.0"
  sha256 "REPLACE_WITH_SHA256_OF_NOTARIZED_DMG"

  url "https://REPLACE_WITH_RELEASE_HOST/downloads/AISessionMonitor-#{version}.dmg"
  name "AISessionMonitor"
  desc "Privacy-first menu-bar monitor for local AI coding sessions"
  homepage "https://REPLACE_WITH_HOMEPAGE_DOMAIN/"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "AISessionMonitor.app"

  uninstall quit: "de.yannik.AISessionMonitor"

  zap trash: [
    "~/.config/ai-session-monitor",
    "~/Library/Application Support/AISessionMonitor",
    "~/Library/Preferences/de.yannik.AISessionMonitor.plist",
  ]

  caveats <<~EOS
    Before uninstalling AISessionMonitor, remove managed provider hooks and any
    stored provider API keys (Keychain service de.yannik.AISessionMonitor.accounts)
    inside the app under Einstellungen -> Datenschutz and Einstellungen -> Anbieter.
  EOS
end
