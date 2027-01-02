import Foundation

// What the phone sees and asks of this Mac (SPEC-mobile «Hub → phone», «Phone → hub»): the state's collections built
// from the app's stores, patches when they change, and the commands carried out the way the Telegram bot does them.
// The other computers it reaches over SSH come as its workers, each under its own computer id (`ComputerIDs`).

extension Mobile {
    /// One collection's items: id → the item's JSON.
    typealias Collection = [(id: String, value: JSONOut)]

    static let collectionNames = ["computers", "sessions", "requests", "runs", "limits", "hub"]

    /// One id per computer on the phone (SPEC-mobile «Computers»): a worker goes by the id its helper reports — its own
    /// AI Hub Bar's `computer`, or one the helper keeps — so a Mac paired directly and the same Mac seen through this hub
    /// are one computer. A worker whose helper is older and reports none (or reports an id already taken here: this
    /// Mac's own, another worker's) stays under its `RemoteMachine.id`, as before.
    struct ComputerIDs {
        private var byMachine: [String: String] = [:]
        private var byComputer: [String: String] = [:]

        /// `reported`: `RemoteMachines.computerIDs`, by `RemoteMachine.id`.
        init(hub: String, workers: [RemoteMachine], reported: [String: String]) {
            var taken: Set<String> = [hub]
            for machine in workers {
                let others = workers.contains { $0.id != machine.id && $0.id == reported[machine.id] }
                let id = reported[machine.id].flatMap { taken.contains($0) || others ? nil : $0 } ?? machine.id
                taken.insert(id)
                byMachine[machine.id] = id
                byComputer[id] = machine.id
            }
        }

        /// The id the phone knows a worker by.
        func computer(for machineID: String) -> String { byMachine[machineID] ?? machineID }

        /// The worker (`RemoteMachine.id`) a computer id from the phone points at; its `RemoteMachine.id` too, from a
        /// phone that still has the state from before its helper reported an id.
        func machine(for computer: String) -> String? {
            byComputer[computer] ?? (byMachine[computer] != nil ? computer : nil)
        }
    }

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

    /// The agent by its own name, where `agent` has none for it: an older app would drop the whole state over a value it
    /// doesn't know (README «Every agent alike»).
    static func agentID(_ kind: AgentKind?) -> [(String, JSONOut)] {
        kind == .antigravity ? [("agent_id", .string(AgentKind.antigravity.rawValue))] : []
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

    static func session(_ item: SessionStore.Item, computer: String, logRev: Int64? = nil, writable: Bool = false,
                        inbox: Bool = false, resumable: Bool = false, field: Bool = false,
                        stopsAfterStep: Bool = false, stopping: Bool = false) -> JSONOut {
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
        var fields: [(String, JSONOut)] = [
            ("id", .string(session.id)), ("computer", .string(computer)), ("agent", .string(agent(session.agent))),
            ("project", .string(String(session.displayProject.prefix(128)))),
            ("worktree", optional(session.worktreeName.map { String($0.prefix(128)) })), ("state", .string(state)),
            ("task", optional(session.promptTask.map { cut($0) })), ("doing", optional(doing.map { cut($0) })),
            ("context_percent", item.context.map { .number(($0 * 1000).rounded() / 10) } ?? .null),
            ("started_at", session.startedAt.map(seconds) ?? .null), ("updated_at", seconds(session.updatedAt)),
        ] + agentID(session.agent)
        // Only a conversation this Mac can read has one; `writable` only on a session the hub runs itself.
        if let rev = logRev { fields.append(("log_rev", .integer(rev))) }
        // `inbox`: open elsewhere on this Mac, `session.send` goes in as a message from AI Hub Bar; no «Стоп», no end.
        // `resumable`: closed, and `session.resume` goes on with it there.
        if stopsAfterStep { fields.append(("stops_after_step", .bool(true))) }
        if stopping { fields.append(("stopping", .bool(true))) }
        // `field`: its model, effort, mode and commands can be asked for.
        if writable { fields += [("writable", .bool(true))] + (field ? [("field", .bool(true))] : []) }
        else if inbox { fields.append(("inbox", .bool(true))) }
        else if resumable { fields.append(("resumable", .bool(true))) }
        if let title = session.title { fields.append(("title", .string(String(title.prefix(SessionMarks.titleLimit))))) }
        if session.pinned { fields.append(("pinned", .bool(true))) }
        return .object(fields)
    }

    /// `sessions.archived`'s answer: this Mac's hidden sessions, newest first, at most 100.
    static func archived(_ items: [SessionStore.Item]) -> JSONOut {
        let rows = items.sorted { $0.session.updatedAt > $1.session.updatedAt }.prefix(100).map { item -> JSONOut in
            let session = item.session
            return .object([
                ("id", .string(session.id)), ("agent", .string(agent(session.agent))),
                ("project", .string(String(session.displayProject.prefix(128)))),
                ("task", optional(session.promptTask.map { cut($0) })),
                ("title", optional(session.title.map { String($0.prefix(SessionMarks.titleLimit)) })),
                ("updated_at", seconds(session.updatedAt)),
            ])
        }
        return .object([("sessions", .array(rows))])
    }

    /// The most lines in a `session.log` page, and the most bytes they take, so the frame stays under 60 KB.
    static let logPageLines = 500
    static let logPageBytes = 56_000

    /// `session.log`'s answer: with `after` the lines newer than it, oldest first; else the page that ends before
    /// `before` (or at the end). Lines are numbered by their place, so `n` is an index.
    static func sessionLog(session: String, lines: [SessionTranscript.Line], rev: Int64, before: Int64?, after: Int64?) -> JSONOut {
        func line(_ line: SessionTranscript.Line) -> JSONOut {
            var fields: [(String, JSONOut)] = [("n", .integer(Int64(line.n))), ("kind", .string(line.kind.rawValue))]
            if let at = line.at { fields.append(("at", seconds(at))) }
            fields.append(("text", .string(line.text)))
            if let tool = line.tool { fields.append(("tool", .string(String(tool.prefix(64))))) }
            if line.cont { fields.append(("cont", .bool(true))) }
            if let via = line.via { fields.append(("via", .string(via.rawValue))) }
            if let name = line.name { fields.append(("name", .string(String(name.prefix(SessionTranscript.nameLimit))))) }
            if let of = line.of { fields.append(("of", .integer(Int64(of)))) }
            if !line.diffs.isEmpty { fields.append(("diff", diff(line.diffs))) }
            return .object(fields)
        }
        var page: [JSONOut] = []
        var bytes = 0
        func fits(_ value: JSONOut) -> Bool {
            let size = value.bytes.count + 1
            guard page.isEmpty || (page.count < logPageLines && bytes + size <= logPageBytes) else { return false }
            bytes += size
            return true
        }
        let more: Bool
        if let after {
            var index = Int(min(after, Int64(lines.count - 1))) + 1
            while index < lines.count {
                let value = line(lines[index])
                guard fits(value) else { break }
                page.append(value)
                index += 1
            }
            more = index < lines.count
        } else {
            var index = Int(min(before ?? Int64(lines.count), Int64(lines.count)))
            while index > 0 {
                let value = line(lines[index - 1])
                guard fits(value) else { break }
                page.append(value)
                index -= 1
            }
            page.reverse()
            more = index > 0
        }
        return .object([("session", .string(session)), ("lines", .array(page)), ("more", .bool(more)), ("rev", .integer(rev))])
    }

    /// A line's `diff`: at most five files, and no more text than a phone shows under a step.
    static func diff(_ diffs: [StepDiff]) -> JSONOut {
        var left = 6000
        return .array(diffs.filter { (1...1024).contains($0.path.unicodeScalars.count) }.prefix(5).map { diff in
            let (text, cut) = StepDiff.head(diff.text.components(separatedBy: "\n"), limit: min(4000, left))
            left -= text.unicodeScalars.count
            var fields: [(String, JSONOut)] = [("path", .string(diff.path)), ("added", .integer(Int64(diff.added))), ("removed", .integer(Int64(diff.removed)))]
            if !text.isEmpty { fields.append(("text", .string(text))) }
            if cut || diff.cut { fields.append(("cut", .bool(true))) }
            return .object(fields)
        })
    }

    static func sessionWork(session: String, todos: [SessionTodo], work: [SessionWork.Item], stoppable: Bool) -> JSONOut {
        .object([("session", .string(session)),
                 ("todos", .array(todos.filter { !$0.content.isEmpty }.prefix(50).map {
                     .object([("text", .string(cut($0.content, 200))), ("state", .string($0.status.rawValue))])
                 })),
                 ("work", .array(work.filter { (1...64).contains($0.id.unicodeScalars.count) }.suffix(20).map { item in
                     var fields: [(String, JSONOut)] = [("id", .string(item.id)), ("kind", .string(item.kind.rawValue)), ("title", .string(cut(item.title, 200)))]
                     if let since = item.since { fields.append(("since", seconds(since))) }
                     if stoppable, item.stoppable { fields.append(("stoppable", .bool(true))) }
                     return .object(fields)
                 }))])
    }

    /// What `session.field` answers. `modes` — those a device may choose: both ask.
    static let deviceModes = ["default", "plan"]

    static func sessionField(session: String, _ field: HostedField) -> JSONOut {
        func short(_ text: String, _ limit: Int) -> String { String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit))) }
        var fields: [(String, JSONOut)] = [("session", .string(session))]
        if let model = field.current?.id, model.count <= 64 { fields.append(("model", .string(model))) }
        if let effort = field.effort { fields.append(("effort", .string(short(effort, 16)))) }
        if let mode = field.mode { fields.append(("mode", .string(short(mode, 32)))) }
        fields.append(("models", .array(field.models.filter { $0.id.count <= 64 }.prefix(24).map { model in
            .object([("id", .string(model.id)), ("title", .string(short(model.title.isEmpty ? model.id : model.title, 64))),
                     ("efforts", .array(model.efforts.prefix(8).map { .string(short($0, 16)) }))])
        })))
        fields.append(("commands", .array(field.commands.filter { $0.id.count <= 64 }.prefix(150).map { command in
            var item: [(String, JSONOut)] = [("name", .string(command.id))]
            if !command.hint.isEmpty { item.append(("hint", .string(short(command.hint, 64)))) }
            if !command.about.isEmpty { item.append(("about", .string(short(command.about, 120)))) }
            if field.sign != "/" { item.append(("sign", .string(field.sign))) }
            return .object(item)
        })))
        fields.append(("modes", .array(deviceModes.map { .string($0) })))
        // One of the agent's own, which the other side has no words for.
        if let mode = field.mode, !HostedField.modes.contains(mode) {
            fields.append(("mode_names", .array([.object([("id", .string(short(mode, 32))), ("title", .string(short(HostedField.modeTitle(mode), 64)))])])))
        }
        return .object(fields)
    }

    static func request(_ own: ApprovalRequest, agent: String, computer: String) -> JSONOut {
        let request = own.elsewhere()
        let created = Date(timeIntervalSince1970: request.created)
        var fields: [(String, JSONOut)] = [
            ("id", .string(request.id)), ("session", .string(request.sessionID)), ("computer", .string(computer)),
            ("agent", .string(agent)), ("project", optional(request.project.map { String($0.prefix(128)) })),
            ("tool", .string(String((request.tool.isEmpty ? "?" : request.tool).prefix(64)))),
            ("summary", .string(cut(request.summary))), ("created_at", seconds(created)),
            ("expires_at", seconds(created.addingTimeInterval(TimeInterval(ApprovalFiles.waitSeconds)))),
        ]
        if let questions = request.questions { fields.append(("questions", Mobile.questions(questions))) }
        if let plan = request.plan { fields.append(("plan", .string(plan))) }
        if request.thereOnly { fields.append(("there_only", .bool(true))) }
        fields += agentID(request.agent.flatMap(AgentKind.init(rawValue:)))
        return .object(fields)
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
            ("session", optional(run.continues)),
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

    static func reply(ok: Bool, error code: String? = nil, text: String? = nil, id: String? = nil, note: String? = nil) -> JSONOut {
        var fields: [(String, JSONOut)] = [("ok", .bool(ok))]
        if let code {
            var error: [(String, JSONOut)] = [("code", .string(code))]
            if let text { error.append(("text", .string(String(text.prefix(500))))) }
            fields.append(("error", .object(error)))
        }
        if let id { fields.append(("id", .string(id))) }
        if let note { fields.append(("note", .string(String(note.prefix(500))))) }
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
    // MARK: Other computers

    static func remoteRun(_ run: RemoteSnapshot.Run, computer: String, now: Date) -> JSONOut {
        let state: String = switch run.state {
        case .running: "running"
        case .succeeded: "succeeded"
        case .failed: "failed"
        case .stopped: "stopped"
        }
        return .object([
            ("id", .string(run.id)), ("computer", .string(computer)), ("agent", .string("claude")),
            ("project", .string(String(run.project.prefix(128)))), ("title", .null), ("task", .string(cut(run.task ?? ""))),
            ("state", .string(state)), ("paused_by_limit", .bool(false)), ("started_at", seconds(run.started ?? run.finished ?? now)),
            ("finished_at", run.finished.map(seconds) ?? .null), ("summary", optional(run.summary.map { cut($0) })),
            ("branch", optional(run.tidied ? nil : run.branch.map { String($0.prefix(200)) })),
            ("branch_pending", .bool(run.pending && !run.tidied)), ("pr", .null), ("tokens", .null),
            ("cost_usd", run.cost.map { .number((max(0, $0) * 100).rounded() / 100) } ?? .null),
        ])
    }

    // MARK: Journal

    /// `journal`: a page of «Журнал», newest first — the records older than `before` (none when nobody has that id) that
    /// `takes` keeps, each text one line cut as README «Журнал» says.
    static func journal(_ events: [JournalEvent], before: String?, filter: String, takes: (JournalEvent.Kind) -> Bool,
                        page: Int = 50) -> JSONOut {
        var older = events.sorted { $0.at > $1.at }[...]
        if let before {
            guard let index = older.firstIndex(where: { $0.id == before }) else {
                return .object([("filter", .string(filter)), ("events", .array([])), ("more", .bool(false))])
            }
            older = older[(index + 1)...]
        }
        var shown: [JournalEvent] = []
        for event in older where takes(event.kind) {
            shown.append(event)
            if shown.count > page { break }
        }
        func text(_ key: String, _ value: String?, _ limit: Int) -> [(String, JSONOut)] {
            guard let value, !value.isEmpty else { return [] }
            return [(key, .string(ActionJournal.line(value, limit: limit)))]
        }
        let items: [JSONOut] = shown.prefix(page).map { event in
            let origin: [(String, JSONOut)] = [("place", .string(event.origin.place.rawValue))] + text("name", event.origin.name, 64)
            var fields: [(String, JSONOut)] = [
                ("id", .string(event.id)), ("at", seconds(event.at)), ("kind", .string(event.kind.rawValue)), ("origin", .object(origin)),
            ]
            fields += text("project", event.project, 80) + text("computer", event.computer, 80) + text("title", event.title, 120)
                + text("detail", event.detail, 160)
            if let result = event.result { fields.append(("result", .string(result.rawValue))) }
            return .object(fields)
        }
        return .object([("filter", .string(filter)), ("events", .array(items)), ("more", .bool(shown.count > page))])
    }

    // MARK: Economics

    /// `economics`: the last 30 days of Claude Code tokens (priced with the Anthropic API price from Settings, as
    /// «История лимитов» does; without one, no days) and the 20 models cheapest for the chosen task, released in the
    /// last year, with the task's cost, the month's cost and the time, as «Экономика AI» shows them.
    static func economics(size: String, days: [UsageDay], price: APIPrice?, models: [ModelPrice], speeds: [String: ModelSpeed],
                          readAt: Date?, now: Date) -> JSONOut {
        let taskSize: TaskSize = switch size {
        case "question": .question
        case "feature": .large
        default: .task
        }
        let recent = UsageDays.recent(days, count: 30, now: now).sorted { $0.day < $1.day }.suffix(31)
        let dayItems: [JSONOut] = price.map { price in
            recent.map { day in
                .object([
                    ("day", .string(day.day)), ("model", .string("claude-code")), ("tokens", .integer(Int64(day.tokens))),
                    ("cost_usd", .number((day.cost(price) * 100).rounded() / 100)),
                ])
            }
        } ?? []
        let rows = ModelPriceRow.rows(models, task: taskSize.tokens, month: TaskTokens.of(Array(recent)), provider: nil, search: "",
                                      since: ModelPriceRow.yearAgo(from: now), speeds: speeds, steps: taskSize.steps)
            .sorted { $0.taskCost < $1.taskCost }
            .prefix(20)
        let modelItems: [JSONOut] = rows.map { row in
            .object([
                ("id", .string(String(row.id.prefix(200)))), ("name", .string(String(row.name.prefix(128)))),
                ("provider", .string(String(row.price.provider.prefix(64)))),
                // A question costs fractions of a cent, a month hundreds of dollars.
                ("task_cost_usd", .number((max(0, row.taskCost) * 100_000).rounded() / 100_000)),
                ("month_cost_usd", .number((max(0, row.monthCost) * 100).rounded() / 100)),
                ("task_seconds", row.taskSeconds.isFinite ? .number(row.taskSeconds.rounded()) : .null),
            ])
        }
        // The month's tokens by kind: a computer that sees this one prices them at any model it has (a field the
        // phone ignores until it needs it — unknown body fields are allowed).
        let month = TaskTokens.of(Array(recent))
        return .object([
            ("size", .string(size)), ("days", .array(dayItems)), ("models", .array(modelItems)),
            ("read_at", readAt.map(seconds) ?? .null),
            ("month_tokens", .object([
                ("input", .integer(Int64(month.input))), ("output", .integer(Int64(month.output))),
                ("cache_read", .integer(Int64(month.cacheRead))), ("cache_write", .integer(Int64(month.cacheWrite))),
            ])),
        ])
    }

    // MARK: A service's history

    static let historyWindows = 12
    static let historyPoints = 400
    /// All the windows' together: at some 36 bytes each the answer stays well under a frame's 60 KB.
    static let historyTotal = 1_300
    /// One reading for each half an hour: 8 days of them (`LimitHistory.keep`) are 384.
    static let historyStep: TimeInterval = 30 * 60

    /// `limits.history`: the readings kept of a service's windows, its notes and its tokens per project. A service this
    /// Mac doesn't read has empty lists; nothing is worked out from a percentage.
    static func limitsHistory(service: String, limit: HubLimit?, history: LimitHistory, now: Date) -> JSONOut {
        let shown = Array((limit?.windows ?? []).prefix(historyWindows))
        let readings = shown.map { window in limit.map { history.readings[LimitHistory.key($0.source, window.title)] ?? [] } ?? [] }
        var step = historyStep
        var points = readings.map { thinned($0, step: step, now: now) }
        while points.reduce(0, { $0 + $1.count }) > historyTotal {
            step *= 2
            points = readings.map { thinned($0, step: step, now: now) }
        }
        let windows = shown.enumerated().map { index, window in
            JSONOut.object([
                ("window", .string(String(index))), ("title", .string(String(window.title.prefix(128)))),
                ("points", .array(points[index].map {
                    .object([("at", seconds($0.at)), ("percent", .number((min(max($0.percent, 0), 150) * 10).rounded() / 10))])
                })),
            ])
        }
        return .object([
            ("service", .string(service)), ("windows", .array(windows)),
            ("notes", .array((limit?.notes ?? []).prefix(10).map { .string(cut($0.text, 190)) })),
            ("projects", .array((limit?.projects ?? []).prefix(20).map {
                .object([("name", .string(String($0.name.prefix(128)))), ("tokens", .integer(Int64(max(0, $0.tokens))))])
            })),
        ])
    }

    /// The last reading of every `step`, the oldest first; those of the days kept only (a service no longer read
    /// keeps its old ones in the file).
    static func thinned(_ readings: [LimitHistory.Reading], step: TimeInterval = historyStep, now: Date) -> [LimitHistory.Reading] {
        var kept: [LimitHistory.Reading] = []
        var slot: Int?
        for reading in readings where now.timeIntervalSince(reading.at) <= LimitHistory.keep {
            let own = Int((reading.at.timeIntervalSince1970 / step).rounded(.down))
            if own == slot { kept.removeLast() }
            kept.append(reading)
            slot = own
        }
        return kept.suffix(historyPoints)
    }
}

/// The app's side of `MobileHub`: builds the state from the stores, makes patches, carries out commands.
@MainActor
final class MobileAppState: Mobile.HubHandler {
    private let settings: AppSettings
    private let sessions: SessionStore
    private let runs: RunStore
    private let usage: UsageStore
    private let limits: HubLimitsStore
    private let projects: ProjectStore
    private let launcher: LaunchController
    private let services: AIServiceStore
    private let remote: RemoteMachines
    private let prices: ModelPriceStore
    private let hosted: HostedSessions
    /// This computer's id and name, known once the hub's identity is read.
    var computer = (id: "", name: "Mac")
    /// Where a phone's actions are written: «Журнал» (`AppLog`); tests read them here.
    var journal: (String) -> Void = { AppLog.info($0) }
    /// The person's own «Журнал» (the main window, `ActionJournal`): what another device did to a session here — a
    /// message typed into it, its answer stopped, a rename, a file written — with who, which session and when, never
    /// the text (SPEC-remote-sessions «Security», stage 4). The text log alone is not where a person looks.
    var noted: (_ words: String, _ session: String, _ project: String, _ from: String) -> Void = { words, session, project, from in
        ActionJournal.record(.other, keys: [ActionJournal.sessionKey(session)], project: project, detail: words, origin: .phone(from))
    }
    /// Whether «Не спать» holds this Mac awake now (`hub.keep_awake`); nil — not known.
    var keepsAwake: () -> Bool? = { nil }
    /// Lumen's side (README «The companion»); nil — the hub has none.
    var companion: Mobile.CompanionSide?
    /// The pairings whose question the companion is answering now: one at a time each (`busy`).
    private var companionAsking: Set<String> = []
    /// Each answer and each spoken piece of text may cost money: an hour's worth per paired device.
    private var companionAsks = Mobile.HourlyLimit(most: 60)
    private var companionSpeeches = Mobile.HourlyLimit(most: 200)

    /// `session.continue` requests waiting for a limit's reset, kept across quits (tests point it at a temporary file).
    var later = Mobile.LaterContinues(file: SessionFiles.supportDirectory.appending(path: "later-continues.json"))

    private var rev: Int64 = 0
    private var sent: [String: Mobile.Collection] = [:]
    private var pushWatch = Mobile.PushWatch()

    init(settings: AppSettings, sessions: SessionStore, runs: RunStore, usage: UsageStore, limits: HubLimitsStore,
         projects: ProjectStore, launcher: LaunchController, services: AIServiceStore, remote: RemoteMachines,
         prices: ModelPriceStore, hosted: HostedSessions) {
        self.settings = settings
        self.sessions = sessions
        self.runs = runs
        self.usage = usage
        self.limits = limits
        self.projects = projects
        self.launcher = launcher
        self.services = services
        self.remote = remote
        self.prices = prices
        self.hosted = hosted
    }

    /// The other computers the phone sees: those switched on in Settings.
    private var workers: [RemoteMachine] {
        settings.remoteMachines.filter(\.isOn)
    }

    // MARK: The state

    private var computerIDs: Mobile.ComputerIDs {
        Mobile.ComputerIDs(hub: computer.id, workers: workers, reported: remote.computerIDs)
    }

    private var freeBytes = Remembered<Int64?>(life: 30)

    func collections(now: Date = .now) -> [String: Mobile.Collection] {
        let id = computer.id
        let ids = computerIDs
        let shown = Set(workers.map(\.id))
        let items = sessions.items.filter { $0.session.machine.map { shown.contains($0.id) } ?? true }
        let agents = Dictionary(items.map { ($0.id, Mobile.agent($0.session.agent)) }) { first, _ in first }
        let requests = sessions.approvals.values.filter { $0.machineID.map(shown.contains) ?? true }
            .sorted { $0.created < $1.created }
        // Finished tasks for a day, at most 50 (SPEC-mobile «The state»), this Mac's and the other computers'.
        let dayAgo = now.addingTimeInterval(-86_400)
        var runItems: [(started: Date, id: String, value: Mobile.JSONOut)] = runs.runs
            .filter { $0.state == .running || ($0.finishedAt ?? $0.startedAt) > dayAgo }
            .map { ($0.startedAt, $0.id, Mobile.run($0, computer: id)) }
        for machine in workers {
            for run in remote.runs[machine.id] ?? [] where run.state == .running || (run.finished ?? run.started ?? now) > dayAgo {
                runItems.append((run.started ?? now, run.id, Mobile.remoteRun(run, computer: ids.computer(for: machine.id), now: now)))
            }
        }
        runItems.sort { $0.started > $1.started }
        var computers: Mobile.Collection = [(id, .object([
            ("id", .string(id)), ("name", .string(String(computer.name.prefix(128)))), ("color", .integer(0)),
            ("via", .string("self")), ("online", .bool(true)),
            ("agents", .object([
                ("claude", .bool(services.agents[.claudeCode] != nil)), ("codex", .bool(services.agents[.codex] != nil)),
                ("copilot", .bool(services.agents[.copilot] != nil)), ("antigravity", .bool(services.agents[.antigravity] != nil)),
            ])),
            ("background_allowed", .bool(true)),
            ("projects", .array(projects.projects.prefix(500).map { project in
                .object([("key", .string(Mobile.projectKey(project.path))), ("name", .string(String(project.name.prefix(128))))])
            })),
            // This Mac is the one answering: «last seen» is now, so it isn't sent (it would make a patch every second).
            ("running_tasks", .integer(Int64(runs.running.count))), ("last_seen", .null),
        ]))]
        for machine in workers {
            let place = remote.places[machine.id]
            let running = (remote.runs[machine.id] ?? []).filter { $0.state == .running }.count
            let key = ids.computer(for: machine.id)
            computers.append((key, .object([
                ("id", .string(key)), ("name", .string(String(machine.title.prefix(128)))),
                // The panel's colour for it, after this Mac's 0.
                ("color", .integer(Int64(MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1))),
                ("via", .string("worker")), ("online", .bool(remote.links[machine.id] == .connected)),
                ("agents", .object([
                    ("claude", .bool(place?.agents.claude ?? false)), ("codex", .bool(place?.agents.codex ?? false)),
                ])),
                ("background_allowed", .bool(place?.agents.background ?? false)),
                ("projects", .array((place?.projects ?? []).prefix(500).map { project in
                    .object([("key", .string(Mobile.projectKey(project.path))), ("name", .string(String(project.name.prefix(128))))])
                })),
                ("running_tasks", .integer(Int64(running))), ("last_seen", .null),
            ])))
        }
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
        // Asking the volume takes some 20 ms, and this runs every second while a device is connected: on beta.24 it
        // was 5 % of a core. The figure is sent rounded to 100 MB, so half a minute old is as good.
        let free = freeBytes.value(now: now) {
            (try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
        }
        // For `inbox`: a hidden session of the same process counts too.
        let known = items + sessions.hiddenItems
        // Closed ones too: what a device goes on with once they left the list.
        let listed = Set(items.map(\.id))
        let rows = items + sessions.closedItems.filter { !listed.contains($0.id) }
        return [
            "computers": computers,
            "sessions": rows.map {
                let runsHere = $0.session.machine == nil && hosted.isHosted($0.id)
                return ($0.id, Mobile.session($0, computer: $0.session.machine.map { ids.computer(for: $0.id) } ?? id,
                                              logRev: SessionTranscript.logRev(of: $0.session),
                                              writable: runsHere && hosted.takesMessageFromDevice(hosted: $0.id),
                                              inbox: !runsHere && hosted.takesFromDevice($0, among: known),
                                              resumable: isResumable($0), field: runsHere && hosted.takesMessageFromDevice(hosted: $0.id),
                                              stopsAfterStep: !runsHere && SessionStore.stopsAfterStep($0), stopping: !runsHere && sessions.stopping.contains($0.id)))
            },
            "requests": requests.map {
                ($0.id, Mobile.request($0, agent: agents[$0.sessionID] ?? "claude", computer: $0.machineID.map(ids.computer(for:)) ?? id))
            },
            "runs": runItems.prefix(50).map { ($0.id, $0.value) },
            "limits": limitItems,
            "hub": [("hub", .object([
                // In steps of 100 MB: the exact count moves all the time.
                ("id", .string("hub")), ("free_bytes", free.map { .integer(max(0, $0) / 100_000_000 * 100_000_000) } ?? .null),
                ("tasks_allowed", .bool(true)), ("keep_awake", keepsAwake().map { .bool($0) } ?? .null),
                ("companion", companion?.row().map(Mobile.companionRow) ?? .null),
            ]))],
        ]
    }

    /// Whether a device may be offered to go on with it; whether it is open anywhere is asked when it does.
    private func isResumable(_ item: SessionStore.Item) -> Bool {
        let session = item.session
        var isFolder: ObjCBool = false
        return session.machine == nil && [.claudeCode, .codex, .antigravity].contains(session.agent) && item.state == .ended && !session.isInAntigravityApp
            && !hosted.holds(item.id) && !session.cwd.isEmpty && SessionFolderFiles.isSessionFolder(session.cwd)
            && FileManager.default.fileExists(atPath: session.cwd, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// A session by its id: the list's, else a closed one that left it.
    private func listed(_ id: String) -> SessionStore.Item? {
        sessions.items.first { $0.id == id } ?? sessions.closedItems.first { $0.id == id }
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

    // MARK: Pushes

    /// What happened since the last look that a phone away from the Mac should hear about (README «Push»): a new
    /// permission request, a session waiting for an answer, a finished background task, a Claude limit past a threshold,
    /// a session that may be stuck.
    func pushEvents() -> [Mobile.PushBody] {
        pushWatch.changes(pushCandidates())
    }

    private func pushCandidates() -> [(key: String, body: Mobile.PushBody)] {
        let id = computer.id
        let ids = computerIDs
        let shown = Set(workers.map(\.id))
        var list: [(key: String, body: Mobile.PushBody)] = []
        let items = sessions.items.filter { $0.session.machine.map { shown.contains($0.id) } ?? true }
        for request in sessions.approvals.values where request.machineID.map(shown.contains) ?? true {
            let place = items.first { $0.id == request.sessionID }?.session.placeTitle
            // A question is answered in the app: its push has no «Разрешить / Отклонить».
            let asks = !request.isPlain
            let title = asks ? request.asksQuestionTitle : request.asksTitle
            list.append(("approval|\(request.id)", Mobile.PushBody(
                kind: .approval, title: place.map { "\(title) — \($0)" } ?? title,
                text: [request.project, asks ? request.summary : request.text].compactMap { $0 }.joined(separator: ": "),
                computer: request.machineID.map(ids.computer(for:)) ?? id, request: asks ? nil : request.id, session: request.sessionID)))
        }
        for item in items where item.state == .waiting && sessions.approvals[item.id] == nil {
            let session = item.session
            list.append(("waiting|\(item.id)", Mobile.PushBody(
                kind: .waiting,
                title: session.agent == .claudeCode ? String(localized: "Claude ждёт ответа — \(session.placeTitle)")
                    : String(localized: "\(session.agentName) ждёт ответа — \(session.placeTitle)"),
                text: session.message ?? session.task ?? String(localized: "Нужно ваше решение."),
                computer: session.machine.map { ids.computer(for: $0.id) } ?? id, session: item.id)))
        }
        // Once per quiet stretch and per repeated command, as the Mac's own notification (`StuckWatch`).
        for item in items {
            guard let alert = sessions.stuckAlerts.entries[item.id] else { continue }
            list.append((Mobile.stuckPushKey(session: item.id, at: alert.at), Mobile.PushBody(
                kind: .stuck, title: StuckWatch.title(item.session), text: StuckWatch.body(alert.reason),
                computer: item.session.machine.map { ids.computer(for: $0.id) } ?? id, session: item.id)))
        }
        for run in runs.runs where run.state != .running {
            list.append(("run|\(run.id)", Mobile.PushBody(
                kind: .run, title: RunMessage.notificationTitle(run), text: RunMessage.notificationBody(run),
                computer: id, run: run.id)))
        }
        if let snapshot = usage.snapshot {
            let thresholds = settings.thresholds(for: .claude)
            for window in snapshot.windows where window.key == "five_hour" || window.key == "seven_day" {
                guard let threshold = thresholds.filter({ Double($0) <= window.utilization }).max() else { continue }
                let period = UsageWindow.resetMinutes(window.resetsAt).map(String.init) ?? "none"
                list.append(("limit|\(window.key)|\(period)|\(threshold)", Mobile.PushBody(
                    kind: .limit,
                    title: String(localized: "Лимит Claude: \(window.title.lowercased()) — \(UsageText.percent(window.utilization))"),
                    text: String(localized: "Порог \(threshold) %"), computer: id)))
            }
        }
        return list
    }

    // MARK: Commands

    /// The other computer a run of it belongs to, when it isn't this Mac's.
    private func worker(running runID: String) -> (machine: RemoteMachine, run: RemoteSnapshot.Run)? {
        for machine in workers {
            if let run = remote.run(runID, on: machine.id) { return (machine, run) }
        }
        return nil
    }

    func answer(_ command: Mobile.HubCommand, to message: Mobile.Message, from pairing: Mobile.PairingRecord) async
        -> (Mobile.MessageType, Mobile.JSONOut)? {
        let from = pairing.phone.name
        switch command {
        case let .approvalAnswer(id, allow, answers, plan, message):
            let shown = Set(workers.map(\.id))
            guard let request = sessions.approvals.values.first(where: {
                $0.id == id && ($0.machineID.map(shown.contains) ?? true)
            }) else {
                return (.reply, Mobile.reply(ok: false, error: "not_found"))
            }
            if request.elsewhere().thereOnly || (request.plan != nil && allow && !plan) {
                return (.reply, Mobile.reply(ok: false, error: "not_allowed"))
            }
            if request.plan != nil {
                guard answers == nil else { return (.reply, Mobile.reply(ok: false, error: "invalid")) }
                ActionJournal.$origin.withValue(.phone(from)) { sessions.answerPlan(requestID: id, change: allow ? nil : message ?? "") }
                journal(Mobile.Journal.approval(allow: allow, tool: request.tool, project: request.project, from: from))
                return (.reply, Mobile.reply(ok: true))
            }
            guard !plan, message == nil else { return (.reply, Mobile.reply(ok: false, error: "invalid")) }
            if let answers {
                // Only to a question, one text per question; a plain «Разрешить» to one is told to the agent as such.
                guard allow, answers.count == request.questions?.count else { return (.reply, Mobile.reply(ok: false, error: "invalid")) }
                ActionJournal.$origin.withValue(.phone(from)) { sessions.answer(requestID: id, answers: answers) }
                journal(Mobile.Journal.answered(tool: request.tool, project: request.project, from: from))
                return (.reply, Mobile.reply(ok: true))
            }
            // A hosted agent is told to ask in text; the hook of an open session would only stop waiting.
            if allow, request.questions != nil, hosted.sessions[request.sessionID] == nil {
                return (.reply, Mobile.reply(ok: false, error: "not_allowed"))
            }
            ActionJournal.$origin.withValue(.phone(from)) { sessions.decide(requestID: id, allow: allow) }
            journal(Mobile.Journal.approval(allow: allow, tool: request.tool, project: request.project, from: from))
            return (.reply, Mobile.reply(ok: true))
        case let .taskStart(task):
            if Mobile.sameComputer(task.computer, computer.id) { return (.reply, await start(task, from: from)) }
            return (.reply, await startRemotely(task, from: from))
        case let .sessionContinue(request):
            return (.reply, await continueSession(request, from: from))
        case .linkOffer:
            // Answered by the hub itself, which knows whether it agreed to see that computer back.
            return (.reply, Mobile.reply(ok: false, error: "not_allowed"))
        case let .runStop(id):
            if let run = runs.run(id: id), run.state == .running {
                ActionJournal.$origin.withValue(.phone(from)) { runs.stop(id) }
                journal(Mobile.Journal.runStopped(id, project: run.project, from: from))
            } else if let found = worker(running: id), found.run.state == .running {
                ActionJournal.$origin.withValue(.phone(from)) { remote.stopRun(id, machineID: found.machine.id) }
                journal(Mobile.Journal.runStopped(id, project: found.run.project, computer: found.machine.title, from: from))
            } else {
                return (.reply, Mobile.reply(ok: false, error: "not_found"))
            }
            return (.reply, Mobile.reply(ok: true))
        case .runStopAll:
            // As «Остановить все» in the panel: this Mac's runs.
            let count = ActionJournal.$origin.withValue(.phone(from)) { runs.stopAll() }
            journal(Mobile.Journal.runsStopped(count, from: from))
            return (.reply, Mobile.reply(ok: true))
        case let .runLog(id, after):
            let text: String
            if let run = runs.run(id: id) {
                let url = run.logURL
                text = await Task.detached(priority: .utility) { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }.value
            } else if let found = worker(running: id) {
                guard let log = await remote.readLog(.init(machineID: found.machine.id, runID: id), from: 0) else {
                    return (.reply, Mobile.reply(ok: false, error: "failed"))
                }
                text = log.text
            } else {
                return (.reply, Mobile.reply(ok: false, error: "not_found"))
            }
            let entries = await Task.detached(priority: .utility) { StreamJSON.entries(fromLog: text) }.value
            return (.runLog, Mobile.runLog(id: id, entries: entries, after: Int(after ?? 0)))
        case let .sessionLog(id, before, after):
            return await sessionLog(id, before: before, after: after)
        case let .sessionSend(id, text):
            if !hosted.isHosted(id), let item = sessions.items.first(where: { $0.id == id }),
               hosted.takesFromDevice(item, among: sessions.items + sessions.hiddenItems) {
                return (.reply, await intoOpenSession(item, text: text, from: from))
            }
            if let refused = unaskedAgent(id) { return (.reply, refused) }
            return (.reply, intoSession(id, from: from) { hosted.send(id, text, fromDevice: true, device: from) })
        case let .sessionInterrupt(id):
            if !hosted.isHosted(id), let item = sessions.items.first(where: { $0.id == id }), SessionStore.stopsAfterStep(item) {
                return (.reply, manage(id, "asked to stop after the step", from: from) {
                    ActionJournal.$origin.withValue(.phone(from)) { sessions.stopAfterStep(id) }
                })
            }
            return (.reply, intoSession(id, from: from, interrupt: true) { hosted.interrupt(id) })
        case let .sessionField(id):
            guard hosted.isHosted(id) else {
                return (.reply, Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found"))
            }
            if let refused = unaskedAgent(id) { return (.reply, refused) }
            guard let field = hosted.fields[id], !field.models.isEmpty else { return (.reply, Mobile.reply(ok: false, error: "unavailable")) }
            return (.sessionField, Mobile.sessionField(session: id, field))
        case let .sessionWork(id):
            return await sessionWork(id)
        case let .sessionStopWork(id, work):
            guard hosted.sessions[id]?.agent == .claudeCode, let item = listed(id) else {
                return (.reply, Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found"))
            }
            guard let found = await running(in: item).first(where: { $0.id == work }) else { return (.reply, Mobile.reply(ok: false, error: "not_found")) }
            guard found.stoppable else { return (.reply, Mobile.reply(ok: false, error: "not_allowed")) }
            guard hosted.stop(work: work, in: id) else { return (.reply, Mobile.reply(ok: false, error: "failed")) }
            journal(Mobile.Journal.managed("stopped a command or an agent", id, project: item.session.displayProject, from: from))
            return (.reply, Mobile.reply(ok: true))
        case let .sessionSet(id, choice):
            guard hosted.isHosted(id) else {
                return (.reply, Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found"))
            }
            if let refused = unaskedAgent(id) { return (.reply, refused) }
            // Letting an agent act with fewer questions stays at the computer (SPEC-session-window, «Security»).
            if case .mode(let mode) = choice, !Mobile.deviceModes.contains(mode) { return (.reply, Mobile.reply(ok: false, error: "not_allowed")) }
            guard hosted.choose(choice, in: id) else { return (.reply, Mobile.reply(ok: false, error: "failed")) }
            journal(Mobile.Journal.managed("set up", id, project: hosted.sessions[id]?.project ?? "?", from: from))
            return (.reply, Mobile.reply(ok: true))
        case let .sessionRename(id, title):
            return (.reply, manage(id, "renamed", from: from) { sessions.rename(id, to: title) })
        case let .sessionHide(id):
            return (.reply, manage(id, "hidden", from: from) { sessions.hide(id) })
        case let .sessionPin(id, pinned):
            return (.reply, manage(id, pinned ? "pinned" : "unpinned", from: from) { sessions.pin(id, pinned) })
        case let .sessionRestore(id):
            return (.reply, manage(id, "restored", from: from) { sessions.restore(id) })
        case let .sessionDelete(id):
            return (.reply, delete(id, from: from))
        case .sessionsArchived:
            return (.sessionsArchived, Mobile.archived(sessions.hiddenItems))
        case let .sessionEnd(id):
            guard hosted.isHosted(id) else {
                // A terminal session ends in its terminal; another computer's on that computer.
                return (.reply, Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found"))
            }
            return (.reply, manage(id, "ended", from: from) { hosted.end(id); return true })
        case let .sessionStart(request):
            return (.reply, await startSession(request, from: from))
        case let .sessionResume(request):
            return (.reply, await resumeSession(request, from: from))
        case let .sessionDiff(id, path):
            return await files(id, answer: .sessionDiff) { folder, session in
                if let path {
                    let diff = try await SessionFolderFiles.diff(path, in: folder, since: session.startedAt)
                    return Mobile.sessionDiff(session: id, path: path, diff: diff.text, cut: diff.cut)
                }
                let changes = await SessionFolderFiles.changes(in: folder, since: session.startedAt) ?? []
                return Mobile.sessionDiff(session: id, changes: changes)
            }
        case let .filesList(id, path, after):
            return await files(id, answer: .filesList) { folder, _ in
                let list = try SessionFolderFiles.list(path, in: folder, after: after)
                return Mobile.filesList(session: id, path: path, entries: list.entries, more: list.more)
            }
        case let .filesRead(id, path, offset):
            return await files(id, answer: .filesRead) { folder, _ in
                let page = try await Task.detached(priority: .userInitiated) {
                    try SessionFolderFiles.read(path, in: folder, offset: Int(clamping: offset))
                }.value
                return Mobile.filesRead(session: id, path: path, page: page)
            }
        case let .filesWrite(request):
            return await files(request.session, answer: .filesWrite, writing: true) { folder, session in
                let version = try SessionFolderFiles.write(request, in: folder)
                journal(Mobile.Journal.fileWritten(request.path, session: request.session, project: session.displayProject, from: from))
                noted(String(localized: "Файл изменён с другого устройства: \(Mobile.cut(request.path, 100))"), request.session, session.displayProject, from)
                return Mobile.filesWritten(session: request.session, path: request.path, version: version)
            }
        case let .runFetchBranch(id):
            // A computer that sees this one takes a run of this Mac's own through GitHub (no bundle fits a link).
            if pairing.isComputer, let run = runs.run(id: id) { return (.reply, await pushBranch(run, from: from)) }
            return (.reply, await fetchBranch(id, from: from))
        case let .economicsGet(size):
            // The price list as «Экономика AI» keeps it; speeds only as last read (asking for them takes long).
            if prices.list?.isStale(now: .now) ?? true { await prices.refresh() }
            return (.economics, Mobile.economics(
                size: size, days: usage.days, price: settings.aiServices.prices[APIProvider.anthropic.rawValue],
                models: prices.list?.models ?? [], speeds: prices.speeds?.speeds ?? [:], readAt: prices.list?.fetchedAt,
                now: .now))
        case let .limitsHistory(service):
            return (.limitsHistory, Mobile.limitsHistory(
                service: service, limit: limits.limits.first { $0.source.rawValue == service }, history: limits.history, now: .now))
        case let .journalGet(before, filter):
            // Up to 20 000 lines: read away from the main thread.
            let events = await Task.detached(priority: .userInitiated) { ActionJournal.load() }.value
            let kept = JournalText.Filter(rawValue: filter) ?? .all
            return (.journal, Mobile.journal(events, before: before, filter: kept.rawValue, takes: kept.takes))
        case .hello, .sync, .unpair, .pushPrefs, .notForHub: // `push.prefs` is kept by the hub itself
            return nil
        case .companionAsk, .companionSpeech: // answered in pieces (`stream`)
            return nil
        }
    }

    // MARK: The companion

    func stream(_ command: Mobile.HubCommand, from pairing: Mobile.PairingRecord,
                part: @escaping @Sendable (Mobile.MessageType, Mobile.JSONOut) async -> Void) async -> (Mobile.MessageType, Mobile.JSONOut) {
        let refused = (Mobile.MessageType.reply, Mobile.reply(ok: false, error: "not_allowed"))
        guard let companion, let row = companion.row() else { return refused }
        switch command {
        case let .companionAsk(ask):
            guard row.answers else { return refused }
            guard companionAsking.insert(pairing.pairing).inserted else {
                return (.companionAnswer, Mobile.companionAnswer("", done: true, error: "busy"))
            }
            defer { companionAsking.remove(pairing.pairing) }
            guard companionAsks.take(pairing.pairing) else {
                return (.companionAnswer, Mobile.companionAnswer("", done: true, error: "busy"))
            }
            journal(Mobile.Journal.companionAsked(byVoice: ask.voice, detailed: ask.detailed, from: pairing.phone.name))
            let pace = CompanionPace()
            let outcome = await companion.ask(ask) { text in
                // The whole text so far, at most four times a second: the last one carries it all anyway.
                guard pace.due(Date()) else { return }
                Task { await part(.companionAnswer, Mobile.companionAnswer(text, done: false)) }
            }
            switch outcome {
            case let .answered(text, task):
                return (.companionAnswer, Mobile.companionAnswer(text, done: true, task: task))
            case let .refused(code):
                return (.companionAnswer, Mobile.companionAnswer("", done: true, error: code))
            }
        case let .companionSpeech(text):
            guard row.voice == CompanionVoiceEngine.openai.rawValue else { return refused }
            guard companionSpeeches.take(pairing.pairing) else {
                return (.companionAudio, Mobile.companionAudio("", n: 0, done: true, error: "busy"))
            }
            switch await companion.speech(text) {
            case let .success(audio):
                let parts = Mobile.companionAudioParts(audio)
                for (n, data) in parts.dropLast().enumerated() {
                    await part(.companionAudio, Mobile.companionAudio(data, n: n, done: false))
                }
                return (.companionAudio, Mobile.companionAudio(parts[parts.count - 1], n: parts.count - 1, done: true))
            case let .failure(refusal):
                return (.companionAudio, Mobile.companionAudio("", n: 0, done: true, error: refusal.code))
            }
        default:
            return refused
        }
    }

    /// `session.send` into a session open elsewhere on this Mac (`SessionInbox`, `CodexQueue`). «Журнал» as for one the hub runs.
    private func intoOpenSession(_ item: SessionStore.Item, text: String, from: String) async -> Mobile.JSONOut {
        // Only spaces: taken, as a session the hub runs takes it, with nothing to write.
        guard SessionInbox.message(text) != nil else { return Mobile.reply(ok: true) }
        guard await hosted.write(text, into: item.id, in: sessions, fromThisMac: false, device: from) == nil else {
            return Mobile.reply(ok: false, error: "failed")
        }
        let project = item.session.displayProject
        journal(Mobile.Journal.intoSession(item.id, project: project, interrupt: false, from: from))
        noted(String(localized: "Сообщение в сессию с другого устройства"), item.id, project, from)
        return Mobile.reply(ok: true)
    }

    /// The refusal of a device's message into a session whose agent may run commands without asking; nil — it may go.
    /// Nor may a device start or go on with an Antigravity session where agy may act without asking.
    private func unaskedAgent(_ agent: AgentKind, conversation: String?, folder: String) -> Mobile.JSONOut? {
        guard agent == .antigravity, hosted.antigravityAccess(conversation, folder: folder) != .limited else { return nil }
        return Mobile.reply(ok: false, error: "not_allowed",
                            text: String(localized: "Antigravity на том компьютере может действовать без вопросов: начать или продолжить его сессию можно только там."))
    }

    private func unaskedAgent(_ id: String) -> Mobile.JSONOut? {
        guard hosted.isHosted(id), !hosted.takesMessageFromDevice(hosted: id) else { return nil }
        return Mobile.reply(ok: false, error: "not_allowed",
                            text: String(localized: "Antigravity может действовать в этой сессии без вопросов: писать в неё можно только на Mac, где она идёт."))
    }

    /// `session.send` / `session.interrupt` into a session the hub runs itself; any other is `not_allowed` (one open
    /// elsewhere takes `session.send` only, above). «Журнал» says who and which session, never the text.
    private func intoSession(_ id: String, from: String, interrupt: Bool = false, _ act: () -> Bool) -> Mobile.JSONOut {
        guard hosted.isHosted(id) else {
            // Its row can lag behind a session just started; a terminal session (or another computer's) is not typed into.
            return Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found")
        }
        let project = hosted.sessions[id]?.project ?? "?"
        guard act() else { return Mobile.reply(ok: false, error: "failed") }
        journal(Mobile.Journal.intoSession(id, project: project, interrupt: interrupt, from: from))
        noted(interrupt ? String(localized: "Ответ в сессии остановлен с другого устройства")
                        : String(localized: "Сообщение в сессию с другого устройства"), id, project, from)
        return Mobile.reply(ok: true)
    }

    /// `session.rename` / `session.hide` / `session.end` (stage 3): only this Mac's own sessions — another computer's
    /// is managed there (`not_allowed`). «Журнал» says who and which session, never the title.
    private func manage(_ id: String, _ what: String, from: String, _ act: () -> Bool) -> Mobile.JSONOut {
        guard sessions.isLocal(id) else {
            return Mobile.reply(ok: false, error: listed(id) != nil ? "not_allowed" : "not_found")
        }
        let project = (sessions.items + sessions.hiddenItems + sessions.closedItems).first { $0.id == id }?.session.displayProject ?? "?"
        guard act() else { return Mobile.reply(ok: false, error: "failed") }
        journal(Mobile.Journal.managed(what, id, project: project, from: from))
        noted(Mobile.Journal.managedWords(what), id, project, from)
        return Mobile.reply(ok: true)
    }

    /// `session.delete`: the person confirmed it on the device. An ended session of this Mac that AI Hub Bar doesn't run
    /// loses its conversation to the Trash; one still going is `busy`.
    private func delete(_ id: String, from: String) -> Mobile.JSONOut {
        let running = Mobile.reply(ok: false, error: "busy", text: SessionStore.DeleteRefusal.running.errorDescription)
        guard !hosted.holds(id) else { return running }
        var refusal: SessionStore.DeleteRefusal?
        let reply = manage(id, "deleted", from: from) {
            do {
                try sessions.deleteConversation(id)
                return true
            } catch {
                refusal = error as? SessionStore.DeleteRefusal
                if refusal == nil { AppLog.error("Session \(id) not deleted: \(error.localizedDescription)") }
                return false
            }
        }
        return refusal == .running ? running : reply
    }

    /// The files of one of this Mac's sessions (stage 4): its own folder, never another computer's session's
    /// (`not_allowed`); a write never while its agent answers (`busy`). A refusal is a `reply` with its code.
    private func files(_ id: String, answer: Mobile.MessageType, writing: Bool = false,
                       _ act: (String, Session) async throws -> Mobile.JSONOut) async -> (Mobile.MessageType, Mobile.JSONOut) {
        guard let item = (sessions.items + sessions.hiddenItems + sessions.closedItems).first(where: { $0.id == id }) else {
            return (.reply, Mobile.reply(ok: false, error: "not_found"))
        }
        // Not another computer's session, and not one started in the home folder or above it (all the person's files).
        guard item.session.machine == nil, !item.session.cwd.isEmpty, SessionFolderFiles.isSessionFolder(item.session.cwd) else {
            return (.reply, Mobile.reply(ok: false, error: "not_allowed"))
        }
        if writing, item.state == .running {
            return (.reply, Mobile.reply(ok: false, error: "busy", text: String(localized: "Агент сейчас отвечает: файл можно изменить, когда он закончит.")))
        }
        do {
            return (answer, try await act(item.session.cwd, item.session))
        } catch {
            return (.reply, Mobile.reply(ok: false, error: (error as? SessionFolderFiles.Refusal)?.rawValue ?? "failed"))
        }
    }

    /// `session.start`: a session the hub runs itself, in one of this Mac's projects, with its first message — Claude Code
    /// or Codex (`app-server`); the limit question is `task.start`'s.
    private func startSession(_ request: Mobile.SessionStart, from: String) async -> Mobile.JSONOut {
        guard Mobile.sameComputer(request.computer, computer.id) else {
            // Another computer's session is started there (Mac ↔ Mac comes next).
            return Mobile.reply(ok: false, error: "not_allowed")
        }
        guard let project = projects.projects.first(where: { Mobile.projectKey($0.path) == request.project }) else {
            return Mobile.reply(ok: false, error: "not_found")
        }
        let agent = request.agent
        guard [.claudeCode, .codex, .antigravity].contains(agent) else { return Mobile.reply(ok: false, error: "not_allowed") }
        if let refused = unaskedAgent(agent, conversation: nil, folder: project.path) { return refused }
        // Antigravity has no limit AI Hub Bar holds a start for.
        if request.whenLimit != "force", agent != .antigravity, let limit = launcher.limitHold(codex: agent == .codex) {
            journal(Mobile.Journal.task(.asked("limit"), project: project.name, from: from))
            return question("limit", limit.text)
        }
        do {
            let id = try await ActionJournal.$origin.withValue(.phone(from)) {
                try await hosted.start(agent, folder: project.path, project: project.name, text: request.text)
            }
            journal(Mobile.Journal.sessionStarted(id, project: project.name, from: from))
            return Mobile.reply(ok: true, id: id)
        } catch {
            journal(Mobile.Journal.task(.failed, project: project.name, from: from))
            return Mobile.reply(ok: false, error: "failed", text: error.localizedDescription)
        }
    }

    /// `session.resume`: a closed session of this Mac goes on as one the hub runs, with the message
    /// (`HostedSessions.resume`, which refuses unless it is known to be closed). The limit question is `session.start`'s.
    private func resumeSession(_ request: Mobile.SessionResume, from: String) async -> Mobile.JSONOut {
        let id = request.session
        guard let item = listed(id) else { return Mobile.reply(ok: false, error: "not_found") }
        guard item.session.machine == nil else { return Mobile.reply(ok: false, error: "not_allowed") }
        if hosted.isHosted(id) {
            return unaskedAgent(id) ?? intoSession(id, from: from) { hosted.send(id, request.text, fromDevice: true, device: from) }
        }
        guard [.claudeCode, .codex, .antigravity].contains(item.session.agent), !item.session.cwd.isEmpty,
              SessionFolderFiles.isSessionFolder(item.session.cwd) else { return Mobile.reply(ok: false, error: "not_allowed") }
        let open = HostedSessions.Refusal.open
        guard item.state == .ended else { return Mobile.reply(ok: false, error: "busy", text: open.localizedDescription) }
        if let refused = unaskedAgent(item.session.agent, conversation: id, folder: item.session.cwd) { return refused }
        let project = item.session.displayProject
        if request.whenLimit != "force", item.session.agent != .antigravity, let limit = launcher.limitHold(codex: item.session.agent == .codex) {
            journal(Mobile.Journal.task(.asked("limit"), project: project, from: from))
            return question("limit", limit.text)
        }
        do {
            try await ActionJournal.$origin.withValue(.phone(from)) {
                _ = try await hosted.resume(item.session, text: request.text)
            }
            journal(Mobile.Journal.sessionResumed(id, project: project, from: from))
            return Mobile.reply(ok: true, id: id)
        } catch let refusal as HostedSessions.Refusal {
            journal(Mobile.Journal.task(.failed, project: project, from: from))
            return Mobile.reply(ok: false, error: refusal == .open ? "busy" : "not_found", text: refusal.localizedDescription)
        } catch {
            journal(Mobile.Journal.task(.failed, project: project, from: from))
            return Mobile.reply(ok: false, error: "failed", text: error.localizedDescription)
        }
    }

    /// A page of a local session's conversation, read from the file its hooks named. Another computer's session is read
    /// on that computer, an agent whose file isn't known answers `not_allowed`.
    private func sessionLog(_ id: String, before: Int64?, after: Int64?) async -> (Mobile.MessageType, Mobile.JSONOut) {
        let shown = Set(workers.map(\.id))
        guard let item = listed(id), item.session.machine.map({ shown.contains($0.id) }) ?? true else {
            return (.reply, Mobile.reply(ok: false, error: "not_found"))
        }
        guard let url = SessionTranscript.file(of: item.session) else { return (.reply, Mobile.reply(ok: false, error: "not_allowed")) }
        let read = await SessionTranscriptCache.shared.lines(of: url)
        return (.sessionLog, Mobile.sessionLog(session: id, lines: hosted.sent.known.marked(read.lines, session: id), rev: read.rev, before: before, after: after))
    }

    private func sessionWork(_ id: String) async -> (Mobile.MessageType, Mobile.JSONOut) {
        let shown = Set(workers.map(\.id))
        guard let item = listed(id), item.session.machine.map({ shown.contains($0.id) }) ?? true else {
            return (.reply, Mobile.reply(ok: false, error: "not_found"))
        }
        // No transcript yet, as right after the start: nothing to list, not a refusal — a phone does not ask again after one.
        let listed = item.session.todos.isEmpty ? await beside(item)?.todos ?? [] : item.session.todos
        return (.sessionWork, Mobile.sessionWork(session: id, todos: listed, work: await running(in: item), stoppable: hosted.isHosted(id)))
    }

    private func running(in item: SessionStore.Item) async -> [SessionWork.Item] {
        guard item.state != .ended else { return [] }
        return await beside(item)?.running(since: SessionWork.started(item.session.claudePID)) ?? []
    }

    private func beside(_ item: SessionStore.Item) async -> SessionWork? {
        guard let url = SessionTranscript.file(of: item.session) else { return nil }
        return await SessionTranscriptCache.shared.work(of: url)
    }

    /// `task.start` the way the Telegram bot starts a task: the launcher's background rules, its limit guard and its
    /// questions (`reply.question`), which the phone answers by sending the same task with its choice.
    private func start(_ task: Mobile.TaskStart, from: String) async -> Mobile.JSONOut {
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
        ActionJournal.$origin.withValue(.phone(from)) {
            if task.whenLimit == "force", launcher.pendingLimit[project.path] != nil {
                launcher.launchDespiteLimit(in: project)
            } else if task.whenLimit == "after_reset", launcher.pendingLimit[project.path] != nil {
                launcher.launchAfterReset(in: project)
            } else if task.worktree == "yes", launcher.pendingConfirmation[project.path] != nil {
                launcher.confirmPending(in: project)
            } else {
                launcher.launch(.customTask(task.text), in: project, mode: .background, codexPath: codexPath)
            }
        }
        for _ in 0..<120 where launcher.working.contains(project.path) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        let message = launcher.messages[project.path]
        if let message, launcher.pendingLimit[project.path] != nil {
            journal(Mobile.Journal.task(.asked("limit"), project: project.name, from: from))
            return question("limit", message.text)
        }
        if let message, launcher.pendingConfirmation[project.path] != nil {
            journal(Mobile.Journal.task(.asked("busy_folder"), project: project.name, from: from))
            return question("busy_folder", message.text)
        }
        if let message, message.isError {
            journal(Mobile.Journal.task(.failed, project: project.name, from: from))
            return Mobile.reply(ok: false, error: "failed", text: message.text)
        }
        let started = runs.runs.filter { $0.projectPath == project.path && $0.startedAt >= asked.addingTimeInterval(-1) }
            .max { $0.startedAt < $1.startedAt }
        journal(Mobile.Journal.task(.started(run: started?.id), project: project.name, from: from))
        return Mobile.reply(ok: true, id: started?.id)
    }

    /// A task for another computer, the way «Фоновая задача…» in «Компьютеры» sends it (Claude Code there, with this
    /// Mac's background rules).
    private func startRemotely(_ task: Mobile.TaskStart, from: String) async -> Mobile.JSONOut {
        guard let machineID = computerIDs.machine(for: task.computer), let machine = workers.first(where: { $0.id == machineID }),
              let project = remote.places[machine.id]?.projects.first(where: { Mobile.projectKey($0.path) == task.project })
        else { return Mobile.reply(ok: false, error: "not_found") }
        guard task.agent == .claude else { return Mobile.reply(ok: false, error: "not_allowed") }
        guard remote.links[machine.id] == .connected else { return Mobile.reply(ok: false, error: "busy") }
        let sent = await ActionJournal.$origin.withValue(.phone(from)) { await RemoteMachines.sendRun(on: machine, folder: project.path, task: task.text) }
        if let failure = sent.failure {
            AppLog.error("Mobile: task on \(machine.host) did not start: \(failure)")
            journal(Mobile.Journal.task(.failed, project: project.name, computer: machine.title, from: from))
            return Mobile.reply(ok: false, error: "failed", text: failure)
        }
        journal(Mobile.Journal.task(.started(run: sent.id), project: project.name, computer: machine.title, from: from))
        return Mobile.reply(ok: true, id: sent.id)
    }

    /// «Забрать ветку»: another computer's finished run, into the project of the same name here.
    private func fetchBranch(_ id: String, from: String) async -> Mobile.JSONOut {
        guard let found = worker(running: id), found.run.branch != nil, !found.run.tidied else {
            return Mobile.reply(ok: false, error: "not_found")
        }
        guard found.run.state != .running else { return Mobile.reply(ok: false, error: "busy") }
        guard let project = projects.projects.first(where: { $0.name == found.run.project }) else {
            return Mobile.reply(ok: false, error: "not_found")
        }
        await remote.fetchBranch(machineID: found.machine.id, run: found.run, into: project.path)
        let state = remote.fetched[id]
        let fetched: Bool? = switch state {
        case .done?: true
        case .failed?: false
        default: nil
        }
        journal(Mobile.Journal.branch(id, project: project.name, computer: found.machine.title, fetched: fetched, from: from))
        switch state {
        case .done?: return Mobile.reply(ok: true)
        case .failed(let text)?: return Mobile.reply(ok: false, error: "failed", text: text)
        default: return Mobile.reply(ok: false, error: "busy")
        }
    }

    /// «Забрать ветку» asked by a computer that sees this one: the run's branch, with what it left uncommitted, pushed to
    /// the project's remote; that computer fetches it from there.
    private func pushBranch(_ run: BackgroundRun, from: String) async -> Mobile.JSONOut {
        guard let branch = run.worktreeBranch, !branch.isEmpty, run.discarded != true else {
            return Mobile.reply(ok: false, error: "not_found")
        }
        guard run.state != .running else { return Mobile.reply(ok: false, error: "busy") }
        let outcome = await ActionJournal.$origin.withValue(.phone(from)) {
            await Mobile.pushRunBranch(folder: run.folder, branch: branch, task: run.task)
        }
        journal(Mobile.Journal.branchPushed(run.id, project: run.project, pushed: outcome == .pushed, from: from))
        switch outcome {
        case .pushed: return Mobile.reply(ok: true)
        case .noRemote: return Mobile.reply(ok: false, error: "not_allowed", text: "no remote")
        case .failed(let text): return Mobile.reply(ok: false, error: "failed", text: text)
        }
    }

    /// `session.continue` (protocol README «Continuing a session»): one of this Mac's sessions goes on with a new
    /// instruction as a background run tied to it. An open session is never typed into: asked first, then a copy.
    private func continueSession(_ request: Mobile.SessionContinue, from: String) async -> Mobile.JSONOut {
        guard let item = listed(request.session) else { return Mobile.reply(ok: false, error: "not_found") }
        // Workers' sessions go on there; that is not done through this Mac yet.
        guard item.session.machine == nil else { return Mobile.reply(ok: false, error: "not_allowed", text: String(localized: "Это сессия другого компьютера: продолжите её там.")) }
        let codex: Bool
        switch item.session.agent {
        case .claudeCode: codex = false
        case .codex: codex = true
        default: return Mobile.reply(ok: false, error: "not_allowed")
        }
        let project = item.session.displayProject
        // A session that is `done` can still be open: a second process would write into its file.
        var open = item.state == .running || item.state == .waiting || item.state == .unknown || hosted.holds(request.session)
        if !open { open = await hosted.isOpen(request.session) == true }
        if runs.running.contains(where: { $0.continues == request.session || $0.id == request.session }) {
            journal(Mobile.Journal.task(.failed, project: project, from: from))
            return Mobile.reply(ok: false, error: "busy")
        }
        if open, request.ifOpen != "fork" {
            journal(Mobile.Journal.task(.asked("session_open"), project: project, from: from))
            return question("session_open", String(localized: "Сессия открыта на \(computer.name). Продолжить копией?"))
        }
        if open, codex {
            return Mobile.reply(ok: false, error: "not_allowed", text: String(localized: "Сессию Codex, пока она открыта, копией продолжить нельзя."))
        }
        let folder = item.session.cwd
        guard FileManager.default.fileExists(atPath: folder) else { return Mobile.reply(ok: false, error: "not_found") }
        // As for a session's files: not in the home folder or above it, where the agent's edits reach all the person's
        // files (`~/.zshrc`, `~/Library/LaunchAgents`).
        guard SessionFolderFiles.isSessionFolder(folder) else { return Mobile.reply(ok: false, error: "not_allowed") }
        let codexPath = codex ? services.agents[.codex]?.path : nil
        if codex, codexPath == nil { return Mobile.reply(ok: false, error: "not_found") }
        if request.whenLimit != "force", let limit = launcher.limitHold(codex: codex) {
            guard request.whenLimit == "after_reset" else {
                journal(Mobile.Journal.task(.asked("limit"), project: project, from: from))
                return question("limit", limit.text)
            }
            // After the reset: the same request again then, with the limit no longer in the way (kept on disk).
            let at = (limit.resetsAt ?? .now.addingTimeInterval(3600)).addingTimeInterval(120)
            let item = Mobile.LaterContinue(id: UUID().uuidString, at: at, session: request.session, text: request.text,
                                            ifOpen: request.ifOpen, from: from)
            guard later.add(item) else { return Mobile.reply(ok: false, error: "busy") }
            schedule(item)
            journal(Mobile.Journal.task(.started(run: nil), project: project, from: from))
            return Mobile.reply(ok: true, note: String(localized: "Продолжу после сброса лимита, в \(at.formatted(date: .omitted, time: .shortened))"))
        }
        let projectPath = projects.projects.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }?.path ?? folder
        let branch = CodexExec.isWorktree(folder: folder) ? await Self.currentBranch(folder) : nil
        // Gone on with while the branch was read (`session.resume`): in place it would be a second process.
        if !open, hosted.holds(request.session) || runs.running.contains(where: { $0.continues == request.session }) {
            return Mobile.reply(ok: false, error: "busy")
        }
        do {
            let run = try ActionJournal.$origin.withValue(.phone(from)) {
                try runs.launch(
                    title: String(localized: "Продолжение сессии"), prompt: request.text, project: project, projectPath: projectPath,
                    folder: folder, worktreeBranch: branch, profile: .code, resultFile: nil,
                    claudePath: ClaudeLocator.resolve(configured: settings.claudePath), codexPath: codexPath,
                    resume: (request.session, open))
            }
            journal(Mobile.Journal.task(.started(run: run.id), project: project, from: from))
            return Mobile.reply(ok: true, id: run.id, note: open ? String(localized: "Продолжаю копией") : nil)
        } catch {
            journal(Mobile.Journal.task(.failed, project: project, from: from))
            return Mobile.reply(ok: false, error: "failed", text: error.localizedDescription)
        }
    }

    /// The continuations saved before a quit, each sent at its time (or a minute after the launch, once the sessions
    /// are read, when its time has passed).
    func resumeLaterContinues() {
        for item in later.load() { schedule(item, settle: 60) }
    }

    private func schedule(_ item: Mobile.LaterContinue, settle: TimeInterval = 0) {
        let wait = Mobile.LaterContinues.delay(until: item.at, settle: settle)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.later.take(item.id) else { return }
            AppLog.info("Continuing session \(item.session) after the limit's reset, asked by \(item.from)")
            _ = await self.continueSession(item.request, from: item.from)
        }
    }

    nonisolated private static func currentBranch(_ folder: String) async -> String? {
        let result = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "rev-parse", "--abbrev-ref", "HEAD"], timeout: .seconds(10))
        let name = result?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return result?.exitCode == 0 && !name.isEmpty && name != "HEAD" ? name : nil
    }

    private func question(_ kind: String, _ text: String) -> Mobile.JSONOut {
        .object([
            ("ok", .bool(false)), ("error", .null),
            ("question", .object([("kind", .string(kind)), ("text", .string(String((text.isEmpty ? "?" : text).prefix(500))))])),
        ])
    }
}

/// How often pieces of a companion's answer go to the phone.
@MainActor
private final class CompanionPace {
    private var last = Date.distantPast

    func due(_ now: Date) -> Bool {
        guard now.timeIntervalSince(last) >= Mobile.companionPartInterval else { return false }
        last = now
        return true
    }
}
