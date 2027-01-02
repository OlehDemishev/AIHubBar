import Foundation

// A computer seen through a link, as its own screen shows it (SPEC-computers-relay stage 2; the Mac mini from the Air,
// in the private repository AIHubBar-mobile): its projects, each with its open sessions and background tasks, read from
// the hub's last state — kept on disk, so it is there with its time while that computer is away.

extension Mobile {
    /// One background task of the hub, as its state has it.
    struct LinkedRun: Identifiable, Equatable, Sendable {
        let id: String
        var project: String
        var title: String?
        var task: String
        var state: BackgroundRun.State
        var pausedByLimit: Bool
        var started: Date
        var finished: Date?
        var summary: String?
        var branch: String?
        var cost: Double?
        var codex: Bool
        /// The session it goes on with (`session.continue`): shown under that session.
        var session: String?

        init?(_ item: [String: JSON]) {
            guard let id = item["id"]?.string, let project = item["project"]?.string,
                  let state = item["state"]?.string.flatMap(BackgroundRun.State.init(rawValue:)),
                  let started = item["started_at"]?.safeInteger else { return nil }
            self.id = id
            self.project = project
            title = item["title"]?.string
            task = item["task"]?.string ?? ""
            self.state = state
            pausedByLimit = item["paused_by_limit"]?.bool ?? false
            self.started = Date(timeIntervalSince1970: TimeInterval(started))
            finished = item["finished_at"]?.safeInteger.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            summary = item["summary"]?.string
            branch = item["branch"]?.string
            if case .number(let value)? = item["cost_usd"] { cost = value } else { cost = nil }
            codex = item["agent"]?.string == "codex"
            session = item["session"]?.string
        }

        var latest: Date { finished ?? started }
    }

    /// One project of the hub with what is open in it.
    struct LinkedProject: Identifiable, Equatable, Sendable {
        var name: String
        /// Its key in the hub's `computers[].projects`, which `task.start` names it by; nil for a name only seen in a
        /// session or a task (a folder the hub doesn't list as a project).
        var key: String?
        var sessions: [RemoteSnapshot.Entry] = []
        var requests: [ApprovalRequest] = []
        var runs: [LinkedRun] = []
        var id: String { name }

        /// A request or a session that waits for an answer.
        var waits: Bool { !requests.isEmpty || sessions.contains { $0.session.state == .waiting } }
        var openSessions: [RemoteSnapshot.Entry] { sessions.filter { $0.session.state != .ended } }
        var runningRuns: Int { runs.filter { $0.state == .running }.count }

        var latest: Date {
            (sessions.map(\.session.updatedAt) + runs.map(\.latest) + requests.map { Date(timeIntervalSince1970: $0.created) })
                .max() ?? .distantPast
        }
    }

    /// The hub's projects from its state: those waiting for you first, then by their last move; projects with
    /// nothing in them after, by name.
    struct LinkedComputer: Equatable, Sendable {
        var projects: [LinkedProject]
        var keepsAwake: Bool?
        /// The hub's own id as its state writes it, for `task.start`.
        var computerID: String?
        var hasClaude = false
        var hasCodex = false
        /// Its AI Hub Bar starts Antigravity sessions for another computer.
        var hasAntigravity = false
        /// Background tasks allowed there (a Claude sign-in for work without a window).
        var backgroundAllowed = false

        /// Projects a task can go to: those the hub lists.
        var startable: [LinkedProject] { projects.filter { $0.key != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

        init(_ state: MobileLinkClient.HubState, hub: LinkRecord.Hub) {
            let items = linkedItems(state, hub: hub)
            let own = { (item: [String: JSON]) in sameComputer(item["computer"]?.string, hub.computer) }
            var byName: [String: LinkedProject] = [:]
            let computer = state.collections["computers"]?.values.compactMap(\.object).first(where: { sameComputer($0["id"]?.string, hub.computer) })
            for project in computer?["projects"]?.array ?? [] {
                guard let name = project.object?["name"]?.string else { continue }
                byName[name, default: LinkedProject(name: name)].key = project.object?["key"]?.string
            }
            for entry in items.entries {
                let name = entry.session.displayProject
                byName[name, default: LinkedProject(name: name)].sessions.append(entry)
            }
            for request in items.requests {
                let name = request.project ?? items.entries.first { $0.session.id == request.sessionID }?.session.displayProject ?? "?"
                byName[name, default: LinkedProject(name: name)].requests.append(request)
            }
            for item in (state.collections["runs"] ?? [:]).values.compactMap(\.object).filter(own) {
                guard let run = LinkedRun(item) else { continue }
                byName[run.project, default: LinkedProject(name: run.project)].runs.append(run)
            }
            projects = byName.values.map { project in
                var project = project
                project.sessions.sort { $0.session.updatedAt > $1.session.updatedAt }
                project.runs.sort { $0.started > $1.started }
                return project
            }
            .sorted { a, b in
                if a.waits != b.waits { return a.waits }
                if (a.latest == .distantPast) != (b.latest == .distantPast) { return a.latest != .distantPast }
                if a.latest != b.latest { return a.latest > b.latest }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            keepsAwake = state.collections["hub"]?["hub"]?.object?["keep_awake"]?.bool
            computerID = computer?["id"]?.string
            let agents = computer?["agents"]?.object
            hasClaude = agents?["claude"]?.bool ?? false
            hasCodex = agents?["codex"]?.bool ?? false
            hasAntigravity = agents?["antigravity"]?.bool ?? false
            backgroundAllowed = computer?["background_allowed"]?.bool ?? false
        }
    }

    /// The hub's tasks that ended, or stopped for the limit, between two of its states.
    struct RunChanges: Equatable, Sendable {
        var finished: [LinkedRun] = []
        var paused: [LinkedRun] = []
    }

    /// Only a task seen running before: a state kept from an earlier launch counts, so one that ended while this
    /// Mac was away is told once it is back; nothing is told for a link's first state.
    static func runChanges(before: MobileLinkClient.HubState?, after: MobileLinkClient.HubState, hub: LinkRecord.Hub) -> RunChanges {
        guard let before else { return RunChanges() }
        func runs(_ state: MobileLinkClient.HubState) -> [String: LinkedRun] {
            let own = (state.collections["runs"] ?? [:]).values.compactMap(\.object).filter { sameComputer($0["computer"]?.string, hub.computer) }
            return Dictionary(own.compactMap(LinkedRun.init).map { ($0.id, $0) }) { first, _ in first }
        }
        let was = runs(before)
        var changes = RunChanges()
        for run in runs(after).values.sorted(by: { $0.started < $1.started }) {
            guard let earlier = was[run.id], earlier.state == .running else { continue }
            if run.state != .running {
                changes.finished.append(run)
            } else if run.pausedByLimit, !earlier.pausedByLimit {
                changes.paused.append(run)
            }
        }
        return changes
    }

    /// The notification for a linked computer's task, in the words of the SSH computers' ones.
    struct RunNotice: Equatable, Sendable {
        var title: String
        var body: String

        init(finished run: LinkedRun, computer: String) {
            title = switch run.state {
            case .succeeded: String(localized: "Готово на «\(computer)»: \(run.project)")
            case .stopped: String(localized: "Остановлено на «\(computer)»: \(run.project)")
            case .failed, .timedOut, .running: String(localized: "Ошибка на «\(computer)»: \(run.project)")
            }
            body = [run.summary, run.task].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        }

        /// The same in Telegram: the title, the task, its summary.
        func telegramHTML(_ run: LinkedRun) -> String {
            ["<b>\(RunMessage.escape(title))</b>", "<i>\(RunMessage.escape(run.task))</i>", run.summary.map(RunMessage.escape)]
                .compactMap { $0 }
                .filter { !$0.isEmpty && $0 != "<i></i>" }
                .joined(separator: "\n")
        }

        init(paused run: LinkedRun, computer: String) {
            title = String(localized: "Ждёт сброса лимита на «\(computer)»: \(run.project)")
            body = run.task
        }
    }

    /// What the hub answered `task.start`.
    enum TaskAnswer: Equatable, Sendable {
        case started(run: String?)
        /// The hub asks first, as it asks a phone: `limit` or `busy_folder`, with its text. The same task goes again
        /// with the answer (`when_limit`, `worktree`).
        case question(kind: String, text: String)
        case failed(String)

        /// `session`: the answer to `session.continue`, whose «not found» is the session, not a project.
        init(_ reply: Mobile.Message?, session: Bool = false) {
            guard let reply else {
                self = .failed(String(localized: "Тот компьютер не ответил."))
                return
            }
            if reply.b["ok"]?.bool == true {
                self = .started(run: reply.b["id"]?.string)
                return
            }
            if let question = reply.b["question"]?.object, let kind = question["kind"]?.string {
                self = .question(kind: kind, text: question["text"]?.string ?? "")
                return
            }
            let error = reply.b["error"]?.object
            let text = error?["text"]?.string
            let words: String = switch error?["code"]?.string {
            case "not_found" where session: String(localized: "Этой сессии или её папки там уже нет.")
            case "not_allowed" where session: text ?? String(localized: "Эту сессию оттуда продолжить нельзя.")
            case "not_found": String(localized: "Такого проекта или агента там нет.")
            case "not_allowed": String(localized: "Тот компьютер не разрешает фоновые задачи этому агенту.")
            case "busy": String(localized: "Тот компьютер сейчас занят: попробуйте чуть позже.")
            case "rate_limited": String(localized: "Слишком много задач подряд: попробуйте через минуту.")
            // Pro can't be bought yet: until then a plain refusal, whatever its text says (`Availability.Released.pro`,
            // read off the main actor).
            case "needs_pro": Availability.Released.pro ? String(localized: "Для этого на том компьютере нужен AI Hub Bar Pro.")
                                                        : String(localized: "Задача не запустилась.")
            default: text.map { String(localized: "Задача не запустилась: \($0)") } ?? String(localized: "Задача не запустилась.")
            }
            self = .failed(words)
        }
    }

    /// The last state of each linked computer, so its screen has something to show (with its time) after this app
    /// started again while that computer is away. One file per link, 0600, beside the links.
    struct LinkStateCache: Sendable {
        let folder: URL

        static var standard: LinkStateCache {
            LinkStateCache(folder: Mobile.folder.appending(path: "LinkStates", directoryHint: .isDirectory))
        }

        private func file(_ pairing: String) -> URL? {
            guard pairing.wholeMatch(of: /[0-9a-f]{32}/) != nil else { return nil }
            return folder.appending(path: pairing + ".json", directoryHint: .notDirectory)
        }

        func save(_ state: MobileLinkClient.HubState, pairing: String) {
            guard let url = file(pairing), let rev = state.rev else { return }
            let body: [String: Any] = [
                "rev": rev, "at": (state.lastSeen ?? .now).timeIntervalSince1970,
                "c": state.collections.mapValues { $0.mapValues(\.foundation) },
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        func load(_ pairing: String) -> MobileLinkClient.HubState? {
            guard let url = file(pairing), let data = try? Data(contentsOf: url),
                  case .object(let body)? = try? Mobile.parseJSON(Array(data)),
                  let rev = body["rev"]?.safeInteger, case .number(let at)? = body["at"], let c = body["c"]?.object else { return nil }
            var state = MobileLinkClient.HubState(rev: rev)
            state.collections = c.compactMapValues(\.object)
            state.lastSeen = Date(timeIntervalSince1970: at)
            return state
        }

        func remove(_ pairing: String) {
            guard let url = file(pairing) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// «Забрать ветку» through the link: the hub pushed the run's branch to the project's remote; it comes into the
    /// project of the same name here from there.
    /// The name comes from the other computer, so it is checked as git would (`check-ref-format`, a subset) and the
    /// fetch is not forced: a branch that is already here only moves forward, never loses its own commits.
    nonisolated static func fetchPushedBranch(_ branch: String, into folder: String) async -> String? {
        guard isFetchableBranch(branch) else { return "branch name" }
        let fetched = try? await ProcessRunner.run(
            "/usr/bin/git", ["-C", folder, "fetch", "-q", "origin", "refs/heads/\(branch):refs/heads/\(branch)"],
            environment: ["GIT_TERMINAL_PROMPT": "0"], timeout: .seconds(300))
        guard let fetched else { return "git fetch" }
        guard fetched.exitCode == 0 else {
            return String(fetched.stderrText.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))
        }
        AppLog.action("Branch \(branch) fetched from the project's remote into \((folder as NSString).lastPathComponent)", says: String(localized: "Ветка \(branch) забрана в \((folder as NSString).lastPathComponent)"))
        return nil
    }

    /// A branch name a linked computer may hand over: letters, digits and `._/-`, no `..`, `//`, `@{`, no leading `-`
    /// or `/`, no trailing `/`, `.` or `.lock`, at most 200 bytes.
    nonisolated static func isFetchableBranch(_ name: String) -> Bool {
        guard (1...200).contains(name.utf8.count),
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._/-".unicodeScalars.contains($0) })
        else { return false }
        if name.hasPrefix("-") || name.hasPrefix("/") || name.hasPrefix(".") || name.hasSuffix("/") || name.hasSuffix(".")
            || name.hasSuffix(".lock") || name.contains("..") || name.contains("//") || name.contains("/.") {
            return false
        }
        return name != "HEAD"
    }
}

extension Mobile.JSON {
    /// The value as `JSONSerialization` takes it.
    var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        case .array(let items): items.map(\.foundation)
        case .object(let fields): fields.mapValues(\.foundation)
        }
    }
}
