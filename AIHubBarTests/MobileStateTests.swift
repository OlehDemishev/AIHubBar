import Foundation
import Testing
@testable import AIHubBar

/// What the phone is sent about this Mac: items, patches, the run log (SPEC-mobile «The state»).
struct MobileStateTests {
    private func json(_ value: Mobile.JSONOut) throws -> Mobile.JSON {
        try Mobile.parseJSON(value.bytes)
    }

    @Test func numbersAreWrittenAsJavaScriptWritesThem() {
        #expect(Mobile.JSONOut.number(41.5).text == "41.5")
        #expect(Mobile.JSONOut.number(63).text == "63")
        #expect(Mobile.JSONOut.number(0.1).text == "0.1")
        #expect(Mobile.JSONOut.number(.nan).text == "null")
    }

    @Test func projectKeysAreStableAndShort() {
        let key = Mobile.projectKey("/Users/x/Projects/ClaudePult")
        #expect(key == Mobile.projectKey("/Users/x/Projects/ClaudePult"))
        #expect(key != Mobile.projectKey("/Users/x/Projects/Other"))
        #expect(key.count == 16 && Mobile.isID(key))
    }

    @Test func diffPutsChangedAndNewItemsAndDeletesGoneOnes() throws {
        let old: [String: Mobile.Collection] = [
            "sessions": [("a", .object([("id", .string("a")), ("state", .string("running"))])), ("b", .object([("id", .string("b"))]))],
            "runs": [("r", .object([("id", .string("r"))]))],
        ]
        let new: [String: Mobile.Collection] = [
            "sessions": [("a", .object([("id", .string("a")), ("state", .string("waiting"))])), ("c", .object([("id", .string("c"))]))],
            "runs": [("r", .object([("id", .string("r"))]))],
        ]
        let ops = try Mobile.diff(old, new).map { try json($0) }
        #expect(ops.count == 3)
        #expect(ops[0].object?["op"] == .string("put") && ops[0].object?["v"]?.object?["state"] == .string("waiting"))
        #expect(ops[1].object?["op"] == .string("put") && ops[1].object?["v"]?.object?["id"] == .string("c"))
        #expect(ops[2].object?["op"] == .string("del") && ops[2].object?["c"] == .string("sessions") && ops[2].object?["id"] == .string("b"))
        #expect(Mobile.diff(new, new).isEmpty)
    }

    @Test func stateHasEveryCollection() throws {
        let body = try json(Mobile.stateBody(rev: 3, ["sessions": [("a", .object([("id", .string("a"))]))]]))
        #expect(body.object?["rev"] == .number(3))
        let c = try #require(body.object?["c"]?.object)
        #expect(Set(c.keys) == Set(Mobile.collectionNames))
        #expect(c["sessions"]?.array?.count == 1 && c["hub"]?.array?.isEmpty == true)
    }

    @Test func runLogComesInPages() throws {
        let entries = (0..<250).map { StreamJSON.Entry(id: $0, kind: $0 == 249 ? .result : .tool, text: String(repeating: "x", count: $0 == 0 ? 500 : 3)) }
        let first = try json(Mobile.runLog(id: "run-1", entries: entries, after: 0)).object ?? [:]
        #expect(first["lines"]?.array?.count == 200 && first["more"] == .bool(true))
        #expect(first["lines"]?.array?.first?.object?["text"]?.string?.count == 400)
        let second = try json(Mobile.runLog(id: "run-1", entries: entries, after: 200)).object ?? [:]
        #expect(second["lines"]?.array?.count == 50 && second["more"] == .bool(false))
        #expect(second["lines"]?.array?.last?.object?["kind"] == .string("result"))
        let past = try json(Mobile.runLog(id: "run-1", entries: entries, after: 900)).object ?? [:]
        #expect(past["after"] == .number(250) && past["lines"]?.array?.isEmpty == true)
    }

    @Test func runItem() throws {
        var run = BackgroundRun(
            id: "run-7", project: "MeisterHub", projectPath: "/p", folder: "/p", worktreeBranch: "aihubbar/x",
            commandTitle: "Задача", task: "Почини\nвёрстку", startedAt: Date(timeIntervalSince1970: 1_764_416_400),
            timeLimitMinutes: 60, pid: nil, state: .succeeded, finishedAt: Date(timeIntervalSince1970: 1_764_418_800),
            summary: "Готово", pullRequestURL: "javascript:alert(1)", notified: true)
        run.usage = RunUsage(input: 1000, output: 500)
        let item = try #require(try json(Mobile.run(run, computer: "C1")).object)
        #expect(item["task"] == .string("Почини вёрстку"))
        #expect(item["state"] == .string("succeeded") && item["agent"] == .string("claude"))
        #expect(item["started_at"] == .number(1_764_416_400) && item["finished_at"] == .number(1_764_418_800))
        #expect(item["pr"] == .null) // only https links reach the phone
        #expect(item["branch"] == .string("aihubbar/x"))
    }

    @Test func requestItemExpiresWithTheHook() throws {
        let request = ApprovalRequest(id: "req-1", sessionID: "s1", project: "ClaudePult", tool: "Bash", summary: "npm test",
                                      created: 1_764_419_995)
        let item = try #require(try json(Mobile.request(request, agent: "claude", computer: "C1")).object)
        #expect(item["created_at"] == .number(1_764_419_995))
        #expect(item["expires_at"] == .number(1_764_419_995 + Double(ApprovalFiles.waitSeconds)))
        #expect(item["summary"] == .string("npm test") && item["tool"] == .string("Bash"))
    }

    @Test func limitItemKeepsPercentInRange() throws {
        let item = try #require(try json(Mobile.limit(
            id: "claude|five_hour", service: "claude", window: "five_hour", title: "5 часов", percent: 163.27, resetsAt: nil,
            runsOutAt: nil, readAt: nil, error: nil)).object)
        #expect(item["used_percent"] == .number(150))
        #expect(item["resets_at"] == .null)
    }

    @Test func replies() throws {
        #expect(Mobile.reply(ok: true, id: "run-1").text == #"{"ok":true,"id":"run-1"}"#)
        #expect(Mobile.reply(ok: false, error: "not_found").text == #"{"ok":false,"error":{"code":"not_found"}}"#)
    }

    @Test func otherComputersRun() throws {
        let data = Data(#"{"id":"run-7a8b","folder":"/Users/x/Projects/MeisterHub","branch":"aihubbar/calendar","started":1764416400,"finished":1764418800,"state":"succeeded","summary":"Fixed","cost":1.418,"log_size":10,"task":"Fix the layout","pending":true}"#.utf8)
        let run = try JSONDecoder().decode(RemoteSnapshot.Run.self, from: data)
        let item = try #require(try json(Mobile.remoteRun(run, computer: "AIR", now: .now)).object)
        #expect(item["computer"] == .string("AIR") && item["project"] == .string("MeisterHub"))
        #expect(item["state"] == .string("succeeded") && item["branch_pending"] == .bool(true))
        #expect(item["cost_usd"] == .number(1.42) && item["started_at"] == .number(1_764_416_400))
        var tidied = run
        tidied.tidied = true
        let gone = try #require(try json(Mobile.remoteRun(tidied, computer: "AIR", now: .now)).object)
        #expect(gone["branch"] == .null && gone["branch_pending"] == .bool(false))
    }

    @Test func workerGoesByTheComputerIDItsHelperReports() {
        let air = RemoteMachine(id: "M-AIR", name: "Air", host: "air")
        let linux = RemoteMachine(id: "M-LINUX", name: "", host: "box")
        let airID = "6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90"
        let ids = Mobile.ComputerIDs(hub: "HUB", workers: [air, linux], reported: [air.id: airID])
        // Out to the phone: the Air under its own id; the Linux box's helper is older and reports none.
        #expect(ids.computer(for: air.id) == airID)
        #expect(ids.computer(for: linux.id) == linux.id)
        // Back from the phone (`task.start`): either id finds the machine; the old one still works for a phone's old state.
        #expect(ids.machine(for: airID) == air.id)
        #expect(ids.machine(for: air.id) == air.id)
        #expect(ids.machine(for: linux.id) == linux.id)
        #expect(ids.machine(for: "HUB") == nil && ids.machine(for: "nobody") == nil)
    }

    @Test func aTakenComputerIDLeavesTheWorkerUnderItsOwnID() {
        let a = RemoteMachine(id: "M-A", name: "A", host: "a")
        let b = RemoteMachine(id: "M-B", name: "B", host: "b")
        let c = RemoteMachine(id: "M-C", name: "C", host: "c")
        let same = "6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90"
        // A is this Mac itself; B and C are one computer under two hosts; C's id clashes with nothing.
        let ids = Mobile.ComputerIDs(hub: "HUB", workers: [a, b, c], reported: [a.id: "HUB", b.id: same, c.id: same])
        #expect(ids.computer(for: a.id) == a.id)
        #expect(ids.computer(for: b.id) == same)
        #expect(ids.computer(for: c.id) == c.id)
        #expect(ids.machine(for: same) == b.id)
        // A helper can't take another worker's place by reporting its id.
        let taking = Mobile.ComputerIDs(hub: "HUB", workers: [a, b], reported: [a.id: b.id])
        #expect(taking.computer(for: a.id) == a.id && taking.machine(for: b.id) == b.id)
    }

    @Test func helperReportsItsComputerFromFormat16() throws {
        let id = "6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90"
        let new = try #require(RemoteSnapshot.parse(line: Data(#"{"format":16,"computer":"\#(id)","sessions":[],"requests":[]}"#.utf8)))
        #expect(new.computer == id)
        let old = try #require(RemoteSnapshot.parse(line: Data(#"{"format":15,"sessions":[],"requests":[]}"#.utf8)))
        #expect(old.computer == nil)
        let odd = try #require(RemoteSnapshot.parse(line: Data(#"{"format":16,"computer":"../x","sessions":[],"requests":[]}"#.utf8)))
        #expect(odd.computer == nil)
    }

    @Test func sharedComputerFileIsReadOnlyWhenItHoldsAnID() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "computer-id-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(Mobile.IdentityStore.sharedComputerID(at: url) == nil)
        try Data("6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90\n".utf8).write(to: url)
        #expect(Mobile.IdentityStore.sharedComputerID(at: url) == "6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90")
        try Data("not an id".utf8).write(to: url)
        #expect(Mobile.IdentityStore.sharedComputerID(at: url) == nil)
    }

    /// A service's readings go out one for each half an hour, only the days kept, with its notes and tokens per project;
    /// a service this Mac doesn't read is empty lists.
    @Test func limitsHistory() throws {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        var history = LimitHistory()
        let key = LimitHistory.key(.antigravity, "Gemini · неделя")
        for (ago, percent) in [(9.0 * 86_400, 90.0), (7200, 10), (3600 + 600, 20), (3600, 25.55), (60, 3)] {
            history.record(key, percent: percent, resetsAt: nil, at: now.addingTimeInterval(-ago))
        }
        var limit = HubLimit(source: .antigravity, windows: [
            .init(title: "Gemini · неделя", percent: 3), .init(title: "Gemini · 5 ч", percent: 0),
        ])
        limit.notes = [ServiceNote(text: "Pro", symbol: "person")]
        limit.projects = [ProjectTokens(path: "/Users/x/Projects/Secret", name: "Secret", tokens: 1200)]
        let out = Mobile.limitsHistory(service: "antigravity", limit: limit, history: history, now: now)
        #expect(!out.text.contains("/Users/x"), "a folder's path stays here")
        let body = try json(out).object ?? [:]
        let windows = try #require(body["windows"]?.array)
        #expect(windows.map { $0.object?["window"]?.string } == ["0", "1"])
        let points = try #require(windows[0].object?["points"]?.array)
        // One reading for each half an hour: the 20 % gives way to the 25.55 % ten minutes later.
        #expect(points.map { $0.object?["percent"] } == [.number(10), .number(25.6), .number(3)])
        #expect(points.last?.object?["at"]?.safeInteger == 1_764_419_940)
        #expect(windows[1].object?["points"]?.array?.isEmpty == true)
        #expect(body["notes"]?.array == [.string("Pro")])
        #expect(body["projects"]?.array?.first?.object?["tokens"]?.safeInteger == 1200)

        let none = try json(Mobile.limitsHistory(service: "mistral", limit: nil, history: history, now: now)).object ?? [:]
        #expect(none["windows"]?.array?.isEmpty == true && none["service"]?.string == "mistral")
    }

    @Test func thinnedHistoryFitsTheWire() {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        let readings = (0..<2304).reversed().map { LimitHistory.Reading(at: now.addingTimeInterval(Double(-$0) * 300), percent: Double($0 % 100)) }
        let kept = Mobile.thinned(readings, now: now)
        #expect(kept.count <= Mobile.historyPoints && kept.count >= 380)
        #expect(kept.last == readings.last)
        #expect(zip(kept, kept.dropFirst()).allSatisfy { $0.at < $1.at })
    }

    /// Twelve full windows still go in one frame (60 KB).
    @Test func fullHistoryFitsAFrame() {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        let titles = (0..<12).map { "Окно \($0)" }
        var history = LimitHistory()
        for step in (0..<384).reversed() {
            for title in titles {
                history.record(LimitHistory.key(.codex, title), percent: Double(step % 90) + 0.5, resetsAt: nil, at: now.addingTimeInterval(Double(-step) * 1800))
            }
        }
        let limit = HubLimit(source: .codex, windows: titles.map { .init(title: $0, percent: 1) })
        let bytes = Mobile.limitsHistory(service: "codex", limit: limit, history: history, now: now).bytes.count
        #expect(bytes < 56_000 && bytes > 15_000)
    }

    @Test func economics() throws {
        let now = Date(timeIntervalSince1970: 1_764_460_800) // 2025-11-30
        let days = [
            UsageDay(day: "2025-11-29", input: 1_000_000, output: 100_000, cacheWrite: 0, cacheRead: 0),
            UsageDay(day: "2025-09-01", input: 5, output: 5, cacheWrite: 0, cacheRead: 0), // over 30 days back
        ]
        let models = [
            ModelPrice(provider: "anthropic", model: "claude-opus", name: "Claude Opus", input: 15, output: 75, released: "2025-10-01"),
            ModelPrice(provider: "openai", model: "cheap", name: "Cheap", input: 0.1, output: 0.4, released: "2025-06-01"),
            ModelPrice(provider: "old", model: "ancient", name: "Ancient", input: 0.01, output: 0.01, released: "2023-01-01"),
        ]
        let body = try #require(try json(Mobile.economics(
            size: "feature", days: days, price: APIPrice(input: 3, output: 15), models: models, speeds: [:], readAt: now, now: now)).object)
        let dayItems = try #require(body["days"]?.array)
        #expect(dayItems.count == 1)
        #expect(dayItems[0].object?["cost_usd"] == .number(4.5)) // 1M × $3 + 0.1M × $15
        let modelItems = try #require(body["models"]?.array?.compactMap { $0.object })
        #expect(modelItems.map { $0["id"] } == [.string("openai/cheap"), .string("anthropic/claude-opus")]) // cheapest first, no old ones
        #expect(modelItems[0]["task_seconds"] == .null && body["read_at"] == .number(1_764_460_800))
        let noPrice = try #require(try json(Mobile.economics(
            size: "task", days: days, price: nil, models: [], speeds: [:], readAt: nil, now: now)).object)
        #expect(noPrice["days"]?.array?.isEmpty == true && noPrice["read_at"] == .null)
        // The month by kind goes with or without a price: another computer prices it at its own models.
        #expect(noPrice["month_tokens"]?.object == ["input": .number(1_000_000), "output": .number(100_000),
                                                    "cache_read": .number(0), "cache_write": .number(0)])
    }

    /// `journal`: newest first, 50 at a time older than `before`, the Mac's filter, texts cut to one line; an unknown
    /// `before` gives an empty page.
    @Test func journalPagesNewestFirstWithTheMacsFilter() throws {
        let start = Date(timeIntervalSince1970: 1_764_460_800)
        var events = (0..<120).map { index in
            JournalEvent(id: "e\(index)", at: start.addingTimeInterval(Double(index)), kind: index.isMultiple(of: 3) ? .phonePaired : .taskStarted,
                         origin: .mac, keys: [], project: "Cantero", computer: nil, title: "Задача \(index)", detail: nil, result: nil)
        }
        events[119].origin = JournalEvent.Origin(place: .phone, name: "iPhone")
        events[119].title = "Строка\nвторая " + String(repeating: "я", count: 200)
        events[119].result = .succeeded
        let all = JournalText.Filter.all
        let first = try #require(try json(Mobile.journal(events, before: nil, filter: "all", takes: all.takes)).object)
        let page = try #require(first["events"]?.array?.compactMap { $0.object })
        #expect(page.count == 50 && first["more"] == .bool(true) && first["filter"] == .string("all"))
        #expect(page[0]["id"] == .string("e119") && page[49]["id"] == .string("e70"))
        #expect(page[0]["origin"]?.object == ["place": .string("phone"), "name": .string("iPhone")])
        #expect(page[0]["kind"] == .string("taskStarted") && page[0]["result"] == .string("succeeded") && page[1]["result"] == nil)
        #expect(page[0]["at"] == .number(1_764_460_919) && page[0]["computer"] == nil)
        let title = try #require(page[0]["title"]?.string)
        #expect(!title.contains("\n") && title.hasSuffix(" […]") && title.count == 124)
        let last = try #require(try json(Mobile.journal(events, before: "e20", filter: "all", takes: all.takes)).object)
        #expect(last["events"]?.array?.count == 20 && last["more"] == .bool(false))
        let tasks = try #require(try json(Mobile.journal(events, before: nil, filter: "tasks", takes: JournalText.Filter.tasks.takes)).object)
        #expect(tasks["events"]?.array?.allSatisfy { $0.object?["kind"] == .string("taskStarted") } == true)
        let access = try #require(try json(Mobile.journal(events, before: "e100", filter: "access", takes: JournalText.Filter.access.takes)).object)
        #expect(access["events"]?.array?.count == 34 && access["more"] == .bool(false)) // 0, 3 … 99
        let unknown = try #require(try json(Mobile.journal(events, before: "gone", filter: "all", takes: all.takes)).object)
        #expect(unknown["events"]?.array?.isEmpty == true && unknown["more"] == .bool(false))
    }

    /// The controller reads a linked computer's month from the same `economics`: tokens and cost summed, no price there
    /// — no cost; a broken day is skipped, anything but `economics` is nothing.
    @Test func aLinkedComputersMonthIsReadFromItsEconomics() throws {
        let now = Date(timeIntervalSince1970: 1_764_460_800)
        let days = [
            UsageDay(day: "2025-11-28", input: 1_000_000, output: 100_000, cacheWrite: 0, cacheRead: 0),
            UsageDay(day: "2025-11-29", input: 2_000_000, output: 0, cacheWrite: 0, cacheRead: 0),
        ]
        func message(_ out: Mobile.JSONOut, _ t: Mobile.MessageType = .economics) throws -> Mobile.Message {
            Mobile.Message(t: t, id: "m1", re: "m0", at: 0, b: try #require(try json(out).object))
        }
        let priced = try message(Mobile.economics(size: "task", days: days, price: APIPrice(input: 3, output: 15), models: [], speeds: [:],
                                                  readAt: nil, now: now))
        let month = try #require(Mobile.linkedMonth(priced))
        #expect(month.tokens == 3_100_000 && month.days == 2)
        #expect(abs((month.cost ?? 0) - 10.5) < 0.001) // 4.5 + 6
        #expect(month.byKind == TaskTokens(input: 3_000_000, output: 100_000))
        let unpriced = try message(Mobile.economics(size: "task", days: days, price: nil, models: [], speeds: [:], readAt: nil, now: now))
        let unpricedMonth = Mobile.linkedMonth(unpriced)
        #expect(unpricedMonth == Mobile.LinkedMonth(tokens: 3_100_000, cost: nil, days: 0, byKind: TaskTokens(input: 3_000_000, output: 100_000)))
        // Priced here at the chosen model, whatever is set there: 3M × $15 + 0.1M × $75.
        let opus = ModelPrice(provider: "anthropic", model: "claude-opus", name: "Claude Opus", input: 15, output: 75, released: "2025-10-01")
        #expect(abs(opus.cost(try #require(unpricedMonth?.byKind)) - 52.5) < 0.001)
        // A kind missing or below zero: no month by kind (a computer on an older version sends none).
        let bad = Mobile.Message(t: .economics, id: "m1", re: nil, at: 0, b: ["days": .array([]), "month_tokens": .object([
            "input": .number(-1), "output": .number(0), "cache_read": .number(0), "cache_write": .number(0)])])
        #expect(Mobile.linkedMonth(bad)?.byKind == nil)
        let broken = Mobile.Message(t: .economics, id: "m1", re: nil, at: 0, b: ["days": .array([
            .object(["day": .string("2025-11-29"), "tokens": .number(-5), "cost_usd": .number(1)]),
            .object(["day": .string("2025-11-29"), "tokens": .number(10), "cost_usd": .number(0.5)]),
        ])])
        #expect(Mobile.linkedMonth(broken) == Mobile.LinkedMonth(tokens: 10, cost: 0.5, days: 1))
        #expect(Mobile.linkedMonth(try message(.object([("ok", .bool(false))]), .reply)) == nil)
    }
}
