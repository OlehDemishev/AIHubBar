import Foundation
import Testing
@testable import AIHubBar

/// Codex sessions AI Hub Bar runs itself through `codex app-server` (SPEC-remote-sessions stage 2): the JSON-RPC lines,
/// the session's row AI Hub Bar writes, the permission and question cards, the queue, «Стоп» and the resume.
@MainActor
struct HostedCodexTests {
    private func object(_ data: Data) throws -> [String: Any] {
        #expect(data.last == 0x0A)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theServerRunsWithItsHooksOff() {
        #expect(CodexAppServer.arguments == ["app-server", "--disable", "hooks"])
    }

    @Test func linesInAreJSONRPC() throws {
        let start = try object(CodexAppServer.threadStart(2, folder: "/p"))
        #expect(start["jsonrpc"] as? String == "2.0" && start["id"] as? Int == 2 && start["method"] as? String == "thread/start")
        #expect((start["params"] as? [String: Any])?["cwd"] as? String == "/p")

        let resume = try object(CodexAppServer.threadResume(3, thread: "th", folder: "/p"))
        #expect((resume["params"] as? [String: Any])?["threadId"] as? String == "th")

        let turn = try object(CodexAppServer.turnStart(4, thread: "th", text: "добавь тесты"))
        let input = try #require((turn["params"] as? [String: Any])?["input"] as? [[String: Any]])
        #expect(input.first?["type"] as? String == "text" && input.first?["text"] as? String == "добавь тесты")

        let stop = try object(CodexAppServer.turnInterrupt(5, thread: "th", turn: "t1"))
        #expect(stop["method"] as? String == "turn/interrupt" && (stop["params"] as? [String: Any])?["turnId"] as? String == "t1")

        #expect(try object(CodexAppServer.notification("initialized"))["id"] == nil)

        let accept = try object(CodexAppServer.decision(.number(0), .allow))
        #expect(accept["id"] as? Int == 0 && (accept["result"] as? [String: Any])?["decision"] as? String == "accept")
        for no: ApprovalDecision? in [.deny, nil, .answers(["x"])] {
            #expect((try object(CodexAppServer.decision(.text("r"), no))["result"] as? [String: Any])?["decision"] as? String == "decline")
        }

        let answers = try object(CodexAppServer.answers(.number(7), ids: ["q1", "q2"], .answers(["В памяти", "Юнит, UI"])))
        let map = try #require((answers["result"] as? [String: Any])?["answers"] as? [String: [String: [String]]])
        #expect(map == ["q1": ["answers": ["В памяти"]], "q2": ["answers": ["Юнит, UI"]]])
        let none = try object(CodexAppServer.answers(.number(7), ids: ["q1"], .deny))
        #expect(((none["result"] as? [String: Any])?["answers"] as? [String: Any])?.isEmpty == true)

        let refused = try object(CodexAppServer.error(.number(9), message: "no"))
        #expect((refused["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    /// Lines as Codex 0.173.0 wrote them (2026-12-04), shortened.
    @Test func linesOutAreRead() {
        if case let .response(id, result, error) = CodexAppServer.event(#"{"id":2,"result":{"thread":{"id":"th-1","path":"/r.jsonl"}}}"#) {
            #expect(id == 2 && error == nil && CodexAppServer.thread(result) == .init(id: "th-1", path: "/r.jsonl"))
        } else {
            Issue.record("not a response")
        }
        if case let .response(id, _, error) = CodexAppServer.event(#"{"id":3,"error":{"code":-1,"message":"bad"}}"#) {
            #expect(id == 3 && error == "bad")
        } else {
            Issue.record("not a response")
        }
        #expect(CodexAppServer.thread(Data(#"{"thread":{"id":"th-1","path":null}}"#.utf8)) == .init(id: "th-1", path: nil))
        #expect(CodexAppServer.turn(Data(#"{"turn":{"id":"t1","items":[],"status":"inProgress"}}"#.utf8)) == "t1")

        let approval = CodexAppServer.event(#"{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"th-1","turnId":"t1","itemId":"call_1","command":"/bin/zsh -lc 'touch made.txt'","startedAtMs":1}}"#)
        #expect(approval == .approval(.init(id: .number(0), tool: "Bash", summary: "/bin/zsh -lc 'touch made.txt'", item: "call_1")))
        let patch = CodexAppServer.event(#"{"id":"p","method":"item/fileChange/requestApproval","params":{"threadId":"th-1","turnId":"t1","itemId":"call_2","startedAtMs":1}}"#)
        #expect(patch == .approval(.init(id: .text("p"), tool: "apply_patch", summary: "", item: "call_2")))
        #expect(CodexAppServer.event(#"{"method":"item/started","params":{"item":{"type":"fileChange","id":"call_2","status":"inProgress","changes":[{"path":"/p/a.swift","kind":"add","diff":""}]}}}"#)
            == .files(item: "call_2", paths: ["/p/a.swift"]))
        #expect(CodexAppServer.filesSummary(["/p/a.swift", "/p/b.swift", "/p/c.swift", "/p/d.swift"]) == "a.swift, b.swift, c.swift +1")

        let question = CodexAppServer.event(#"{"id":5,"method":"item/tool/requestUserInput","params":{"threadId":"th-1","turnId":"t1","itemId":"i","isBlocking":true,"questions":[{"id":"q1","header":"Кэш","question":"Где хранить кэш?","options":[{"label":"В памяти","description":"Быстро"},{"label":"На диске","description":"Надолго"}]}]}}"#)
        guard case .questions(let asked) = question else {
            Issue.record("not questions: \(question)")
            return
        }
        #expect(asked.ids == ["q1"] && asked.shown?.first?.question == "Где хранить кэш?" && asked.shown?.first?.options.count == 2)
        // A question without options doesn't fit a card.
        let free = CodexAppServer.event(#"{"id":6,"method":"item/tool/requestUserInput","params":{"questions":[{"id":"q","header":"","question":"Имя?","options":null}]}}"#)
        if case .questions(let asked) = free { #expect(asked.shown == nil) } else { Issue.record("not questions") }

        #expect(CodexAppServer.event(#"{"id":8,"method":"mcpServer/elicitation/request","params":{}}"#)
            == .unsupported(id: .number(8), method: "mcpServer/elicitation/request"))
        #expect(CodexAppServer.event(#"{"method":"turn/started","params":{"threadId":"th-1","turn":{"id":"t1","items":[],"status":"inProgress"}}}"#) == .turnStarted(turn: "t1"))
        #expect(CodexAppServer.event(#"{"method":"turn/completed","params":{"threadId":"th-1","turn":{"id":"t1","items":[],"status":"failed"}}}"#) == .turnEnded(turn: "t1", failed: true))
        #expect(CodexAppServer.event(#"{"method":"item/started","params":{"item":{"type":"commandExecution","id":"c","command":"npm test","commandActions":[],"cwd":"/p","status":"inProgress"}}}"#)
            == .action(tool: "Bash", target: "npm test"))
        #expect(CodexAppServer.event(#"{"method":"item/agentMessage/delta","params":{}}"#) == .other)
        #expect(CodexAppServer.event("not json") == .other)
    }

    private func session(_ directory: URL, _ id: String) throws -> Session {
        try JSONDecoder().decode(Session.self, from: Data(contentsOf: directory.appending(path: "\(id).json")))
    }

    @Test func theRowReadsAsACodexSession() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "hosted-row-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let row = HostedRow(directory: directory, id: "th-1")
        row.apply(.started(folder: "/p/Ambo", project: "Ambo", transcript: "/r.jsonl", pid: getpid()))
        var read = try session(directory, "th-1")
        #expect(read.agent == .codex && read.state == .done && read.cwd == "/p/Ambo" && read.project == "Ambo")
        #expect(read.transcriptPath == "/r.jsonl" && read.claudePID == getpid() && read.startedAt != nil)

        row.apply(.prompt("  почини\n тест  "))
        row.apply(.action(tool: "Bash", target: "npm test"))
        read = try session(directory, "th-1")
        #expect(read.state == .running && read.lastPrompt == "почини тест" && read.firstPrompt == "почини тест")
        #expect(read.lastTool == "Bash" && read.lastTarget == "npm test")

        row.apply(.waiting(tool: "Bash"))
        read = try session(directory, "th-1")
        #expect(read.state == .waiting && read.message != nil)

        row.apply(.turnEnded(failed: false))
        read = try session(directory, "th-1")
        #expect(read.state == .done && read.message == nil && read.lastTool == nil)

        row.apply(.prompt("второе"))
        #expect(try session(directory, "th-1").firstPrompt == "почини тест")
        row.apply(.ended)
        #expect(try session(directory, "th-1").state == .ended)
    }

    /// A stand-in for `codex app-server`: the first message asks to run a command, the second asks a question; each
    /// answer is written down, then the turn ends. A third message is held until `turn/interrupt`.
    private func fakeCodex(in folder: URL) throws -> URL {
        let script = folder.appending(path: "codex")
        try """
        #!/usr/bin/python3 -I
        import json, os, sys
        here = os.path.dirname(sys.argv[0])
        out = open(os.path.join(here, "got.jsonl"), "a")
        out.write(json.dumps({"argv": sys.argv[1:], "hosted": os.environ.get("AIHUBBAR_HOSTED")}) + "\\n"); out.flush()
        def send(o): print(json.dumps(o), flush=True)
        turns = 0
        for line in sys.stdin:
            m = json.loads(line)
            out.write(line); out.flush()
            method = m.get("method")
            if method == "initialize":
                send({"id": m["id"], "result": {"userAgent": "fake"}})
            elif method in ("thread/start", "thread/resume"):
                thread = m["params"].get("threadId", "th-1")
                send({"id": m["id"], "result": {"thread": {"id": thread, "path": os.path.join(here, "rollout.jsonl")}}})
            elif method == "turn/start":
                turns += 1
                turn = "t%d" % turns
                send({"id": m["id"], "result": {"turn": {"id": turn, "items": [], "status": "inProgress"}}})
                send({"method": "turn/started", "params": {"threadId": "th-1", "turn": {"id": turn, "items": [], "status": "inProgress"}}})
                if turns == 1:
                    send({"method": "item/started", "params": {"item": {"type": "commandExecution", "id": "c1", "command": "npm test", "commandActions": [], "cwd": here, "status": "inProgress"}}})
                    send({"id": 100, "method": "item/commandExecution/requestApproval", "params": {"threadId": "th-1", "turnId": turn, "itemId": "c1", "command": "npm test", "startedAtMs": 1}})
                elif turns == 2:
                    send({"id": 101, "method": "item/tool/requestUserInput", "params": {"threadId": "th-1", "turnId": turn, "itemId": "u", "isBlocking": True,
                          "questions": [{"id": "q1", "header": "Кэш", "question": "Где хранить кэш?", "options": [{"label": "В памяти", "description": "Быстро"}, {"label": "На диске", "description": "Надолго"}]}]}})
                    send({"id": 102, "method": "mcpServer/elicitation/request", "params": {}})
            elif method == "turn/interrupt":
                send({"id": m["id"], "result": {}})
                send({"method": "turn/completed", "params": {"threadId": "th-1", "turn": {"id": m["params"]["turnId"], "items": [], "status": "interrupted"}}})
            elif "id" in m and "method" not in m and m["id"] in (100, 101):
                send({"method": "turn/completed", "params": {"threadId": "th-1", "turn": {"id": "t%d" % turns, "items": [], "status": "completed"}}})
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func got(_ folder: URL) -> [[String: Any]] {
        ((try? String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private func make(_ folder: URL, codex: URL) -> HostedSessions {
        let hosted = HostedSessions()
        hosted.codexPath = { codex.path }
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        return hosted
    }

    @Test func aCodexSessionAsksAsCardsAndTakesAnswers() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = make(folder, codex: try fakeCodex(in: folder))
        let approvals = hosted.approvalsDirectory, rows = hosted.sessionsDirectory

        let id = try await hosted.start(.codex, folder: folder.path, project: "Ambo", text: "почини тест")
        #expect(id == "th-1" && hosted.isHosted(id) && hosted.sessions[id]?.agent == .codex && hosted.sessions[id]?.answering == true)
        #expect(got(folder).first?["argv"] as? [String] == ["app-server", "--disable", "hooks"])
        #expect(got(folder).first?["hosted"] as? String == "1")

        // A command to allow: the card, the row waiting, «Разрешить» → accept.
        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let card = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(card.sessionID == id && card.tool == "Bash" && card.summary == "npm test" && card.agent == "codex" && card.questions == nil)
        #expect(try session(rows, id).state == .waiting)
        ApprovalFiles.decide(card.id, allow: true, in: approvals)
        await wait { hosted.sessions[id]?.answering == false }
        let accepted = try #require(got(folder).last { $0["id"] as? Int == 100 })
        #expect((accepted["result"] as? [String: Any])?["decision"] as? String == "accept")
        #expect(ApprovalFiles.requests(in: approvals).isEmpty)
        let row = try session(rows, id)
        #expect(row.state == .done && row.agent == .codex && row.lastPrompt == "почини тест" && row.transcriptPath?.hasSuffix("rollout.jsonl") == true)

        // A question: the card with options, the answers back under Codex's ids; MCP's own request is refused.
        #expect(hosted.send(id, "сделай кэш"))
        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let question = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(question.questions?.first?.question == "Где хранить кэш?" && question.summary == "Где хранить кэш?")
        #expect(ApprovalFiles.answer(question.id, answers: ["На диске"], in: approvals))
        await wait { hosted.sessions[id]?.answering == false }
        let answered = try #require(got(folder).last { $0["id"] as? Int == 101 })
        #expect(((answered["result"] as? [String: Any])?["answers"] as? [String: [String: [String]]]) == ["q1": ["answers": ["На диске"]]])
        let refused = try #require(got(folder).last { $0["id"] as? Int == 102 })
        #expect(refused["error"] != nil)

        // A message held by Codex, and one queued behind it; «Стоп» stops both.
        #expect(hosted.send(id, "третье"))
        #expect(hosted.send(id, "в очереди"))
        await wait { got(folder).contains { $0["method"] as? String == "turn/start" && (($0["params"] as? [String: Any])?["input"] as? [[String: Any]])?.first?["text"] as? String == "третье" } }
        #expect(hosted.interrupt(id))
        await wait { hosted.sessions[id]?.answering == false }
        #expect(got(folder).contains { $0["method"] as? String == "turn/interrupt" })
        try await Task.sleep(for: .milliseconds(200))
        #expect(!got(folder).contains { (($0["params"] as? [String: Any])?["input"] as? [[String: Any]])?.first?["text"] as? String == "в очереди" })

        hosted.end(id)
        await wait { !hosted.isHosted(id) }
        #expect(!hosted.isHosted(id) && !hosted.send(id, "ещё"))
        #expect(try session(rows, id).state == .ended)
    }

    @Test func aMessageSentWhileItAnswersWaitsItsTurn() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-codex-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = make(folder, codex: try fakeCodex(in: folder))
        let id = try await hosted.start(.codex, folder: folder.path, project: "Ambo", text: "первое")
        defer { hosted.end(id) }
        #expect(hosted.send(id, "второе"))
        let starts = { self.got(folder).filter { $0["method"] as? String == "turn/start" }.count }
        await wait { !ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty }
        // The second waits while the first answers.
        #expect(starts() == 1)
        let card = try #require(ApprovalFiles.requests(in: hosted.approvalsDirectory).first)
        ApprovalFiles.decide(card.id, allow: false, in: hosted.approvalsDirectory)
        await wait { starts() == 2 }
        #expect(starts() == 2)
        let declined = try #require(got(folder).last { $0["id"] as? Int == 100 })
        #expect((declined["result"] as? [String: Any])?["decision"] as? String == "decline")
        #expect(hosted.sessions[id]?.answering == true)
    }

    @Test func aQuitKeepsACodexSessionAndTheLaunchResumesItsThread() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-codex-quit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = try fakeCodex(in: folder)
        let first = make(folder, codex: codex)
        let id = try await first.start(.codex, folder: folder.path, project: "Ambo", text: nil)
        first.quit(keep: true)
        await wait { !first.isHosted(id) }
        let kept = try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: first.directory.appending(path: "sessions.json")))
        #expect(kept == [HostedSessions.Kept(id: id, folder: folder.path, project: "Ambo", agent: "codex")])

        let second = make(folder, codex: codex)
        second.restore()
        await wait { second.isHosted(id) }
        #expect(second.isHosted(id) && second.sessions[id]?.agent == .codex)
        #expect(got(folder).contains { $0["method"] as? String == "thread/resume" && ($0["params"] as? [String: Any])?["threadId"] as? String == id })
        second.quit(keep: false)
        await wait { !second.isHosted(id) }
        #expect(try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: second.directory.appending(path: "sessions.json"))).isEmpty)
    }

    @Test func withoutCodexNothingStarts() async {
        let hosted = HostedSessions()
        hosted.codexPath = { nil }
        await #expect(throws: (any Error).self) { try await hosted.start(.codex, folder: "/tmp", project: "x", text: "y") }
        #expect(hosted.sessions.isEmpty)
    }
}

/// The same against the real `codex app-server` — off unless `AIHB_CODEX_LIVE` names a scratch folder (pass it to
/// xcodebuild as `TEST_RUNNER_AIHB_CODEX_LIVE=<folder>`; `codex` from Homebrew, signed in). One short message: Codex
/// creates a file, any permission it asks is allowed through the card, and the row names its rollout.
@MainActor
struct HostedCodexLiveTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AIHB_CODEX_LIVE"]

    @Test(.enabled(if: folder != nil), .timeLimit(.minutes(3))) func aRealCodexSessionAnswers() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hosted = HostedSessions()
        hosted.codexPath = { "/opt/homebrew/bin/codex" }
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        let id = try await hosted.start(.codex, folder: folder.path, project: "Live",
                                        text: "Run the shell command `touch made.txt` in the current folder, then reply with the single word done.")
        defer { hosted.end(id) }
        var allowed: [String] = []
        for _ in 0..<600 where hosted.sessions[id]?.answering == true {
            for card in ApprovalFiles.requests(in: hosted.approvalsDirectory) where !allowed.contains(card.id) {
                allowed.append(card.id)
                ApprovalFiles.decide(card.id, allow: true, in: hosted.approvalsDirectory)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(hosted.sessions[id]?.answering == false)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "made.txt").path))
        let row = try JSONDecoder().decode(Session.self, from: Data(contentsOf: hosted.sessionsDirectory.appending(path: "\(id).json")))
        #expect(row.agent == .codex && row.state == .done)
        let rollout = try #require(row.transcriptPath)
        #expect(FileManager.default.fileExists(atPath: rollout))
        let read = await SessionTranscriptCache.shared.lines(of: URL(fileURLWithPath: rollout))
        #expect(!read.lines.isEmpty)
        print("live: \(id), cards allowed \(allowed.count), log lines \(read.lines.count), rollout \(rollout)")
    }
}
