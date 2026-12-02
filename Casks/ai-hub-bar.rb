cask "ai-hub-bar" do
  version "0.16.0"
  sha256 "cf6ad7c5683e170016237a5bd76fcb9f208046d9614771b5f52ba8703154e1c8"

  url "https://github.com/OlehDemishev/AIHubBar/releases/download/v#{version}/AIHubBar-#{version}.dmg"
  name "AI Hub Bar"
  desc "Menu bar panel for Claude Code limits, agent sessions and projects"
  homepage "https://github.com/OlehDemishev/AIHubBar"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: :sonoma

  app "AI Hub Bar.app"

  zap trash: [
    "~/Library/Application Support/AI Hub Bar",
    "~/Library/Application Support/ClaudePult",
    "~/Library/Logs/AI Hub Bar",
    "~/Library/Logs/ClaudePult",
    "~/Library/Preferences/com.demishev.aihubbar.plist",
    "~/Library/Preferences/com.demishev.claudepult.plist",
  ]
end
