import Foundation
import Testing
@testable import AIHubBar

/// «Остановить после шага» (SPEC-session-window stage 7): what the hook does with the note, and who may leave one.
struct SessionStopTests {
    private struct Harness {
        let dir: URL
        var stops: URL { dir.appending(path: "stops") }
        var sessions: URL { dir.appending(path: "sessions") }

        init() throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "stop-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try HookScript.write(to: dir.appending(path: "aihubbar-hook.py"))
        }

        /// What the hook prints; empty — the agent goes on.
        func send(_ event: String, _ more: [String: Any] = [:], agent: String? = nil) async throws -> String {
            var fields: [String: Any] = ["session_id": "abc-123", "hook_event_name": event, "cwd": "/Users/me/Projects/Ambo"]
            if event == "PostToolUse" { fields.merge(["tool_name": "Bash", "tool_input": ["command": "npm test"]]) { $1 } }
            let result = try await ProcessRunner.run(
                dir.appending(path: "aihubbar-hook.py").path,
                ["--projects-dir", "/Users/me/Projects", "--sessions-dir", sessions.path] + (agent.map { ["--agent", $0] } ?? []),
                input: JSONSerialization.data(withJSONObject: fields.merging(more) { $1 }), timeout: .seconds(20))
            return String(decoding: result.stdout, as: UTF8.self)
        }

        func state() throws -> String? {
            let record = try JSONSerialization.jsonObject(with: Data(contentsOf: sessions.appending(path: "abc-123.json"))) as? [String: Any]
            return record?["state"] as? String
        }
    }

    @Test func theAnswerEndsAfterTheStepOnce() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        #expect(try await h.send("UserPromptSubmit", ["prompt": "Go"]).isEmpty)
        #expect(try await h.send("PostToolUse").isEmpty)
        #expect(SessionStops.ask("abc-123", in: h.stops) && SessionStops.isAsked("abc-123", in: h.stops))
        // The same step again within a minute: written nothing otherwise, but the note is never passed over.
        let said = try JSONSerialization.jsonObject(with: Data(try await h.send("PostToolUse").utf8)) as? [String: Any]
        #expect(said?["continue"] as? Bool == false && said?.count == 2)
        #expect(try h.state() == "done" && !SessionStops.isAsked("abc-123", in: h.stops))
        #expect(try await h.send("PostToolUse").isEmpty)
    }

    @Test func aSubagentsStepAndAnotherAgentLeaveTheNote() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        SessionStops.ask("abc-123", in: h.stops)
        #expect(try await h.send("PostToolUse", ["agent_id": "a1"]).isEmpty)
        #expect(try await h.send("PostToolUse", agent: "codex").isEmpty)
        #expect(SessionStops.isAsked("abc-123", in: h.stops))
    }

    @Test func aNoteNoStepTookIsOverWithTheAnswer() async throws {
        for event in ["Stop", "UserPromptSubmit"] {
            let h = try Harness()
            defer { try? FileManager.default.removeItem(at: h.dir) }
            SessionStops.ask("abc-123", in: h.stops)
            #expect(try await h.send(event, ["prompt": "Go"]).isEmpty)
            #expect(!SessionStops.isAsked("abc-123", in: h.stops))
            #expect(try await h.send("PostToolUse").isEmpty)
        }
    }

    @Test func anOldNoteStopsNothing() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        SessionStops.ask("abc-123", in: h.stops)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-2 * 3600)], ofItemAtPath: h.stops.appending(path: "abc-123").path)
        #expect(!SessionStops.isAsked("abc-123", in: h.stops))
        #expect(try await h.send("PostToolUse").isEmpty)
    }

    @Test func aSessionsNameCannotLeadOutOfTheFolder() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["../x", "a/b", "", "..", String(repeating: "a", count: 129)] { #expect(!SessionStops.ask(name, in: dir)) }
    }

    @Test func aDeviceIsToldWhereItWorks() throws {
        func session(_ agent: String) throws -> Session {
            try JSONDecoder().decode(Session.self, from: Data(#"{"session_id": "s", "state": "running", "updated_at": "2026-12-25T10:00:00Z", "agent": "\#(agent)"}"#.utf8))
        }
        let claude = SessionStore.Item(session: try session("claude"), state: .running)
        #expect(SessionStore.stopsAfterStep(claude))
        #expect(!SessionStore.stopsAfterStep(SessionStore.Item(session: try session("claude"), state: .done)))
        #expect(!SessionStore.stopsAfterStep(SessionStore.Item(session: try session("codex"), state: .running)))
        let row = try Mobile.parseJSON(Mobile.session(claude, computer: "C", stopsAfterStep: true, stopping: true).bytes).object
        #expect(row?["stops_after_step"]?.bool == true && row?["stopping"]?.bool == true)
        #expect(try Mobile.parseJSON(Mobile.session(claude, computer: "C").bytes).object?["stops_after_step"] == nil)
    }

    @Test func theConversationSaysItWasStopped() {
        let record = #"{"type":"attachment","isSidechain":false,"attachment":{"type":"hook_stopped_continuation","message":"Stopped from AI Hub Bar"}}"#
        #expect(SessionTranscript.lines(fromJSONL: record).map(\.kind) == [.note])
    }
}
