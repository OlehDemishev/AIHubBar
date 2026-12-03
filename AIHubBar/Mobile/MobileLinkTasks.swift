import Foundation

// MCP `list_computers`, `run_task` and `task_status` for computers linked through the relay (SPEC-computers-relay
// stage 2; the Mac mini from the Air, in the private repository AIHubBar-mobile). The MCP server is a process of its
// own (`AIHubBar --mcp`) with no link of its own: the running app writes what its links show, and takes a task to send
// through a link the way the agent-task check goes (`AgentTaskFiles`) — a request file, its answer beside it. The app
// runs the person's check itself before it sends anything, so a request written by any other process still goes
// through it.

nonisolated enum LinkTaskFiles {
    static let directory = SessionFiles.supportDirectory.appending(path: "link-tasks", directoryHint: .isDirectory)
    /// The app takes a request within a second or two; the hub waits up to a minute for its launcher, the person's
    /// check up to two.
    static let answerSeconds: TimeInterval = AgentTaskFiles.askSeconds + 90

    /// A linked computer as the app last saw it.
    struct Computer: Codable, Equatable, Sendable {
        var pairing: String
        var name: String
        var online: Bool
        var lastSeen: Double?
        var claude: Bool
        var codex: Bool
        var backgroundAllowed: Bool
        var projects: [String]
        var runs: [Run]
    }

    struct Run: Codable, Equatable, Sendable {
        var id: String
        var project: String
        var state: String
        var task: String
        var summary: String?
        var branch: String?
        var cost: Double?
        var started: Double
        var finished: Double?
    }

    struct Request: Codable, Equatable, Sendable {
        var id: String
        var pairing: String
        var project: String
        var task: String
        var created: Double
        /// The MCP server that waits: once it is gone, nobody would read an answer.
        var pid: Int32
        /// «Журнал»: the agent's request and the task are one thread.
        var thread: String?
    }

    struct Answer: Codable, Equatable, Sendable {
        var run: String?
        /// The hub asked first (the limit, a busy folder): an agent can't answer it, the person can in the app.
        var question: String?
        var error: String?
    }

    static func computers(in directory: URL = directory) -> [Computer] {
        guard let data = try? Data(contentsOf: directory.appending(path: "computers.json")) else { return [] }
        return (try? JSONDecoder().decode([Computer].self, from: data)) ?? []
    }

    static func writeComputers(_ computers: [Computer], in directory: URL = directory) {
        guard let data = try? JSONEncoder().encode(computers) else { return }
        write(data, to: directory.appending(path: "computers.json"), in: directory)
    }

    static func requests(in directory: URL = directory, now: Date = .now) -> [Request] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { try? JSONDecoder().decode(Request.self, from: Data(contentsOf: $0)) }
            .filter { ApprovalFiles.isValidID($0.id) && now.timeIntervalSince1970 - $0.created < answerSeconds && ApprovalFiles.isRunning($0.pid) }
            .sorted { $0.created < $1.created }
    }

    static func answer(_ id: String, _ answer: Answer, in directory: URL = directory) {
        guard ApprovalFiles.isValidID(id), let data = try? JSONEncoder().encode(answer) else { return }
        write(data, to: directory.appending(path: "\(id).answer.json"), in: directory)
        try? FileManager.default.removeItem(at: directory.appending(path: "\(id).request.json"))
    }

    /// The MCP server's side: the request, then its answer; nil when the app didn't answer in time (or isn't open).
    @concurrent
    static func ask(_ request: Request, in directory: URL = directory, wait: TimeInterval = answerSeconds,
                    poll: Duration = .milliseconds(250)) async -> Answer? {
        guard ApprovalFiles.isValidID(request.id), let data = try? JSONEncoder().encode(request) else { return nil }
        let answerURL = directory.appending(path: "\(request.id).answer.json")
        write(data, to: directory.appending(path: "\(request.id).request.json"), in: directory)
        defer {
            try? FileManager.default.removeItem(at: directory.appending(path: "\(request.id).request.json"))
            try? FileManager.default.removeItem(at: answerURL)
        }
        let deadline = Date.now.addingTimeInterval(wait)
        while Date.now < deadline {
            if let data = try? Data(contentsOf: answerURL), let answer = try? JSONDecoder().decode(Answer.self, from: data) { return answer }
            try? await Task.sleep(for: poll)
        }
        return nil
    }

    /// The computer an agent named: its whole name, else the only one with that word in its name.
    static func computer(named name: String, in computers: [Computer]) -> Computer? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        if let exact = computers.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return exact }
        let partial = computers.filter { $0.name.range(of: wanted, options: .caseInsensitive) != nil }
        return partial.count == 1 ? partial[0] : nil
    }

    private static func write(_ data: Data, to url: URL, in directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

extension LinkTaskFiles.Computer {
    /// From a link's last state: its projects the hub lists, its tasks of the last day.
    init(link: MobileLinks.Link, computer: Mobile.LinkedComputer, now: Date = .now) {
        pairing = link.id
        name = link.name
        online = link.online
        lastSeen = link.lastSeen?.timeIntervalSince1970
        claude = computer.hasClaude
        codex = computer.hasCodex
        backgroundAllowed = computer.backgroundAllowed
        projects = computer.startable.map(\.name)
        runs = computer.projects.flatMap(\.runs)
            .filter { $0.state == .running || now.timeIntervalSince($0.latest) < 86_400 }
            .sorted { $0.started > $1.started }
            .prefix(50)
            .map { run in
                LinkTaskFiles.Run(id: run.id, project: run.project, state: run.state.rawValue, task: run.task, summary: run.summary,
                                  branch: run.branch, cost: run.cost, started: run.started.timeIntervalSince1970,
                                  finished: run.finished?.timeIntervalSince1970)
            }
    }
}
