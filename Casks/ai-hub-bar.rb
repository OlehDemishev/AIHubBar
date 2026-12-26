cask "ai-hub-bar" do
  version "0.18.2"
  sha256 "83b96a24124b77104a97715c27c1bd0c76b7cf01195a4d186f372998a304e29f"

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
