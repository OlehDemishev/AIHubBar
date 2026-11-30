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
}
