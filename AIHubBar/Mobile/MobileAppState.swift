import Foundation

// What the phone sees and asks of this Mac (SPEC-mobile «Hub → phone», «Phone → hub»): the state's collections built
// from the app's stores, patches when they change, and the commands carried out the way the Telegram bot does them.
// This Mac only for now; other computers come later.

extension Mobile {
    /// One collection's items: id → the item's JSON.
    typealias Collection = [(id: String, value: JSONOut)]

    static let collectionNames = ["computers", "sessions", "requests", "runs", "limits", "hub"]

    /// A project's key on the wire: a short hash of its folder, the same on every start.
    static func projectKey(_ path: String) -> String {
        hex(Libsodium.hash(8, utf8(path)))
    }

    static func agent(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .copilot: "copilot"
        case .gemini: "gemini"
        case .cursor: "cursor"
        case .antigravity: "other"
        }
    }

    static func seconds(_ date: Date) -> JSONOut {
        .integer(Int64(date.timeIntervalSince1970.rounded(.down)))
    }

    static func optional(_ text: String?) -> JSONOut {
        text.map(JSONOut.string) ?? .null
    }

    /// At most `limit` characters, one line (as `HubMCP.cut`).
    static func cut(_ text: String, _ limit: Int = 200) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    // MARK: Items

    static func session(_ item: SessionStore.Item, computer: String) -> JSONOut {
        let session = item.session
        let state: String = switch item.state {
        case .running, .unknown: "running"
        case .waiting: "waiting"
        case .done: "done"
        case .ended: "ended"
        case .error: "error"
        }
        let doing = session.lastTool.map { tool in
            [tool, session.lastTarget.map { ($0 as NSString).lastPathComponent }].compactMap { $0 }.joined(separator: " ")
        }
        return .object([
            ("id", .string(session.id)), ("computer", .string(computer)), ("agent", .string(agent(session.agent))),
            ("project", .string(String(session.displayProject.prefix(128)))),
            ("worktree", optional(session.worktreeName.map { String($0.prefix(128)) })), ("state", .string(state)),
            ("task", optional(session.task.map { cut($0) })), ("doing", optional(doing.map { cut($0) })),
            ("context_percent", item.context.map { .number(($0 * 1000).rounded() / 10) } ?? .null),
            ("started_at", session.startedAt.map(seconds) ?? .null), ("updated_at", seconds(session.updatedAt)),
        ])
    }

    static func request(_ request: ApprovalRequest, agent: String, computer: String) -> JSONOut {
        let created = Date(timeIntervalSince1970: request.created)
        return .object([
            ("id", .string(request.id)), ("session", .string(request.sessionID)), ("computer", .string(computer)),
            ("agent", .string(agent)), ("project", optional(request.project.map { String($0.prefix(128)) })),
            ("tool", .string(String((request.tool.isEmpty ? "?" : request.tool).prefix(64)))),
            ("summary", .string(cut(request.summary))), ("created_at", seconds(created)),
            ("expires_at", seconds(created.addingTimeInterval(TimeInterval(ApprovalFiles.waitSeconds)))),
        ])
    }

    static func run(_ run: BackgroundRun, computer: String) -> JSONOut {
        let pr = run.pullRequestURL.flatMap { $0.hasPrefix("https://") && $0.count <= 500 ? $0 : nil }
        return .object([
            ("id", .string(run.id)), ("computer", .string(computer)),
            ("agent", .string(run.agent == CodexExec.agent ? "codex" : "claude")),
            ("project", .string(String(run.project.prefix(128)))),
            ("title", optional(run.commandTitle.isEmpty ? nil : String(run.commandTitle.prefix(128)))),
            ("task", .string(cut(run.task))), ("state", .string(run.state.rawValue)),
            ("paused_by_limit", .bool(run.isPaused)), ("started_at", seconds(run.startedAt)),
            ("finished_at", run.finishedAt.map(seconds) ?? .null), ("summary", optional(run.summary.map { cut($0) })),
            ("branch", optional(run.worktreeBranch.map { String($0.prefix(200)) })), ("branch_pending", .bool(false)),
            ("pr", optional(pr)), ("tokens", run.usage.map { .integer(Int64($0.tokens)) } ?? .null),
            ("cost_usd", run.usage?.cost.map { .number(($0 * 100).rounded() / 100) } ?? .null),
        ])
    }

    static func limit(id: String, service: String, window: String, title: String, percent: Double?, resetsAt: Date?,
                      runsOutAt: Date?, readAt: Date?, error: String?) -> JSONOut {
        .object([
            ("id", .string(id)), ("service", .string(String(service.prefix(64)))), ("window", .string(String(window.prefix(64)))),
            ("title", .string(String(title.prefix(128)))),
            ("used_percent", percent.map { .number((min(max($0, 0), 150) * 10).rounded() / 10) } ?? .null),
            ("resets_at", resetsAt.map(seconds) ?? .null), ("runs_out_at", runsOutAt.map(seconds) ?? .null),
            ("read_at", readAt.map(seconds) ?? .null), ("stale", .bool(false)),
            ("error", optional(error.map { cut($0) })),
        ])
    }

    // MARK: Patches

    /// The ops that turn `old` into `new`, collection by collection: changed or new items `put`, gone ones `del`.
    static func diff(_ old: [String: Collection], _ new: [String: Collection]) -> [JSONOut] {
        var ops: [JSONOut] = []
        for name in collectionNames {
            let before = Dictionary((old[name] ?? []).map { ($0.id, $0.value.text) }) { first, _ in first }
            let after = new[name] ?? []
            let now = Set(after.map(\.id))
            for item in after where before[item.id] != item.value.text {
                ops.append(.object([("op", .string("put")), ("c", .string(name)), ("v", item.value)]))
            }
            for id in before.keys.sorted() where !now.contains(id) {
                ops.append(.object([("op", .string("del")), ("c", .string(name)), ("id", .string(id))]))
            }
        }
        return ops
    }

    static func stateBody(rev: Int64, _ collections: [String: Collection]) -> JSONOut {
        .object([
            ("rev", .integer(rev)),
            ("c", .object(collectionNames.map { name in (name, .array((collections[name] ?? []).map(\.value))) })),
        ])
    }

    static func reply(ok: Bool, error code: String? = nil, text: String? = nil, id: String? = nil) -> JSONOut {
        var fields: [(String, JSONOut)] = [("ok", .bool(ok))]
        if let code {
            var error: [(String, JSONOut)] = [("code", .string(code))]
            if let text { error.append(("text", .string(String(text.prefix(500))))) }
            fields.append(("error", .object(error)))
        }
        if let id { fields.append(("id", .string(id))) }
        return .object(fields)
    }

    /// `run.log`'s answer: the log's entries after `after`, at most 200, each cut to 400 characters.
    static func runLog(id: String, entries: [StreamJSON.Entry], after: Int) -> JSONOut {
        let start = min(max(after, 0), entries.count)
        let page = entries[start...].prefix(200)
        let lines = page.map { entry -> JSONOut in
            let kind: String = switch entry.kind {
            case .text: "text"
            case .tool: "tool"
            case .result: "result"
            case .error: "error"
            }
            return .object([("kind", .string(kind)), ("text", .string(String(entry.text.prefix(400))))])
        }
        return .object([
            ("id", .string(id)), ("after", .integer(Int64(start))), ("lines", .array(lines)),
            ("more", .bool(start + page.count < entries.count)),
        ])
    }
}

/// The app's side of `MobileHub`: builds the state from the stores, makes patches, carries out commands.
@MainActor
final class MobileAppState: Mobile.HubHandler {
    private let sessions: SessionStore
    private let runs: RunStore
    private let usage: UsageStore
    private let limits: HubLimitsStore
    private let projects: ProjectStore
    private let launcher: LaunchController
    private let services: AIServiceStore
    /// This computer's id and name, known once the hub's identity is read.
    var computer = (id: "", name: "Mac")

    private var rev: Int64 = 0
    private var sent: [String: Mobile.Collection] = [:]

    init(sessions: SessionStore, runs: RunStore, usage: UsageStore, limits: HubLimitsStore, projects: ProjectStore,
         launcher: LaunchController, services: AIServiceStore) {
        self.sessions = sessions
        self.runs = runs
        self.usage = usage
        self.limits = limits
        self.projects = projects
        self.launcher = launcher
        self.services = services
    }

    // MARK: The state

    func collections(now: Date = .now) -> [String: Mobile.Collection] {
        let id = computer.id
        let local = sessions.items.filter { $0.session.machine == nil }
        let agents = Dictionary(local.map { ($0.id, Mobile.agent($0.session.agent)) }) { first, _ in first }
        let requests = sessions.approvals.values.filter { $0.machineID == nil }.sorted { $0.created < $1.created }
        // Finished tasks for a day, at most 50 (SPEC-mobile «The state»).
        let shownRuns = runs.runs
            .filter { $0.state == .running || ($0.finishedAt ?? $0.startedAt) > now.addingTimeInterval(-86_400) }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(50)
        let computers: Mobile.Collection = [(id, .object([
            ("id", .string(id)), ("name", .string(String(computer.name.prefix(128)))), ("color", .integer(0)),
            ("via", .string("self")), ("online", .bool(true)),
            ("agents", .object([
                ("claude", .bool(services.agents[.claudeCode] != nil)), ("codex", .bool(services.agents[.codex] != nil)),
                ("copilot", .bool(services.agents[.copilot] != nil)),
            ])),
            ("background_allowed", .bool(true)),
            ("projects", .array(projects.projects.prefix(500).map { project in
                .object([("key", .string(Mobile.projectKey(project.path))), ("name", .string(String(project.name.prefix(128))))])
            })),
            // This Mac is the one answering: «last seen» is now, so it isn't sent (it would make a patch every second).
            ("running_tasks", .integer(Int64(runs.running.count))), ("last_seen", .null),
        ]))]
        var limitItems: Mobile.Collection = []
        if let snapshot = usage.snapshot {
            for window in snapshot.windows {
                let key = "claude|\(window.key)"
                limitItems.append((key, Mobile.limit(
                    id: key, service: "claude", window: window.key, title: window.title, percent: window.utilization,
                    resetsAt: window.resetsAt, runsOutAt: nil, readAt: snapshot.fetchedAt, error: nil)))
            }
        }
        for service in limits.limits {
            for (index, window) in service.windows.enumerated() {
                let key = "\(service.source.rawValue)|\(index)"
                limitItems.append((key, Mobile.limit(
                    id: key, service: service.source.rawValue, window: String(index), title: window.title,
                    percent: window.percent, resetsAt: window.resetsAt, runsOutAt: window.runsOutAt, readAt: nil,
                    error: service.error)))
            }
        }
        let free = (try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        return [
            "computers": computers,
            "sessions": local.map { ($0.id, Mobile.session($0, computer: id)) },
            "requests": requests.map { ($0.id, Mobile.request($0, agent: agents[$0.sessionID] ?? "claude", computer: id)) },
            "runs": shownRuns.map { ($0.id, Mobile.run($0, computer: id)) },
            "limits": limitItems,
            "hub": [("hub", .object([
                // In steps of 100 MB: the exact count moves all the time.
                ("id", .string("hub")), ("free_bytes", free.map { .integer(max(0, $0) / 100_000_000 * 100_000_000) } ?? .null),
                ("tasks_allowed", .bool(true)),
            ]))],
        ]
    }

    func state(for pairing: Mobile.PairingRecord) async -> Mobile.JSONOut {
        let now = collections()
        if sent.isEmpty || !Mobile.diff(sent, now).isEmpty {
            rev += 1
            sent = now
        }
        return Mobile.stateBody(rev: rev, sent)
    }

    /// A `patch` body when something changed since the last state or patch; nil otherwise.
    func patch() -> Mobile.JSONOut? {
        guard !sent.isEmpty else { return nil }
        let now = collections()
        let ops = Mobile.diff(sent, now)
        guard !ops.isEmpty else { return nil }
        let base = rev
        rev += 1
        sent = now
        return .object([("rev", .integer(rev)), ("base", .integer(base)), ("ops", .array(Array(ops.prefix(2000))))])
    }

    // MARK: Commands

    func answer(_ command: Mobile.HubCommand, to message: Mobile.Message, from pairing: Mobile.PairingRecord) async
        -> (Mobile.MessageType, Mobile.JSONOut)? {
        let from = pairing.phone.name
        switch command {
        case let .approvalAnswer(id, allow):
            guard sessions.approvals.values.contains(where: { $0.id == id && $0.machineID == nil }) else {
                return (.reply, Mobile.reply(ok: false, error: "not_found"))
            }
            sessions.decide(requestID: id, allow: allow)
            AppLog.info("Mobile: permission \(allow ? "allowed" : "denied") from \(from)")
            return (.reply, Mobile.reply(ok: true))
        case let .taskStart(task):
            return (.reply, await start(task, from: from))
        case let .runStop(id):
            guard runs.run(id: id)?.state == .running else { return (.reply, Mobile.reply(ok: false, error: "not_found")) }
            runs.stop(id)
            AppLog.info("Mobile: background run stopped from \(from)")
            return (.reply, Mobile.reply(ok: true))
        case .runStopAll:
            let count = runs.stopAll()
            AppLog.info("Mobile: \(count) background run(s) stopped from \(from)")
            return (.reply, Mobile.reply(ok: true))
        case let .runLog(id, after):
            guard let run = runs.run(id: id) else { return (.reply, Mobile.reply(ok: false, error: "not_found")) }
            let url = run.logURL
            let entries = await Task.detached(priority: .utility) {
                StreamJSON.entries(fromLog: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
            }.value
            return (.runLog, Mobile.runLog(id: id, entries: entries, after: Int(after ?? 0)))
        case .runFetchBranch:
            // Branches are fetched from other computers' runs; this Mac's runs are here already.
            return (.reply, Mobile.reply(ok: false, error: "not_found"))
        case .economicsGet, .pushPrefs:
            return (.reply, Mobile.reply(ok: false, error: "not_allowed"))
        case .hello, .sync, .unpair, .notForHub:
            return nil
        }
    }

    /// `task.start` the way the Telegram bot starts a task: the launcher's background rules, its limit guard and its
    /// questions (`reply.question`), which the phone answers by sending the same task with its choice.
    private func start(_ task: Mobile.TaskStart, from: String) async -> Mobile.JSONOut {
        guard task.computer == computer.id else { return Mobile.reply(ok: false, error: "not_found") }
        guard let project = projects.projects.first(where: { Mobile.projectKey($0.path) == task.project }) else {
            return Mobile.reply(ok: false, error: "not_found")
        }
        let codexPath: String?
        switch task.agent {
        case .claude: codexPath = nil
        case .codex:
            guard let path = services.agents[.codex]?.path else { return Mobile.reply(ok: false, error: "not_found") }
            codexPath = path
        default: return Mobile.reply(ok: false, error: "not_allowed")
        }
        let asked = Date()
        if task.whenLimit == "force", launcher.pendingLimit[project.path] != nil {
            launcher.launchDespiteLimit(in: project)
        } else if task.whenLimit == "after_reset", launcher.pendingLimit[project.path] != nil {
            launcher.launchAfterReset(in: project)
        } else if task.worktree == "yes", launcher.pendingConfirmation[project.path] != nil {
            launcher.confirmPending(in: project)
        } else {
            launcher.launch(.customTask(task.text), in: project, mode: .background, codexPath: codexPath)
        }
        AppLog.info("Mobile: task sent to \(project.name) from \(from)")
        for _ in 0..<120 where launcher.working.contains(project.path) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        let message = launcher.messages[project.path]
        if let message, launcher.pendingLimit[project.path] != nil {
            return question("limit", message.text)
        }
        if let message, launcher.pendingConfirmation[project.path] != nil {
            return question("busy_folder", message.text)
        }
        if let message, message.isError {
            return Mobile.reply(ok: false, error: "failed", text: message.text)
        }
        let started = runs.runs.filter { $0.projectPath == project.path && $0.startedAt >= asked.addingTimeInterval(-1) }
            .max { $0.startedAt < $1.startedAt }
        return Mobile.reply(ok: true, id: started?.id)
    }

    private func question(_ kind: String, _ text: String) -> Mobile.JSONOut {
        .object([
            ("ok", .bool(false)), ("error", .null),
            ("question", .object([("kind", .string(kind)), ("text", .string(String((text.isEmpty ? "?" : text).prefix(500))))])),
        ])
    }
}
