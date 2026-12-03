import AppKit
import Foundation
import UserNotifications

/// How a task an agent starts on another computer through MCP (`run_task`) is checked with the person
/// (Oleh, 2026-12-02). The agent may have read its order in a web page or a repository, not heard it from the person.
nonisolated enum AgentTaskCheck: String, CaseIterable, Identifiable, Sendable {
    /// The task waits 15 seconds under a notification with «Отменить», then starts.
    case cancelWindow
    /// The task starts only on «Запустить».
    case ask
    /// As before 2026-12-02: only the agent's own question stands between.
    case none

    static let key = "agentTaskCheck"
    var id: String { rawValue }

    /// The MCP server is another process of the same app: it reads the choice from the same defaults.
    static func saved(in defaults: UserDefaults = .standard) -> AgentTaskCheck {
        defaults.string(forKey: key).flatMap(AgentTaskCheck.init(rawValue:)) ?? .cancelWindow
    }

    var title: String {
        switch self {
        case .cancelWindow: String(localized: "Старт через 15 секунд, можно отменить")
        case .ask: String(localized: "Спрашивать перед запуском")
        case .none: String(localized: "Без подтверждения")
        }
    }
}

/// One task an agent wants started, as the MCP server writes it for the app to show.
nonisolated struct AgentTaskRequest: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var computer: String
    var project: String
    /// Cut to `AgentTaskFiles.shownTask` characters.
    var task: String
    var created: Double
    /// The MCP server that waits: once it is gone, nobody would read an answer.
    var pid: Int32
    /// «Запустить» is needed; false — it starts by itself unless «Отменить» comes.
    var asks: Bool
}

/// The files between the MCP server (`AIHubBar --mcp`, started by the agent) and the running app, the way the hook's
/// approvals go: a request, and the person's answer beside it.
nonisolated enum AgentTaskFiles {
    static let directory = SessionFiles.supportDirectory.appending(path: "agent-tasks", directoryHint: .isDirectory)
    static let cancelSeconds: TimeInterval = 15
    static let askSeconds: TimeInterval = 120
    static let shownTask = 300
    /// The app touches `alive` every second; older than this, nobody is there to show a request.
    static let aliveSeconds: TimeInterval = 5

    /// Under the unit tests nothing is shown to anyone.
    static var underTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    enum Outcome: Equatable, Sendable {
        case go
        case cancelled
        case refused(String)
    }

    static func touchAlive(in directory: URL = directory, now: Date = .now) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data("\(now.timeIntervalSince1970)".utf8).write(to: directory.appending(path: "alive"), options: .atomic)
    }

    static func isAppAlive(in directory: URL = directory, now: Date = .now) -> Bool {
        guard let text = try? String(contentsOf: directory.appending(path: "alive"), encoding: .utf8), let time = Double(text) else { return false }
        return abs(now.timeIntervalSince1970 - time) < aliveSeconds
    }

    static func requests(in directory: URL = directory, now: Date = .now) -> [AgentTaskRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { try? JSONDecoder().decode(AgentTaskRequest.self, from: Data(contentsOf: $0)) }
            .filter { ApprovalFiles.isValidID($0.id) && now.timeIntervalSince1970 - $0.created < askSeconds + 10 && ApprovalFiles.isRunning($0.pid) }
            .sorted { $0.created < $1.created }
    }

    @discardableResult
    static func decide(_ id: String, allow: Bool, in directory: URL = directory) -> Bool {
        guard ApprovalFiles.isValidID(id) else { return false }
        return (try? Data((allow ? "allow" : "deny").utf8).write(to: directory.appending(path: "\(id).decision"), options: .atomic)) != nil
    }

    static func decision(_ id: String, in directory: URL = directory) -> Bool? {
        guard let text = try? String(contentsOf: directory.appending(path: "\(id).decision"), encoding: .utf8) else { return nil }
        return text == "allow" ? true : text == "deny" ? false : nil
    }

    static func remove(_ id: String, in directory: URL = directory) {
        for name in ["\(id).request.json", "\(id).decision"] { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
    }

    /// With the check the person chose in Settings. Under the unit tests nothing is shown to anyone.
    @concurrent
    static func passSaved(computer: String, project: String, task: String) async -> Outcome {
        underTests ? .go : await pass(computer: computer, project: project, task: task, check: .saved())
    }

    /// The MCP server's side: shows the task to the person through the app and waits as the chosen check says.
    /// With the app closed nobody can be shown anything: «спрашивать» refuses, the cancel window has nobody to cancel.
    static func pass(computer: String, project: String, task: String, check: AgentTaskCheck, in directory: URL = directory,
                     cancelSeconds: TimeInterval = cancelSeconds, askSeconds: TimeInterval = askSeconds,
                     poll: Duration = .milliseconds(200)) async -> Outcome {
        guard check != .none else { return .go }
        let asks = check == .ask
        guard isAppAlive(in: directory) else {
            return asks ? .refused("AI Hub Bar isn't open on this Mac, and the person confirms an agent's tasks there. Ask them to open it and try again.") : .go
        }
        let line = task.split(whereSeparator: \.isNewline).joined(separator: " ")
        let request = AgentTaskRequest(id: UUID().uuidString.lowercased(), computer: computer, project: project,
                                       task: line.count > shownTask ? String(line.prefix(shownTask)) + " […]" : line,
                                       created: Date.now.timeIntervalSince1970, pid: ProcessInfo.processInfo.processIdentifier, asks: asks)
        do {
            try JSONEncoder().encode(request).write(to: directory.appending(path: "\(request.id).request.json"), options: .atomic)
        } catch {
            return asks ? .refused("AI Hub Bar could not show the task to the person: \(error.localizedDescription)") : .go
        }
        defer { remove(request.id, in: directory) }
        let deadline = Date.now.addingTimeInterval(asks ? askSeconds : cancelSeconds)
        while Date.now < deadline {
            if let allow = decision(request.id, in: directory) { return allow ? .go : .cancelled }
            try? await Task.sleep(for: poll)
        }
        return asks ? .refused("The person didn't confirm the task in AI Hub Bar within \(Int(askSeconds / 60)) minutes. Tell them and don't start it another way.") : .go
    }
}

/// The app's side: keeps `alive` fresh and shows each waiting request once — a notification with its buttons, or a
/// dialog when macOS doesn't let AI Hub Bar notify (a question nobody sees is a refusal nobody chose).
@MainActor
final class AgentTaskWatch {
    private var shown: Set<String> = []
    private var task: Task<Void, Never>?
    private let directory: URL

    init(directory: URL = AgentTaskFiles.directory) { self.directory = directory }

    func start() {
        guard task == nil, !DemoMode.isActive, !TestHost.isActive else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        try? FileManager.default.removeItem(at: directory.appending(path: "alive"))
    }

    nonisolated static func notificationID(_ id: String) -> String { "agent-task-\(id)" }

    static func title(_ request: AgentTaskRequest) -> String {
        request.asks ? String(localized: "Агент просит запустить задачу на «\(request.computer)»")
            : String(localized: "Агент запускает задачу на «\(request.computer)» через \(Int(AgentTaskFiles.cancelSeconds)) с")
    }

    static func body(_ request: AgentTaskRequest) -> String { "\(request.project): \(request.task)" }

    private func tick() {
        AgentTaskFiles.touchAlive(in: directory)
        let waiting = AgentTaskFiles.requests(in: directory).filter { AgentTaskFiles.decision($0.id, in: directory) == nil }
        let ids = Set(waiting.map(\.id))
        let gone = shown.subtracting(ids)
        if !gone.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone.map(Self.notificationID))
            shown.subtract(gone)
        }
        for request in waiting where shown.insert(request.id).inserted { show(request) }
    }

    private func show(_ request: AgentTaskRequest) {
        AppLog.info("Agent task for \(request.computer) / \(request.project): \(request.asks ? "asked" : "cancel window")")
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            if status == .denied {
                ask(request)
            } else {
                Notifier.post(id: Self.notificationID(request.id), title: Self.title(request), body: Self.body(request),
                              target: .agentTask(id: request.id, asks: request.asks))
            }
        }
    }

    private func ask(_ request: AgentTaskRequest) {
        let alert = NSAlert()
        alert.messageText = Self.title(request)
        alert.informativeText = Self.body(request)
        if request.asks { alert.addButton(withTitle: String(localized: "Запустить")) }
        alert.addButton(withTitle: request.asks ? String(localized: "Отклонить") : String(localized: "Отменить задачу"))
        if !request.asks { alert.addButton(withTitle: String(localized: "Пусть идёт")) }
        NSApp.activate(ignoringOtherApps: true)
        let first = alert.runModal() == .alertFirstButtonReturn
        // «Спрашивать»: the first button allows. The cancel window: the first button cancels.
        AgentTaskFiles.decide(request.id, allow: request.asks ? first : !first, in: directory)
    }
}
