cask "ai-hub-bar" do
  version "0.18.1"
  sha256 "1ff12c3d7060c624eb9dfb93bc7eb69105047ec91a7f01ec105a1c419920b836"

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
