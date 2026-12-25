import Foundation
import Testing
@testable import AIHubBar

/// The other services' answers, from anonymised samples of the formats in docs/specs/SPEC-hub.md.
struct HubLimitsTests {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    @Test func codexAppServer() throws {
        let answer = """
        {"jsonrpc":"2.0","id":2,"result":{"rateLimits":{"primary":{"usedPercent":42.5,"windowDurationMins":300,"resetsAt":1793000000},\
        "secondary":{"usedPercent":12,"windowDurationMins":10080,"resetsAt":1793500000}}}}
        """
        let windows = try #require(HubParse.codexRPC(data(answer)))
        #expect(windows.count == 2)
        #expect(windows[0].percent == 42.5)
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1_793_000_000))
        #expect(windows[1].title == HubParse.windowTitle(minutes: 10080))
    }

    /// The ChatGPT desktop app's own `codex` on a free plan (2026-10-31): one 30-day window, no second one.
    @Test func codexAppServerFreePlan() throws {
        let answer = """
        {"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","limitName":null,\
        "primary":{"usedPercent":0,"windowDurationMins":43200,"resetsAt":1796067080},"secondary":null,\
        "credits":{"hasCredits":false,"unlimited":false,"balance":null},"planType":"free"}}}
        """
        let windows = try #require(HubParse.codexRPC(data(answer)))
        #expect(windows.count == 1)
        #expect(windows[0].percent == 0)
        #expect(windows[0].title == HubParse.windowTitle(minutes: 43200))
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_067_080))
    }

    @Test func codexSessionLineWithSecondsToReset() throws {
        let line = """
        {"timestamp":"2026-10-30T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,\
        "rate_limits":{"primary":{"used_percent":80,"window_minutes":300,"resets_in_seconds":3600},\
        "secondary":{"used_percent":30,"window_minutes":10080,"resets_at":1793500000}}}}
        """
        let windows = try #require(HubParse.codexSessionLine(data(line)))
        #expect(windows[0].percent == 80)
        #expect(windows[0].resetsAt == ISODate.parse("2026-10-30T11:00:00.000Z"))
        #expect(windows[1].resetsAt == Date(timeIntervalSince1970: 1_793_500_000))
        #expect(HubParse.codexSessionLine(data(#"{"type":"event_msg","payload":{"type":"agent_message"}}"#)) == nil)
    }

    @Test func openRouterKey() throws {
        let answer = #"{"data":{"label":"sk-or-v1-abc","limit":20,"limit_remaining":15,"usage":7.5,"usage_monthly":5}}"#
        let windows = try #require(HubParse.openRouter(data(answer)))
        #expect(windows[0].percent == 25)
        #expect(windows[1].percent == nil)
        #expect(windows[1].detail == HubParse.money(5))
        // No credit limit on the key: only the spend.
        let unlimited = try #require(HubParse.openRouter(data(#"{"data":{"limit":null,"usage":3}}"#)))
        #expect(unlimited.count == 1 && unlimited[0].percent == nil)
    }

    @Test func copilotPremiumRequests() throws {
        let answer = """
        {"copilot_plan":"individual","quota_reset_date":"2026-11-01","quota_snapshots":{\
        "chat":{"entitlement":0,"remaining":0,"unlimited":true},\
        "completions":{"entitlement":0,"remaining":0,"unlimited":true},\
        "premium_interactions":{"entitlement":300,"remaining":225,"unlimited":false,"overage_count":0}}}
        """
        let windows = try #require(HubParse.copilot(data(answer)))
        #expect(windows.count == 1)
        #expect(windows[0].percent == 25)
        #expect(windows[0].resetsAt != nil)
    }

    /// The free plan as gh returned it: no premium requests at all, chat and completions with a monthly allowance.
    @Test func copilotFreePlan() throws {
        let answer = """
        {"access_type_sku":"free_limited_copilot","quota_reset_date":"2026-11-01","quota_reset_date_utc":"2026-11-01T00:00:00.000Z",        "quota_snapshots":{"chat":{"entitlement":200,"remaining":150,"unlimited":false,"quota_reset_at":0},        "completions":{"entitlement":2000,"remaining":2000,"unlimited":false},        "premium_interactions":{"entitlement":0,"remaining":0,"unlimited":false,"has_quota":false}}}
        """
        let windows = try #require(HubParse.copilot(data(answer)))
        #expect(windows.map(\.percent) == [25, 0])
        #expect(windows[0].resetsAt == ISODate.parse("2026-11-01T00:00:00.000Z"))
    }

    @Test func geminiQuotaAndLogs() throws {
        let answer = #"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.4,"resetTime":"2026-10-31T07:00:00Z"}]}"#
        let windows = try #require(HubParse.geminiQuota(data(answer)))
        #expect(abs((windows[0].percent ?? 0) - 60) < 0.001)
        #expect(windows[0].title == "2.5-pro")

        let start = try #require(ISODate.parse("2026-10-30T07:00:00Z"))
        let session = """
        {"messages":[{"type":"user","timestamp":"2026-10-30T08:00:00Z"},{"type":"gemini","timestamp":"2026-10-30T08:00:05Z"},\
        {"type":"user","timestamp":"2026-10-30T09:00:00Z"},{"type":"user","timestamp":"2026-10-29T09:00:00Z"}]}
        """
        var seen: Set<String> = []
        #expect(HubParse.geminiUserTurns(data(session), since: start, seen: &seen) == 2)
        let window = HubParse.geminiRequests(today: 250, dailyLimit: 1000, now: start.addingTimeInterval(3600))
        #expect(window.percent == 25)
        #expect(window.resetsAt == ISODate.parse("2026-10-31T07:00:00Z"))
    }

    /// Session files as Gemini CLI 0.73.0 writes them: a line per record, a message again when it changes.
    @Test func geminiCountsSessionLines() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gemini-lines-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let chats = home.appending(path: ".gemini/tmp/ambo/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let now = try #require(ISODate.parse("2026-12-25T12:00:00Z"))
        func keep(_ name: String, _ text: String, at date: Date) throws {
            let url = chats.appending(path: name)
            try data(text).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        #expect(HubFetch.geminiTodayRequests(home: home, now: now) == 0)

        // Midnight in California is 08:00 UTC.
        try keep("session-2026-12-25T07-50-aaaa.jsonl", """
        {"sessionId":"aaaa","projectHash":"h","startTime":"2026-12-25T07:50:00.000Z","kind":"main"}
        {"id":"u1","timestamp":"2026-12-25T07:59:00.000Z","type":"user","content":"yesterday there"}
        {"id":"u2","timestamp":"2026-12-25T09:00:00.000Z","type":"user","content":"one"}
        {"$set":{"lastUpdated":"2026-12-25T09:00:00.000Z"}}
        {"id":"g1","timestamp":"2026-12-25T09:00:05.000Z","type":"gemini","content":"answer"}
        {"id":"i1","timestamp":"2026-12-25T09:00:06.000Z","type":"info","content":"note"}
        {"id":"u2","timestamp":"2026-12-25T09:00:00.000Z","type":"user","content":"one, changed"}
        {"$set":{"messages":[{"id":"u2","timestamp":"2026-12-25T09:00:00.000Z","type":"user"},{"id":"u3","timestamp":"2026-12-25T10:00:00.000Z","type":"user"}]}}
        {"id":"u4","timestamp":"2026-12-25T11:00:00.0
        """, at: now)
        #expect(HubFetch.geminiTodayRequests(home: home, now: now) == 2, "u2 and u3; the last line is cut")

        // The older format next to it, with a message that is in the new file too.
        try keep("session-old.json", #"{"messages":[{"id":"u3","type":"user","timestamp":"2026-12-25T10:00:00Z"},{"id":"u5","type":"user","timestamp":"2026-12-25T11:00:00Z"}]}"#, at: now)
        #expect(HubFetch.geminiTodayRequests(home: home, now: now) == 3)

        // Not a session, and a session not written since midnight there.
        try keep("logs.jsonl", #"{"id":"u6","type":"user","timestamp":"2026-12-25T11:00:00Z"}"#, at: now)
        try keep("session-before.jsonl", #"{"id":"u7","type":"user","timestamp":"2026-12-25T11:00:00Z"}"#, at: now.addingTimeInterval(-5 * 3600))
        #expect(HubFetch.geminiTodayRequests(home: home, now: now) == 3)
    }

    @Test func geminiSignInStates() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gemini-sign-in-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let now = try #require(ISODate.parse("2026-12-10T12:00:00Z"))
        #expect(HubFetch.geminiSignIn(home: home, now: now) == .missing)

        try FileManager.default.createDirectory(at: home.appending(path: ".gemini"), withIntermediateDirectories: true)
        let creds = home.appending(path: ".gemini/oauth_creds.json")
        let ms = now.timeIntervalSince1970 * 1000
        try data(#"{"access_token":"abc","expiry_date":\#(Int(ms) - 60_000)}"#).write(to: creds)
        #expect(HubFetch.geminiSignIn(home: home, now: now) == .expired)
        try data(#"{"access_token":"abc","expiry_date":\#(Int(ms) + 60_000)}"#).write(to: creds)
        #expect(HubFetch.geminiSignIn(home: home, now: now) == .valid("abc"))

        #expect(HubParse.geminiNote(.expired).text.contains("agy"))
        #expect(HubParse.geminiNote(.expired) != HubParse.geminiNote(.signedOut))
    }

    @Test func apiCosts() throws {
        let openAI = """
        {"object":"page","data":[{"results":[{"amount":{"value":1.25,"currency":"usd"}}]},\
        {"results":[{"amount":{"value":2.5,"currency":"usd"}},{"amount":{"value":0.25,"currency":"usd"}}]}]}
        """
        #expect(try #require(HubParse.openAICosts(data(openAI)))[0].detail == HubParse.money(4))
        let anthropic = #"{"data":[{"results":[{"amount":"150.5","currency":"USD"}]},{"results":[{"amount":"49.5","currency":"USD"}]}]}"#
        #expect(try #require(HubParse.anthropicCosts(data(anthropic)))[0].detail == HubParse.money(2))
        #expect(HubParse.openAICosts(data(#"{"error":{"message":"bad key"}}"#)) == nil)
    }

    @Test func cursorPeriod() throws {
        let answer = #"{"billingCycleEnd":"1793000000000","planUsage":{"totalSpend":1250,"limit":2000,"totalPercentUsed":62.5}}"#
        let window = try #require(HubParse.cursor(data(answer))?.first)
        #expect(window.percent == 62.5)
        #expect(window.detail == "\(HubParse.money(12.5)) из \(HubParse.money(20))" || window.detail?.contains(HubParse.money(12.5)) == true)
        #expect(window.resetsAt == Date(timeIntervalSince1970: 1_793_000_000))
    }

    @Test func antigravityStatus() throws {
        let now = Date(timeIntervalSince1970: 1_794_400_000)
        func time(_ hours: Double) -> String { now.addingTimeInterval(hours * 3600).ISO8601Format() }
        let status = """
        {"product":"antigravity","plan_tier":"Antigravity Starter Quota","email":"someone@example.com","quota":{
          "3p-weekly":{"remaining_fraction":1,"reset_time":"\(time(160))","reset_in_seconds":576000},
          "gemini-weekly":{"remaining_fraction":0.75,"reset_time":"\(time(100))","reset_in_seconds":360000},
          "gemini-5h":{"reset_in_seconds":3600},
          "old-weekly":{"remaining_fraction":0.1,"reset_time":"\(time(-1))"}}}
        """
        let read = try #require(HubParse.antigravityStatus(data(status), now: now))
        #expect(read.plan == "Antigravity Starter Quota")
        #expect(read.windows.map(\.title) == ["Gemini · 5h", "Gemini", String(localized: "другие модели")], "Gemini first; a passed reset is no limit")
        #expect(read.windows[0].percent == 100, "nothing left: the zero is left out")
        #expect(read.windows[0].resetsAt == now.addingTimeInterval(3600))
        #expect(read.windows[1].percent == 25)
        #expect(read.windows[1].resetsAt == now.addingTimeInterval(100 * 3600))
        #expect(read.windows[2].percent == 0)
        // Before the quota arrives («authenticating») there is nothing to show.
        #expect(HubParse.antigravityStatus(data(#"{"product":"antigravity","agent_state":"authenticating"}"#), now: now) == nil)
        #expect(HubParse.antigravityStatus(data("not json"), now: now) == nil)
    }

    /// The fields as agy 1.5.13 sent them while it asked «Run this command?» (2026-11-20).
    @Test func antigravityWaitsWhileAConfirmationIsPending() throws {
        let pending = #"{"product":"antigravity","agent_state":"tool_use","tool_confirmation_pending":true,"conversation_id":"1e48","session_id":"1e48"}"#
        #expect(HubParse.antigravityWaiting(data(pending)) == "1e48")
        #expect(HubParse.antigravityWaiting(data(#"{"agent_state":"working","conversation_id":"1e48"}"#)) == nil)
        #expect(HubParse.antigravityWaiting(data(#"{"agent_state":"idle","tool_confirmation_pending":false,"conversation_id":"1e48"}"#)) == nil)
        #expect(HubParse.antigravityWaiting(data(#"{"tool_confirmation_pending":true}"#)) == nil, "no conversation to mark")

        let folder = FileManager.default.temporaryDirectory.appending(path: "agy-wait-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = AntigravityStatusLine(settingsURL: folder.appending(path: "settings.json"), scriptURL: folder.appending(path: "statusline.sh"))
        #expect(line.waitingConversation(isOpen: { true }) == nil, "nothing kept yet")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data(pending).write(to: line.statusURL)
        #expect(line.waitingConversation(isOpen: { true }) == "1e48")
        #expect(line.waitingConversation(isOpen: { false }) == nil, "agy was closed in the middle of the question")
    }

    /// The Gemini app's own `agy --hub` runs all the time and is no open Antigravity.
    @Test func antigravityHubIsNotATerminal() {
        let hub = "/Users/me/Applications/Gemini.app/Contents/Helpers/agy --hub --hub-port=61166 --app_data_dir=antigravity\n"
        #expect(!AntigravityStatusLine.hasTerminalUI(hub))
        #expect(!AntigravityStatusLine.hasTerminalUI(""), "closed between the two looks")
        #expect(AntigravityStatusLine.hasTerminalUI("agy\n"))
        #expect(AntigravityStatusLine.hasTerminalUI(hub + "/opt/homebrew/bin/agy --model gemini-3-pro\n"))
    }

    /// The notification of a wait: once per question, without the panel being opened.
    @MainActor @Test func antigravityWaitIsAnnouncedOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "agy-watch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = AntigravityStatusLine(settingsURL: folder.appending(path: "settings.json"), scriptURL: folder.appending(path: "statusline.sh"))
        var isOpen = true
        var posted: [String] = []
        let thread = AgentThread(agent: .antigravity, id: "1e48", project: "Ambo", folder: "/P/Ambo", title: "Add the export", updatedAt: .now)
        let watcher = AntigravityWaitWatcher(line: line, isOpen: { isOpen }, thread: { $0 == "1e48" ? thread : nil })
        watcher.post = { id, title, body in posted.append("\(id) | \(title) | \(body)") }
        var clock = Date.now
        // Each write gets its own modification time, as a real rewrite does.
        func keep(_ json: String) throws {
            clock += 1
            try data(json).write(to: line.statusURL)
            try FileManager.default.setAttributes([.modificationDate: clock], ofItemAtPath: line.statusURL.path)
            watcher.check(now: clock)
        }
        let pending = #"{"tool_confirmation_pending":true,"conversation_id":"1e48"}"#
        let working = #"{"agent_state":"working","conversation_id":"1e48"}"#

        watcher.check()
        #expect(posted.isEmpty, "no file yet")
        try keep(pending)
        #expect(posted.count == 1)
        #expect(posted.first?.hasPrefix("waiting-agy-1e48 | ") == true && posted.first?.hasSuffix("Ambo | Add the export") == true)
        #expect(NotificationKind(id: "waiting-agy-1e48") == .waiting, "the frequency and the switch of «ждёт ответа»")
        try keep(pending + " ")
        #expect(posted.count == 1, "the status line runs again while the question stands")
        try keep(working)
        try keep(pending)
        #expect(posted.count == 2, "answered and asked again")
        // Another conversation with no row: still said, by the agent's name.
        try keep(#"{"tool_confirmation_pending":true,"conversation_id":"77aa"}"#)
        #expect(posted.count == 3 && posted.last?.hasPrefix("waiting-agy-77aa | Antigravity | ") == true)

        // agy closed in the middle of a question leaves «pending» behind.
        try keep(working)
        isOpen = false
        try keep(pending)
        #expect(posted.count == 3)
        // A wait from before the app started is not replayed.
        isOpen = true
        try keep(working)
        clock += 1
        try data(pending).write(to: line.statusURL)
        try FileManager.default.setAttributes([.modificationDate: clock], ofItemAtPath: line.statusURL.path)
        watcher.check(now: clock + 3600)
        #expect(posted.count == 3)
        // «Сессии» switched off: nothing.
        watcher.isActive = { false }
        try keep(working)
        try keep(pending)
        #expect(posted.count == 3)
    }

    @Test func antigravityStatusLineIsAddedAndTakenOut() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "agy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = AntigravityStatusLine(settingsURL: folder.appending(path: "agy/settings.json"), scriptURL: folder.appending(path: "App Support/statusline.sh"))
        #expect(line.status() == .notInstalled)
        #expect(line.limit().error != nil)

        // No settings yet: the file is made, and removed again when ours was all it held.
        try line.install()
        #expect(line.status() == .installed)
        #expect(FileManager.default.isExecutableFile(atPath: line.scriptURL.path))
        try line.uninstall()
        #expect(!FileManager.default.fileExists(atPath: line.settingsURL.path))

        // The person's other settings stay, with a backup before each change.
        try Data(#"{"theme":"dark"}"#.utf8).write(to: line.settingsURL)
        let backup = try #require(try line.install())
        #expect(try String(contentsOf: backup, encoding: .utf8) == #"{"theme":"dark"}"#)
        var settings = try #require(HubParse.object(try Data(contentsOf: line.settingsURL)))
        #expect(settings["theme"] as? String == "dark")
        let entry = try #require(settings["statusLine"] as? [String: Any])
        #expect(entry["command"] as? String == "'\(line.scriptURL.path)'", "a path with a space is quoted")
        #expect(entry["stack_with_default"] as? Bool == true, "Antigravity's own line stays")
        #expect(try line.install() == nil, "nothing to change the second time")

        // An older script is «outdated» and comes back by itself.
        try "#!/bin/sh\n".write(to: line.scriptURL, atomically: true, encoding: .utf8)
        #expect(line.status() == .outdated)
        #expect(try line.updateScriptIfNeeded())
        #expect(line.status() == .installed)

        // What the script keeps is read; the script itself works with a space in its path.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s' '{\"plan_tier\":\"Pro\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.5,\"reset_in_seconds\":7200}}}' | \(line.command)"]
        try process.run()
        process.waitUntilExit()
        let limit = line.limit()
        #expect(limit.error == nil)
        #expect(limit.windows.first?.percent == 50)
        #expect(limit.notes.first?.text.contains("Pro") == true)
        let later = line.limit(now: Date.now.addingTimeInterval(3600))
        #expect(later.error != nil && later.windows.count == 1, "closed for an hour: the last numbers with their time")
        #expect(ServiceUsage.hub(later, history: LimitHistory()).isStale)

        try line.uninstall()
        settings = try #require(HubParse.object(try Data(contentsOf: line.settingsURL)))
        #expect(settings["statusLine"] == nil && settings["theme"] as? String == "dark")
        #expect(!FileManager.default.fileExists(atPath: line.statusURL.path))

        // A status line the person set up is theirs.
        try Data(#"{"statusLine":{"type":"command","command":"my-line.sh"}}"#.utf8).write(to: line.settingsURL)
        #expect(throws: AntigravityStatusLine.Failure.self) { try line.install() }
        #expect(line.status() == .notInstalled)
        try line.uninstall()
        #expect(try String(contentsOf: line.settingsURL, encoding: .utf8).contains("my-line.sh"))
        #expect(ServiceTab(hub: .antigravity) == .gemini)
    }

    @Test func windowTitles() {
        #expect(HubParse.windowTitle(minutes: 300) == String(localized: "\(5) ч"))
        #expect(HubParse.windowTitle(minutes: 10080) == String(localized: "неделя"))
        #expect(HubParse.windowTitle(minutes: 43200) == String(localized: "\(30) дн"), "Codex free plan: not a week")
    }

    @MainActor @Test func switchedOffAndConsent() {
        let defaults = UserDefaults(suiteName: "hub-\(UUID())")!
        let settings = AppSettings(defaults: defaults)
        #expect(settings.hubEnabled(.codex))
        #expect(!settings.hubEnabled(.cursor), "Cursor waits for consent")
        settings.hubCursor = true
        #expect(settings.hubEnabled(.cursor))
        settings.setHubEnabled(.codex, false)
        #expect(!AppSettings(defaults: defaults).hubEnabled(.codex))
        #expect(settings.hubGeminiDailyLimit == 1000)
    }

    @Test func forecastOnlyWhenItRunsOutBeforeTheReset() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = HubForecast.Reading(at: start, percent: 20)
        let latest = HubForecast.Reading(at: start.addingTimeInterval(3600), percent: 40)
        // 20 % an hour from 40 %: out in 3 hours.
        #expect(HubForecast.runsOut(first: first, latest: latest, resetsAt: start.addingTimeInterval(10 * 3600)) == start.addingTimeInterval(4 * 3600))
        #expect(HubForecast.runsOut(first: first, latest: latest, resetsAt: start.addingTimeInterval(2 * 3600)) == nil)
        #expect(HubForecast.runsOut(first: first, latest: HubForecast.Reading(at: start.addingTimeInterval(600), percent: 30), resetsAt: nil) == nil)
        #expect(HubForecast.runsOut(first: first, latest: HubForecast.Reading(at: start.addingTimeInterval(3600), percent: 20), resetsAt: nil) == nil)
    }

    @Test func menuBarShowsTheFullestOrTheChosenService() {
        var config = MenuBarConfig.make(.minimum)
        config.set(.otherAI) { $0.enabled = true }
        var data = MenuBarData()
        data.otherAI = ["codex": 42, "copilot": 70]
        #expect(MenuBarComposer.groups(config, data).contains([.text("Copilot 70%", .level(70))]))
        config.set(.otherAI) { $0.model = "codex" }
        #expect(MenuBarComposer.groups(config, data).contains([.text("Codex 42%", .level(42))]))
        // The chosen one has no limit now: nothing, not another service.
        config.set(.otherAI) { $0.model = "gemini" }
        #expect(!MenuBarComposer.groups(config, data).contains { $0.contains { if case .text = $0 { true } else { false } } })
        #expect(MenuBarComposer.accessibilityText(config, data) == "AI Hub Bar")
    }
}
