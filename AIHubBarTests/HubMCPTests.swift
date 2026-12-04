import Foundation
import Testing
@testable import AIHubBar

@MainActor
struct HubMCPTests {
    /// The app's folder with a few files in it, as the app writes them.
    @MainActor
    final class Bench {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hub-mcp-\(UUID().uuidString)")
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        var context: HubMCP.Context { HubMCP.Context(support: folder, now: now) }

        init() throws {
            try FileManager.default.createDirectory(at: folder.appending(path: "runs"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder.appending(path: "sessions"), withIntermediateDirectories: true)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: folder) }

        func call(_ method: String, _ params: [String: Any] = [:], id: Any = 1) throws -> [String: Any] {
            let request = HubMCP.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            let line = try #require(HubMCP.handle(request, context: context))
            #expect(!line.contains("\n"), "one message, one line")
            return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }

        func tool(_ name: String) throws -> [String: Any] {
            let result = try #require(try call("tools/call", ["name": name, "arguments": [String: Any]()])["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == false)
            // The text is the same value, for clients that read only the text.
            let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
            #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
            return try #require(result["structuredContent"] as? [String: Any])
        }
    }

    @Test func initializeAnswersTheClientsVersionWhenItKnowsIt() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let known = try #require(try bench.call("initialize", ["protocolVersion": "2025-03-26"])["result"] as? [String: Any])
        #expect(known["protocolVersion"] as? String == "2025-03-26")
        #expect((known["serverInfo"] as? [String: Any])?["name"] as? String == "aihubbar")
        #expect((known["capabilities"] as? [String: Any])?["tools"] != nil)
        let other = try #require(try bench.call("initialize", ["protocolVersion": "1999-01-01"])["result"] as? [String: Any])
        #expect(other["protocolVersion"] as? String == HubMCP.protocolVersions[0], "an unknown one gets the newest this server speaks")
    }

    @Test func theIdComesBackAsItCame() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        #expect(try bench.call("ping", id: "abc")["id"] as? String == "abc")
        #expect(try bench.call("ping", id: 7)["id"] as? Int == 7)
        #expect(try bench.call("ping")["result"] is [String: Any])
    }

    @Test func notificationsAndAnswersGetNoReply() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        #expect(HubMCP.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, context: bench.context) == nil)
        #expect(HubMCP.handle(#"{"jsonrpc":"2.0","id":3,"result":{}}"#, context: bench.context) == nil)
    }

    @Test func whatItDoesNotKnowIsAnError() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        #expect((try bench.call("resources/list")["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((try bench.call("tools/call", ["name": "stop_everything"])["error"] as? [String: Any])?["code"] as? Int == -32602)
        let broken = try #require(HubMCP.handle("{not json", context: bench.context))
        #expect(broken.contains("-32700"))
    }

    @Test func onlyRunTaskDoesSomethingAndItSaysSo() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let tools = try #require((try bench.call("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["limits", "sessions", "background_tasks", "list_computers", "run_task", "task_status"])
        for tool in tools {
            let name = tool["name"] as? String
            #expect((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == (name != "run_task"))
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let properties = try #require(schema["properties"] as? [String: Any])
            #expect(schema["type"] as? String == "object" && schema["additionalProperties"] as? Bool == false)
            switch name {
            case "run_task": #expect(Set(properties.keys) == ["computer", "project", "task"] && (schema["required"] as? [String])?.count == 3)
            case "task_status": #expect(Set(properties.keys) == ["id"])
            default: #expect(properties.isEmpty && schema["required"] == nil)
            }
        }
    }

    @Test func runInTelegramFindsTheComputerAndTheProjectByTheirNames() {
        #expect(BotCommand(text: "/run Air ClaudePult прогони тесты") == .remoteRun("Air ClaudePult прогони тесты"))
        #expect(BotCommand(text: "/run@AIHubBarBot") == .remoteRun(""))
        let air = RemoteMachine(id: "air", name: "Demishev’s MacBook Air", host: "oleh@air.local")
        let mini = RemoteMachine(id: "mini", name: "Mac mini", host: "mini")
        let projects: [String: [RemoteSnapshot.Project]] = [
            "air": [RemoteSnapshot.Project(path: "/Users/o/Projects/AI Hub", name: "AI Hub"), RemoteSnapshot.Project(path: "/Users/o/Projects/AI", name: "AI"),
                    RemoteSnapshot.Project(path: "/Users/o", name: "~")],
        ]
        func ask(_ text: String) -> RemoteMachines.RunRequest { RemoteMachines.runRequest(text, machines: [air, mini], projects: projects) }

        #expect(ask("Demishev’s MacBook Air AI Hub run the tests") == .run(machineID: "air", project: projects["air"]![0], task: "run the tests"),
                "names with spaces, the longest project name first")
        #expect(ask("air AI fix it") == .run(machineID: "air", project: projects["air"]![1], task: "fix it"), "one word of the name, any case")
        #expect(ask("oleh@air.local ai hub go") == .run(machineID: "air", project: projects["air"]![0], task: "go"))
        guard case let .refused(empty) = ask("") else { Issue.record("an empty /run explains itself"); return }
        #expect(empty.contains("/run Air AIHubBar") && empty.contains("Mac mini"))
        guard case let .refused(noTask) = ask("Air AI Hub") else { Issue.record("no task"); return }
        #expect(noTask.hasPrefix("Что сделать?"))
        guard case let .refused(noComputer) = ask("iPad AI go") else { Issue.record("unknown computer"); return }
        #expect(noComputer.contains("«iPad»"))
        guard case let .refused(asleep) = ask("Mac mini AI go") else { Issue.record("not online"); return }
        #expect(asleep.contains("не на связи"))
        guard case let .refused(noProject) = ask("Air Cantero go") else { Issue.record("unknown project"); return }
        #expect(noProject.contains("«Cantero»") && noProject.contains("AI Hub"))
        guard case let .refused(home) = ask("Air ~ delete everything") else { Issue.record("the home folder is not a project for /run"); return }
        #expect(home.contains("«~»") && !home.contains("~,") && !home.hasSuffix("~."))
    }

    /// `/run` names a linked computer too (SPEC-computers-relay stage 2): of a computer added over SSH and linked, the
    /// one that answers takes the task.
    @Test func runInTelegramReachesALinkedComputer() {
        typealias Target = RemoteMachines.RunTarget
        let sshAsleep = Target(id: "5D1C3E2A-0000-4000-8000-0000000000A1", name: "MacBook Air", host: "oleh@air.local", projects: nil)
        let linked = Target(id: "link:c0ffee", name: "MacBook Air", pairing: "p-1", projects: ["Papiro", "AI Hub"])
        let mini = Target(id: "link:beef", name: "Mac mini", pairing: "p-2", projects: nil)
        let targets = [linked, mini, sshAsleep]
        #expect(RemoteMachines.parseRun("MacBook Air Papiro fix the header", targets: targets) == .run(target: linked, project: "Papiro", task: "fix the header"))
        #expect(RemoteMachines.parseRun("MacBook Air Papiro go", targets: [sshAsleep, linked]) == .run(target: linked, project: "Papiro", task: "go"),
                "the one that answers, whichever comes first")
        #expect(RemoteMachines.parseRun("air ai hub go", targets: targets) == .run(target: linked, project: "AI Hub", task: "go"), "one word of two names")
        guard case let .refused(asleep) = RemoteMachines.parseRun("mini Papiro go", targets: targets) else { Issue.record("not online"); return }
        #expect(asleep.contains("не на связи"))
        guard case let .refused(empty) = RemoteMachines.parseRun("", targets: targets) else { Issue.record("an empty /run explains itself"); return }
        #expect(empty.contains("MacBook Air, Mac mini") && !empty.contains("MacBook Air, Mac mini, MacBook Air"), "each name once")
    }

    @Test func aTaskGoesToAnotherComputerAndItsStateComesBack() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let air = RemoteMachine(id: "air", name: "MacBook Air", host: "oleh@air.local")
        let asleep = RemoteMachine(id: "srv", name: "Server", host: "srv")
        let line = #"{"format": 14, "sessions": [], "projects": [{"path": "/Users/o/Projects/ClaudePult", "name": "ClaudePult"}, {"path": "/Users/o", "name": "~"}], "agents": {"claude": true, "codex": false, "background": true}, "runs": [{"id": "7cf3f14d-0b61-4733-8616-49d9ba418379", "folder": "/Users/o/Projects/ClaudePult", "branch": "aihubbar/7cf3f14d", "state": "succeeded", "summary": "Created REMOTE-TEST.md", "task": "Create a file", "cost": 0.0712, "pending": true, "log_size": 9}]}"#
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(line.utf8)))
        let sent = SentBox()
        var context = bench.context
        context.machines = { [air, asleep] }
        context.look = { $0.id == "air" ? snapshot : nil }
        context.send = { machine, folder, task in
            sent.value = "\(machine.id) \(folder) \(task)"
            return ("new-run-1", nil)
        }
        func call(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
            let request = HubMCP.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]])
            let line = try #require(HubMCP.handle(request, context: context))
            return try #require((try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["result"] as? [String: Any])
        }

        let listed = try #require(try call("list_computers", [:])["structuredContent"] as? [String: Any])
        let computers = try #require(listed["computers"] as? [[String: Any]])
        #expect(computers.map { $0["name"] as? String } == ["MacBook Air", "Server"])
        #expect(computers[0]["online"] as? Bool == true && computers[0]["projects"] as? [String] == ["ClaudePult"], "the home folder is not offered")
        #expect(computers[1]["online"] as? Bool == false)

        let started = try call("run_task", ["computer": "air", "project": "claudepult", "task": "Run the tests"])
        #expect(started["isError"] as? Bool == false)
        #expect((started["structuredContent"] as? [String: Any])?["id"] as? String == "new-run-1")
        #expect(sent.value == "air /Users/o/Projects/ClaudePult Run the tests", "the project's folder there, the task as asked")

        // The person's check stands before the send (`AgentTaskGate`): stopped or not confirmed, nothing goes out.
        sent.value = nil
        let shown = SentBox()
        context.confirm = { computer, project, task in
            shown.value = "\(computer) / \(project) / \(task)"
            return .cancelled
        }
        let stopped = try call("run_task", ["computer": "air", "project": "claudepult", "task": "Run the tests"])
        #expect(stopped["isError"] as? Bool == true && sent.value == nil)
        #expect(shown.value == "MacBook Air / ClaudePult / Run the tests")
        context.confirm = { _, _, _ in .refused("not confirmed") }
        #expect(try call("run_task", ["computer": "air", "project": "claudepult", "task": "Run the tests"])["isError"] as? Bool == true)
        #expect(sent.value == nil)
        context.confirm = { _, _, _ in .go }
        sent.value = "air /Users/o/Projects/ClaudePult Run the tests" // as the first, sent task left it

        // Refusals are results with isError, in words an agent can act on.
        let noProject = try call("run_task", ["computer": "MacBook Air", "project": "Cantero", "task": "x"])
        #expect(noProject["isError"] as? Bool == true)
        #expect(((noProject["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("Перенести с этого Mac") == true)
        #expect(try call("run_task", ["computer": "Server", "project": "x", "task": "x"])["isError"] as? Bool == true, "it doesn't answer")
        // The home folder has no worktree: an agent here can't start a task that may edit everything in it.
        #expect(try call("run_task", ["computer": "MacBook Air", "project": "~", "task": "x"])["isError"] as? Bool == true)
        #expect(try call("run_task", ["computer": "MacBook Air", "project": "/Users/o", "task": "x"])["isError"] as? Bool == true)
        #expect(sent.value == "air /Users/o/Projects/ClaudePult Run the tests", "nothing else was sent")
        #expect(try call("run_task", ["computer": "iPad", "project": "x", "task": "x"])["isError"] as? Bool == true)
        #expect(try call("run_task", ["computer": "MacBook Air", "project": "ClaudePult", "task": String(repeating: "a", count: 4001)])["isError"] as? Bool == true)

        let status = try #require(try call("task_status", ["id": "7cf3f14d"])["structuredContent"] as? [String: Any])
        #expect(status["state"] as? String == "succeeded" && status["computer"] as? String == "MacBook Air")
        #expect(status["branch"] as? String == "aihubbar/7cf3f14d")
        #expect(status["branch_waiting_to_be_fetched"] as? Bool == true)
        #expect(abs((status["cost_usd"] as? Double ?? 0) - 0.07) < 0.0001, "rounded to cents")
        #expect(try call("task_status", ["id": "ffffffff"])["isError"] as? Bool == true)
        #expect(try call("task_status", ["id": "../x"])["isError"] as? Bool == true)
    }

    /// A computer linked through the internet: listed as the app last saw it, a task sent through the app (which
    /// asks the person itself), its state from what the app wrote; no project is carried there.
    @Test func aTaskGoesToALinkedComputerThroughTheApp() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let run = LinkTaskFiles.Run(id: "9a1b2c3d-run", project: "Papiro", state: "running", task: "Fix the build", summary: nil,
                                    branch: "aihubbar/9a1b2c3d", cost: 0.123, started: 1_795_000_000, finished: nil)
        var mini = LinkTaskFiles.Computer(pairing: String(repeating: "ab", count: 16), name: "Mac mini", online: true, lastSeen: 1_795_000_100,
                                          claude: true, codex: false, backgroundAllowed: true, projects: ["Papiro", "Cantero"], runs: [run])
        let asked = SentBox()
        var context = bench.context
        context.machines = { [] }
        let connected = mini
        context.linked = { [connected] }
        context.askLink = { request in
            asked.value = "\(request.pairing.prefix(4)) \(request.project) \(request.task) \(request.thread != nil)"
            return LinkTaskFiles.Answer(run: "new-linked-run")
        }
        func call(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
            let request = HubMCP.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]])
            let line = try #require(HubMCP.handle(request, context: context))
            return try #require((try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["result"] as? [String: Any])
        }

        let listed = try #require(try call("list_computers", [:])["structuredContent"] as? [String: Any])
        let computers = try #require(listed["computers"] as? [[String: Any]])
        #expect(computers.count == 1)
        #expect(computers[0]["name"] as? String == "Mac mini" && computers[0]["via"] as? String == "internet")
        #expect(computers[0]["projects"] as? [String] == ["Papiro", "Cantero"] && computers[0]["running_tasks"] as? Int == 1)

        let started = try call("run_task", ["computer": "mini", "project": "papiro", "task": "Run the tests"])
        #expect(started["isError"] as? Bool == false)
        #expect((started["structuredContent"] as? [String: Any])?["id"] as? String == "new-linked-run")
        #expect(asked.value == "abab Papiro Run the tests true", "the project by its name there, one journal thread")

        asked.value = nil
        #expect(try call("run_task", ["computer": "Mac mini", "project": "ClaudePult", "task": "x"])["isError"] as? Bool == true,
                "only a project that is there")
        context.askLink = { _ in LinkTaskFiles.Answer(question: "The limit is nearly used up.") }
        let question = try call("run_task", ["computer": "Mac mini", "project": "Papiro", "task": "x"])
        #expect(question["isError"] as? Bool == true)
        #expect(((question["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("nearly used up") == true)
        context.askLink = { _ in nil }
        #expect(try call("run_task", ["computer": "Mac mini", "project": "Papiro", "task": "x"])["isError"] as? Bool == true, "the app is closed")
        mini.online = false
        let away = mini
        context.linked = { [away] }
        context.askLink = { _ in asked.value = "sent"; return LinkTaskFiles.Answer(run: "x") }
        #expect(try call("run_task", ["computer": "Mac mini", "project": "Papiro", "task": "x"])["isError"] as? Bool == true)
        #expect(asked.value == nil, "nothing goes to a computer that isn't connected")

        let status = try #require(try call("task_status", ["id": "9a1b2c3d"])["structuredContent"] as? [String: Any])
        #expect(status["state"] as? String == "running" && status["via"] as? String == "internet")
        #expect(status["branch"] as? String == "aihubbar/9a1b2c3d")
    }

    @Test func limitsComeFromWhatTheAppLastWrote() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        #expect(try bench.tool("limits")["claude"] is NSNull, "the app has written nothing yet")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshot = UsageSnapshot(fetchedAt: bench.now, windows: [
            UsageWindow(key: "five_hour", title: "Сессия (5 ч)", utilization: 41.26, resetsAt: bench.now.addingTimeInterval(3600)),
            UsageWindow(key: "seven_day", title: "Неделя", utilization: 65, resetsAt: nil),
        ], extra: nil)
        try encoder.encode(snapshot).write(to: bench.context.snapshot)
        var history = LimitHistory()
        history.record(LimitHistory.key(.codex, "5 ч"), percent: 34, resetsAt: nil, at: bench.now.addingTimeInterval(-600))
        history.record(LimitHistory.key(.copilot, "30 дн"), percent: 12, resetsAt: nil, at: bench.now.addingTimeInterval(-3 * 86_400))
        history.save(to: bench.context.limitHistory)

        let limits = try bench.tool("limits")
        let windows = try #require((limits["claude"] as? [String: Any])?["windows"] as? [[String: Any]])
        #expect(windows.map { $0["key"] as? String } == ["five_hour", "seven_day"])
        #expect(windows[0]["used_percent"] as? Double == 41.3 && windows[0]["resets_at"] is String && windows[1]["resets_at"] is NSNull)
        let others = try #require(limits["other_services"] as? [[String: Any]])
        #expect(others.count == 1, "a reading three days old says nothing about now")
        #expect(others[0]["service"] as? String == "codex" && others[0]["window"] as? String == "5 ч" && others[0]["used_percent"] as? Double == 34)
    }

    @Test func backgroundTasksAreListedNewestFirstAndNothingIsRemoved() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func run(_ id: String, started: TimeInterval, state: BackgroundRun.State, task: String, usage: RunUsage? = nil, agent: String? = nil) throws {
            let start = bench.now.addingTimeInterval(started)
            let run = BackgroundRun(id: id, project: "atlas", projectPath: "/p", folder: "/p", worktreeBranch: nil, commandTitle: "Своя задача",
                                    task: task, startedAt: start, timeLimitMinutes: 90, pid: nil, state: state,
                                    finishedAt: state == .running ? nil : start.addingTimeInterval(60), summary: state == .running ? nil : "Готово",
                                    pullRequestURL: nil, notified: true, agent: agent, usage: usage)
            try encoder.encode(run).write(to: bench.context.runs.appending(path: "\(id).json"))
        }
        // Long finished: the app's own loader would delete this file, the server must not.
        try run("old", started: -40 * 86_400, state: .succeeded, task: "старое")
        try run("new", started: -600, state: .running, task: String(repeating: "очень длинная задача\n", count: 40), agent: "codex")
        try run("mid", started: -7200, state: .succeeded, task: "починить поиск", usage: RunUsage(input: 1000, output: 500, cacheRead: 9000, cacheWrite: 100, cost: 1.234))
        try "не json".write(to: bench.context.runs.appending(path: "broken.json"), atomically: true, encoding: .utf8)

        let tasks = try #require(try bench.tool("background_tasks")["background_tasks"] as? [[String: Any]])
        #expect(tasks.map { $0["id"] as? String } == ["new", "mid", "old"])
        #expect(tasks[0]["agent"] as? String == "codex" && tasks[1]["agent"] as? String == "claude")
        let task = try #require(tasks[0]["task"] as? String)
        #expect(task.count == HubMCP.textLimit + 1 && !task.contains("\n") && task.hasSuffix("…"), "one line, cut short")
        #expect(tasks[0]["finished_at"] is NSNull && tasks[0]["tokens"] == nil)
        #expect(tasks[1]["tokens"] as? Int == 1600 && tasks[1]["cost_usd"] as? Double == 1.23)
        #expect(FileManager.default.fileExists(atPath: bench.context.runs.appending(path: "old.json").path), "read-only")
    }

    @Test func noSessionsIsAnEmptyList() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        #expect((try bench.tool("sessions")["sessions"] as? [Any])?.isEmpty == true)
    }
}

private final class SentBox: @unchecked Sendable {
    var value: String?
}
