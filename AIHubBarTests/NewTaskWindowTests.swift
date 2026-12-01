import Foundation
import Testing
@testable import AIHubBar

/// «Новая задача» (the Quick Prompt window by the 1.0 mock-up): the limit line shown before a task is sent.
@MainActor
struct NewTaskWindowTests {
    @Test func limitDetail() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let soon = QuickPromptLimit.Line(title: "Claude · сессия", percent: 63.6, resetsAt: now.addingTimeInterval(2 * 3600 + 46 * 60))
        let text = QuickPromptLimit.detail(soon, now: now)
        #expect(text.hasPrefix("64 % · "))
        #expect(text.contains("2"))
        // No reset known, or one already past: the percent alone.
        #expect(QuickPromptLimit.detail(.init(title: "x", percent: 4, resetsAt: nil), now: now) == "4 %")
        #expect(QuickPromptLimit.detail(.init(title: "x", percent: 4, resetsAt: now.addingTimeInterval(-60)), now: now) == "4 %")
    }
}
