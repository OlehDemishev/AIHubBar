import Foundation
import Testing
@testable import AIHubBar

/// The hub's `session.log` (protocol README «Reading and working in a session»): pages of a session's conversation,
/// newest first, and `log_rev` in a session row.
struct MobileSessionLogTests {
    private func lines(_ count: Int, text: (Int) -> String = { "line \($0)" }) -> [SessionTranscript.Line] {
        (0..<count).map { SessionTranscript.Line(n: $0, kind: $0.isMultiple(of: 2) ? .user : .assistant, at: nil, text: text($0)) }
    }

    private func page(_ body: Mobile.JSONOut) throws -> (numbers: [Int64], more: Bool, rev: Int64?, body: [String: Mobile.JSON]) {
        let parsed = try #require(try Mobile.parseJSON(body.bytes).object)
        let numbers = (parsed["lines"]?.array ?? []).compactMap { $0.object?["n"]?.safeInteger }
        return (numbers, parsed["more"]?.bool ?? false, parsed["rev"]?.safeInteger, parsed)
    }

    @Test func newestPageThenOlderPagesUntilTheStart() throws {
        let all = lines(1_200)
        let newest = try page(Mobile.sessionLog(session: "s", lines: all, rev: 42, before: nil, after: nil))
        #expect(newest.numbers == Array(700..<1_200).map(Int64.init))
        #expect(newest.more && newest.rev == 42)
        let older = try page(Mobile.sessionLog(session: "s", lines: all, rev: 42, before: 700, after: nil))
        #expect(older.numbers == Array(200..<700).map(Int64.init) && older.more)
        let first = try page(Mobile.sessionLog(session: "s", lines: all, rev: 42, before: 200, after: nil))
        #expect(first.numbers == Array(0..<200).map(Int64.init) && !first.more)
    }

    @Test func linesAfterALineOldestFirst() throws {
        let all = lines(30)
        let after = try page(Mobile.sessionLog(session: "s", lines: all, rev: 1, before: nil, after: 27))
        #expect(after.numbers == [28, 29] && !after.more)
        let none = try page(Mobile.sessionLog(session: "s", lines: all, rev: 1, before: nil, after: 29))
        #expect(none.numbers.isEmpty && !none.more)
        let past = try page(Mobile.sessionLog(session: "s", lines: all, rev: 1, before: nil, after: 900))
        #expect(past.numbers.isEmpty && !past.more)
        let empty = try page(Mobile.sessionLog(session: "s", lines: [], rev: 0, before: nil, after: nil))
        #expect(empty.numbers.isEmpty && !empty.more)
    }

    /// Long texts: a page stops before it passes 56 000 bytes, so the frame fits a link's 64 KB.
    @Test func aPageStaysUnderItsBytes() throws {
        let all = lines(40) { _ in String(repeating: "ж", count: 8_000) } // 16 000 bytes each
        let body = Mobile.sessionLog(session: "s", lines: all, rev: 1, before: nil, after: nil)
        let newest = try page(body)
        #expect(newest.numbers == [37, 38, 39] && newest.more)
        #expect(body.bytes.count < 60_000)
        let message = Mobile.message("session.log", body: body, at: 1_764_420_000)
        #expect((try? Mobile.pad(message)) != nil)
    }

    /// The answer reads back as a valid `session.log` (the schema's limits), with `at`, `tool` and `cont` when set.
    @Test func theAnswerIsAValidMessage() throws {
        let at = Date(timeIntervalSince1970: 1_764_419_940)
        let all = [
            SessionTranscript.Line(n: 0, kind: .tool, at: at, text: "npm test", tool: "Bash"),
            SessionTranscript.Line(n: 1, kind: .result, at: at, text: "ok"),
            SessionTranscript.Line(n: 2, kind: .result, at: at, text: "more", cont: true),
        ]
        let bytes = Mobile.message("session.log", body: Mobile.sessionLog(session: "s-1", lines: all, rev: 9, before: nil, after: nil),
                                   re: String(repeating: "a", count: 32), at: 1_764_420_000)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else {
            Issue.record("not read back")
            return
        }
        #expect(try Mobile.hubCommand(message) == .sessionLog(session: "s-1", before: nil, after: nil))
        let first = try #require(message.b["lines"]?.array?.first?.object)
        #expect(first["at"]?.safeInteger == 1_764_419_940 && first["tool"]?.string == "Bash" && first["cont"] == nil)
        #expect(message.b["lines"]?.array?.last?.object?["cont"]?.bool == true)
    }

    /// What a linked Mac reads back from the hub's answer is what the hub had: numbers, kinds, times, tools, `cont`.
    @Test func aLinkedMacReadsThePageBack() throws {
        let at = Date(timeIntervalSince1970: 1_764_419_940)
        let all = [
            SessionTranscript.Line(n: 0, kind: .user, at: at, text: "Почини тест"),
            SessionTranscript.Line(n: 1, kind: .tool, at: at, text: "npm test", tool: "Bash"),
            SessionTranscript.Line(n: 2, kind: .result, at: nil, text: "x", cont: true),
        ]
        let bytes = Mobile.message("session.log", body: Mobile.sessionLog(session: "s", lines: all, rev: 5, before: nil, after: nil),
                                   re: String(repeating: "b", count: 32), at: 1_764_420_000)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else {
            Issue.record("not read back")
            return
        }
        #expect(Mobile.sessionLogAnswer(message) == .page(Mobile.SessionLogPage(lines: all, more: false, rev: 5)))

        let refusal = Mobile.message("reply", body: Mobile.reply(ok: false, error: "unknown"), at: 1_764_420_000)
        guard case .known(let refused) = try Mobile.parseMessage(refusal) else {
            Issue.record("reply not read back")
            return
        }
        #expect(Mobile.sessionLogAnswer(refused) == .refused("unknown"))
    }

    @Test func aSessionRowCarriesLogRevOnlyWhenItHasOne() throws {
        let file: [String: Any] = ["session_id": "s1", "cwd": "/repo", "state": "running", "updated_at": Date().ISO8601Format()]
        let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        let item = SessionStore.Item(session: session, state: .running)
        let without = try #require(try Mobile.parseJSON(Mobile.session(item, computer: "C").bytes).object)
        #expect(without["log_rev"] == nil && without["writable"] == nil)
        let with = try #require(try Mobile.parseJSON(Mobile.session(item, computer: "C", logRev: 1_234).bytes).object)
        #expect(with["log_rev"]?.safeInteger == 1_234)
    }

    @Test func logRevIsTheTranscriptsSizeForClaudeAndCodexOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rev-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0x41, count: 321).write(to: url)
        func session(_ agent: String) throws -> Session {
            let file: [String: Any] = ["session_id": "s", "cwd": "/repo", "state": "running", "updated_at": Date().ISO8601Format(),
                                       "agent": agent, "transcript_path": url.path]
            return try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        }
        #expect(SessionTranscript.logRev(of: try session("claude")) == 321)
        #expect(SessionTranscript.logRev(of: try session("codex")) == 321)
        #expect(SessionTranscript.logRev(of: try session("copilot")) == nil)
        var reader = SessionTranscript.Reader(url: url)
        reader.read()
        #expect(reader.rev == 321)
    }
}
