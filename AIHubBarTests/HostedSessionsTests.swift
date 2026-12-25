import Foundation
import Testing
@testable import AIHubBar

/// Sessions AI Hub Bar runs itself (SPEC-remote-sessions stage 2): the stream-json lines, the permission cards, and the
/// hub's `session.send` / `session.interrupt` / `session.start`.
@MainActor
struct HostedSessionsTests {
    @Test func theCommandLineKeepsClaudeAndAsksTheHost() {
        let new = HostedStream.arguments(session: "s-1", resume: false)
        #expect(new.starts(with: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]))
        #expect(new.contains("--replay-user-messages"))
        #expect(new.suffix(4) == ["--permission-prompt-tool", "stdio", "--session-id", "s-1"])
        #expect(HostedStream.arguments(session: "s-1", resume: true).suffix(2) == ["--resume", "s-1"])
    }

    private func object(_ data: Data) throws -> [String: Any] {
        #expect(data.last == 0x0A)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func linesInAreTheOnesClaudeReads() throws {
        let user = try object(HostedStream.userMessage("теперь добавь тесты"))
        #expect(user["type"] as? String == "user")
        #expect((user["message"] as? [String: Any])?["content"] as? String == "теперь добавь тесты")

        let stop = try object(HostedStream.interrupt(requestID: "i1"))
        #expect(stop["type"] as? String == "control_request" && (stop["request"] as? [String: Any])?["subtype"] as? String == "interrupt")

        let input = Data(#"{"command":"npm test"}"#.utf8)
        let allow = try object(HostedStream.permission("r1", allow: true, input: input))
        let response = try #require(allow["response"] as? [String: Any])
        #expect(response["request_id"] as? String == "r1" && response["subtype"] as? String == "success")
        let decision = try #require(response["response"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
        #expect((decision["updatedInput"] as? [String: Any])?["command"] as? String == "npm test")

        let deny = try object(HostedStream.permission("r2", allow: false, input: input, message: "no"))
        let denied = try #require((deny["response"] as? [String: Any])?["response"] as? [String: Any])
        #expect(denied["behavior"] as? String == "deny" && denied["message"] as? String == "no")
    }

    /// Lines as Claude Code 2.1.330 wrote them (2026-12-04), shortened.
    @Test func linesOutAreRead() {
        let asked = HostedStream.event(#"{"type":"control_request","request_id":"9183","request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash","input":{"command":"touch made.txt","description":"Create made.txt"}}}"#)
        guard case .permission(let permission) = asked else {
            Issue.record("not a permission: \(asked)")
            return
        }
        #expect(permission.requestID == "9183" && permission.tool == "Bash" && permission.summary == "touch made.txt")
        #expect(HostedStream.event(#"{"type":"control_cancel_request","request_id":"9183"}"#) == .cancelled(requestID: "9183"))
        #expect(HostedStream.event(#"{"type":"result","subtype":"success","stop_reason":"end_turn"}"#) == .turnEnded)
        #expect(HostedStream.event(#"{"type":"control_response","response":{"subtype":"success","request_id":"int-1"}}"#) == .other)
        #expect(HostedStream.event("not json") == .other)
        let long = String(repeating: "x", count: 500)
        #expect(HostedStream.summary(["command": long]).count == ApprovalRequest.summaryLimit)
        #expect(HostedStream.summary(["file_path": "/a/b.swift", "description": "d"]) == "/a/b.swift")
    }

    @Test func approvalFilesOpenDecideAndClose() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "hosted-approvals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = ApprovalRequest(id: "a1b2", sessionID: "s1", project: "Ambo", tool: "Bash", summary: "npm test",
                                      created: Date.now.timeIntervalSince1970, pid: getpid(), agent: "claude")
        try ApprovalFiles.open(request, in: directory)
        #expect(ApprovalFiles.requests(in: directory) == [request])
        #expect(ApprovalFiles.decision("a1b2", in: directory) == nil)
        ApprovalFiles.decide("a1b2", allow: false, in: directory)
        #expect(ApprovalFiles.decision("a1b2", in: directory) == false)
        ApprovalFiles.close("a1b2", in: directory)
        #expect(ApprovalFiles.requests(in: directory).isEmpty && ApprovalFiles.decision("a1b2", in: directory) == nil)
    }

    /// A stand-in for `claude`: on a message it asks for Bash, writes down the answer it got, and ends the turn.
    private func fakeClaude(in folder: URL) throws -> URL {
        let script = folder.appending(path: "claude")
        try """
        #!/usr/bin/python3 -I
        import json, os, sys
        out = open(os.path.join(os.path.dirname(sys.argv[0]), "got.jsonl"), "a")
        out.write(json.dumps({"argv": sys.argv[1:], "hosted": os.environ.get("AIHUBBAR_HOSTED")}) + "\\n"); out.flush()
        for line in sys.stdin:
            message = json.loads(line)
            out.write(line); out.flush()
            if message.get("type") == "user":
                print(json.dumps({"type": "control_request", "request_id": "r1", "request": {"subtype": "can_use_tool",
                      "tool_name": "Bash", "input": {"command": "npm test"}}}), flush=True)
            elif message.get("type") == "control_response":
                print(json.dumps({"type": "result", "subtype": "success"}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func aMessageGoesInAndAPermissionComesAsACard() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = try fakeClaude(in: folder)
        let approvals = folder.appending(path: "approvals")
        let hosted = HostedSessions()
        hosted.claudePath = { claude.path }
        hosted.approvalsDirectory = approvals
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        hosted.directory = folder.appending(path: "hosted")

        let id = try hosted.start(folder: folder.path, project: "Ambo", text: "почини тест")
        #expect(hosted.isHosted(id) && hosted.sessions[id]?.answering == true)
        await wait { !ApprovalFiles.requests(in: approvals).isEmpty }
        let card = try #require(ApprovalFiles.requests(in: approvals).first)
        #expect(card.sessionID == id && card.tool == "Bash" && card.summary == "npm test" && card.project == "Ambo")

        ApprovalFiles.decide(card.id, allow: true, in: approvals)
        await wait { hosted.sessions[id]?.answering == false }
        #expect(hosted.sessions[id]?.answering == false)
        #expect(ApprovalFiles.requests(in: approvals).isEmpty)

        let got = try String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(got.first?["hosted"] as? String == "1")
        #expect((got.first?["argv"] as? [String])?.suffix(2) == ["--session-id", id])
        let answer = try #require(got.last { $0["type"] as? String == "control_response" })
        #expect(((answer["response"] as? [String: Any])?["response"] as? [String: Any])?["behavior"] as? String == "allow")

        hosted.end(id)
        await wait { !hosted.isHosted(id) }
        #expect(!hosted.isHosted(id))
        #expect(!hosted.send(id, "ещё"))
    }

    /// A stand-in that dies on its first message (exit 3), then answers like `fakeClaude` once resumed.
    private func crashingClaude(in folder: URL) throws -> URL {
        let script = folder.appending(path: "claude")
        try """
        #!/usr/bin/python3 -I
        import json, os, sys
        here = os.path.dirname(sys.argv[0])
        open(os.path.join(here, "argv.jsonl"), "a").write(json.dumps(sys.argv[1:]) + "\\n")
        crashed = os.path.join(here, "crashed")
        for line in sys.stdin:
            if json.loads(line).get("type") == "user":
                if not os.path.exists(crashed):
                    open(crashed, "w").close()
                    sys.exit(3)
                print(json.dumps({"type": "result", "subtype": "success"}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func kept(_ hosted: HostedSessions) throws -> [HostedSessions.Kept] {
        try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: hosted.directory.appending(path: "sessions.json")))
    }

    @Test func aCrashedSessionIsResumedInPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = try crashingClaude(in: folder)
        let hosted = HostedSessions()
        hosted.claudePath = { claude.path }
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.restartDelay = .milliseconds(50)

        let id = try hosted.start(folder: folder.path, project: "Ambo", text: "почини")
        await wait { FileManager.default.fileExists(atPath: folder.appending(path: "crashed").path) }
        await wait { ((try? String(contentsOf: folder.appending(path: "argv.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n").count == 2 }
        let runs = try String(contentsOf: folder.appending(path: "argv.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(runs.count == 2 && runs.last?.contains("\"--resume\", \"\(id)\"") == true)
        #expect(hosted.isHosted(id))
        #expect(try kept(hosted) == [HostedSessions.Kept(id: id, folder: folder.path, project: "Ambo")])

        // Ended on purpose: not resumed, out of the list.
        hosted.end(id)
        await wait { !hosted.isHosted(id) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!hosted.isHosted(id))
        #expect(try kept(hosted).isEmpty)
    }

    @Test func aQuitKeepsSessionsForTheNextLaunchOrEndsThem() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-quit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = try fakeClaude(in: folder)
        func make() -> HostedSessions {
            let hosted = HostedSessions()
            hosted.claudePath = { claude.path }
            hosted.directory = folder.appending(path: "hosted")
            hosted.sessionsDirectory = folder.appending(path: "sessions")
            hosted.approvalsDirectory = folder.appending(path: "approvals")
            return hosted
        }
        let first = make()
        let id = try first.start(folder: folder.path, project: "Ambo", text: nil)
        first.quit(keep: true)
        await wait { !first.isHosted(id) }
        #expect(try kept(first).map(\.id) == [id])

        // The next launch resumes it in place.
        let second = make()
        second.restore()
        #expect(second.isHosted(id))
        let got = { (try? String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)) ?? "" }
        await wait { got().contains("\"--resume\", \"\(id)\"") }
        #expect(got().contains("\"--resume\", \"\(id)\""))

        second.quit(keep: false)
        await wait { !second.isHosted(id) }
        #expect(try kept(second).isEmpty)
        let third = make()
        third.restore()
        #expect(third.sessions.isEmpty)
    }

    // MARK: The hub's commands

    @Test func onlyAHostedSessionIsTypedInto() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        #expect(await mac.send(.sessionSend(session: "nobody", text: "привет")) == false)
        #expect(await mac.send(.sessionInterrupt(session: "nobody")) == false)
        #expect(await mac.send(.sessionStart(Mobile.SessionStart(computer: "elsewhere", project: "p", agent: .claude, text: "x",
                                                                   whenLimit: nil, worktree: nil))) == false)
        #expect(mac.lines.isEmpty)
    }

    @Test func aHostedSessionTakesMessagesFromThePhone() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let claude = try fakeClaude(in: mac.folder)
        mac.hosted.claudePath = { claude.path }
        mac.hosted.directory = mac.folder.appending(path: "hosted")
        let id = try mac.hosted.start(folder: mac.folder.path, project: "Ambo", text: nil)
        defer { mac.hosted.end(id) }
        #expect(await mac.send(.sessionSend(session: id, text: "секретный текст")) == true)
        #expect(await mac.send(.sessionInterrupt(session: id)) == true)
        #expect(mac.lines == [
            "Mobile: message sent into session \(id) (Ambo) from «iPhone Олега»",
            "Mobile: answer stopped in session \(id) (Ambo) from «iPhone Олега»",
        ])
        #expect(!mac.lines.joined().contains("секретный"))
        // The person's own «Журнал» has both, with the session and who, and no text either.
        #expect(mac.noted.map(\.session) == [id, id] && mac.noted.map(\.from) == ["iPhone Олега", "iPhone Олега"])
        #expect(mac.noted.map(\.project) == ["Ambo", "Ambo"] && Set(mac.noted.map(\.words)).count == 2)
        #expect(!mac.noted.map(\.words).joined().contains("секретный"))
    }

    /// «Открыть» from a notification, the notch or the panel: a session AI Hub Bar runs opens its conversation, not
    /// Finder (it has no terminal).
    @Test func showingAHostedSessionOpensItsConversation() throws {
        let file: [String: Any] = ["session_id": "hosted-1", "cwd": "/nowhere", "state": "running", "updated_at": Date().ISO8601Format()]
        let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        let before = SessionActions.openConversation
        defer { SessionActions.openConversation = before }
        var asked: [String] = []
        SessionActions.openConversation = { asked.append($0); return true }
        SessionActions.show(session)
        #expect(asked == ["hosted-1"])
    }

    @Test func aHostedSessionRowIsWritable() throws {
        let file: [String: Any] = ["session_id": "s1", "cwd": "/repo", "state": "running", "updated_at": Date().ISO8601Format()]
        let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        let item = SessionStore.Item(session: session, state: .running)
        let row = try #require(try Mobile.parseJSON(Mobile.session(item, computer: "C", writable: true).bytes).object)
        #expect(row["writable"] == .bool(true))
        let plain = try #require(try Mobile.parseJSON(Mobile.session(item, computer: "C").bytes).object)
        #expect(plain["writable"] == nil)
    }
}

/// A linked Mac writing into another's session: what it reads from that computer's rows and replies.
@MainActor
struct LinkedSessionWriteTests {
    private func reply(_ body: Mobile.JSONOut) throws -> Mobile.Message {
        let bytes = Mobile.message("reply", body: body, re: String(repeating: "c", count: 32), at: 1_764_420_000)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else { throw CancellationError() }
        return message
    }

    /// «Стоп» on another computer's session shows while it answers: the view that reads the row is redrawn when that
    /// computer's next state comes (it stayed as drawn before — seen live from the Air, 2026-12-21).
    @Test func aViewThatReadsARowIsRedrawnWhenAStateComes() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "links-\(UUID().uuidString)")!)
        let sessions = SessionStore(directory: folder.appending(path: "sessions"), approvalsDirectory: folder.appending(path: "approvals"))
        let links = MobileLinks(
            phones: MobilePhones(store: Mobile.PairingStore(folder: folder.appending(path: "pairings"), machine: "MAC-A")),
            sessions: sessions, remote: RemoteMachines(settings: settings, sessions: sessions),
            store: Mobile.LinkStore(folder: folder.appending(path: "links"), machine: "MAC-A"),
            cache: Mobile.LinkStateCache(folder: folder.appending(path: "states")))
        let pairing = String(repeating: "a", count: 32)
        let reads: [() -> Void] = [{ _ = links.sessionRow("s", on: pairing) }, { _ = links.logRev(session: "s", on: pairing) }]
        for read in reads {
            nonisolated(unsafe) var redrawn = false
            withObservationTracking(read) { redrawn = true }
            links.lastStates[pairing] = MobileLinkClient.HubState(rev: Int64.random(in: 1...1_000_000))
            #expect(redrawn)
        }
    }

    /// A stopped answer: Claude runs no `Stop` hook for it, so the app ends the row's «работает» itself — unless the
    /// next message from Claude's queue is being answered already.
    @Test func aStoppedAnswerNoLongerSaysItWorks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "row-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let row = HostedRow(directory: folder, id: "s1")
        func write(_ record: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: record).write(to: folder.appending(path: "s1.json"))
        }
        func read() throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "s1.json"))) as? [String: Any])
        }
        let asked: [String: Any] = ["session_id": "s1", "agent": "claude", "entrypoint": "sdk-cli", "state": "running",
                                    "event": "UserPromptSubmit", "prompt_at": "2026-12-21T17:14:31+01:00", "last_tool": "Bash"]
        #expect(!row.answerStopped(prompt: nil))  // no row yet

        try write(asked)
        #expect(row.promptStamp() == "2026-12-21T17:14:31+01:00")
        #expect(row.answerStopped(prompt: row.promptStamp()))
        let stopped = try read()
        #expect(stopped["state"] as? String == "done" && stopped["event"] as? String == "Stop" && stopped["last_tool"] == nil)
        // Claude's own row: the agent and where it was started stay as its hook wrote them.
        #expect(stopped["agent"] as? String == "claude" && stopped["entrypoint"] as? String == "sdk-cli")

        // The next message is being answered already: its «работает» stays.
        try write(asked.merging(["prompt_at": "2026-12-21T17:14:40+01:00"]) { $1 })
        #expect(!row.answerStopped(prompt: "2026-12-21T17:14:31+01:00"))
        #expect(try read()["state"] as? String == "running")
        // Its own hook ended the answer first: nothing to do.
        try write(asked.merging(["state": "done", "event": "Stop"]) { $1 })
        #expect(!row.answerStopped(prompt: "2026-12-21T17:14:31+01:00"))
    }

    private static func rowState(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file), let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return row["state"] as? String
    }

    /// The same through the process: «Стоп», then Claude's `result` line.
    @Test func stoppingAnAnswerEndsItsRow() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hosted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "claude")
        try """
        #!/usr/bin/python3 -I
        import json, sys
        for line in sys.stdin:
            message = json.loads(line)
            if message.get("type") == "control_request" and message["request"].get("subtype") == "interrupt":
                print(json.dumps({"type": "result", "subtype": "error_during_execution"}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let hosted = HostedSessions()
        hosted.claudePath = { script.path }
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: hosted.sessionsDirectory, withIntermediateDirectories: true)

        let id = try hosted.start(folder: folder.path, project: "Ambo", text: "напиши длинный текст")
        defer { hosted.end(id) }
        // What Claude's `UserPromptSubmit` hook leaves.
        let file = hosted.sessionsDirectory.appending(path: "\(id).json")
        let asked: [String: Any] = ["session_id": id, "agent": "claude", "state": "running", "event": "UserPromptSubmit",
                                    "prompt_at": "2026-12-21T17:14:31+01:00"]
        try JSONSerialization.data(withJSONObject: asked).write(to: file)
        #expect(hosted.interrupt(id))
        for _ in 0..<100 where Self.rowState(file) != "done" { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(Self.rowState(file) == "done")
        #expect(hosted.sessions[id]?.answering == false)
    }

    @Test func aRowSaysWhetherItIsWritableAndAnswering() throws {
        let row = try Mobile.parseJSON(Mobile.JSONOut.object([("id", .string("s")), ("state", .string("running")), ("writable", .bool(true))]).bytes)
        #expect(MobileLinks.sessionRow(row) == MobileLinks.SessionRow(writable: true, running: true))
        let terminal = try Mobile.parseJSON(Mobile.JSONOut.object([("id", .string("s")), ("state", .string("done"))]).bytes)
        #expect(MobileLinks.sessionRow(terminal) == MobileLinks.SessionRow())
        #expect(MobileLinks.sessionRow(nil) == nil)
    }

    @Test func repliesBecomeWords() throws {
        #expect(MobileLinks.intoSessionRefusal(try reply(Mobile.reply(ok: true))) == nil)
        #expect(MobileLinks.intoSessionRefusal(try reply(Mobile.reply(ok: false, error: "not_allowed")))?.contains("AI Hub Bar") == true)
        #expect(MobileLinks.intoSessionRefusal(try reply(Mobile.reply(ok: false, error: "not_found"))) != nil)
        #expect(MobileLinks.intoSessionRefusal(nil) != nil)
    }

    /// `session.start` from another Mac starts here and answers with the session's id, as a phone's does.
    @Test func aComputerStartsASessionHere() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        #expect(await mac.send(.sessionStart(Mobile.SessionStart(computer: "nowhere", project: "x", agent: .claude, text: "привет",
                                                                   whenLimit: nil, worktree: nil)), from: MobileJournalTests.Mac.computer) == false)
        #expect(await mac.send(.sessionStart(Mobile.SessionStart(computer: mac.state.computer.id, project: "nope", agent: .codex, text: "x",
                                                                   whenLimit: nil, worktree: nil)), from: MobileJournalTests.Mac.computer) == false)
    }
}
