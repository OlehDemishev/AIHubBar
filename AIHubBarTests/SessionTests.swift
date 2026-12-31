import Foundation
import Testing
@testable import AIHubBar

private func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "aihubbar-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct HookInstallerTests {
    private static var foreignHook: [String: Any] { [
        "matcher": "Bash",
        "hooks": [["type": "command", "command": "/usr/local/bin/my-guard"]],
    ] }

    @Test func mergeKeepsOtherSettingsAndIsIdempotent() throws {
        let original: [String: Any] = ["theme": "dark", "hooks": ["PreToolUse": [Self.foreignHook], "Stop": [Self.foreignHook]]]
        let once = HookInstaller.merged(original, command: "'/x/aihubbar-hook.py'")
        let twice = HookInstaller.merged(once, command: "'/x/aihubbar-hook.py'")
        #expect(NSDictionary(dictionary: once).isEqual(to: twice))
        #expect(once["theme"] as? String == "dark")

        let hooks = try #require(once["hooks"] as? [String: Any])
        #expect((hooks["PreToolUse"] as? [Any])?.count == 1)
        #expect((hooks["Stop"] as? [Any])?.count == 2)
        for event in HookInstaller.events {
            #expect(hooks[event] != nil, "missing \(event)")
        }
        let post = try #require((hooks["PostToolUse"] as? [[String: Any]])?.last)
        #expect(post["matcher"] as? String == "*")
        #expect(HookInstaller.status(of: once, expectedCommand: "'/x/aihubbar-hook.py'") == .installed)
        #expect(HookInstaller.status(of: once, expectedCommand: "'/y/aihubbar-hook.py'") == .outdated)
    }

    @Test func removeRestoresOriginal() {
        let original: [String: Any] = ["theme": "dark", "hooks": ["Stop": [Self.foreignHook]]]
        let restored = HookInstaller.removed(HookInstaller.merged(original, command: "c aihubbar-hook"))
        #expect(NSDictionary(dictionary: restored).isEqual(to: original))

        let bare = HookInstaller.removed(HookInstaller.merged(["theme": "dark"], command: "c aihubbar-hook"))
        #expect(NSDictionary(dictionary: bare).isEqual(to: ["theme": "dark"]))
        #expect(HookInstaller.status(of: bare, expectedCommand: "c aihubbar-hook") == .notInstalled)
    }

    @Test func installAndUninstallFiles() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settingsURL = dir.appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"theme": "dark", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "other"}]}]}}"#.utf8).write(to: settingsURL)

        let installer = HookInstaller(settingsURL: settingsURL, scriptURL: dir.appending(path: "Support Dir/hooks/aihubbar-hook.py"), projectsDirectory: "/P")
        #expect(installer.status() == .notInstalled)
        #expect(installer.command == "'\(dir.path)/Support Dir/hooks/aihubbar-hook.py' --projects-dir '/P'")

        let backup = try #require(try installer.install())
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(try String(contentsOf: backup, encoding: .utf8).contains("other"))
        #expect(installer.status() == .installed)
        #expect(FileManager.default.isExecutableFile(atPath: installer.scriptURL.path))

        // An older script (an app update) is replaced without touching settings.json.
        try Data("old".utf8).write(to: installer.scriptURL)
        #expect(installer.status() == .outdated)
        #expect(try installer.updateScriptIfNeeded())
        #expect(installer.status() == .installed)
        #expect(try !installer.updateScriptIfNeeded(), "nothing to do when current")

        // A second install changes nothing: no rewrite, no new backup that could replace the original one.
        #expect(try installer.install() == nil)
        let backups = try FileManager.default.contentsOfDirectory(atPath: settingsURL.deletingLastPathComponent().path)
            .filter { $0.contains("aihubbar-backup") }
        #expect(backups.count == 1)

        let secondBackup = try #require(try installer.uninstall())
        #expect(secondBackup != backup)
        #expect(try String(contentsOf: backup, encoding: .utf8).contains("other"))
        #expect(try !String(contentsOf: backup, encoding: .utf8).contains("aihubbar-hook"))
        #expect(installer.status() == .notInstalled)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        #expect(NSDictionary(dictionary: after ?? [:]).isEqual(to: [
            "theme": "dark", "hooks": ["Stop": [["hooks": [["type": "command", "command": "other"]]]]],
        ]))
    }

    @Test func refusesMalformedSettings() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settingsURL = dir.appending(path: "settings.json")
        try Data("{ not json".utf8).write(to: settingsURL)
        let installer = HookInstaller(settingsURL: settingsURL, scriptURL: dir.appending(path: "h/aihubbar-hook.py"), projectsDirectory: "/P")
        #expect(throws: HookInstallError.self) { try installer.install() }
        #expect(try String(contentsOf: settingsURL, encoding: .utf8) == "{ not json")
    }

    @Test func installsIntoMissingSettings() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = HookInstaller(settingsURL: dir.appending(path: ".claude/settings.json"), scriptURL: dir.appending(path: "h/aihubbar-hook.py"), projectsDirectory: "/P")
        #expect(try installer.install() == nil)
        #expect(installer.status() == .installed)
    }
}

/// Runs the real hook script with python3, feeding events the way Claude Code does.
struct HookScriptTests {
    private struct Harness {
        let dir: URL
        var script: URL { dir.appending(path: "aihubbar-hook.py") }
        var sessions: URL { dir.appending(path: "sessions") }

        init() throws {
            dir = try tempDirectory()
            try HookScript.write(to: script)
        }

        @discardableResult
        func send(_ event: [String: Any], environment: [String: String] = [:], arguments: [String] = []) async throws -> ProcessResult {
            let input = try JSONSerialization.data(withJSONObject: event)
            return try await ProcessRunner.run(
                script.path, ["--projects-dir", "/Users/me/Projects", "--sessions-dir", sessions.path] + arguments,
                input: input, environment: environment.merging(["TERM_PROGRAM": "Apple_Terminal"]) { $1 }, timeout: .seconds(10)
            )
        }

        func session(_ id: String) throws -> Session {
            try JSONDecoder().decode(Session.self, from: Data(contentsOf: sessions.appending(path: "\(id).json")))
        }
    }

    /// The name given in AI Hub Bar goes to Claude Code with a message, once, and to no other agent.
    @Test func aNameGivenInAIHubBarIsToldToClaudeCodeOnce() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let marks = h.dir.appending(path: "session-marks.json")
        try Data(#"{"titles":{"s1":"Вход по Apple"},"hidden":{}}"#.utf8).write(to: marks)
        func told(_ arguments: [String] = [], id: String = "s1", _ more: [String: Any] = [:]) async throws -> String? {
            let sent: [String: Any] = ["hook_event_name": "UserPromptSubmit", "session_id": id, "cwd": "/tmp", "prompt": "Дальше"]
            let result = try await h.send(sent.merging(more) { $1 }, arguments: arguments)
            guard !result.stdout.isEmpty else { return nil }
            let json = try JSONSerialization.jsonObject(with: result.stdout) as? [String: [String: String]]
            return json?["hookSpecificOutput"]?["sessionTitle"]
        }
        #expect(try await told(["--agent", "codex"]) == nil)
        #expect(try await told() == "Вход по Apple")
        #expect(try await told() == nil, "a later name given in Claude stays")
        #expect(try await told(id: "s2") == nil)
        try Data(#"{"titles":{"s1":"Новое"}}"#.utf8).write(to: marks)
        #expect(try await told([], ["session_title": "Новое"]) == nil)
    }

    @Test func theClaudeAppsSystemTextIsNotATitle() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let reminder = "<system-reminder>\n" + String(repeating: "Служебный текст. ", count: 40) + "\n</system-reminder>\n"
        try await h.send(event("UserPromptSubmit", ["prompt": reminder + "Почини заголовок сессии"]))
        var session = try h.session("abc-123")
        #expect(session.firstPrompt == "Почини заголовок сессии")
        #expect(session.task == "Почини заголовок сессии")

        // Only that text: nothing to call the session by, and no title made of it.
        let other = event("UserPromptSubmit", ["prompt": reminder, "session_id": "only-system"])
        try await h.send(other)
        session = try h.session("only-system")
        #expect(session.firstPrompt == nil)
        #expect(session.task == nil)

        // A file from the previous hook: the title is that text cut off at its limit, and the next prompt replaces it.
        let old = h.sessions.appending(path: "old-format.json")
        var record = try JSONSerialization.jsonObject(with: Data(contentsOf: h.sessions.appending(path: "only-system.json"))) as! [String: Any]
        record["first_prompt"] = "<system-reminder> The user started this session"
        record["last_prompt"] = "<system-reminder> The user started this session"
        record["session_id"] = "old-format"
        try JSONSerialization.data(withJSONObject: record).write(to: old)
        session = try h.session("old-format")
        #expect(session.task == nil, "the app hides it in files already there")
        try await h.send(event("UserPromptSubmit", ["prompt": "Новая задача", "session_id": "old-format"]))
        #expect(try h.session("old-format").firstPrompt == "Новая задача")
    }

    @Test func theHookDropsTheAppsWrappers() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let context = #"<artifact-view-context artifact="775dd6db"> {"context":{"mode":"edit","rev":17}}"#
        // The wrapper alone is no prompt; a real one after it is the title, with nothing lost to the 200-character limit.
        try await h.send(event("UserPromptSubmit", ["prompt": context]))
        #expect(try h.session("abc-123").firstPrompt == nil)
        try await h.send(event("UserPromptSubmit", ["prompt": context + "</artifact-view-context>\nПоправь заголовок"]))
        #expect(try h.session("abc-123").firstPrompt == "Поправь заголовок")
    }

    @Test func hookMessagesFollowTheAppsLanguage() {
        // Tests run in Russian, where the wording is the key itself; the catalog check covers the 12 translations.
        #expect(Session.localizedMessage("Нужно разрешение: Bash") == String(localized: "Нужно разрешение: \("Bash")"))
        #expect(Session.localizedMessage("Нужно разрешение: инструмент") == String(localized: "Нужно разрешение: \(String(localized: "инструмент"))"))
        #expect(Session.localizedMessage("Ответ прерван ошибкой API") == String(localized: "Ответ прерван ошибкой API"))
        #expect(Session.localizedMessage("Claude needs your permission") == "Claude needs your permission", "the agent's own words stay")
    }

    @Test func aPromptAboutTheTagKeepsItsWords() {
        #expect(Session.withoutSystemText("Что такое тег? <system-reminder>x</system-reminder> Объясни") == "Что такое тег?   Объясни")
        #expect(Session.withoutSystemText("  Обычный запрос\n") == "Обычный запрос")
    }

    @Test func theAppsWrappersAreNotTheTask() {
        // What the Claude app puts in front of the person's words (seen 2026-11-09 as a session's title).
        let context = #"<artifact-view-context artifact="775dd6db"> {"context":{"mode":"edit","rev":17}}"#
        #expect(Session.withoutSystemText(context).isEmpty, "no closing tag: the hook cut it off")
        #expect(Session.withoutSystemText(context + "</artifact-view-context> Поправь заголовок") == "Поправь заголовок")
        #expect(Session.withoutSystemText("<ide-selection>let x = 1</ide-selection>\n<ide-opened-file>a.swift</ide-opened-file> Что это?") == "Что это?")
        #expect(Session.withoutSystemText(#"<pasted_content id="2d13">3 строки</pasted_content> Разбери"#) == "Разбери")
        // A tag the person writes about stays: no hyphen in its name, or not at the start.
        #expect(Session.withoutSystemText("<div> не закрыт, почему?") == "<div> не закрыт, почему?")
        #expect(Session.withoutSystemText("Что делает <my-tag>?") == "Что делает <my-tag>?")
    }

    @Test func theSocketForMessagesIsKeptAndItsTokenNever() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let token = "throwaway-token-0123456789"
        func environment(_ socket: String) -> [String: String] {
            ["CLAUDE_CODE_MESSAGING_SOCKET": socket, "CLAUDE_CODE_MESSAGING_TOKEN": token]
        }
        let file = h.sessions.appending(path: "abc-123.json")

        try await h.send(event("UserPromptSubmit", ["prompt": "x", "permission_mode": "default"]), environment: environment("/tmp/cc/1.sock"))
        var s = try h.session("abc-123")
        #expect(s.messagingSocket == "/tmp/cc/1.sock" && s.permissionMode == "default")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(token))
        // An event without a mode keeps the last one.
        try await h.send(event("Stop"), environment: environment("/tmp/cc/1.sock"))
        #expect(try h.session("abc-123").permissionMode == "default")

        // Resumed by a Claude Code that has none, or with a path that can't be a socket's: nothing old is kept.
        for socket in ["", "relative/1.sock", "/" + String(repeating: "a", count: 103)] {
            try await h.send(event("Stop"), environment: environment("/tmp/cc/1.sock"))
            try await h.send(event("Stop"), environment: socket.isEmpty ? [:] : environment(socket))
            #expect(try h.session("abc-123").messagingSocket == nil, "\(socket)")
        }

        // A running session within the minute, the same action again: its socket and a switched mode are written.
        let tool = event("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "ls"], "permission_mode": "default"])
        try await h.send(tool)
        #expect(try h.session("abc-123").messagingSocket == nil)
        try await h.send(tool, environment: environment("/tmp/cc/2.sock"))
        #expect(try h.session("abc-123").messagingSocket == "/tmp/cc/2.sock")
        try await h.send(tool.merging(["permission_mode": "bypassPermissions"]) { $1 }, environment: environment("/tmp/cc/2.sock"))
        s = try h.session("abc-123")
        #expect(s.permissionMode == "bypassPermissions" && s.state == .running)

        for agent in ["codex", "copilot"] {
            try await h.send(event("UserPromptSubmit", ["prompt": "x", "session_id": agent, "permission_mode": "default"]),
                             environment: environment("/tmp/cc/1.sock"), arguments: ["--agent", agent])
            s = try h.session(agent)
            #expect(s.messagingSocket == nil && s.permissionMode == nil)
        }
    }

    private func event(_ name: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["session_id": "abc-123", "hook_event_name": name, "cwd": "/Users/me/Projects/Ambo/.claude/worktrees/cb-x/apps",
         "transcript_path": "/t.jsonl"].merging(extra) { $1 }
    }

    @Test func tracksStateThroughASession() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }

        let start = try await h.send(event("SessionStart", ["source": "startup"]))
        #expect(start.exitCode == 0 && start.stdout.isEmpty && start.stderr.isEmpty)
        var s = try h.session("abc-123")
        #expect(s.state == .done)
        #expect(s.project == "Ambo")
        #expect(s.projectPath == "/Users/me/Projects/Ambo")
        #expect(s.worktreeName == "cb-x")
        #expect(s.termProgram == "Apple_Terminal")
        #expect(s.startedAt != nil)

        let prompt = try await h.send(event("UserPromptSubmit", ["prompt": "  Сделай\nэкспорт  " + String(repeating: "x", count: 300)]))
        #expect(prompt.stdout.isEmpty)
        s = try h.session("abc-123")
        #expect(s.state == .running)
        #expect(s.firstPrompt?.hasPrefix("Сделай экспорт xxx") == true)
        #expect(s.firstPrompt?.count == 200)

        try await h.send(event("UserPromptSubmit", ["prompt": "second"]))
        s = try h.session("abc-123")
        #expect(s.lastPrompt == "second")
        #expect(s.task?.hasPrefix("Сделай") == true)

        try await h.send(event("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "ls"]]))
        s = try h.session("abc-123")
        #expect(s.state == .waiting)
        #expect(s.message == "Нужно разрешение: Bash")

        try await h.send(event("PostToolUse", ["tool_name": "Bash"]))
        #expect(try h.session("abc-123").state == .running)

        try await h.send(event("Notification", ["notification_type": "idle_prompt", "message": "idle"]))
        #expect(try h.session("abc-123").state == .running)

        try await h.send(event("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"]))
        s = try h.session("abc-123")
        #expect(s.state == .waiting)
        #expect(s.message == "Claude needs your permission to use Bash")

        try await h.send(event("Stop", ["stop_hook_active": false]))
        s = try h.session("abc-123")
        #expect(s.state == .done)
        #expect(s.message == nil)

        try await h.send(event("SessionStart", ["source": "compact"]))
        #expect(try h.session("abc-123").state == .done)

        try await h.send(event("SessionEnd", ["reason": "prompt_input_exit"]))
        #expect(try h.session("abc-123").state == .ended)
    }

    /// The hook run under a process named `claude`, as Claude Code runs it.
    private func sendUnderClaude(_ h: Harness, _ event: [String: Any]) async throws {
        let claude = h.dir.appending(path: "claude")
        // A link, not a copy: macOS kills a copied system binary; `ps` reports the link's name.
        if !FileManager.default.fileExists(atPath: claude.path) { try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: "/bin/sh") }
        let input = try JSONSerialization.data(withJSONObject: event)
        // «; true» keeps the shell alive as the hook's parent instead of exec-ing the script.
        _ = try await ProcessRunner.run(
            claude.path, ["-c", "'\(h.script.path)' --projects-dir /Users/me/Projects --sessions-dir '\(h.sessions.path)'; true"],
            input: input, timeout: .seconds(10)
        )
    }

    @Test func followsAResumedSessionToItsNewProcess() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        try await sendUnderClaude(h, event("SessionStart", ["source": "startup"]))
        let first = try #require(try h.session("abc-123").claudePID)
        try await sendUnderClaude(h, event("SessionStart", ["source": "resume"]))
        let second = try #require(try h.session("abc-123").claudePID)
        #expect(first != second, "a new process after a restart is recorded")
        try await h.send(event("Stop"))
        #expect(try h.session("abc-123").claudePID == second, "an event without a claude parent keeps the last one")
    }

    @Test func ignoresGarbageSilently() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        for input in [Data("not json".utf8), Data(#"{"session_id": "../../etc/passwd", "hook_event_name": "Stop"}"#.utf8), Data()] {
            let result = try await ProcessRunner.run(
                h.script.path, ["--sessions-dir", h.sessions.path], input: input, timeout: .seconds(10)
            )
            #expect(result.exitCode == 0)
            #expect(result.stdout.isEmpty && result.stderr.isEmpty)
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: h.sessions.path)) ?? []
        #expect(files.filter { $0.hasSuffix(".json") }.isEmpty)
    }

    @Test func sessionsOutsideProjects() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        try await h.send(["session_id": "s2", "hook_event_name": "SessionStart", "cwd": "/Users/me/Documents/notes"])
        let s = try h.session("s2")
        #expect(s.project == nil)
        #expect(s.displayProject == "notes")
    }
}

struct SessionRulesTests {
    private func session(id: String = UUID().uuidString, state: String, updated: Date, pid: Int? = nil) throws -> Session {
        var json: [String: Any] = ["session_id": id, "cwd": "/P/A", "state": state,
                                   "updated_at": updated.ISO8601Format()]
        if let pid { json["claude_pid"] = pid }
        return try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func deadProcessMeansEnded() throws {
        let s = try session(state: "running", updated: .now)
        #expect(SessionRules.effectiveState(s, isAlive: false) == .ended)
        #expect(SessionRules.effectiveState(s, isAlive: true) == .running)
        #expect(SessionRules.effectiveState(s, isAlive: nil) == .running)
    }

    @Test func finishedSessionsCanBeContinued() throws {
        let now = Date.now
        let old = try session(state: "done", updated: now.addingTimeInterval(-3 * 3600))
        #expect(SessionRules.isResumable(old, isAlive: nil, now: now, folderExists: true))
        #expect(!SessionRules.isResumable(old, isAlive: nil, now: now, folderExists: false), "a removed worktree can't be continued")
        #expect(!SessionRules.isResumable(old, isAlive: true, now: now, folderExists: true), "still running")
        let fresh = try session(state: "ended", updated: now.addingTimeInterval(-60))
        #expect(!SessionRules.isResumable(fresh, isAlive: false, now: now, folderExists: true), "still a row in the list")
        #expect(ShellQuote.claudeResumeCommandLine(folder: "/P/My App", claude: "/bin/claude", sessionID: "abc")
            == "cd \(ShellQuote.quote("/P/My App")) && \(ShellQuote.quote("/bin/claude")) --resume \(ShellQuote.quote("abc"))")
    }

    @Test func visibility() throws {
        let now = Date.now
        #expect(SessionRules.isVisible(try session(state: "done", updated: now.addingTimeInterval(-3 * 3600)), isAlive: true, now: now))
        #expect(!SessionRules.isVisible(try session(state: "done", updated: now.addingTimeInterval(-3 * 3600)), isAlive: nil, now: now))
        #expect(SessionRules.isVisible(try session(state: "running", updated: now.addingTimeInterval(-3600)), isAlive: nil, now: now))
        #expect(SessionRules.isVisible(try session(state: "ended", updated: now.addingTimeInterval(-60)), isAlive: false, now: now))
        #expect(!SessionRules.isVisible(try session(state: "ended", updated: now.addingTimeInterval(-3600)), isAlive: false, now: now))
        #expect(!SessionRules.isVisible(try session(state: "running", updated: now.addingTimeInterval(-3600)), isAlive: false, now: now))
    }

    @Test func waitingFirst() throws {
        let now = Date.now
        let done = try session(state: "done", updated: now)
        let waiting = try session(state: "waiting", updated: now.addingTimeInterval(-600))
        let running = try session(state: "running", updated: now.addingTimeInterval(-60))
        let sorted = SessionRules.sorted([(done, .done), (running, .running), (waiting, .waiting)])
        // Waiting on top; the rest float by their last turn, so the just-finished one is above the older running one.
        #expect(sorted.map(\.state) == [.waiting, .done, .running])
    }

    @Test func aNewPromptFloatsUpTheAgentsStepsDont() throws {
        let now = Date.now
        var old = try session(id: "old", state: "running", updated: now)
        old.startedAt = now.addingTimeInterval(-3600)
        var recent = try session(id: "recent", state: "done", updated: now.addingTimeInterval(-600))
        recent.startedAt = now.addingTimeInterval(-900)
        #expect(SessionRules.sorted([(old, .running), (recent, .done)]).map(\.session.id) == ["recent", "old"])
        // The agent of «old» keeps working: no move.
        old.lastToolAt = now
        #expect(SessionRules.sorted([(old, .running), (recent, .done)]).map(\.session.id) == ["recent", "old"])
        // The person gives «old» a new task: up it goes.
        old.promptAt = now
        #expect(SessionRules.sorted([(old, .running), (recent, .done)]).map(\.session.id) == ["old", "recent"])
    }

    @Test func aNewRequestJoinsBelowTheOlderOnes() throws {
        let now = Date.now
        let older = try session(id: "older", state: "waiting", updated: now.addingTimeInterval(-60))
        let newer = try session(id: "newer", state: "waiting", updated: now)
        let sorted = SessionRules.sorted([(newer, .waiting), (older, .waiting)])
        #expect(sorted.map(\.session.id) == ["older", "newer"])
    }

    @Test func activityDoesNotReorderRunningSessions() throws {
        let now = Date.now
        var first = try session(id: "first", state: "running", updated: now)
        first.startedAt = now.addingTimeInterval(-600)
        var second = try session(id: "second", state: "running", updated: now.addingTimeInterval(-300))
        second.startedAt = now.addingTimeInterval(-60)
        #expect(SessionRules.sorted([(first, .running), (second, .running)]).map(\.session.id) == ["second", "first"])
        second.updatedAt = now.addingTimeInterval(-500)
        #expect(SessionRules.sorted([(first, .running), (second, .running)]).map(\.session.id) == ["second", "first"])
    }

    @Test func taskTitleDropsClaudePultWrappers() {
        #expect(Session.taskTitle(ClaudeCommand.customTask("Добавь экспорт").prompt(sharedRules: "~/Projects/CLAUDE.md", language: .ru)) == "Добавь экспорт")
        #expect(Session.taskTitle(String(ClaudeCommand.nextStep.prompt(sharedRules: "~/Projects/CLAUDE.md", language: .ru).prefix(200))) == "Следующий шаг")
        #expect(Session.taskTitle(String(ClaudeCommand.finishSession.prompt(sharedRules: "~/Projects/CLAUDE.md", language: .ru).prefix(200))) == "Завершить сессию")
        let long = String(ClaudeCommand.customTask(String(repeating: "очень длинная задача ", count: 20)).prompt(sharedRules: "~/Projects/CLAUDE.md", language: .ru).prefix(200))
        #expect(Session.taskTitle(long).hasPrefix("очень длинная задача"))
        #expect(!Session.taskTitle(long).hasPrefix("Задача от Олега"))
        #expect(Session.taskTitle("Почини   логин\nсрочно") == "Почини логин срочно")
    }

    @Test func childEnvironmentDropsClaudeVariables() {
        let env = ProcessRunner.environment(base: ["PATH": "/usr/bin", "CLAUDE_CODE_ENTRYPOINT": "claude-desktop", "CLAUDECODE": "1", "HOME": "/h"])
        #expect(env["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["HOME"] == "/h")
    }

    @Test func desktopSessionLink() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let org = root.appending(path: "account/org")
        try FileManager.default.createDirectory(at: org, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let records: [(String, [String: Any])] = [
            ("local_a", ["sessionId": "local_a", "cliSessionId": "cli-1"]),
            ("local_b", ["sessionId": "local_b", "cliSessionId": "cli-3", "previousCliSessionIds": ["cli-2"]]),
            ("local_c", ["sessionId": "local_c", "cliSessionId": "cli-4", "isArchived": true]),
        ]
        for (name, json) in records {
            try JSONSerialization.data(withJSONObject: json).write(to: org.appending(path: "\(name).json"))
        }
        try Data("{".utf8).write(to: org.appending(path: "local_broken.json"))

        #expect(SessionActions.desktopLink(cliSessionID: "cli-1", in: root)?.absoluteString == "claude://code/continue?session=local_a")
        #expect(SessionActions.desktopSessionID(cliSessionID: "cli-2", in: root) == "local_b")
        #expect(SessionActions.desktopSessionID(cliSessionID: "cli-4", in: root) == nil)
        #expect(SessionActions.desktopLink(cliSessionID: "missing", in: root) == nil)
        #expect(SessionActions.desktopLink(cliSessionID: "cli-1", in: root.appending(path: "nope")) == nil)
    }

    @Test func liveProcessCheck() {
        #expect(!SessionStore.isClaudeProcessAlive(getpid()))
        #expect(!SessionStore.isClaudeProcessAlive(999_999))
    }

    @Test(arguments: [(30.0, "30 с"), (125, "2 мин"), (3 * 3600 + 5 * 60, "3 ч 05 мин"), (2 * 86_400 + 5, "2 дн")] as [(TimeInterval, String)])
    func duration(seconds: TimeInterval, expected: String) {
        let start = Date(timeIntervalSince1970: 0)
        #expect(DurationText.short(from: start, to: start.addingTimeInterval(seconds)) == expected)
    }

    @Test func loadsDirectory() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date.now
        func write(_ id: String, _ state: String, _ age: TimeInterval) throws {
            let json: [String: Any] = ["session_id": id, "cwd": "/P/\(id)", "state": state, "updated_at": now.addingTimeInterval(-age).ISO8601Format()]
            try JSONSerialization.data(withJSONObject: json).write(to: dir.appending(path: "\(id).json"))
        }
        try write("a", "done", 60)
        try write("b", "waiting", 120)
        try write("old", "done", 5 * 3600)
        try Data("garbage".utf8).write(to: dir.appending(path: "bad.json"))
        let items = SessionStore.loadItems(from: dir, now: now)
        #expect(items.map(\.id) == ["b", "a"])
    }
}
