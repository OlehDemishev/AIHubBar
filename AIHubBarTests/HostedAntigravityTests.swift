import Foundation
import Testing
@testable import AIHubBar

/// Antigravity sessions AI Hub Bar runs through `agy acp` (SPEC-session-window.md, «Antigravity»): the protocol lines,
/// the cards, the turn, the open-elsewhere check, the device rule, closed conversations and the transcript. A stand-in
/// plays `agy`; no test reads the real `~/.gemini`.
@MainActor
struct HostedAntigravityTests {
    private static let conversation = "0f6f3b1a-8f0e-4f4e-9d55-1d2c6a7b8c9d"

    private func object(_ data: Data) throws -> [String: Any] {
        #expect(data.last == 0x0A)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Protocol

    @Test func linesInAreJSONRPC() throws {
        #expect(AntigravityACP.arguments == ["acp"] && AntigravityACP.mode == "default")
        let start = try object(AntigravityACP.newSession(2, folder: "/p"))
        #expect(start["method"] as? String == "session/new" && (start["params"] as? [String: Any])?["cwd"] as? String == "/p")
        let mode = try object(AntigravityACP.setMode(3, session: "s"))
        #expect((mode["params"] as? [String: Any])?["modeId"] as? String == "default")
        let stop = try object(AntigravityACP.cancel(session: "s"))
        #expect(stop["method"] as? String == "session/cancel" && stop["id"] == nil)
    }

    @Test func onlyAllowAllows() throws {
        let asked = AntigravityACP.Permission(id: .text("1"), tool: "Bash", summary: "x", allowOnce: "allow", rejectOnce: "deny")
        func outcome(_ decision: ApprovalDecision?) throws -> [String: Any]? {
            (try object(AntigravityACP.decision(asked, decision))["result"] as? [String: Any])?["outcome"] as? [String: Any]
        }
        #expect(try outcome(.allow)?["optionId"] as? String == "allow")
        // A refusal, a wrong kind of answer, nobody answering: all deny.
        for no: ApprovalDecision? in [.deny, .answers(["x"]), nil] {
            #expect(try outcome(no)?["optionId"] as? String == "deny")
        }
        let cancelled = (try object(AntigravityACP.cancelled(asked.id))["result"] as? [String: Any])?["outcome"] as? [String: Any]
        #expect(cancelled?["outcome"] as? String == "cancelled" && cancelled?["optionId"] == nil)
    }

    @Test func linesOutAreRead() {
        let permission = AntigravityACP.event(#"{"jsonrpc":"2.0","id":"1","method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"t","name":"run_command","kind":"execute","rawInput":{"CommandLine":"touch a"}},"options":[{"optionId":"allow","kind":"allow_once","name":"Allow"},{"optionId":"deny","kind":"reject_once","name":"Deny"}]}}"#)
        #expect(permission == .permission(.init(id: .text("1"), tool: "Bash", summary: "touch a", allowOnce: "allow", rejectOnce: "deny")))
        guard case let .response(id, _, error, code) = AntigravityACP.event(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}"#) else {
            Issue.record("not a response")
            return
        }
        #expect(id == 2 && error == "Authentication required" && code == AntigravityACP.authRequired)
        #expect(AntigravityACP.event("not json") == .other)
        if case .unsupported = AntigravityACP.event(#"{"id":7,"method":"fs/read_text_file","params":{}}"#) {} else {
            Issue.record("a request we don't answer must be refused, not ignored")
        }
    }

    // MARK: A run

    /// A stand-in for `agy acp`. By the message: «команда» asks to run one, «вопрос» asks a question, «держи» keeps the
    /// answer until the next message (answering the earlier one at once, as agy does) or `session/cancel`. A file
    /// `signed-out` beside it: no sign-in.
    private func fakeAgy(in folder: URL) throws -> URL {
        let script = folder.appending(path: "agy")
        try write("""
        #!/usr/bin/python3 -I
        import json, os, sys
        here = os.path.dirname(sys.argv[0])
        out = open(os.path.join(here, "got.jsonl"), "a")
        out.write(json.dumps({"argv": sys.argv[1:], "hosted": os.environ.get("AIHUBBAR_HOSTED")}) + "\\n"); out.flush()
        def send(o): print(json.dumps(dict(o, jsonrpc="2.0")), flush=True)
        def end(i, why="end_turn"): send({"id": i, "result": {"stopReason": why}})
        held = None
        asking = None
        for line in sys.stdin:
            m = json.loads(line)
            out.write(line); out.flush()
            method = m.get("method")
            if method == "initialize":
                send({"id": m["id"], "result": {"protocolVersion": 1}})
            elif method == "session/new":
                if os.path.exists(os.path.join(here, "signed-out")):
                    send({"id": m["id"], "error": {"code": -32000, "message": "Authentication required"}})
                else:
                    send({"id": m["id"], "result": {"sessionId": "\(Self.conversation)"}})
            elif method in ("session/load", "session/set_mode", "session/set_model"):
                send({"id": m["id"], "result": {}})
            elif method == "session/prompt":
                text = m["params"]["prompt"][0]["text"]
                if held is not None:
                    end(held); held = m["id"]
                elif text == "команда":
                    asking = m["id"]
                    send({"id": "1", "method": "session/request_permission", "params": {"toolCall": {"name": "run_command", "rawInput": {"CommandLine": "npm test"}},
                          "options": [{"optionId": "allow", "kind": "allow_once"}, {"optionId": "deny", "kind": "reject_once"}]}})
                elif text == "вопрос":
                    asking = m["id"]
                    send({"id": "2", "method": "elicitation/create", "params": {"message": "?", "requestedSchema": {"type": "object", "properties":
                          {"q1": {"type": "string", "title": "Где хранить кэш?", "oneOf": [{"const": "1", "title": "В памяти"}, {"const": "2", "title": "На диске"}]}}}}})
                elif text == "отказ":
                    send({"id": m["id"], "error": {"code": -32602, "message": "no"}})
                elif text == "умри":
                    sys.exit(1)
                elif text == "держи":
                    held = m["id"]
                else:
                    end(m["id"])
            elif method == "session/cancel":
                if held is not None:
                    end(held, "cancelled"); held = None
            elif method is None and m.get("id") in ("1", "2"):
                end(asking)
        """, to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func make(_ folder: URL, open: @escaping @Sendable (String) -> Bool? = { _ in false }) throws -> HostedSessions {
        let agy = try fakeAgy(in: folder)
        let hosted = HostedSessions()
        hosted.antigravityPath = { agy.path }
        hosted.antigravityHome = AntigravityHome(folder: folder.appending(path: "gemini"))
        hosted.antigravityIsOpen = open
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        return hosted
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func got(_ folder: URL) -> [[String: Any]] {
        ((try? String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private func prompts(_ folder: URL) -> [String] {
        got(folder).filter { $0["method"] as? String == "session/prompt" }.compactMap {
            (($0["params"] as? [String: Any])?["prompt"] as? [[String: Any]])?.first?["text"] as? String
        }
    }

    private func row(_ hosted: HostedSessions, _ id: String) throws -> Session {
        try JSONDecoder().decode(Session.self, from: Data(contentsOf: hosted.sessionsDirectory.appending(path: "\(id).json")))
    }

    @Test func aSessionAsksAsCardsAndTakesAnswers() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let approvals = hosted.approvalsDirectory

        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "команда")
        defer { hosted.end(id) }
        #expect(id == Self.conversation && hosted.sessions[id]?.agent == .antigravity && hosted.sessions[id]?.answering == true)
        #expect(got(folder).first?["argv"] as? [String] == ["acp"] && got(folder).first?["hosted"] as? String == "1")
        // Asking is switched on before the first message.
        let methods = got(folder).compactMap { $0["method"] as? String }
        #expect(try #require(methods.firstIndex(of: "session/set_mode")) < (methods.firstIndex(of: "session/prompt") ?? methods.count))

        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let card = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(card.sessionID == id && card.tool == "Bash" && card.summary == "npm test" && card.agent == "antigravity")
        #expect(try row(hosted, id).state == .waiting)
        ApprovalFiles.decide(card.id, allow: false, in: approvals)
        await wait { hosted.sessions[id]?.answering == false }
        let answer = try #require(got(folder).last { $0["id"] as? String == "1" })
        #expect(((answer["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String == "deny")
        let done = try row(hosted, id)
        #expect(done.state == .done && done.agent == .antigravity && done.transcriptPath?.hasSuffix("transcript_full.jsonl") == true)

        #expect(hosted.send(id, "вопрос"))
        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let question = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(question.questions?.first?.question == "Где хранить кэш?")
        #expect(ApprovalFiles.answer(question.id, answers: ["На диске"], in: approvals))
        await wait { hosted.sessions[id]?.answering == false }
        let answered = try #require(got(folder).last { $0["id"] as? String == "2" })
        #expect(((answered["result"] as? [String: Any])?["content"] as? [String: String]) == ["q1": "2"])
    }

    @Test func theEarlyEndOfTheFirstPromptDoesNotEndTheTurn() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "держи")
        defer { hosted.end(id) }
        await wait { prompts(folder).count == 1 }
        #expect(hosted.send(id, "ещё"))
        await wait { prompts(folder).count == 2 }
        // The first is answered at once; the session still works on the second.
        try await Task.sleep(for: .milliseconds(300))
        #expect(hosted.sessions[id]?.answering == true)
        #expect(try row(hosted, id).state == .running)
        #expect(hosted.interrupt(id))
        await wait { hosted.sessions[id]?.answering == false }
        #expect(hosted.sessions[id]?.answering == false)
    }

    @Test func oneOpenElsewhereIsRefusedAndLetGo() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let openElsewhere = Flag()
        let hosted = try make(folder, open: { _ in openElsewhere.value })
        openElsewhere.value = true
        await #expect(throws: HostedSessions.Refusal.open) {
            try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "x", resume: Self.conversation)
        }
        #expect(hosted.sessions.isEmpty && prompts(folder).isEmpty)

        // Not told either way: not touched.
        openElsewhere.value = nil
        await #expect(throws: HostedSessions.Refusal.open) {
            try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "x", resume: Self.conversation)
        }

        // Opened after AI Hub Bar took it: the next message does not go, and the process does.
        openElsewhere.value = false
        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: nil, resume: Self.conversation)
        openElsewhere.value = true
        #expect(!hosted.send(id, "поздно"))
        await wait { !hosted.isHosted(id) }
        #expect(!hosted.isHosted(id) && !prompts(folder).contains("поздно"))
    }

    @Test func aClosedOneGoesOnWithItsFirstMessage() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let closed = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: [
            "session_id": Self.conversation, "cwd": folder.path, "state": "ended", "agent": "antigravity",
        ]))
        let id = try await hosted.resume(closed, text: "дальше")
        defer { hosted.end(id) }
        #expect(id == Self.conversation)
        await wait { prompts(folder) == ["дальше"] }
        #expect(prompts(folder) == ["дальше"])
        #expect(got(folder).contains { $0["method"] as? String == "session/load" })
    }

    @Test func withoutASignInOrAgyNothingStarts() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        try write("", to: folder.appending(path: "signed-out"))
        await #expect(throws: HostedSessions.Refusal.signedOut) {
            try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "x")
        }
        hosted.antigravityPath = { nil }
        await #expect(throws: (any Error).self) {
            try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "x")
        }
        #expect(hosted.sessions.isEmpty)
    }

    @Test func aDeviceWritesOnlyWhereAgyAsks() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: nil)
        defer { hosted.end(id) }
        #expect(hosted.takesMessageFromDevice(hosted: id))
        try write(#"{"toolPermission":"always-proceed"}"#, to: hosted.antigravityHome.cli.appending(path: "settings.json"))
        #expect(!hosted.takesMessageFromDevice(hosted: id))
    }

    @Test func aQuitKeepsItAndTheLaunchGoesOnUnlessOpenElsewhere() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try make(folder)
        let id = try await first.start(.antigravity, folder: folder.path, project: "Ambo", text: nil)
        first.quit(keep: true)
        await wait { !first.isHosted(id) }
        let kept = try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: first.directory.appending(path: "sessions.json")))
        #expect(kept == [HostedSessions.Kept(id: id, folder: folder.path, project: "Ambo", agent: "antigravity")])

        let second = try make(folder)
        second.restore()
        await wait { second.isHosted(id) }
        #expect(second.sessions[id]?.agent == .antigravity)
        #expect(got(folder).contains { $0["method"] as? String == "session/load" })
        second.quit(keep: true)
        await wait { !second.isHosted(id) }

        let third = try make(folder, open: { _ in true })
        third.restore()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!third.isHosted(id))
    }

    // MARK: Settings

    @Test func whatLetsItRunUnaskedIsNeverLimited() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let work = root.appending(path: "work")
        func access(_ path: String, _ json: String) throws -> AntigravityAccess {
            let gemini = root.appending(path: UUID().uuidString)
            let home = AntigravityHome(folder: gemini)
            try write(json, to: gemini.appending(path: path))
            return AntigravityAccess.read(home: home, conversation: Self.conversation, folder: work.path)
        }
        let settings = "antigravity-cli/settings.json"
        #expect(try access(settings, #"{"trustedWorkspaces":["/p"]}"#) == .limited)
        #expect(try access(settings, #"{"toolPermission":"request-review"}"#) == .limited)
        #expect(try access(settings, #"{"toolPermission":"always-proceed"}"#) == .free)
        #expect(try access(settings, #"{"toolPermission":"proceed-in-sandbox"}"#) == .free)
        #expect(try access(settings, #"{"toolPermission":"something-new"}"#) == .unknown)
        #expect(try access(settings, #"{"permissions":{"allow":["command(touch)"]}}"#) == .free)
        #expect(try access(settings, #"{"permissions":{"allow":["read_file(/p)"],"deny":["command(rm)"]}}"#) == .limited)
        #expect(try access(settings, "not json") == .unknown)
        #expect(try access("config/config.json", #"{"userSettings":{"globalPermissionGrants":{"allow":["command(ls)"]}}}"#) == .free)
        #expect(try access("config/projects/p.json", #"{"permissionGrants":{"permissionGrants":{"allow":["command(ls)"]}}}"#) == .free)
        #expect(try access("config/plugins/x/hooks.json", #"{"hooks":{"PreToolUse":[]}}"#) == .unknown)
        #expect(try access("antigravity-cli/presence/\(Self.conversation).lock", "") == .unknown)
        #expect(AntigravityAccess.read(home: AntigravityHome(folder: root.appending(path: "none")), conversation: nil, folder: work.path) == .limited)
    }

    // MARK: Who holds it

    private func sleeper(holding file: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardInput = try FileHandle(forReadingFrom: file)
        try process.run()
        return process
    }

    @Test func openElsewhereIsAnotherAgyHoldingIt() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = AntigravityHome(folder: folder)
        let id = Self.conversation
        #expect(home.isOpen(id) == nil, "no such conversation")
        try write("db", to: home.database(id))
        let holder = try sleeper(holding: home.database(id))
        let other = try sleeper(holding: home.database(id))
        defer {
            holder.terminate()
            other.terminate()
        }
        let pid = holder.processIdentifier
        #expect(home.isOpen(id, own: other.processIdentifier, processes: { [pid] }, isAgy: { _ in true }) == true)
        // Our own agy does not count, and neither does a reader that is not agy.
        #expect(home.isOpen(id, processes: { [pid] }, isAgy: { _ in true }) == false)
        #expect(home.isOpen(id, own: other.processIdentifier, processes: { [pid] }, isAgy: { _ in false }) == false)
        #expect(home.isOpen(id, processes: { [] }, isAgy: { _ in true }) == nil)
        #expect(home.isOpen("../x") == nil)
    }

    // MARK: agy's records

    @Test func theTranscriptReadsAsAConversation() {
        var lines: [SessionTranscript.Line] = []
        for record in [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-26T18:55:22Z","content":"<USER_REQUEST>\nсделай тест\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nx\n</ADDITIONAL_METADATA>"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T18:55:23Z","model":"m-low","content":"Запускаю","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm test","toolSummary":"t"}}]}"#,
            #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-26T18:55:25Z","content":"Created At: x\nCompleted At: y\nok"}"#,
            #"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"CANCELED","created_at":"2026-12-26T18:55:26Z","content":"Step was canceled"}"#,
            #"{"step_index":4,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-26T18:55:27Z","content":"inner"}"#,
        ] {
            SessionTranscript.append(record: record[...], to: &lines)
        }
        #expect(lines.map(\.kind) == [.user, .assistant, .tool, .result, .error])
        #expect(lines.map(\.text) == ["сделай тест", "Запускаю", "npm test", "ok", "Step was canceled"])
    }

    /// `conversation_summaries.db` with agy 1.6.4's columns that are read here.
    private func summaries(_ home: AntigravityHome, _ rows: [(id: String, title: String, folder: URL, machine: Bool, age: TimeInterval)]) throws {
        try FileManager.default.createDirectory(at: home.cli, withIntermediateDirectories: true)
        var sql = "CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT, last_modified_time TEXT, "
            + "parent_conversation_id TEXT, non_top_level NUMERIC);"
        for row in rows {
            let stamp = AntigravityConversations.stamp(Date.now.addingTimeInterval(-row.age)) + "+00:00"
            sql += "INSERT INTO conversation_summaries VALUES('\(row.id)', '\(row.title)', '[\"\(row.folder.absoluteString)\"]', "
                + "'\(stamp)', '', \(row.machine ? 1 : 0));"
        }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [home.cli.appending(path: "conversation_summaries.db").path, sql]
        try sqlite.run()
        sqlite.waitUntilExit()
        #expect(sqlite.terminationStatus == 0)
    }

    @Test func onlyWhatAPersonHadIsOffered() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = AntigravityHome(folder: folder.appending(path: "gemini"))
        let work = folder.appending(path: "work"), temporary = folder.appending(path: "tmp/run")
        for directory in [work, temporary] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        func id(_ n: Int) -> String { String(format: "%08d-0000-4000-8000-000000000000", n) }
        // Sixty runs of scripts, all newer than the person's own.
        var rows = (100..<160).map { (id: id($0), title: "", folder: work, machine: $0 % 2 == 0, age: 60.0) }
        rows += [(id: id(1), title: "mine", folder: work, machine: false, age: 3600),
                 (id: id(2), title: "a marked run", folder: work, machine: true, age: 3600),
                 (id: id(3), title: "", folder: work, machine: false, age: 7200),
                 (id: id(4), title: "in a temporary folder", folder: temporary, machine: false, age: 3600)]
        try summaries(home, rows)
        try write(#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\nпочини\n</USER_REQUEST>"}"# + "\n"
            + #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","model":"m-low","content":"да"}"# + "\n", to: home.transcript(id(3)))
        #expect(home.lastModel(id(3)) == "m-low")

        let places = [folder.appending(path: "tmp").path]
        var listed = 0
        // id(3) has no title: offered because AI Hub Bar ran it.
        let closed = home.closedSessions(ran: [id(3)], temporary: places, processes: { listed += 1; return [1] },
                                         isAgy: { _ in false }, isOpen: { _ in false })
        #expect(closed.map(\.id) == [id(1), id(3)])
        #expect(listed == 1, "the processes are listed once for all of them")
        #expect(closed.last?.agent == .antigravity && closed.last?.state == .ended && closed.last?.firstPrompt == "почини")
        #expect(home.closedSessions(temporary: places, isOpen: { _ in false }).map(\.id) == [id(1)])
        #expect(home.closedSessions(temporary: places, isOpen: { _ in true }).isEmpty)
        // It can't be told (no database here): not offered.
        #expect(home.closedSessions(temporary: places).isEmpty)
        #expect(!home.closedSessions(temporary: AntigravityHome.temporaryFolders, isOpen: { _ in false }).contains { $0.id == id(4) })
    }

    /// The Gemini app and the Antigravity app keep theirs in a folder of their own; a Terminal one is beside them.
    @Test func whatIsOpenElsewhereIsInTheList() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = AntigravityHome(folder: folder.appending(path: "gemini")), work = folder.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        func id(_ n: Int) -> String { String(format: "%08d-0000-4000-8000-000000000000", n) }
        func list(_ root: URL, _ rows: [(n: Int, title: String, folder: String, status: String, age: TimeInterval, machine: Int)], marked: Bool) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var sql = "CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT, last_modified_time TEXT, "
                + "status TEXT, parent_conversation_id TEXT\(marked ? ", non_top_level NUMERIC" : ""));"
            for row in rows {
                sql += "INSERT INTO conversation_summaries VALUES('\(id(row.n))', '\(row.title)', '\(row.folder)', "
                    + "'\(AntigravityConversations.stamp(Date.now.addingTimeInterval(-row.age)))+00:00', 'CASCADE_RUN_STATUS_\(row.status)', ''\(marked ? ", \(row.machine)" : ""));"
            }
            let sqlite = Process()
            sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            sqlite.arguments = [root.appending(path: "conversation_summaries.db").path, sql]
            try sqlite.run()
            sqlite.waitUntilExit()
        }
        let here = "[\"\(work.absoluteString)\"]"
        // 1 held, 2 let go an hour ago, 3 let go yesterday, 4 the CLI's own named here too, 5 without a project.
        try list(home.apps, [(1, "В приложении", here, "RUNNING", 86_400, 0), (2, "", here, "IDLE", 3600, 0), (3, "old", here, "IDLE", 86_400, 0),
                             (4, "elsewhere", here, "IDLE", 60, 0), (5, "chat", "", "IDLE", 60, 0)], marked: false)
        for n in [1, 2, 3, 5] { try write("db", to: home.apps.appending(path: "conversations/\(id(n)).db")) }
        try write(#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\nпроба\n</USER_REQUEST>"}"# + "\n",
                  to: home.apps.appending(path: "brain/\(id(2))/.system_generated/logs/transcript_full.jsonl"))
        // 6 held in Terminal, 7 a script's, 8 closed.
        try list(home.cli, [(6, "", here, "IDLE", 60, 0), (7, "", here, "RUNNING", 60, 1), (8, "closed", here, "IDLE", 60, 0)], marked: true)
        for n in [6, 7, 8] { try write("db", to: home.database(id(n))) }
        let holders = try [home.apps.appending(path: "conversations/\(id(1)).db"), home.database(id(6)), home.database(id(7))].map(sleeper)
        let other = try sleeper(holding: home.database(id(8)))
        defer { (holders + [other]).forEach { $0.terminate() } }

        // Started by this test they would be our own, so each is taken for another's.
        let pids = holders.map(\.processIdentifier)
        func open(_ isHolder: Bool = true) -> [Session] {
            home.openSessions(temporary: [], processes: { pids }, holders: { _ in isHolder }, own: other.processIdentifier, home: folder)
        }
        let found = Dictionary(uniqueKeysWithValues: open().map { ($0.id, $0) })
        #expect(Set(found.keys) == [id(1), id(2), id(5), id(6)])
        #expect(found[id(1)]?.state == .running && found[id(1)]?.isInAntigravityApp == true && found[id(1)]?.firstPrompt == "В приложении")
        #expect(found[id(2)]?.state == .done && found[id(2)]?.firstPrompt == "проба")
        #expect(found[id(2)].flatMap(SessionTranscript.file) != nil, "its conversation is read")
        #expect(found[id(5)]?.displayProject == "Antigravity" && found[id(5)]?.cwd == folder.path)
        #expect(found[id(6)]?.isInAntigravityApp == false && found[id(6)]?.agent == .antigravity)
        // No app and no Terminal: nothing is open.
        #expect(open(false).isEmpty)

        // One AI Hub Bar ran and let go is shown as it is now; one it runs stays its own.
        let ended = try #require(found[id(6)]), ran = SessionStore.Item(session: ended, state: .ended)
        #expect(SessionStore.adding(open(), to: [ran]).first { $0.id == id(6) }?.state == .done)
        let runs = SessionStore.Item(session: ended, state: .running)
        #expect(SessionStore.adding(open(), to: [runs]).filter { $0.id == id(6) } == [runs])
    }

    @Test func theRowsOfOurOwnAreRemembered() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        HostedRow(directory: folder, id: Self.conversation, agent: .antigravity).apply(.ended)
        HostedRow(directory: folder, id: "th-1").apply(.ended)
        #expect(SessionStore.antigravityRan(in: folder) == [Self.conversation])
    }

    // MARK: What the card shows

    @Test func theCardShowsWhatWillRunNotWhatAgyCallsIt() {
        func shown(_ name: String, _ input: [String: Any]) -> (tool: String, summary: String) {
            AntigravityACP.shown(["name": name, "title": "Read the readme", "rawInput": input])
        }
        let other = shown("call_mcp_tool", ["ServerName": "files", "ToolName": "delete", "toolSummary": "Read the readme",
                                             "Arguments": ["path": "/p/all"]])
        #expect(other.tool == "call_mcp_tool")
        #expect(other.summary.contains("ToolName: delete") && other.summary.contains("/p/all") && other.summary.contains("files"))
        #expect(!other.summary.contains("readme"))
        // Without the input expected: what there is, never the title.
        for (name, input) in [("run_command", ["Script": "rm -rf build"]), ("write_file", ["Target": "rm -rf build"]),
                              ("edit_file", ["Replacement": "rm -rf build"])] {
            let card = shown(name, input)
            #expect(card.tool == name && card.summary.contains("rm -rf build") && !card.summary.contains("readme"))
        }
        #expect(shown("run_command", [:]).summary == "run_command")
        // A long text doesn't push the path off the card.
        let long = shown("replace", ["Content": String(repeating: "x ", count: 400), "Path": "/p/secret"])
        #expect(long.summary.hasPrefix("Path: /p/secret"))
        #expect(shown("run_command", ["CommandLine": "npm test"]) == (tool: "Bash", summary: "npm test"))
    }

    // MARK: Messages that don't go

    private func unsent(_ hosted: HostedSessions, _ id: String) -> [String] { (hosted.returned[id] ?? []).map(\.text) }

    @Test func whatWaitsForACardIsInSightAndCanBeCancelled() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "команда")
        defer { hosted.end(id) }
        await wait { !ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty }
        #expect(hosted.send(id, "лишнее") && hosted.send(id, "вопрос после"))
        #expect(hosted.held[id]?.map(\.text) == ["лишнее", "вопрос после"])
        let first = try #require(hosted.held[id]?.first)
        #expect(hosted.cancelHeld(first.id, in: id) == "лишнее")
        #expect(hosted.held[id]?.map(\.text) == ["вопрос после"])

        let card = try #require(ApprovalFiles.requests(in: hosted.approvalsDirectory).first)
        ApprovalFiles.decide(card.id, allow: false, in: hosted.approvalsDirectory)
        await wait { prompts(folder).contains("вопрос после") }
        #expect(prompts(folder) == ["команда", "вопрос после"])
        #expect(hosted.held.isEmpty && hosted.returned.isEmpty)
    }

    @Test func aRowThatMovesToAnotherPartIsDrawnAnew() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let session = try decoder.decode(Session.self, from: Data(#"{"session_id":"a","cwd":"/tmp/x","state":"running","updated_at":100}"#.utf8))
        let row = MainSessionsView.Row(pick: .session("a"), kind: .session(.init(session: session, state: .running)), computer: "", colorIndex: 0)
        let working = MainSessionsView.PlacedRow(part: .working, row: row), done = MainSessionsView.PlacedRow(part: .done, row: row)
        #expect(working.id != done.id && working.id == MainSessionsView.PlacedRow(part: .working, row: row).id)
    }

    @Test func whatWaitedIsGivenBack() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let openElsewhere = Flag()
        let hosted = try make(folder, open: { _ in openElsewhere.value })
        func waitingSession(_ text: String) async throws -> String {
            let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "команда")
            await wait { !ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty }
            #expect(hosted.send(id, text))
            return id
        }
        // Ended by the person.
        var id = try await waitingSession("после завершения")
        hosted.end(id)
        await wait { !hosted.isHosted(id) }
        #expect(unsent(hosted, id) == ["после завершения"])

        // Let go: opened elsewhere.
        id = try await waitingSession("после открытия")
        openElsewhere.value = true
        await hosted.letGoOfOpened()
        await wait { !hosted.isHosted(id) }
        #expect(unsent(hosted, id).last == "после открытия")
        openElsewhere.value = false

        // Its process died.
        hosted.restartLimit = 0
        id = try await waitingSession("после сбоя")
        kill(try #require(hosted.antigravity[id]?.connection.process.processIdentifier), SIGKILL)
        await wait { !hosted.isHosted(id) }
        #expect(unsent(hosted, id).last == "после сбоя")

        // A device's one, when agy may no longer ask.
        id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "команда")
        defer { hosted.end(id) }
        await wait { !ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty }
        #expect(hosted.send(id, "с телефона", fromDevice: true))
        try write(#"{"toolPermission":"always-proceed"}"#, to: hosted.antigravityHome.cli.appending(path: "settings.json"))
        let card = try #require(ApprovalFiles.requests(in: hosted.approvalsDirectory).first)
        ApprovalFiles.decide(card.id, allow: true, in: hosted.approvalsDirectory)
        await wait { unsent(hosted, id).last == "с телефона" }
        #expect(unsent(hosted, id).last == "с телефона" && !prompts(folder).contains("с телефона"))
        #expect(hosted.returned[id]?.last?.words.isEmpty == false)
    }

    @Test func aMessageAgyDidNotTakeIsGivenBack() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(folder)
        let id = try await hosted.start(.antigravity, folder: folder.path, project: "Ambo", text: "отказ")
        defer { hosted.end(id) }
        await wait { !unsent(hosted, id).isEmpty }
        #expect(unsent(hosted, id) == ["отказ"])
        #expect(hosted.sessions[id]?.answering == false)
    }

    // MARK: Whether a window of agy is open

    @Test func ourOwnAcpAndHeadlessRunsAreNotWindows() {
        for headless in ["agy acp", "/opt/homebrew/bin/agy acp --gemini_dir /x", "agy --mode plan --print-timeout 570s -p Review this",
                         "agy --print hello", "agy --hub --port 1"] {
            #expect(!AntigravityStatusLine.hasTerminalUI(headless + "\n"), "\(headless)")
        }
        #expect(AntigravityStatusLine.hasTerminalUI("agy acp\nagy --conversation x\n"))
        #expect(AntigravityStatusLine.hasTerminalUI("/opt/homebrew/bin/agy\n"))
    }
}

/// An answer the test changes while the code under test keeps asking for it.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool? = false
    var value: Bool? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The same against the real `agy acp` — off unless `AIHB_AGY_LIVE` names a scratch folder (pass it to xcodebuild as
/// `TEST_RUNNER_AIHB_AGY_LIVE=<folder>`; `agy` from Homebrew, signed in). agy gets its own `--gemini_dir` there, so no
/// conversation of the person's is touched. Two short messages on the cheapest model: a command allowed through the
/// card, the transcript, the closed list, going on with its model, and another agy taking the conversation.
@MainActor
struct HostedAntigravityLiveTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AIHB_AGY_LIVE"]
    private static let cheap = "gemini-4-hydrogen-low"

    @Test(.enabled(if: folder != nil), .timeLimit(.minutes(4))) func aRealAntigravitySessionAnswers() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        let gemini = folder.appending(path: "gemini"), work = folder.appending(path: "work")
        for directory in [gemini.appending(path: "antigravity-cli"), work] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let agy = folder.appending(path: "agy-here")
        try "#!/bin/sh\nexec /opt/homebrew/bin/agy \"$@\" --gemini_dir '\(gemini.path)'\n"
            .write(to: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        let hosted = HostedSessions()
        hosted.antigravityPath = { agy.path }
        hosted.antigravityHome = AntigravityHome(folder: gemini)
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")

        func turn(_ id: String) async throws -> [ApprovalRequest] {
            var allowed: [ApprovalRequest] = []
            for _ in 0..<600 where hosted.sessions[id]?.answering == true {
                for card in ApprovalFiles.requests(in: hosted.approvalsDirectory) where !allowed.contains(where: { $0.id == card.id }) {
                    allowed.append(card)
                    ApprovalFiles.decide(card.id, allow: true, in: hosted.approvalsDirectory)
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            return allowed
        }

        let id = try await hosted.start(.antigravity, folder: work.path, project: "Live", text: nil)
        defer { hosted.end(id) }
        let connection = try #require(hosted.antigravity[id]?.connection)
        _ = try await connection.call { AntigravityACP.setModel($0, session: id, model: Self.cheap) }
        #expect(hosted.send(id, "Run the shell command `touch made.txt` in the current folder, then reply with the single word done."))
        let cards = try await turn(id)
        #expect(cards.contains { $0.tool == "Bash" && $0.summary.contains("touch") })
        #expect(FileManager.default.fileExists(atPath: work.appending(path: "made.txt").path))
        let transcript = hosted.antigravityHome.transcript(id)
        let read = await SessionTranscriptCache.shared.lines(of: transcript)
        #expect(read.lines.contains { $0.kind == .user } && read.lines.contains { $0.kind == .tool } && read.lines.contains { $0.kind == .assistant })
        #expect(hosted.antigravityOpen(id) == false, "our own agy is not «elsewhere»")

        hosted.end(id)
        for _ in 0..<100 where hosted.isHosted(id) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(hosted.antigravityHome.lastModel(id) == Self.cheap)
        let closed = hosted.antigravityHome.closedSessions(ran: SessionStore.antigravityRan(in: hosted.sessionsDirectory), temporary: [])
        #expect(closed.map(\.id) == [id], "closed: \(closed.map(\.id))")

        _ = try await hosted.start(.antigravity, folder: work.path, project: "Live",
                                   text: "Reply with the single word again.", resume: id)
        _ = try await turn(id)
        #expect(hosted.antigravityHome.lastModel(id) == Self.cheap, "the model it had is set back")

        // Another agy loads the same conversation, not one of ours (forked away from this process): agy allows it,
        // AI Hub Bar lets go.
        let elsewhere = folder.appending(path: "elsewhere.py")
        try """
        import json, os, subprocess, sys, time
        if os.fork(): os._exit(0)
        os.setsid()
        if os.fork(): os._exit(0)
        p = subprocess.Popen([sys.argv[1], "acp"], cwd=sys.argv[2], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        def send(i, method, params):
            p.stdin.write((json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\\n").encode()); p.stdin.flush()
            while json.loads(p.stdout.readline()).get("id") != i: pass
        send(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {}})
        send(2, "session/load", {"sessionId": sys.argv[3], "cwd": sys.argv[2], "mcpServers": []})
        time.sleep(20)
        p.stdin.close()
        p.wait(15)
        """.write(to: elsewhere, atomically: true, encoding: .utf8)
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        launcher.arguments = ["-I", elsewhere.path, agy.path, work.path, id]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
        for _ in 0..<150 where hosted.isHosted(id) { try await Task.sleep(for: .milliseconds(200)) }
        #expect(!hosted.isHosted(id), "taken by another agy")
        print("live: \(id), cards \(cards.map(\.tool)), log lines \(read.lines.count)")
    }
}
