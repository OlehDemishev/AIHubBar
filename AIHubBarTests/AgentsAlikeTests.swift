import AppKit
import Foundation
import Testing
@testable import AIHubBar

/// Codex and Antigravity in the window Claude Code's sessions have (SPEC-session-window, «Every agent alike»): steps,
/// diffs, the task list, the field and the plan card. The lines are codex-cli 0.180.0's and agy 1.6.7's own, 2027-01-02.
@MainActor struct AgentsAlikeTests {
    // MARK: Steps

    @Test func aCodexScriptReadsAsTheStepItIs() {
        let run = CodexScript.read(#"const r = await tools.exec_command({cmd:"ls", workdir:"/p"});"# + "\ntext(r.output);\n")
        #expect(run == .init(tool: "exec", text: "ls"))
        let patch = CodexScript.read(#"const r = await tools.apply_patch("*** Begin Patch\n*** Update File: hello.txt\n@@\n-hi\n+hello \"you\"\n*** End Patch");"#)
        #expect(patch?.tool == "apply_patch" && patch?.text == "hello.txt")
        #expect(patch?.diffs == [StepDiff(path: "hello.txt", added: 1, removed: 1, text: "@@\n-hi\n+hello \"you\"")])
        #expect(CodexScript.read(#"await tools.exec_command({workdir:"/p", cmd:`a \`b\``}); await tools.exec_command({"cmd":'c\u0041'})"#)?.text == "a `b`\ncA")
        #expect(CodexScript.read("text(ALL_TOOLS.filter(x=>x.name))") == nil && CodexScript.read("tools.exec_command({cmd:`ls ${dir}`})") == nil)
        #expect(CodexScript.literal(#""\uD83D\uDE00""#) == "😀" && CodexScript.literal(#""open"#) == nil)
    }

    @Test func aCodexConversationHasItsStepsPicturesAndPlan() {
        let lines = SessionTranscript.lines(fromJSONL: #"""
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"What colour?"},{"type":"input_text","text":"<image name=[Image #1] path=\"/p/red.png\">"},{"type":"input_image","image_url":"data:"},{"type":"input_text","text":"</image>"}]}}
        {"type":"response_item","payload":{"type":"custom_tool_call","call_id":"c1","name":"exec","input":"const r = await tools.exec_command({cmd:\"ls\"});\ntext(r.output);\n"}}
        {"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"c1","output":[{"type":"input_text","text":"Script completed\nWall time 0.0 seconds\nOutput:\n"},{"type":"input_text","text":"hello.txt\n"}]}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"<proposed_plan>\n## Rename\n</proposed_plan>"}]}}
        """#)
        #expect(lines.map(\.kind) == [.user, .user, .tool, .result, .assistant])
        #expect(lines[0].text == "What colour?" && lines[2].text == "ls" && lines[3].text == "hello.txt" && lines[4].text == "## Rename")
    }

    @Test func antigravitysEditsAreDiffs() {
        #expect(StepDiff.of(antigravity: "write_file", ["Path": "/p/a.txt", "Content": "hi\nthere\n"]) == [StepDiff(path: "/p/a.txt", added: 2, removed: 0, text: "+hi\n+there")])
        #expect(StepDiff.of(antigravity: "edit_file", ["Path": "/p/a.txt", "Target": "hi", "Replacement": "hello"]) == [StepDiff(path: "/p/a.txt", added: 1, removed: 1, text: "@@\n-hi\n+hello")])
        let two = StepDiff.of(antigravity: "edit_file", ["Path": "a", "Edits": [["Target": "x\ny\nz", "Replacement": "x\nq\nz"], ["Target": "b", "Replacement": ""]]])
        #expect(two.first?.text == "@@\n x\n-y\n+q\n z\n@@\n-b" && two.first?.added == 1 && two.first?.removed == 2)
        #expect(StepDiff.of(antigravity: "run_command", ["Path": "a"]).isEmpty && StepDiff.replaced("a", with: "a").isEmpty)
        let lines = SessionTranscript.lines(fromJSONL: #"{"step_index":1,"type":"USER_INPUT","content":"<USER_REQUEST>\n/plan Rename it\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe user has uploaded 1 image(s):\n- /x.png\n</ADDITIONAL_METADATA>"}"#)
        #expect(lines.map(\.kind) == [.user, .user] && lines.first?.text == "Rename it")
    }

    // MARK: Beside the conversation

    private func work(_ records: String) -> SessionWork {
        var lines: [SessionTranscript.Line] = [], work = SessionWork()
        for record in records.split(separator: "\n") { SessionTranscript.append(record: record, to: &lines, work: &work) }
        return work
    }

    @Test func theTaskListsAreRead() {
        let codex = work(#"{"type":"response_item","payload":{"type":"function_call","name":"update_plan","arguments":"{\"plan\":[{\"step\":\"A\",\"status\":\"completed\"},{\"step\":\"B\",\"status\":\"in_progress\"}]}"}}"#)
        #expect(codex.todos == [SessionTodo(content: "A", status: .completed), SessionTodo(content: "B", status: .inProgress)])
        let agy = work(#"{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"update_steps","args":{"steps":[{"title":"A","status":"done"},{"title":"B","status":"pending"}]}}]}"#)
        #expect(agy.todos == [SessionTodo(content: "A", status: .completed), SessionTodo(content: "B", status: .pending)])
    }

    @Test func antigravitysBackgroundWorkComesAndGoes() {
        let started = #"""
        {"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"read_file","args":{"Path":"/a"}},{"name":"run_command","args":{"CommandLine":"npm run dev"}},{"name":"invoke_subagent","args":{"Role":"Reviewer","Prompt":"Look"}}]}
        {"step_index":2,"type":"GENERIC","content":"Created At: x\ntext"}
        {"step_index":3,"type":"GENERIC","content":"Created At: x\nTool is running as a background task with task id: c/task-5\nTask Description: dev"}
        {"step_index":4,"type":"GENERIC","content":"Created At: x\nCreated the following subagent:\n{ \"conversationId\": \"sub-1\" }"}
        """# + "\n"
        let running = work(started)
        #expect(running.items.map(\.id) == ["c/task-5", "sub-1"] && running.items.map(\.title) == ["npm run dev", "Reviewer"])
        #expect(running.items.allSatisfy { !$0.stoppable })
        #expect(work(started + #"{"step_index":5,"type":"SYSTEM_MESSAGE","content":"[Message] timestamp=x sender=c/task-5 priority=MESSAGE_PRIORITY_HIGH content=Task id \"c/task-5\" finished with result:\nDuration: 3s"}"#).items.map(\.id) == ["sub-1"])
        #expect(work(started + #"{"step_index":5,"type":"SYSTEM_MESSAGE","content":"[Message] timestamp=x sender=sub-1 priority=MESSAGE_PRIORITY_HIGH content=Done"}"#).items.map(\.id) == ["c/task-5"])
        #expect(work(started + #"{"step_index":5,"type":"SYSTEM_MESSAGE","content":"[Message] sender=system content=[Notice] All your subagents and background tasks have been stopped due to server restart."}"#).items.isEmpty)
    }

    // MARK: The field

    @Test func whatCodexOffersIsRead() {
        let (models, defaults) = CodexAppServer.models(Data(#"{"data":[{"id":"gpt-6-luna","model":"gpt-6-luna","displayName":"GPT-6-Luna","description":"Fast","hidden":false,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}],"defaultReasoningEffort":"low"},{"id":"x","hidden":true}]}"#.utf8))
        #expect(models.map(\.id) == ["gpt-6-luna"] && models.first?.efforts == ["low", "high"] && defaults == ["gpt-6-luna": "low"])
        #expect(CodexAppServer.skills(Data(#"{"data":[{"cwd":"/p","skills":[{"name":"docs","description":"Write","enabled":true},{"name":"off","enabled":false}]}]}"#.utf8)).map(\.id) == ["docs"])
        func mode(_ policy: String, _ sandbox: String) -> String? {
            CodexAppServer.settings(Data(#"{"model":"m","approvalPolicy":"\#(policy)","sandbox":{"type":"\#(sandbox)"},"reasoningEffort":null}"#.utf8))?.mode
        }
        #expect(mode("on-request", "readOnly") == "default" && mode("on-request", "workspaceWrite") == "acceptEdits")
        #expect(mode("untrusted", "workspaceWrite") == "default" && mode("never", "workspaceWrite") == "never" && mode("on-request", "dangerFullAccess") == "bypassPermissions")
        #expect(CodexAppServer.event(#"{"method":"thread/settings/updated","params":{"threadSettings":{"approvalPolicy":"on-request","sandboxPolicy":{"type":"readOnly"},"model":"m","effort":"low","collaborationMode":{"mode":"plan","settings":{}}}}}"#)
            == .settings(.init(model: "m", effort: "low", mode: "plan")))
        #expect(CodexAppServer.event(#"{"method":"item/agentMessage/delta","params":{"itemId":"i","delta":"The"}}"#) == .text(item: "i", "The"))
        #expect(CodexAppServer.event(#"{"method":"item/completed","params":{"item":{"type":"plan","text":"1. A"}}}"#) == .plan("1. A"))
    }

    @Test func aCodexModeIsAPolicyAndASandbox() {
        func policy(_ mode: String, strict: Bool = false) -> [String?] {
            let all = CodexAppServer.settings(model: "m", effort: "low", mode: mode, strict: strict)
            return [all["approvalPolicy"] as? String, (all["sandboxPolicy"] as? [String: Any])?["type"] as? String, (all["collaborationMode"] as? [String: Any])?["mode"] as? String]
        }
        #expect(policy("default") == ["on-request", "readOnly", "default"] && policy("acceptEdits") == ["on-request", "workspaceWrite", "default"])
        #expect(policy("plan") == ["on-request", "readOnly", "plan"] && policy("plan", strict: true).first == "untrusted")
        // Nothing that asks less is ever sent.
        #expect(CodexAppServer.settings(model: nil, effort: nil, mode: "bypassPermissions").isEmpty)
    }

    private static let options = #""configOptions":[{"id":"model","currentValue":"neon","options":[{"value":"neon","name":"Gemini Neon"},{"value":"carbon","name":"Gemini Carbon"}]},{"id":"thought_level","currentValue":"high","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"}]},{"id":"mode","currentValue":"accept-edits","options":[]}]"#

    @Test func whatAntigravityOffersIsRead() {
        let read = AntigravityACP.options(Data("{\(Self.options)}".utf8))
        #expect(read?.models.map(\.title) == ["Gemini Neon", "Gemini Carbon"] && read?.models.map(\.efforts) == [["low", "high"], []])
        #expect(read?.model == "neon" && read?.effort == "high" && read?.mode == "acceptEdits")
        func update(_ body: String) -> AntigravityACP.Event { AntigravityACP.event(Substring(#"{"method":"session/update","params":{"update":{\#(body)}}}"#)) }
        #expect(update(#""sessionUpdate":"agent_message_chunk","messageId":"step-5","content":{"type":"text","text":"Red"}"#) == .text(item: "step-5", "Red"))
        #expect(update(#""sessionUpdate":"current_mode_update","currentModeId":"plan""#) == .mode("plan"))
        #expect(update(#""sessionUpdate":"available_commands_update","availableCommands":[{"name":"goal","description":"Run"}]"#) == .commands([.init(id: "goal", about: "Run", hint: "")]))
        #expect(update(#""sessionUpdate":"tool_call","name":"write_file","args":{"ArtifactMetadata":{"RequestFeedback":true},"Content":"1. A","Path":"/b/plan.md"}"#) == .plan("1. A"))
        #expect(HostedField.typing("$do", sign: "$") == .command("do") && HostedField.typing("/do", sign: "$") == nil)
    }

    // MARK: A run of each

    /// Both agents' stand-in, by its name. «держи» is answered only by the stop or, for Codex, the steer; in the plan mode the turn
    /// ends with a plan.
    private func fake(_ name: String, in folder: URL) throws -> String {
        let script = folder.appending(path: name)
        try """
        #!/usr/bin/python3 -I
        import json, os, sys
        here = os.path.dirname(sys.argv[0])
        out = open(os.path.join(here, "got.jsonl"), "a")
        def send(o): print(json.dumps(o), flush=True)
        options = json.loads('{\(Self.options)}')
        def now(k): return [o for o in options["configOptions"] if o["id"] == k][0]
        now("mode")["currentValue"] = "default"
        turns = 0; held = None
        for line in sys.stdin:
            m = json.loads(line); out.write(line); out.flush()
            method, p = m.get("method"), m.get("params", {})
            def ok(r): send({"id": m["id"], "result": r})
            def over(): send({"method": "turn/completed", "params": {"turn": {"id": "t%d" % turns, "status": "completed"}}})
            if method == "model/list": ok({"data": [{"id": "a", "supportedReasoningEfforts": [{"reasoningEffort": "low"}], "defaultReasoningEffort": "low"}, {"id": "b", "supportedReasoningEfforts": [{"reasoningEffort": "max"}], "defaultReasoningEffort": "max"}]})
            elif method == "skills/list": ok({"data": [{"skills": [{"name": "docs"}]}]})
            elif method in ("thread/start", "thread/resume"): ok({"thread": {"id": "th-1"}, "model": "a", "approvalPolicy": "on-request", "sandbox": {"type": "workspaceWrite"}})
            elif method == "turn/start":
                turns += 1; ok({"turn": {"id": "t%d" % turns}})
                if p["input"][0].get("text") == "держи": held = True; continue
                send({"method": "item/agentMessage/delta", "params": {"itemId": "i%d" % turns, "delta": "пишу"}})
                if p.get("collaborationMode", {}).get("mode") == "plan": send({"method": "item/completed", "params": {"item": {"type": "plan", "text": "## План\\n1. A"}}})
                over()
            elif method == "turn/steer": ok({"turnId": p["expectedTurnId"]}); over()
            elif method == "turn/interrupt": ok({}); send({"method": "turn/completed", "params": {"turn": {"id": p["turnId"], "status": "interrupted"}}})
            elif method == "session/new": ok(dict(options, sessionId="\(Self.conversation)"))
            elif method == "session/set_config_option":
                if p["value"] == "carbon": send({"id": m["id"], "error": {"code": -32602, "message": "No such model"}}); continue
                now(p["configId"])["currentValue"] = p["value"]; ok(options)
            elif method == "session/prompt":
                if p["prompt"][0].get("text") == "держи": held = m["id"]; continue
                if held: send({"id": held, "result": {}}); held = None
                if now("mode")["currentValue"] == "plan": send({"method": "session/update", "params": {"update": {"sessionUpdate": "tool_call", "name": "write_file", "args": {"ArtifactMetadata": {"RequestFeedback": True}, "Content": "## План"}}}})
                ok({"stopReason": "end_turn"})
            elif method == "session/cancel" and held: send({"id": held, "result": {"stopReason": "cancelled"}}); held = None
            elif "id" in m and method: ok({})
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    private static let conversation = "0a1b2c3d-0000-4000-8000-0000000000aa"

    private func make(_ agent: AgentKind, _ folder: URL) throws -> HostedSessions {
        let hosted = HostedSessions(), path = try fake(agent.binary, in: folder)
        hosted.codexPath = { path }
        hosted.antigravityPath = { path }
        hosted.antigravityHome = AntigravityHome(folder: folder.appending(path: "gemini"))
        hosted.antigravityIsOpen = { _ in false }
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        return hosted
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "alike-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func got(_ folder: URL, _ method: String) -> [[String: Any]] {
        ((try? String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["method"] as? String == method }.compactMap { $0["params"] as? [String: Any] }
    }

    private func texts(_ folder: URL) -> [String] {
        (got(folder, "turn/start").compactMap { $0["input"] } + got(folder, "session/prompt").compactMap { $0["prompt"] })
            .compactMap { ($0 as? [[String: Any]])?.first?["text"] as? String }
    }

    private func picture() throws -> HostedPicture {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return HostedPicture(source: .data(try #require(rep.representation(using: .png, properties: [:]))), name: "a")
    }

    @Test(arguments: [AgentKind.codex, .antigravity]) func aPlanWaitsOnItsCardAndGoesOnOnceApproved(_ agent: AgentKind) async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(agent, folder)
        let id = try await hosted.start(agent, folder: folder.path, project: "Ambo", text: nil)
        defer { hosted.end(id) }
        #expect(hosted.choose(.mode("plan"), in: id) && !hosted.choose(.mode("bypassPermissions"), in: id))
        await wait { hosted.fields[id]?.mode == "plan" && hosted.sessions[id]?.mode == "plan" }
        #expect(hosted.say(id, HostedQueued(text: "переименуй")))
        await wait { !ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty }
        var card = try #require(ApprovalFiles.requests(in: hosted.approvalsDirectory).first)
        #expect(card.plan?.hasPrefix("## План") == true && card.summary == "План" && card.agent == agent.rawValue && !card.isPlain)

        // Given back: the change goes in as the next message, still planning.
        #expect(ApprovalFiles.answerPlan(card.id, change: "короче", in: hosted.approvalsDirectory))
        await wait { texts(folder) == ["переименуй", "короче"] && ApprovalFiles.requests(in: hosted.approvalsDirectory).first.map { $0.id != card.id } == true }
        #expect(texts(folder) == ["переименуй", "короче"] && hosted.fields[id]?.mode == "plan")

        card = try #require(ApprovalFiles.requests(in: hosted.approvalsDirectory).first)
        #expect(ApprovalFiles.answerPlan(card.id, change: nil, in: hosted.approvalsDirectory))
        await wait { texts(folder).last == HostedSessions.goAhead && hosted.sessions[id]?.answering == false }
        #expect(texts(folder).last == HostedSessions.goAhead && hosted.fields[id]?.mode == "default")
        #expect(ApprovalFiles.requests(in: hosted.approvalsDirectory).isEmpty)
        if agent == .codex {
            let last = try #require(got(folder, "turn/start").last)
            #expect((last["sandboxPolicy"] as? [String: Any])?["type"] as? String == "readOnly")
            #expect((last["collaborationMode"] as? [String: Any])?["mode"] as? String == "default")
        }
    }

    @Test(arguments: [AgentKind.codex, .antigravity]) func whatIsWrittenMeanwhileWaitsInTheLine(_ agent: AgentKind) async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(agent, folder)
        let id = try await hosted.start(agent, folder: folder.path, project: "Ambo", text: "держи")
        defer { hosted.end(id) }
        await wait { texts(folder) == ["держи"] }
        #expect(hosted.say(id, HostedQueued(text: "потом")) && hosted.queued[id]?.map(\.text) == ["потом"])
        // «Стоп» leaves it in the line.
        #expect(hosted.interrupt(id))
        await wait { hosted.sessions[id]?.answering == false }
        try await Task.sleep(for: .milliseconds(150))
        #expect(hosted.queued[id]?.count == 1 && texts(folder) == ["держи"])
        hosted.sendNow(try #require(hosted.queued[id]?.first?.id), in: id)
        await wait { texts(folder) == ["держи", "потом"] && hosted.sessions[id]?.answering == false }
        #expect(texts(folder) == ["держи", "потом"] && hosted.queued[id] == nil)

        // A picture goes the way the agent takes it, and nothing of it stays.
        #expect(hosted.say(id, HostedQueued(text: "что тут", pictures: [try picture()])))
        await wait { texts(folder).count == 3 && hosted.sessions[id]?.answering == false }
        let input = (got(folder, "turn/start").last?["input"] ?? got(folder, "session/prompt").last?["prompt"]) as? [[String: Any]]
        #expect(input?.last?["type"] as? String == (agent == .codex ? "localImage" : "image"))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: hosted.directory.appending(path: "pictures").path)) ?? []).isEmpty)
        if agent == .codex { #expect(hosted.writing[id] == "пишу" || hosted.writing[id] == nil) }
    }

    @Test func codexReadsAMessageSentNowInTheSameTurn() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try make(.codex, folder)
        let id = try await hosted.start(.codex, folder: folder.path, project: "Ambo", text: "держи")
        defer { hosted.end(id) }
        // It names its turn a moment later.
        for _ in 0..<50 where got(folder, "turn/steer").isEmpty {
            if hosted.queued[id] == nil { #expect(hosted.say(id, HostedQueued(text: "сейчас"))) }
            if let waiting = hosted.queued[id]?.first { hosted.sendNow(waiting.id, in: id) }
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(got(folder, "turn/steer").first?["expectedTurnId"] as? String == "t1" && texts(folder).first == "держи")
    }

    @Test func theChoiceIsKept() async throws {
        for agent in [AgentKind.codex, .antigravity] {
            let folder = try scratch()
            defer { try? FileManager.default.removeItem(at: folder) }
            let hosted = try make(agent, folder)
            let id = try await hosted.start(agent, folder: folder.path, project: "Ambo", text: nil)
            await wait { hosted.fields[id]?.models.count == 2 }
            if agent == .codex {
                await wait { hosted.fields[id]?.commands.isEmpty == false && hosted.fields[id]?.effort == "low" }
                #expect(hosted.fields[id]?.mode == "acceptEdits" && hosted.fields[id]?.sign == "$" && hosted.fields[id]?.commands.map(\.id) == ["docs"])
                // The other model doesn't know «low».
                #expect(hosted.choose(.model("b"), in: id) && hosted.fields[id]?.effort == "max")
            } else {
                #expect(hosted.choose(.model("carbon"), in: id))
                await wait { hosted.fieldProblems[id] != nil }
                #expect(hosted.fieldProblems[id] == "No such model" && hosted.fields[id]?.model == "neon" && hosted.sessions[id]?.model == nil)
                #expect(hosted.choose(.effort("low"), in: id))
                await wait { hosted.sessions[id]?.effort == "low" }
                #expect(hosted.takesMessageFromDevice(hosted: id))
                #expect(hosted.choose(.mode("acceptEdits"), in: id))
                await wait { hosted.sessions[id]?.mode == "acceptEdits" }
                // A device writes only where agy asks before it writes a file.
                #expect(hosted.fields[id]?.mode == "acceptEdits" && !hosted.takesMessageFromDevice(hosted: id))
            }
            let kept = try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: hosted.directory.appending(path: "sessions.json"))).first
            #expect(agent == .codex ? kept?.model == "b" : kept?.effort == "low" && kept?.mode == "acceptEdits")
            hosted.end(id)
            await wait { !hosted.isHosted(id) }
            #expect(hosted.fields[id] == nil)
        }
    }

    // MARK: From other devices

    private func make(_ agent: AgentKind, _ mac: MobileJournalTests.Mac) throws {
        let path = try fake(agent.binary, in: mac.folder)
        mac.hosted.codexPath = { path }
        mac.hosted.antigravityPath = { path }
        mac.hosted.antigravityHome = AntigravityHome(folder: mac.folder.appending(path: "gemini"))
        mac.hosted.antigravityIsOpen = { _ in false }
    }

    private func answer(_ command: Mobile.HubCommand, on mac: MobileJournalTests.Mac) async throws -> (Mobile.MessageType, [String: Mobile.JSON]) {
        let message = Mobile.Message(t: .reply, id: "m1", re: nil, at: 0, b: [:])
        let (type, body) = try #require(await mac.state.answer(command, to: message, from: MobileJournalTests.Mac.phone))
        return (type, try #require(try Mobile.parseJSON(body.bytes).object))
    }

    @Test(arguments: [AgentKind.codex, .antigravity]) func aDeviceSeesTheFieldOfAnyAgent(_ agent: AgentKind) async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        try make(agent, mac)
        let id = try await mac.hosted.start(agent, folder: mac.folder.path, project: "Ambo", text: nil)
        defer { mac.hosted.end(id) }
        await wait { mac.hosted.fields[id]?.models.count == 2 && (agent == .antigravity || mac.hosted.fields[id]?.commands.isEmpty == false) }
        let (type, body) = try await answer(.sessionField(session: id), on: mac)
        #expect(type == .sessionField && body["models"]?.array?.count == 2 && body["modes"]?.array == [.string("default"), .string("plan")])
        let read = MobileLinks.field(Mobile.Message(t: .sessionField, id: "m2", re: nil, at: 0, b: body))
        #expect(read.field.models.count == 2 && read.field.sign == (agent == .codex ? "$" : "/"))

        // Nothing was said yet: an empty list, not a refusal.
        mac.sessions.reload()
        await wait { mac.sessions.items.contains { $0.id == id } }
        let work = try await answer(.sessionWork(session: id), on: mac)
        #expect(work.0 == .sessionWork && (work.1["work"]?.array ?? []).isEmpty, "\(work.1)")

        // A device chooses between asking and planning, as before.
        #expect(try await answer(.sessionSet(session: id, .mode("acceptEdits")), on: mac).1["ok"]?.bool == false)
        #expect(try await answer(.sessionSet(session: id, .mode("plan")), on: mac).1["ok"]?.bool == true)
        guard agent == .antigravity else { return }
        // Where agy writes files unasked, nothing of it is a device's.
        #expect(mac.hosted.choose(.mode("acceptEdits"), in: id))
        await wait { mac.hosted.sessions[id]?.mode == "acceptEdits" }
        #expect(try await answer(.sessionField(session: id), on: mac).1["error"]?.object?["code"]?.string == "not_allowed")
        #expect(try await answer(.sessionSet(session: id, .mode("default")), on: mac).1["ok"]?.bool == false)
    }

    @Test func aDeviceGoesOnWithAnAntigravityConversationOnlyWhereItAsks() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        try make(.antigravity, mac)
        let id = Self.conversation
        let closed = try JSONDecoder().decode(Session.self, from: Data(
            #"{"session_id": "\#(id)", "cwd": "\#(mac.folder.path)", "agent": "antigravity", "state": "ended", "updated_at": "\#(Date.now.ISO8601Format())"}"#.utf8))
        mac.sessions.setLinked(entries: [RemoteSnapshot.Entry(session: closed, alive: nil)], requests: [])
        await wait { mac.sessions.items.count == 1 }
        // An older phone knows no «antigravity»: the row says «other» and names it beside.
        let row = try #require(try mac.state.collections()["sessions"]?.first { $0.id == id }.map { try Mobile.parseJSON($0.value.bytes) }?.object)
        #expect(row["agent"]?.string == "other" && row["agent_id"]?.string == "antigravity" && row["resumable"]?.bool == true)
        let machine = SessionMachine(id: "m", name: "Air", host: "air.local")
        #expect(Mobile.linkedEntry(row, machine: machine)?.session.agent == .antigravity)

        let settings = mac.hosted.antigravityHome.cli.appending(path: "settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"toolPermission":"always-proceed"}"#.utf8).write(to: settings)
        let resume = Mobile.HubCommand.sessionResume(Mobile.SessionResume(session: id, text: "дальше", whenLimit: nil))
        let refused = try await answer(resume, on: mac).1
        #expect(refused["error"]?.object?["code"]?.string == "not_allowed" && refused["error"]?.object?["text"]?.string?.contains("Antigravity") == true)
        #expect(!mac.hosted.isHosted(id))

        try FileManager.default.removeItem(at: settings)
        #expect(try await answer(resume, on: mac).1["ok"]?.bool == true && mac.hosted.isHosted(id))
        await wait { texts(mac.folder) == ["дальше"] }
        #expect(texts(mac.folder) == ["дальше"])
        mac.hosted.end(id)
    }

    @Test func theWireNamesAntigravityBesideTheOldNames() throws {
        func command(_ t: String, _ agent: String) throws -> Mobile.HubCommand {
            let body = Mobile.JSONOut.object([("computer", .string("c")), ("project", .string("p")), ("agent", .string(agent)), ("text", .string("x"))])
            guard case .known(let message) = try Mobile.parseMessage(Mobile.message(t, body: body, re: nil, at: 1_764_420_000)) else { throw CancellationError() }
            return try Mobile.hubCommand(message)
        }
        for agent in [AgentKind.claudeCode, .codex, .antigravity] {
            #expect(try command("session.start", agent.rawValue) == .sessionStart(Mobile.SessionStart(
                computer: "c", project: "p", agent: agent, text: "x", whenLimit: nil, worktree: nil)))
        }
        #expect(throws: (any Error).self) { try command("task.start", "antigravity") }

        // A mode only the agent has goes with its own name.
        let field = HostedField(mode: "auto")
        let body = try #require(try Mobile.parseJSON(Mobile.sessionField(session: "s", field).bytes).object)
        #expect(body["mode_names"]?.array?.first?.object?["id"]?.string == "auto")
        #expect(MobileLinks.field(Mobile.Message(t: .sessionField, id: "m", re: nil, at: 0, b: body)).field.modeNames["auto"]?.isEmpty == false)
    }
}
