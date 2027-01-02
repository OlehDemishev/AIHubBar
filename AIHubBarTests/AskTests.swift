import Foundation
import Testing
@testable import AIHubBar

/// Questions and plans in sessions open elsewhere (SPEC-session-window stage 4): what the hook asks, what it lets through,
/// and what another device gets.
struct AskTests {
    private struct Harness {
        let dir: URL
        var approvals: URL { dir.appending(path: "approvals") }

        init() throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "ask-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try HookScript.write(to: dir.appending(path: "aihubbar-hook.py"))
            ApprovalFiles.touchAlive(in: approvals)
        }

        func send(_ tool: String, _ input: Data, mode: String = "default", event: String = "PermissionRequest") async throws -> ProcessResult {
            let data = try JSONSerialization.data(withJSONObject: [
                "session_id": "abc-123", "hook_event_name": event, "cwd": "/Users/me/Projects/Ambo",
                "permission_mode": mode, "tool_name": tool, "tool_input": try JSONSerialization.jsonObject(with: input)])
            return try await ProcessRunner.run(dir.appending(path: "aihubbar-hook.py").path,
                                               ["--projects-dir", "/Users/me/Projects", "--sessions-dir", dir.appending(path: "sessions").path],
                                               input: data, timeout: .seconds(20))
        }

        func request() async throws -> ApprovalRequest {
            for _ in 0..<400 {
                if let request = ApprovalFiles.requests(in: approvals).first { return request }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw CancellationError()
        }

        func decision(_ result: ProcessResult) throws -> [String: Any]? {
            guard !result.stdout.isEmpty else { return nil }
            let json = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any]
            return (json?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        }
    }

    private static func json(_ input: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: input) }
    private static func object(_ input: Data) -> NSDictionary? { try? JSONSerialization.jsonObject(with: input) as? NSDictionary }

    private static let question = json(["questions": [
        ["question": "Which colour?", "header": "Colour", "multiSelect": false,
         "options": [["label": "Red", "description": "Warm"], ["label": "Blue", "description": "Cold"]]],
    ]])

    @Test func anAnswerGoesBackWithTheInputUnchanged() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        async let result = h.send("AskUserQuestion", Self.question)
        let request = try await h.request()
        #expect(request.questions?.first?.options.map(\.label) == ["Red", "Blue"] && !request.thisMac && !request.thereOnly)
        #expect(request.summary == "Which colour?")
        ApprovalFiles.answer(request.id, answers: ["Blue"], in: h.approvals)
        let decision = try #require(try h.decision(try await result))
        #expect(decision["behavior"] as? String == "allow")
        var input = try #require(decision["updatedInput"] as? [String: Any])
        #expect(input.removeValue(forKey: "answers") as? [String: String] == ["Which colour?": "Blue"])
        #expect(input as NSDictionary == Self.object(Self.question))
    }

    /// An older app's or a notification's «Разрешить» answers nothing; neither do answers that don't fit.
    @Test(arguments: [true, false]) func aPlainAllowAnswersNoQuestion(plain: Bool) async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        async let result = h.send("AskUserQuestion", Self.question)
        let id = try await h.request().id
        if plain { ApprovalFiles.decide(id, allow: true, in: h.approvals) } else { ApprovalFiles.answer(id, answers: ["Blue", "Red"], in: h.approvals) }
        #expect(try h.decision(try await result) == nil)
    }

    @Test func aPlanIsApprovedOnlyAsAPlan() async throws {
        let words = "# Move the button\n\n1. Edit `View.swift`", plan = Self.json(["plan": words])
        for (answer, behavior) in [(0, "allow"), (1, "deny"), (2, "")] {
            let h = try Harness()
            defer { try? FileManager.default.removeItem(at: h.dir) }
            // The mode before plan mode comes from the session's own record.
            _ = try await h.send("Read", Self.json([:]), mode: "default", event: "PreToolUse")
            async let result = h.send("ExitPlanMode", plan, mode: "plan")
            let request = try await h.request()
            #expect(request.plan == words && request.summary == "Move the button" && !request.thisMac)
            switch answer {
            case 0: ApprovalFiles.answerPlan(request.id, change: nil, in: h.approvals)
            case 1: ApprovalFiles.answerPlan(request.id, change: "Keep the icon", in: h.approvals)
            default: ApprovalFiles.decide(request.id, allow: true, in: h.approvals)
            }
            let decision = try h.decision(try await result)
            #expect(decision?["behavior"] as? String ?? "" == behavior)
            if answer == 0 { #expect(decision?["updatedInput"] as? NSDictionary == Self.object(plan)) }
            if answer == 1 { #expect((decision?["message"] as? String)?.contains("Keep the icon") == true) }
        }
    }

    /// A session that acts without asking, or whose mode before the plan isn't known, is answered on this Mac only.
    @Test(arguments: ["bypassPermissions", "plan"]) func aSessionThatActsWithoutAskingStaysHere(mode: String) async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        async let result = h.send("AskUserQuestion", Self.question, mode: mode)
        let request = try await h.request()
        #expect(request.thisMac && request.questions != nil)
        let sent = request.elsewhere()
        #expect(sent.thereOnly && sent.questions == nil && sent.summary == "Which colour?")
        ApprovalFiles.decide(request.id, allow: false, in: h.approvals)
        _ = try await result
    }

    @Test func whatACardCantShowWholeIsAnsweredThere() async throws {
        for input in [Self.json(["questions": [["question": "Q", "options": [["label": "A", "preview": "<b>"], ["label": "B"]]]]]),
                      Self.json(["questions": [Any]()]),
                      Self.json(["questions": [["question": String(repeating: "q", count: 600), "options": [["label": "A"], ["label": "B"]]]]])] {
            let h = try Harness()
            defer { try? FileManager.default.removeItem(at: h.dir) }
            async let result = h.send("AskUserQuestion", input)
            let request = try await h.request()
            #expect(request.thereOnly && request.questions == nil && !request.isPlain)
            ApprovalFiles.decide(request.id, allow: false, in: h.approvals)
            _ = try await result
        }
    }

    @Test func theWireSaysWhatADeviceMayAnswer() throws {
        var request = ApprovalRequest(id: "a", sessionID: "s", tool: "ExitPlanMode", summary: "Plan", created: 1, plan: "# Plan")
        func wire(_ request: ApprovalRequest) -> String { Mobile.request(request, agent: "claude", computer: "c").text }
        #expect(wire(request).contains("\"plan\":\"# Plan\""))
        request.plan = String(repeating: "п", count: ApprovalRequest.wirePlanLimit / 2 + 1)
        #expect(wire(request).contains("\"there_only\":true") && !wire(request).contains("\"plan\":"))
        #expect(request.elsewhere(plan: 0).thereOnly)
        #expect(!wire(ApprovalRequest(id: "a", sessionID: "s", tool: "Bash", summary: "ls", created: 1, thisMac: true)).contains("there_only"))
    }

    @MainActor @Test func aDeviceCantAnswerWhatIsForThisMac() throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let sessions = SessionStore(directory: h.dir.appending(path: "sessions"), approvalsDirectory: h.approvals)
        sessions.approvals["s"] = ApprovalRequest(id: "a", sessionID: "s", tool: "ExitPlanMode", summary: "Plan", created: 1, plan: "# Plan", thisMac: true)
        ActionJournal.$origin.withValue(.phone("iPhone")) { sessions.answerPlan(requestID: "a", change: nil) }
        #expect(ApprovalFiles.answer("a", in: h.approvals) == nil && sessions.approvals["s"] != nil)
        sessions.decide(requestID: "a", allow: true)
        #expect(ApprovalFiles.answer("a", in: h.approvals) == nil, "a plain «Разрешить» approves no plan")
        sessions.answerPlan(requestID: "a", change: nil)
        #expect(ApprovalFiles.answer("a", in: h.approvals) == .approvePlan)
    }
}
