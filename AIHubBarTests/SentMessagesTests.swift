import Foundation
import Testing
@testable import AIHubBar

/// Who wrote a message and from where (SPEC-session-window, stage 3): the record of what AI Hub Bar sent, and what the
/// agent's file says. The records are shortened copies of Claude Code 2.1.36x ones.
@MainActor
struct SentMessagesTests {
    private static let start = Date(timeIntervalSince1970: 1_767_300_000)
    private static func line(_ n: Int, _ text: String, via: SessionTranscript.Via? = .hub, after seconds: TimeInterval = 10) -> SessionTranscript.Line {
        SessionTranscript.Line(n: n, kind: .user, at: start.addingTimeInterval(seconds), text: text, via: via)
    }

    private func record() -> (SentMessages, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "sent-\(UUID().uuidString)/sent.json")
        return (SentMessages(url: url), url)
    }

    @Test func onlyWhatWasSentFromHereIsOurs() {
        var known = SentMessages.Known(since: Self.start)
        known.sessions["s"] = [.init(hash: SentMessages.hash("да"), at: Self.start.addingTimeInterval(9), device: "iPhone"),
                               .init(hash: SentMessages.hash("да"), at: Self.start.addingTimeInterval(19))]
        let lines = known.marked([Self.line(0, "да"), Self.line(1, "да", after: 20), Self.line(2, "да", after: 30),
                                  Self.line(3, "нет", via: nil, after: 40)], session: "s")
        #expect(lines.map(\.kind) == [.user, .user, .note, .user])
        #expect(lines.map(\.via) == [.hub, .hub, .session, nil])
        #expect(lines.map(\.name) == ["iPhone", nil, nil, nil])
    }

    /// Another session's record, a message older than its sending, one typed in Terminal: none is taken for ours.
    @Test func theSameWordsElsewhereAreNotOurs() {
        var known = SentMessages.Known(since: Self.start)
        known.sessions["s"] = [.init(hash: SentMessages.hash("да"), at: Self.start.addingTimeInterval(60), device: "iPhone")]
        #expect(known.marked([Self.line(0, "да")], session: "other").first?.kind == .note)
        #expect(known.marked([Self.line(0, "да")], session: "s").first?.kind == .note)
        let typed = known.marked([Self.line(0, "да", via: .terminal, after: 70)], session: "s")
        #expect(typed.first?.via == .terminal && typed.first?.name == nil)
    }

    /// The record began later: the mark is all there is.
    @Test func messagesFromBeforeTheRecordKeepTheirMark() {
        let known = SentMessages.Known(since: Self.start.addingTimeInterval(100))
        #expect(known.marked([Self.line(0, "да")], session: "s") == [Self.line(0, "да")])
    }

    /// A session AI Hub Bar runs has no mark in its file; a long message is several lines.
    @Test func aLongUnmarkedMessageIsNamedWhole() {
        let long = String(repeating: "слово ", count: 3_000)
        var known = SentMessages.Known(since: Self.start)
        known.sessions["s"] = [.init(hash: SentMessages.hash(long), at: Self.start, device: "iPad")]
        let text = long.trimmingCharacters(in: .whitespacesAndNewlines)
        let half = text.index(text.startIndex, offsetBy: 9_000)
        var second = Self.line(1, String(text[half...]), via: nil)
        second.cont = true
        let lines = known.marked([Self.line(0, String(text[..<half]), via: nil), second], session: "s")
        #expect(lines.allSatisfy { $0.via == .hub && $0.name == "iPad" && $0.kind == .user })
    }

    @Test func theRecordKeepsNoTextAndIsReadBack() throws {
        let (sent, url) = record()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        sent.begin()
        sent.record("секретные слова", into: "s", device: "iPhone")
        sent.record("   ", into: "s", device: nil)
        let file = try String(contentsOf: url, encoding: .utf8)
        #expect(!file.contains("секретные"))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(SentMessages(url: url).known.sessions["s"]?.map(\.device) == ["iPhone"])
        sent.record("позже", into: "t", device: nil, at: .now.addingTimeInterval(SentMessages.lasts + 60))
        #expect(sent.known.sessions.keys.sorted() == ["t"])
    }

    @Test func aFileSaysWhereThePersonTyped() {
        let text = #"""
        {"type":"user","entrypoint":"claude-desktop","origin":{"kind":"human"},"message":{"role":"user","content":[{"type":"text","text":"<system-reminder>\nLinked sessions now\n</system-reminder>\n\nFix the test"}]},"timestamp":"2027-01-01T09:00:00Z"}
        {"type":"user","entrypoint":"claude-desktop","message":{"role":"user","content":"<system-reminder>\nLinked sessions now\n</system-reminder>"},"timestamp":"2027-01-01T09:00:01Z"}
        {"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"npm test"}},{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/a"}}]},"timestamp":"2027-01-01T09:00:02Z"}
        {"type":"user","entrypoint":"claude-desktop","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":"a"}]},"timestamp":"2027-01-01T09:00:03Z"}
        {"type":"user","entrypoint":"claude-desktop","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]},"timestamp":"2027-01-01T09:00:04Z"}
        {"type":"attachment","entrypoint":"claude-desktop","attachment":{"type":"queued_command","prompt":"and the lint","commandMode":"prompt","origin":{"kind":"human"},"humanTurn":true},"timestamp":"2027-01-01T09:00:05Z"}
        {"type":"attachment","entrypoint":"claude-desktop","attachment":{"type":"queued_command","prompt":"<task-notification>\n<task-id>b1</task-id>\n<summary>Background command \"Build\" completed</summary>\n</task-notification>","commandMode":"task-notification","origin":{"kind":"task-notification"}},"timestamp":"2027-01-01T09:00:06Z"}
        {"type":"user","isMeta":true,"message":{"content":"Another Claude session sent a message:\n<agent-message from=\"a1\">\n[Subagent hand-back] report\n</agent-message>"},"origin":{"kind":"peer","from":"a1","senderTaskId":"a1","name":"Explore"},"timestamp":"2027-01-01T09:00:07Z"}
        {"type":"user","isMeta":true,"message":{"content":"Another Claude session sent a message:\n<cross-session-message from=\"local_1\">\nmerge it\n</cross-session-message>\n\nThis came from another Claude session — not typed."},"origin":{"kind":"peer","from":"local_1","name":"Сводка"},"timestamp":"2027-01-01T09:00:08Z"}
        {"type":"user","isCompactSummary":true,"message":{"content":"This session is being continued from a previous conversation"},"timestamp":"2027-01-01T09:00:09Z"}
        {"type":"user","entrypoint":"cli","message":{"content":"go on"},"timestamp":"2027-01-01T09:00:10Z"}
        {"type":"user","entrypoint":"sdk-cli","message":{"content":"[Request interrupted by user]"},"timestamp":"2027-01-01T09:00:11Z"}
        """#
        let lines = SessionTranscript.lines(fromJSONL: text)
        #expect(lines.map(\.kind) == [.user, .tool, .tool, .result, .result, .user, .note, .note, .user, .note])
        #expect(lines.map(\.text).prefix(1) == ["Fix the test"])
        #expect(lines[0].via == .app && lines[5].via == .app && lines[5].text == "and the lint" && lines[8].via == .terminal)
        #expect(lines[3].of == 2 && lines[4].of == 1)
        #expect(lines[6].text == #"Background command "Build" completed"# && lines[6].via == nil)
        #expect(lines[7].text == "merge it" && lines[7].via == .session && lines[7].name == "Сводка")
        #expect(SessionTranscript.entries(lines)[0].authorLines(agent: "Claude Code").place != nil)
    }
}
