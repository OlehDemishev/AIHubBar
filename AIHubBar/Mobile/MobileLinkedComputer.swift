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
        }

        var latest: Date { finished ?? started }
    }

    /// One project of the hub with what is open in it.
    struct LinkedProject: Identifiable, Equatable, Sendable {
        var name: String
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

        init(_ state: MobileLinkClient.HubState, hub: LinkRecord.Hub) {
            let items = linkedItems(state, hub: hub)
            let own = { (item: [String: JSON]) in sameComputer(item["computer"]?.string, hub.computer) }
            var byName: [String: LinkedProject] = [:]
            let computer = state.collections["computers"]?.values.compactMap(\.object).first(where: { sameComputer($0["id"]?.string, hub.computer) })
            for project in computer?["projects"]?.array ?? [] {
                guard let name = project.object?["name"]?.string else { continue }
                byName[name] = byName[name] ?? LinkedProject(name: name)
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
    nonisolated static func fetchPushedBranch(_ branch: String, into folder: String) async -> String? {
        let fetched = try? await ProcessRunner.run(
            "/usr/bin/git", ["-C", folder, "fetch", "-q", "origin", "+refs/heads/\(branch):refs/heads/\(branch)"],
            environment: ["GIT_TERMINAL_PROMPT": "0"], timeout: .seconds(300))
        guard let fetched else { return "git fetch" }
        guard fetched.exitCode == 0 else {
            return String(fetched.stderrText.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))
        }
        AppLog.action("Branch \(branch) fetched from the project's remote into \((folder as NSString).lastPathComponent)")
        return nil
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
