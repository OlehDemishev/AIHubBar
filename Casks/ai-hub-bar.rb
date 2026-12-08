cask "ai-hub-bar" do
  version "0.17.0"
  sha256 "7d4f7d727898f1013f2bd39f1c9e5a08abe59d677d663e5d455d068a3c695852"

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
