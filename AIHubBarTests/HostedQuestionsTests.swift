import Foundation
import Testing
@testable import AIHubBar

/// A question with options (`AskUserQuestion`) in a session AI Hub Bar runs: read from Claude, shown as a card,
/// answered from the Mac, a phone or a linked Mac (AIHubBar-mobile protocol, «A question with options»).
@MainActor
struct HostedQuestionsTests {
    /// The input as Claude Code 2.1.330 sent it (2026-12-04).
    private let input = Data(#"""
        {"questions":[{"question":"Which color?","header":"Color","options":[{"label":"Red","description":"Red"},{"label":"Blue","description":"Blue"}],"multiSelect":false},{"question":"Which sizes?","header":"Sizes","options":[{"label":"S","description":"Small"},{"label":"M","description":"Medium"},{"label":"L","description":"Large"}],"multiSelect":true}]}
        """#.utf8)

    @Test func questionsAreReadAsClaudeSendsThem() throws {
        let questions = try #require(HostedStream.questions(input))
        #expect(questions.count == 2)
        #expect(questions[0] == ApprovalQuestion(question: "Which color?", header: "Color", multi: false,
                                                 options: [.init(label: "Red", description: "Red"), .init(label: "Blue", description: "Blue")]))
        #expect(questions[1].multi && questions[1].options.map(\.label) == ["S", "M", "L"])
    }

    @Test func questionsThatDoNotFitAreNotShown() throws {
        let option = ApprovalQuestion.Option(label: "A")
        let one = ApprovalQuestion(question: "Q", multi: false, options: [option])
        #expect(ApprovalQuestion.fitted([one]) == nil)
        #expect(ApprovalQuestion.fitted([]) == nil)
        let two = ApprovalQuestion(question: "Q", multi: false, options: [option, option, option, option, option])
        #expect(ApprovalQuestion.fitted(Array(repeating: two, count: 5)) == nil)
        #expect(ApprovalQuestion.fitted([two])?.first?.options.count == 4)
        let long = ApprovalQuestion(question: String(repeating: "я", count: 900) + "\u{202E}", header: String(repeating: "h", count: 40),
                                    multi: false, options: [.init(label: String(repeating: "l", count: 100), description: ""), option])
        let cut = try? #require(ApprovalQuestion.fitted([long])?.first)
        #expect(cut?.question.count == ApprovalQuestion.questionLimit && cut?.header?.count == ApprovalQuestion.headerLimit)
        #expect(cut?.options.first?.label.count == ApprovalQuestion.labelLimit && cut?.options.first?.description == nil)
        #expect(HostedStream.questions(Data(#"{"questions":"no"}"#.utf8)) == nil)
    }

    @Test func anAnswerIsOneTextPerQuestion() {
        #expect(ApprovalQuestion.answer(choices: ["S", "L"], own: "") == "S, L")
        #expect(ApprovalQuestion.answer(choices: ["S"], own: "  только M ") == "только M")
        #expect(ApprovalQuestion.answer(choices: [], own: " ") == nil)
    }

    private func decision(_ data: Data) throws -> [String: Any] {
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require((object["response"] as? [String: Any])?["response"] as? [String: Any])
    }

    @Test func claudeIsToldTheAnswersOrToAskInText() throws {
        let tool = HostedStream.questionTool
        let answered = try decision(HostedSessions.reply("r1", tool: tool, input: input, decision: .answers(["Blue", "S, L"])))
        #expect(answered["behavior"] as? String == "allow")
        let updated = try #require(answered["updatedInput"] as? [String: Any])
        #expect(updated["answers"] as? [String: String] == ["Which color?": "Blue", "Which sizes?": "S, L"])
        #expect((updated["questions"] as? [Any])?.count == 2)

        let declined = try decision(HostedSessions.reply("r1", tool: tool, input: input, decision: .deny))
        #expect(declined["behavior"] as? String == "deny" && declined["message"] as? String == HostedStream.questionDeclined)
        // An older app's «Разрешить», or answers that don't match: the agent asks in plain text.
        for wrong in [ApprovalDecision.allow, .answers(["Blue"])] {
            let refused = try decision(HostedSessions.reply("r1", tool: tool, input: input, decision: wrong))
            #expect(refused["behavior"] as? String == "deny" && refused["message"] as? String == HostedStream.questionRefusal)
        }
        // A permission stays a permission: answers don't make it allowed.
        let bash = Data(#"{"command":"npm test"}"#.utf8)
        #expect(try decision(HostedSessions.reply("r2", tool: "Bash", input: bash, decision: .allow))["behavior"] as? String == "allow")
        #expect(try decision(HostedSessions.reply("r2", tool: "Bash", input: bash, decision: .answers(["x"])))["behavior"] as? String == "deny")
    }

    @Test func answersAreWrittenAndReadBack() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "questions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = ApprovalRequest(id: "q1", sessionID: "s1", project: "Ambo", tool: HostedStream.questionTool, summary: "Which color?",
                                      created: Date.now.timeIntervalSince1970, pid: getpid(), agent: "claude",
                                      questions: HostedStream.questions(input))
        try ApprovalFiles.open(request, in: directory)
        #expect(ApprovalFiles.requests(in: directory).first?.questions?.count == 2)
        #expect(ApprovalFiles.answer("q1", answers: ["Blue", "S"], in: directory))
        #expect(ApprovalFiles.answer("q1", in: directory) == .answers(["Blue", "S"]))
        #expect(ApprovalFiles.decision("q1", in: directory) == nil)
        ApprovalFiles.decide("q1", allow: false, in: directory)
        #expect(ApprovalFiles.answer("q1", in: directory) == .deny)
    }

    /// A stand-in for `claude` that asks `AskUserQuestion` on a message and writes down what it was told.
    private func askingClaude(in folder: URL) throws -> URL {
        let script = folder.appending(path: "claude")
        let asked = String(decoding: input, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        try """
        #!/usr/bin/python3 -I
        import json, os, sys
        out = open(os.path.join(os.path.dirname(sys.argv[0]), "got.jsonl"), "a")
        for line in sys.stdin:
            message = json.loads(line)
            out.write(line); out.flush()
            if message.get("type") == "user":
                print(json.dumps({"type": "control_request", "request_id": "q1", "request": {"subtype": "can_use_tool",
                      "tool_name": "AskUserQuestion", "input": json.loads('\(asked)')}}), flush=True)
            elif message.get("type") == "control_response":
                print(json.dumps({"type": "result", "subtype": "success"}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func aQuestionComesAsACardAndTheChoiceGoesBack() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-question-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = try askingClaude(in: folder)
        let approvals = folder.appending(path: "approvals")
        let hosted = HostedSessions()
        hosted.sessionsDirectory = FileManager.default.temporaryDirectory.appending(path: "hosted-rows-\(UUID().uuidString)")
        hosted.claudePath = { claude.path }
        hosted.approvalsDirectory = approvals
        hosted.directory = folder.appending(path: "hosted")

        let id = try hosted.start(folder: folder.path, project: "Ambo", text: "спроси меня")
        defer { hosted.end(id) }
        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let card = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(card.tool == "AskUserQuestion" && card.summary == "Which color?" && card.questions?.count == 2)

        ApprovalFiles.answer(card.id, answers: ["Red", "M, L"], in: approvals)
        await wait { hosted.sessions[id]?.answering == false }
        let got = try String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let answer = try #require(got.last { $0["type"] as? String == "control_response" })
        let response = try #require((answer["response"] as? [String: Any])?["response"] as? [String: Any])
        #expect(response["behavior"] as? String == "allow")
        #expect((response["updatedInput"] as? [String: Any])?["answers"] as? [String: String] == ["Which color?": "Red", "Which sizes?": "M, L"])
    }

    // MARK: The wire

    @Test func aRequestRowCarriesItsQuestionsAndALinkedMacReadsThem() throws {
        let questions = try #require(HostedStream.questions(input))
        let request = ApprovalRequest(id: "q1", sessionID: "s1", project: "Ambo", tool: "AskUserQuestion", summary: "Which color?",
                                      created: 1_764_420_000, pid: nil, agent: "claude", questions: questions)
        let row = try #require(try Mobile.parseJSON(Mobile.request(request, agent: "claude", computer: "C").bytes).object)
        #expect(row["questions"]?.array?.count == 2)
        #expect(Mobile.questions(from: row["questions"]) == questions)
        let plain = ApprovalRequest(id: "r1", sessionID: "s1", project: nil, tool: "Bash", summary: "ls", created: 1, pid: nil)
        #expect(try Mobile.parseJSON(Mobile.request(plain, agent: "claude", computer: "C").bytes).object?["questions"] == nil)
    }

    @Test func thePhoneAnswersAQuestionWithOneTextEach() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        mac.sessions.approvals["s1"] = ApprovalRequest(
            id: "q1", sessionID: "s1", project: "Ambo", tool: "AskUserQuestion", summary: "Which color?",
            created: Date.now.timeIntervalSince1970, pid: nil, agent: "claude", questions: HostedStream.questions(input))
        #expect(await mac.send(.approvalAnswer(id: "q1", allow: true, answers: ["Blue"])) == false)
        #expect(await mac.send(.approvalAnswer(id: "q1", allow: false, answers: ["Blue", "S"])) == false)
        #expect(await mac.send(.approvalAnswer(id: "q1", allow: true, answers: ["Blue", "S"])) == true)
        #expect(mac.lines == ["Mobile: question answered from «iPhone Олега»: AskUserQuestion in Ambo"])
        #expect(!mac.lines.joined().contains("Blue"))

        mac.addRequest("r1", session: "s2")
        #expect(await mac.send(.approvalAnswer(id: "r1", allow: true, answers: ["Да"])) == false)
    }

    @Test func aQuestionsPushHasNoButtons() throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        _ = mac.state.pushEvents()  // The first look only notes what is there.
        mac.sessions.approvals["s1"] = ApprovalRequest(
            id: "q1", sessionID: "s1", project: "Ambo", tool: "AskUserQuestion", summary: "Which color?",
            created: Date.now.timeIntervalSince1970, pid: nil, agent: "claude", questions: HostedStream.questions(input))
        let push = try #require(mac.state.pushEvents().first { $0.kind == .approval })
        #expect(push.request == nil && push.session == "s1" && push.text == "Ambo: Which color?")
    }
}
