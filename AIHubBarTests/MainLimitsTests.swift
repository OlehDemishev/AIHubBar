import Foundation
import Testing
@testable import AIHubBar

/// «Лимиты» in the main window: which windows the banner on top tells about.
struct MainLimitsTests {
    private func line(_ service: String, _ title: String, _ percent: Double?) -> MainLimitLine {
        MainLimitLine(service: service, title: title, percent: percent, detail: nil, resetsAt: nil, runsOutAt: nil)
    }

    @Test func bannerShowsNearlyUsedWindowsFullestFirst() {
        let services = [
            MainLimitService(id: "claude", title: "Claude", lines: [line("claude", "Сессия", 16), line("claude", "Неделя", 99)], error: nil),
            MainLimitService(id: "codex", title: "Codex", lines: [line("codex", "5 часов", 100), line("codex", "Неделя", 89.9)], error: nil),
            MainLimitService(id: "openRouter", title: "OpenRouter", lines: [line("openRouter", "Баланс", nil)], error: nil),
        ]
        let warnings = MainLimits.warnings(services)
        #expect(warnings.map(\.service) == ["Codex", "Claude"])
        #expect(warnings.map(\.line.title) == ["5 часов", "Неделя"])
    }

    @Test func noBannerWhenAllIsCalm() {
        let services = [MainLimitService(id: "claude", title: "Claude", lines: [line("claude", "Сессия", 40)], error: nil)]
        #expect(MainLimits.warnings(services).isEmpty)
        #expect(MainLimits.warnAt == 90)
    }
}

/// This Mac's card in «Компьютеры»: agents' versions kept short.
@MainActor
struct ThisMacCardTests {
    @Test func shortVersions() {
        #expect(ThisMacCard.shortVersion("2.1.330 (Claude Code)") == "2.1.330")
        #expect(ThisMacCard.shortVersion("codex-cli 0.166.0-alpha.5.1") == "0.166.0")
        #expect(ThisMacCard.shortVersion("GitHub Copilot CLI 1.0.105.") == "1.0.105")
        #expect(ThisMacCard.shortVersion("unknown") == nil)
        #expect(ThisMacCard.shortVersion(nil) == nil)
    }
}
