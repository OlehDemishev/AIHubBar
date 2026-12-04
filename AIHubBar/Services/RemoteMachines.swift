import Foundation
import Observation

/// The other computers' sessions (`RemoteMachine`): one `ssh` per computer runs the helper's `watch` and its lines
/// become the sessions and permission requests `SessionStore` shows beside this Mac's. A lost connection is tried
/// again by itself; what that computer showed goes from the list meanwhile, so nothing stale can be answered.
@MainActor
@Observable
final class RemoteMachines {
    enum Link: Equatable {
        case connecting
        case connected
        /// ssh's own words: no route, no key, an unknown host.
        case offline(String)
        /// The helper is not there: «Установить» puts it.
        case needsSetup

        var title: String {
            switch self {
            case .connecting: String(localized: "подключение…")
            case .connected: String(localized: "подключено")
            case .offline: String(localized: "нет связи")
            case .needsSetup: String(localized: "не установлено")
            }
        }
    }

    /// What the last install on a computer did, for Settings.
    struct SetupResult: Equatable {
        var isError: Bool
        var text: String
    }

    private(set) var links: [String: Link] = [:]
    /// Where an agent can be started on each connected computer, and which agents, from its helper's last line.
    private(set) var places: [String: (projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)] = [:]
    /// Background tasks on each computer (SPEC-remote-tasks stage 1), from its helper's last line.
    private(set) var runs: [String: [RemoteSnapshot.Run]] = [:]

    /// A computer's background tasks as its card lists them: the running ones first, then the latest.
    func sortedRuns(_ machineID: String) -> [RemoteSnapshot.Run] {
        (runs[machineID] ?? []).sorted { a, b in
            if (a.state == .running) != (b.state == .running) { return a.state == .running }
            return (a.finished ?? a.started ?? .distantPast) > (b.finished ?? b.started ?? .distantPast)
        }
    }
    @ObservationIgnored private var runStates: [String: RemoteSnapshot.Run.State] = [:]
    /// Runs already announced, kept across launches (the last 300): a restart doesn't announce them again.
    @ObservationIgnored private var announcedRuns: [String] = UserDefaults.standard.stringArray(forKey: "remoteRunsAnnounced") ?? []
    /// Runs whose worktree there goes within a day, already warned about (the last 300).
    @ObservationIgnored private var expiryWarned: [String] = UserDefaults.standard.stringArray(forKey: "remoteRunsExpiryWarned") ?? []
    private(set) var setup: [String: SetupResult] = [:]
    private(set) var settingUp: Set<String> = []
    /// Each computer's own id as its helper last reported it (format 16), by `RemoteMachine.id`: kept across launches,
    /// so an offline computer is still the same one on the phone (`Mobile.ComputerIDs`).
    private(set) var computerIDs: [String: String] = UserDefaults.standard.dictionary(forKey: "remoteComputerIDs") as? [String: String] ?? [:]

    private let settings: AppSettings
    private let sessions: SessionStore
    /// Set by the app: the «Сессии агентов» module is on.
    var isActive: () -> Bool = { true }

    @ObservationIgnored private var streams: [String: RemoteStream] = [:]
    @ObservationIgnored private var snapshots: [String: RemoteSnapshot] = [:]
    /// What each stream was started for: a changed host or answer option starts it again.
    @ObservationIgnored private var started: [String: String] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var failures: [String: Int] = [:]
    /// Computers whose older helper was already replaced once in this run: no loop if that does not help.
    @ObservationIgnored private var upgraded: Set<String> = []

    init(settings: AppSettings, sessions: SessionStore) {
        self.settings = settings
        self.sessions = sessions
    }

    func start() {
        Task { await AppSSHKey.protect() }
        sessions.decideRemotely = { [weak self] machineID, requestID, allow in
            self?.decide(machineID: machineID, requestID: requestID, allow: allow)
        }
        follow()
    }

    /// Follows the list in Settings and the answer option; the module's switch calls `sync` itself.
    private func follow() {
        withObservationTracking {
            _ = settings.remoteMachines
            _ = settings.approvalsFromApp
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        sync()
    }

    func sync() {
        // The demo copy shows its computer as given (`showDemo`) and never connects.
        guard !DemoMode.isActive else { return }
        let wanted = isActive() ? settings.remoteMachines.filter { $0.isOn && RemoteMachine.isValidHost($0.host) } : []
        let approvals = settings.approvalsFromApp
        for (id, _) in streams where !wanted.contains(where: { $0.id == id && Self.key($0, approvals) == started[id] }) {
            stop(id)
        }
        for id in links.keys where !wanted.contains(where: { $0.id == id }) {
            stop(id)
            links[id] = nil
        }
        for machine in wanted where streams[machine.id] == nil && retries[machine.id] == nil && links[machine.id] != .needsSetup {
            connect(machine, approvals: approvals)
        }
        publish()
    }

    private static func key(_ machine: RemoteMachine, _ approvals: Bool) -> String { "\(machine.host)|\(approvals)" }

    /// The demo copy (`DemoMode`): a computer as if its helper had just reported, with no ssh and no notifications.
    func showDemo(machineID id: String, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents, runs: [RemoteSnapshot.Run]) {
        links[id] = .connected
        places[id] = (projects, agents)
        self.runs[id] = runs
    }

    private func connect(_ machine: RemoteMachine, approvals: Bool) {
        guard !DemoMode.isActive else { return }
        let id = machine.id
        if links[id] != .connected { links[id] = .connecting }
        started[id] = Self.key(machine, approvals)
        let remote = SSHCommand.helper(approvals ? "watch --approvals" : "watch")
        let stream = RemoteStream(arguments: machine.sshArguments(remote: remote, keepAlive: true))
        streams[id] = stream
        stream.start(
            onLine: { [weak self] line in Task { @MainActor in self?.received(line, from: id, stream: stream) } },
            onEnd: { [weak self] code, stderr in Task { @MainActor in self?.ended(id, stream: stream, exitCode: code, stderr: stderr) } }
        )
    }

    private func received(_ line: Data, from id: String, stream: RemoteStream) {
        guard streams[id] === stream, let snapshot = RemoteSnapshot.parse(line: line) else { return }
        if snapshot.format != RemoteScript.format, let machine = machine(id), machine.usesAppKey {
            // AI Hub Bar's key cannot replace the helper (its gate runs only the helper): the one login in Terminal does.
            stop(id)
            links[id] = .needsSetup
            return
        }
        if snapshot.format != RemoteScript.format, !upgraded.contains(id), let machine = machine(id) {
            // An older helper from before an update of AI Hub Bar: replaced once, then connected again.
            upgraded.insert(id)
            stop(id)
            install(machine)
            return
        }
        failures[id] = 0
        links[id] = .connected
        if let reported = snapshot.computer, computerIDs[id] != reported {
            let known = Set(settings.remoteMachines.map(\.id))
            computerIDs = computerIDs.filter { known.contains($0.key) }.merging([id: reported]) { $1 }
            UserDefaults.standard.set(computerIDs, forKey: "remoteComputerIDs")
        }
        if places[id]?.projects != snapshot.projects || places[id]?.agents != snapshot.agents {
            places[id] = (snapshot.projects, snapshot.agents)
        }
        if runs[id] != snapshot.runs { runs[id] = snapshot.runs }
        announce(snapshot.runs, machineID: id)
        guard snapshots[id] != snapshot else { return }
        snapshots[id] = snapshot
        publish()
    }

    private func ended(_ id: String, stream: RemoteStream, exitCode: Int32, stderr: String) {
        guard streams[id] === stream else { return }
        streams[id] = nil
        snapshots[id] = nil
        publish()
        guard let machine = machine(id), machine.isOn else { return }
        if SSHCommand.isMissingHelper(stderr: stderr) {
            links[id] = .needsSetup
            return
        }
        let reason = SSHCommand.reason(stderr: stderr, exitCode: exitCode)
        if links[id] != .offline(reason) { AppLog.info("Remote computer \(machine.host): \(reason)") }
        links[id] = .offline(reason)
        // 15 s, 30 s, then every minute: a laptop that went to sleep comes back by itself.
        let count = failures[id, default: 0]
        failures[id] = count + 1
        let wait = [15, 30][safe: count] ?? 60
        retries[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.retries[id] = nil
            self.sync()
        }
    }

    private func stop(_ id: String) {
        streams.removeValue(forKey: id)?.stop()
        retries.removeValue(forKey: id)?.cancel()
        snapshots[id] = nil
        places[id] = nil
        runs[id] = nil
        started[id] = nil
    }

    /// The connected computers with somewhere to start an agent, in the order of Settings.
    var startable: [(machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)] {
        settings.remoteMachines.compactMap { machine in
            guard machine.isOn, links[machine.id] == .connected, let place = places[machine.id], !place.projects.isEmpty,
                  place.agents.claude || place.agents.codex else { return nil }
            return (machine, place.projects, place.agents)
        }
    }

    private func machine(_ id: String) -> RemoteMachine? { settings.remoteMachines.first { $0.id == id } }

    private func publish() {
        var entries: [RemoteSnapshot.Entry] = [], requests: [ApprovalRequest] = []
        for machine in settings.remoteMachines {
            guard let snapshot = snapshots[machine.id] else { continue }
            entries += snapshot.entries(on: machine)
            requests += snapshot.requests(on: machine)
        }
        sessions.setRemote(entries: entries, requests: requests)
    }

    // MARK: - Actions

    /// Tries a computer again now: after «Установить», or from Settings.
    func reconnect(_ machine: RemoteMachine) {
        stop(machine.id)
        failures[machine.id] = 0
        links[machine.id] = nil
        sync()
    }

    /// Puts the hook and the helper on the computer (or replaces them) and connects. What it changed there is said
    /// in Settings: the hook in `~/.claude/settings.json`, with a backup beside it.
    func install(_ machine: RemoteMachine) {
        let id = machine.id
        // A computer reached with AI Hub Bar's key is set up again through the wizard's login in Terminal.
        guard RemoteMachine.isValidHost(machine.host), !machine.usesAppKey, !settingUp.contains(id) else { return }
        settingUp.insert(id)
        setup[id] = nil
        Task {
            let result = await Self.runInstall(host: machine.host)
            settingUp.remove(id)
            setup[id] = result
            if result.isError {
                AppLog.error("Remote install on \(machine.host): \(result.text)")
            } else {
                AppLog.action("Remote install on \(machine.host): \(result.text)", says: String(localized: "AI Hub Bar установлен на \(machine.name)"))
                reconnect(machine)
            }
        }
    }

    /// Removes what `install` put there. The list entry stays for the caller to drop.
    func uninstall(_ machine: RemoteMachine) async {
        stop(machine.id)
        guard RemoteMachine.isValidHost(machine.host) else { return }
        // With AI Hub Bar's key, its line in authorized_keys there goes too.
        let token = machine.usesAppKey ? AppSSHKey.token() : nil
        let arguments = machine.sshArguments(remote: SSHCommand.helper(token.map { "uninstall --key \($0)" } ?? "uninstall"))
        let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(30))
        AppLog.action("Remote uninstall on \(machine.host): \(result.map { "exit \($0.exitCode)" } ?? "no answer")", says: String(localized: "AI Hub Bar удаляется с \(machine.name)"))
    }

    /// Once per run: seen running and now over, or found over within ten minutes (AI Hub Bar started meanwhile).
    private func announce(_ list: [RemoteSnapshot.Run], machineID: String) {
        guard let machine = machine(machineID) else { return }
        for run in list {
            let key = machineID + "/" + run.id
            // A day before its untaken changes are tidied away there: once.
            if run.pending, let expires = run.expires, expires.timeIntervalSinceNow < 86400, !expiryWarned.contains(key) {
                expiryWarned = Array((expiryWarned + [key]).suffix(300))
                UserDefaults.standard.set(expiryWarned, forKey: "remoteRunsExpiryWarned")
                let message = RemoteRunMessage.expiring(run: run, computer: machine.name.isEmpty ? machine.host : machine.name)
                Notifier.post(id: "run-remote-expiry-\(run.id)", title: message.title, body: message.body)
            }
            let before = runStates[key]
            runStates[key] = run.state
            guard run.state != .running, !announcedRuns.contains(key) else { continue }
            let recent = run.finished.map { Date.now.timeIntervalSince($0) < 600 } ?? false
            guard before == .running || (before == nil && recent) else { continue }
            announcedRuns = Array((announcedRuns + [key]).suffix(300))
            UserDefaults.standard.set(announcedRuns, forKey: "remoteRunsAnnounced")
            ActionJournal.record(.taskFinished, keys: [ActionJournal.sessionKey(run.id)], project: run.project, computer: machine.title,
                                 title: run.task.map(Session.taskTitle), result: ActionJournal.result(run.state), origin: .app)
            let message = RemoteRunMessage(run: run, computer: machine.name.isEmpty ? machine.host : machine.name)
            Notifier.post(id: "run-remote-\(run.id)", title: message.title, body: message.body)
            Telegram.notify(.backgroundResults, html: message.telegramHTML, settings: settings)
        }
    }

    /// Sends a background task to a computer (SPEC-remote-tasks stage 1): `claude -p` there with this Mac's background
    /// rules. The run's id is also its session id, so the session its hook writes folds into the run's row.
    /// Nil once it is on its way, else why not, in the person's words.
    func startRun(machineID: String, folder: String, task: String) async -> String? {
        guard let machine = machine(machineID) else { return String(localized: "Этого компьютера больше нет в списке.") }
        let sent = await Self.sendRun(on: machine, folder: folder, task: task)
        if let failure = sent.failure { AppLog.error("Background task on \(machine.host) did not start: \(failure)") } else { AppLog.info("Background task \(sent.id) sent to \(machine.host)") }
        return sent.failure
    }

    /// What `/run …` in Telegram asks for (stage 3): a computer by its name, its address or one word of its name
    /// («Air»), then one of its projects by name, then the task. Names may have spaces; the longest match wins.
    enum RunRequest: Equatable, Sendable {
        case run(machineID: String, project: RemoteSnapshot.Project, task: String)
        case refused(String)
    }

    /// One computer `/run` may name: added over SSH (its machine id), or linked through the relay (its pairing;
    /// SPEC-computers-relay stage 2 — a computer answering over SSH is named there only).
    struct RunTarget: Equatable, Sendable {
        var id: String
        var name: String
        var host = ""
        var pairing: String?
        /// Its projects' names, the home folder left out; nil while it doesn't answer.
        var projects: [String]?

        var title: String { name.isEmpty ? host : name }
    }

    enum ParsedRun: Equatable, Sendable {
        case run(target: RunTarget, project: String, task: String)
        case refused(String)
    }

    /// A computer by what a person or an agent calls it: its name, its address or its id, any case; else one word of its
    /// name («Air» for «Demishev’s MacBook Air») when only one computer has that word.
    nonisolated static func machine(named query: String, in machines: [RemoteMachine]) -> RemoteMachine? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = machines.first(where: { [$0.name, $0.host, $0.id].contains { $0.caseInsensitiveCompare(query) == .orderedSame } }) { return exact }
        let owners = machines.filter { $0.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0 == query.lowercased()[...] } }
        return owners.count == 1 ? owners.first : nil
    }

    /// The same for `/run`'s targets: of two with that word (one computer added over SSH and linked), the one that answers.
    nonisolated static func target(named query: String, in targets: [RunTarget]) -> RunTarget? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = targets.filter { [$0.name, $0.host, $0.id].contains { !$0.isEmpty && $0.caseInsensitiveCompare(query) == .orderedSame } }
        let owners = exact.isEmpty
            ? targets.filter { $0.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0 == query.lowercased()[...] } }
            : exact
        if owners.count == 1 { return owners[0] }
        let answering = owners.filter { $0.projects != nil }
        return answering.count == 1 ? answering[0] : nil
    }

    nonisolated static func runRequest(_ text: String, machines: [RemoteMachine], projects: [String: [RemoteSnapshot.Project]]) -> RunRequest {
        let targets = machines.map { machine in
            RunTarget(id: machine.id, name: machine.name, host: machine.host,
                      projects: projects[machine.id].map { $0.filter { !$0.isHome }.map(\.name) })
        }
        switch parseRun(text, targets: targets) {
        case let .refused(reason):
            return .refused(reason)
        case let .run(target, name, task):
            guard let project = projects[target.id]?.first(where: { $0.name == name && !$0.isHome }) else { return .refused("") }
            return .run(machineID: target.id, project: project, task: task)
        }
    }

    nonisolated static func parseRun(_ text: String, targets: [RunTarget]) -> ParsedRun {
        var titles: [String] = []
        for target in targets where !titles.contains(target.title) { titles.append(target.title) }
        let names = titles.joined(separator: ", ")
        let example = String(localized: "Пример: /run Air AIHubBar прогони тесты")
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .refused(example + (names.isEmpty ? "" : ". " + String(localized: "Компьютеры: \(names)."))) }
        /// The longest of `candidates` that `text` starts with as whole words, and what is left after it.
        func prefix(_ text: String, _ candidates: [String]) -> (match: String, rest: String)? {
            for candidate in candidates.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
                guard text.lowercased().hasPrefix(candidate.lowercased()) else { continue }
                let rest = text.dropFirst(candidate.count)
                if rest.isEmpty || rest.first?.isWhitespace == true { return (candidate, rest.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            return nil
        }
        var found: (target: RunTarget, length: Int, rest: String)?
        for target in targets {
            guard let hit = prefix(text, [target.name, target.host]) else { continue }
            // Longer wins; of the same name, the one that answers (a computer added over SSH and linked too).
            let better = found.map { hit.match.count > $0.length || (hit.match.count == $0.length && $0.target.projects == nil && target.projects != nil) } ?? true
            if better { found = (target, hit.match.count, hit.rest) }
        }
        if found == nil {
            // One word of a computer's name: «Air» for «Demishev’s MacBook Air», when only one computer has it.
            let word = String(text.prefix { !$0.isWhitespace })
            if let owner = target(named: word, in: targets) {
                found = (owner, word.count, text.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        guard let (target, _, rest) = found else {
            let word = String(text.prefix { !$0.isWhitespace })
            return .refused(String(localized: "Не нашёл компьютер «\(word)». Есть: \(names)."))
        }
        let computer = target.title
        guard let list = target.projects else { return .refused(String(localized: "«\(computer)» сейчас не на связи.")) }
        guard let hit = prefix(rest, list) else {
            let word = String(rest.prefix { !$0.isWhitespace })
            return .refused(String(localized: "На «\(computer)» нет проекта «\(word)». Есть: \(list.joined(separator: ", ")). Проект с этого Mac переносится из «Быстрого запроса» на Mac."))
        }
        guard !hit.rest.isEmpty else { return .refused(String(localized: "Что сделать? \(example)")) }
        return .run(target: target, project: hit.match, task: hit.rest)
    }

    /// The computers added over SSH that `/run` may name.
    var runTargets: [RunTarget] {
        settings.remoteMachines.filter(\.isOn).map { machine in
            RunTarget(id: machine.id, name: machine.name, host: machine.host,
                      projects: places[machine.id].map { $0.projects.filter { !$0.isHome }.map(\.name) })
        }
    }

    /// `/run …` from Telegram on a computer added over SSH: the reply, in words.
    func startRun(fromTelegram machineID: String, project name: String, task: String) async -> String {
        let computer = machine(machineID).map { $0.name.isEmpty ? $0.host : $0.name } ?? ""
        guard let project = places[machineID]?.projects.first(where: { $0.name == name && !$0.isHome }) else {
            return String(localized: "«\(computer)» сейчас не на связи.")
        }
        guard places[machineID]?.agents.background == true else {
            return String(localized: "На «\(computer)» фоновые задачи ещё не разрешены: «Разрешить фоновые задачи…» в Настройках на Mac.")
        }
        if let failure = await startRun(machineID: machineID, folder: project.path, task: task) {
            return String(localized: "Не запустилась на «\(computer)»: \(failure)")
        }
        return "🚀 " + String(localized: "Задача ушла на «\(computer)», проект \(project.name). Итог придёт, когда она закончится.")
    }

    /// The same, without the app's state — for `AIHubBar --mcp` (stage 3) too: the run's id, and why it didn't start.
    nonisolated static func sendRun(on machine: RemoteMachine, folder: String, task: String) async -> (id: String, failure: String?) {
        let id = UUID().uuidString.lowercased()
        let payload = (try? JSONSerialization.data(withJSONObject: ["args": BackgroundPermissions.arguments(prompt: task, sessionID: id)])) ?? Data()
        let arguments = machine.sshArguments(remote: SSHCommand.helper("run \(id) \(SSHCommand.quote(folder)) claude"))
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, input: payload, timeout: .seconds(60))
            let failure = runFailure(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
            journalSent(id, machine: machine, folder: folder, task: task, failure: failure)
            return (id, failure)
        } catch {
            journalSent(id, machine: machine, folder: folder, task: task, failure: error.localizedDescription)
            return (id, error.localizedDescription)
        }
    }

    /// «Журнал»: a task sent to another computer, or why it did not start there.
    private nonisolated static func journalSent(_ id: String, machine: RemoteMachine, folder: String, task: String, failure: String?) {
        ActionJournal.record(.taskStarted, keys: [ActionJournal.sessionKey(id)], project: (folder as NSString).lastPathComponent,
                             computer: machine.title, title: Session.taskTitle(task), detail: failure, result: failure == nil ? nil : .failed)
    }

    /// One look at a computer (`snapshot`): its sessions, projects, agents and runs; nil when it doesn't answer.
    nonisolated static func snapshot(of machine: RemoteMachine) async -> RemoteSnapshot? {
        let arguments = machine.sshArguments(remote: SSHCommand.helper("snapshot"))
        guard let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(20)), result.exitCode == 0,
              let line = result.stdoutText.split(whereSeparator: \.isNewline).last else { return nil }
        return RemoteSnapshot.parse(line: Data(line.utf8))
    }

    /// The helper's answer to `run`: nil when it started.
    nonisolated static func runFailure(exitCode: Int32, stdout: String, stderr: String) -> String? {
        let object = SSHCommand.reply(stdout)
        if exitCode == 0, object?["ok"] as? Bool == true { return nil }
        if let error = object?["error"] as? String {
            if error == "claude not found" { return String(localized: "Claude Code на том компьютере не найден.") }
            if error.hasPrefix("claude broken") { return String(localized: "Claude Code на том компьютере установлен не полностью: «Проверить снова» в Настройках покажет, как поправить.") }
            return String(localized: "Задача не запустилась: \(error)")
        }
        if SSHCommand.isMissingHelper(stderr: stderr) { return String(localized: "Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.") }
        return SSHCommand.reason(stderr: stderr, exitCode: exitCode)
    }

    // MARK: Stage 2 — a project of this Mac brought to a computer

    /// What the helper said to `clone` / `receive-bundle`.
    enum TransferReply: Equatable, Sendable {
        case done(folder: String, viaBundle: Bool)
        case exists(folder: String)
        /// The computer can't read the project's remote (private, no sign-in there): the bundle goes instead.
        case noAccess
        case failed(String)
    }

    nonisolated static func transferReply(exitCode: Int32, stdout: String, stderr: String) -> TransferReply {
        let object = SSHCommand.reply(stdout)
        if exitCode == 0, object?["ok"] as? Bool == true, let folder = object?["folder"] as? String {
            return .done(folder: folder, viaBundle: object?["via"] as? String == "bundle")
        }
        switch object?["error"] as? String {
        case "exists": return .exists(folder: object?["folder"] as? String ?? "")
        case "no access": return .noAccess
        case "too big": return .failed(String(localized: "Проект больше 4 ГБ — так его не перенести."))
        case "clone failed":
            let detail = (object?["detail"] as? String).map { ": \($0)" } ?? ""
            return .failed(String(localized: "Не удалось развернуть проект там\(detail)"))
        case let error?: return .failed(String(localized: "Проект не перенесён: \(error)"))
        case nil:
            if SSHCommand.isMissingHelper(stderr: stderr) { return .failed(String(localized: "Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.")) }
            return .failed(SSHCommand.reason(stderr: stderr, exitCode: exitCode))
        }
    }

    /// The remote the helper may clone from: the usual https / ssh shapes only (no local paths, no options).
    nonisolated static func cloneableURL(_ url: String) -> String? {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.range(of: #"^(https://|ssh://|git@)[A-Za-z0-9._~:/@%+-]+$"#, options: .regularExpression) != nil ? url : nil
    }

    /// The project's commits — every branch and tag, HEAD checked out — in one file for `receive-bundle`.
    nonisolated static func makeBundle(of folder: String) async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "aihubbar-\(UUID().uuidString).bundle")
        let result = try await ProcessRunner.run("/usr/bin/git", ["-C", folder, "bundle", "create", "-q", file.path, "HEAD", "--branches", "--tags"],
                                                 timeout: .seconds(600))
        guard result.exitCode == 0 else {
            try? FileManager.default.removeItem(at: file)
            throw TransferError(message: String(localized: "Не удалось упаковать проект: \(result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        return file
    }

    struct TransferError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Whether the project here has changes not in a commit: those stay here (the computer gets the last commit).
    nonisolated static func hasUncommittedChanges(_ folder: String) async -> Bool {
        let result = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "status", "--porcelain"], timeout: .seconds(10))
        return result.map { $0.exitCode == 0 && !$0.stdoutText.isEmpty } ?? false
    }

    /// Brings a project of this Mac to a computer (SPEC-remote-tasks stage 2): cloned there from its remote when that
    /// computer can read it, else from a bundle of its commits streamed over ssh. The folder there, or why not.
    func transfer(machineID: String, project folder: String) async -> Result<String, TransferError> {
        guard let machine = machine(machineID) else { return .failure(TransferError(message: String(localized: "Этого компьютера больше нет в списке."))) }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        let head = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "rev-parse", "--verify", "-q", "HEAD"], timeout: .seconds(10))
        guard head?.exitCode == 0 else {
            return .failure(TransferError(message: String(localized: "«\(name)» — не репозиторий git с коммитами: перенести можно только такой.")))
        }
        let origin = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "remote", "get-url", "origin"], timeout: .seconds(10))
        let url = origin.flatMap { $0.exitCode == 0 ? Self.cloneableURL($0.stdoutText) : nil }

        func ask(_ command: String, input: Data) async -> TransferReply {
            let arguments = machine.sshArguments(remote: SSHCommand.helper(command))
            do {
                let result = try await ProcessRunner.run(SSHCommand.executable, arguments, input: input, timeout: .seconds(1800))
                return Self.transferReply(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        func outcome(_ reply: TransferReply) -> Result<String, TransferError>? {
            switch reply {
            case let .done(there, viaBundle):
                AppLog.action("Project \(name) brought to \(machine.host) \(viaBundle ? "from this Mac" : "from its remote")", says: (viaBundle ? String(localized: "Проект \(name) перенесён на \(machine.name) с этого Mac") : String(localized: "Проект \(name) перенесён на \(machine.name) из репозитория")))
                return .success(there)
            case let .exists(there):
                return .failure(TransferError(message: String(localized: "На «\(machine.title)» уже есть папка \(there) — поверх неё проект не переносится.")))
            case .noAccess:
                return nil
            case let .failed(message):
                return .failure(TransferError(message: message))
            }
        }

        if let url {
            let payload = (try? JSONSerialization.data(withJSONObject: ["url": url])) ?? Data()
            let reply = await ask("clone \(SSHCommand.quote(name))", input: payload)
            // Can't read it there, or the clone broke: this Mac sends the commits itself.
            if case .failed = reply {} else if let done = outcome(reply) { return done }
        }
        do {
            let bundle = try await Self.makeBundle(of: folder)
            defer { try? FileManager.default.removeItem(at: bundle) }
            let data = try Data(contentsOf: bundle, options: .alwaysMapped)
            let command = "receive-bundle \(SSHCommand.quote(name))" + (url.map { " " + SSHCommand.quote($0) } ?? "")
            return outcome(await ask(command, input: data)) ?? .failure(TransferError(message: String(localized: "Проект не перенесён.")))
        } catch let error as TransferError {
            return .failure(error)
        } catch {
            return .failure(TransferError(message: error.localizedDescription))
        }
    }

    // MARK: Stage 2 — the result back here

    /// What «Забрать ветку» did, per run id: shown under the run's row.
    enum FetchState: Equatable, Sendable {
        case fetching
        case done(branch: String, project: String)
        case failed(String)
    }

    private(set) var fetched: [String: FetchState] = [:]

    /// The helper's refusal to `send-branch`, in words.
    nonisolated static func sendBranchFailure(exitCode: Int32, stdout: String, stderr: String) -> String {
        let object = SSHCommand.reply(stdout)
        switch object?["error"] as? String {
        case "running": return String(localized: "Задача ещё идёт: ветку можно забрать, когда она закончится.")
        case "nothing new": return String(localized: "Задача ничего не изменила — забирать нечего.")
        case "no branch", "no run": return String(localized: "У этой задачи нет ветки там: она шла не в репозитории git, или ветку уже убрали.")
        case "commit failed":
            let detail = (object?["detail"] as? String).map { ": \($0)" } ?? ""
            return String(localized: "Не удалось закоммитить то, что задача оставила там\(detail)")
        case let error?: return String(localized: "Ветка не забрана: \(error)")
        case nil:
            if SSHCommand.isMissingHelper(stderr: stderr) { return String(localized: "Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.") }
            return SSHCommand.reason(stderr: stderr, exitCode: exitCode)
        }
    }

    /// The commits the project here has, newest first: the helper packs only what is beyond them.
    nonisolated static func knownCommits(in folder: String) async -> [String] {
        let result = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "for-each-ref", "--sort=-committerdate", "--count=150",
                                                                   "--format=%(objectname)", "refs/heads", "refs/remotes", "refs/tags"], timeout: .seconds(15))
        let head = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "rev-parse", "HEAD"], timeout: .seconds(10))
        let lines = ((head?.exitCode == 0 ? head?.stdoutText : nil) ?? "") + "\n" + ((result?.exitCode == 0 ? result?.stdoutText : nil) ?? "")
        var seen = Set<String>()
        return lines.split(whereSeparator: \.isNewline).map(String.init)
            .filter { $0.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil && seen.insert($0).inserted }
    }

    /// «Забрать ветку»: the run's branch, with what it left uncommitted there, fetched into the project here as a branch
    /// of the same name — read, merged or pushed with this Mac's own sign-in.
    func fetchBranch(machineID: String, run: RemoteSnapshot.Run, into folder: String) async {
        guard let machine = machine(machineID), let branch = run.branch, fetched[run.id] != .fetching else { return }
        fetched[run.id] = .fetching
        let project = URL(fileURLWithPath: folder).lastPathComponent
        let payload = (try? JSONSerialization.data(withJSONObject: ["have": await Self.knownCommits(in: folder)])) ?? Data()
        let arguments = machine.sshArguments(remote: SSHCommand.helper("send-branch \(run.id)"))
        let file = FileManager.default.temporaryDirectory.appending(path: "aihubbar-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, input: payload, timeout: .seconds(900))
            guard result.exitCode == 0, !result.stdout.isEmpty else {
                fetched[run.id] = .failed(Self.sendBranchFailure(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText))
                return
            }
            try result.stdout.write(to: file)
            let fetch = try await ProcessRunner.run("/usr/bin/git", ["-C", folder, "fetch", "-q", file.path, "+refs/heads/\(branch):refs/heads/\(branch)"],
                                                    timeout: .seconds(300))
            if fetch.exitCode == 0 {
                fetched[run.id] = .done(branch: branch, project: project)
                AppLog.action("Branch \(branch) fetched from \(machine.host) into \(project)", says: String(localized: "Ветка \(branch) забрана с \(machine.name) в \(project)"))
                // Here now: the worktree there can go.
                _ = try? await ProcessRunner.run(SSHCommand.executable, machine.sshArguments(remote: SSHCommand.helper("fetched \(run.id)")), timeout: .seconds(60))
            } else {
                fetched[run.id] = .failed(String(localized: "git fetch здесь не прошёл: \(fetch.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
        } catch {
            fetched[run.id] = .failed(error.localizedDescription)
        }
    }

    /// The run whose log the «Журнал задачи» window shows.
    struct LogTarget: Equatable, Sendable {
        let machineID: String
        let runID: String
    }

    var logTarget: LogTarget?

    func run(_ runID: String, on machineID: String) -> RemoteSnapshot.Run? {
        runs[machineID]?.first { $0.id == runID }
    }

    /// The run's log from `offset` on: the new offset and the text, nil when it can't be read.
    func readLog(_ target: LogTarget, from offset: Int) async -> (offset: Int, text: String)? {
        guard let machine = machine(target.machineID) else { return nil }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("run-log \(target.runID) \(offset)"))
        guard let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(30)), result.exitCode == 0,
              let object = SSHCommand.reply(result.stdoutText),
              let next = object["offset"] as? Int, let text = object["text"] as? String else { return nil }
        return (next, text)
    }

    /// One click to link a computer added over SSH (SPEC-computers-relay decision 1): its helper, through the gate of
    /// AI Hub Bar's key, asks AI Hub Bar there for a code approved for this computer alone. The code, or why not.
    func pairCode(machineID: String, computer: String, name: String) async -> Result<String, PairCodeFailure> {
        guard let machine = machine(machineID) else { return .failure(.gone) }
        guard machine.usesAppKey else { return .failure(.ownKey) }
        let command = "pair-code --computer \(computer) --name \(SSHCommand.quote(Mobile.cutToBytes(name, 128)))"
        let arguments = machine.sshArguments(remote: SSHCommand.helper(command))
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(40))
            return Self.pairCodeReply(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
        } catch {
            return .failure(.ssh(error.localizedDescription))
        }
    }

    enum PairCodeFailure: Error, Equatable {
        case gone
        /// Added with the person's own key: no gate there, so the six digits (way 2).
        case ownKey
        /// AI Hub Bar there didn't answer: not running, or not a Mac.
        case noAnswer
        /// The helper there is older and has no `pair-code`.
        case oldHelper
        case refused(String)
        case ssh(String)
    }

    nonisolated static func pairCodeReply(exitCode: Int32, stdout: String, stderr: String) -> Result<String, PairCodeFailure> {
        let object = SSHCommand.reply(stdout)
        if exitCode == 0, let code = object?["code"] as? String, code.hasPrefix(Mobile.pairingURLPrefix) { return .success(code) }
        switch object?["error"] as? String {
        case "no answer"?, "no app"?: return .failure(.noAnswer)
        case "unknown command"?, "not allowed"?: return .failure(.oldHelper)
        case let error?: return .failure(.refused(error))
        case nil:
            if SSHCommand.isMissingHelper(stderr: stderr) { return .failure(.oldHelper) }
            return .failure(.ssh(SSHCommand.reason(stderr: stderr, exitCode: exitCode)))
        }
    }

    /// What a project there needs before work; nil when the computer can't be asked.
    func needs(machineID: String, folder: String) async -> ProjectNeeds? {
        guard let machine = machine(machineID) else { return nil }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("inspect \(SSHCommand.quote(folder))"))
        guard let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(90)), result.exitCode == 0 else { return nil }
        return ProjectNeeds.parse(result.stdoutText)
    }

    /// Runs one install step there (`prepare`: only commands from the helper's own table). Nil when it went through.
    func prepare(machineID: String, folder: String, step: ProjectNeeds.Step) async -> String? {
        guard let machine = machine(machineID) else { return String(localized: "Этого компьютера больше нет в списке.") }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("prepare \(SSHCommand.quote(folder)) \(SSHCommand.quote(step.key))"))
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(1900))
            return Self.prepareFailure(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
        } catch {
            return error.localizedDescription
        }
    }

    nonisolated static func prepareFailure(exitCode: Int32, stdout: String, stderr: String) -> String? {
        let object = SSHCommand.reply(stdout)
        if exitCode == 0, object?["ok"] as? Bool == true { return nil }
        let tail = (object?["tail"] as? String).map { lastLines($0, 3) }
        switch object?["error"] as? String {
        case "no tool":
            return String(localized: "Там нет \(object?["tool"] as? String ?? "нужной программы"): \(object?["install"] as? String ?? "")")
        case "timed out": return String(localized: "Установка шла дольше 30 минут и остановлена.")
        case "failed": return String(localized: "Установка не прошла") + (tail.map { ":\n" + $0 } ?? ".")
        case let error?: return String(localized: "Установка не прошла: \(error)")
        case nil:
            if SSHCommand.isMissingHelper(stderr: stderr) { return String(localized: "Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.") }
            return SSHCommand.reason(stderr: stderr, exitCode: exitCode)
        }
    }

    private nonisolated static func lastLines(_ text: String, _ count: Int) -> String {
        text.split(whereSeparator: \.isNewline).suffix(count).joined(separator: "\n")
    }

    // MARK: Stage 2 part 3c — configuration files

    /// Ignored files of a project here that look like configuration — what a task there may need but git doesn't carry.
    /// Paths relative to the project, at most 40, each under 1 MB.
    nonisolated static func secretCandidates(in folder: String) async -> [String] {
        guard let result = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory"],
                                                        timeout: .seconds(20)), result.exitCode == 0 else { return [] }
        return result.stdoutText.split(whereSeparator: \.isNewline).map(String.init)
            .filter { isSecretLike($0) }
            .filter { path in
                let size = (try? FileManager.default.attributesOfItem(atPath: (folder as NSString).appendingPathComponent(path))[.size] as? Int) ?? Int.max
                return size <= 1_048_576
            }
            .prefix(40).map { $0 }
    }

    /// A file name that looks like configuration or a key; folders (ignored as a whole) and examples are not.
    nonisolated static func isSecretLike(_ path: String) -> Bool {
        guard !path.hasSuffix("/"), path.split(separator: "/").count <= 4 else { return false }
        let name = (path as NSString).lastPathComponent
        let lower = name.lowercased()
        if [".env.example", ".env.sample", ".env.template", ".env.dist"].contains(lower) { return false }
        if lower == ".env" || lower.hasPrefix(".env.") || lower == ".dev.vars" || lower == ".npmrc" { return true }
        if ["googleservice-info.plist", "google-services.json", "credentials.json", "local.properties"].contains(lower) { return true }
        if lower.hasPrefix("secrets.") || lower.hasSuffix(".secrets") || lower.hasPrefix("service-account") { return true }
        if lower.contains(".local.") || lower.hasSuffix(".local") { return true }
        return ["p8", "p12", "pem", "key", "xcconfig", "jks", "keystore"].contains((lower as NSString).pathExtension)
    }

    private static let secretChoicesKey = "remoteSecretChoices"

    /// The files ticked for this project and computer last time (paths only, never their content).
    func secretChoice(machineID: String, project: String) -> Set<String> {
        let all = UserDefaults.standard.dictionary(forKey: Self.secretChoicesKey) as? [String: [String]] ?? [:]
        return Set(all[machineID + "|" + project] ?? [])
    }

    func setSecretChoice(_ files: Set<String>, machineID: String, project: String) {
        var all = UserDefaults.standard.dictionary(forKey: Self.secretChoicesKey) as? [String: [String]] ?? [:]
        all[machineID + "|" + project] = files.isEmpty ? nil : files.sorted()
        UserDefaults.standard.set(all, forKey: Self.secretChoicesKey)
    }

    /// Sends the ticked files of the project here into the project there (`receive-secrets`, mode 0600). Nil when sent.
    func sendSecrets(machineID: String, from local: String, to folder: String, files: [String]) async -> String? {
        guard let machine = machine(machineID) else { return String(localized: "Этого компьютера больше нет в списке.") }
        var items: [[String: String]] = []
        for path in files.sorted() {
            guard let data = FileManager.default.contents(atPath: (local as NSString).appendingPathComponent(path)) else {
                return String(localized: "Не удалось прочитать \(path) здесь.")
            }
            items.append(["path": path, "data": data.base64EncodedString()])
        }
        guard !items.isEmpty, let payload = try? JSONSerialization.data(withJSONObject: ["files": items]) else { return nil }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("receive-secrets \(SSHCommand.quote(folder))"))
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, input: payload, timeout: .seconds(120))
            if result.exitCode == 0 {
                AppLog.action("\(items.count) configuration file(s) sent to \(machine.host)", says: String(localized: "Файлы настроек отправлены на \(machine.name): \(items.count)"))
                return nil
            }
            let object = SSHCommand.reply(result.stdoutText)
            switch object?["error"] as? String {
            case "too big": return String(localized: "Файлы с настройками больше 5 МБ — не отправлены.")
            case "bad path": return String(localized: "Файл \(object?["path"] as? String ?? "") нельзя положить в проект там.")
            case let error?: return String(localized: "Файлы с настройками не отправлены: \(error)")
            case nil: return SSHCommand.reason(stderr: result.stderrText, exitCode: result.exitCode)
            }
        } catch {
            return error.localizedDescription
        }
    }

    /// «Убрать с …»: the run's worktree and branch there removed now.
    func tidyRun(_ runID: String, machineID: String) async -> String? {
        guard let machine = machine(machineID), runID.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else { return nil }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("tidy-run \(runID)"))
        guard let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(120)) else {
            return String(localized: "Тот компьютер не ответил.")
        }
        return result.exitCode == 0 ? nil : Self.sendBranchFailure(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
    }

    /// «Остановить» on a computer's background task.
    func stopRun(_ runID: String, machineID: String) {
        guard let machine = machine(machineID), runID.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else { return }
        let arguments = machine.sshArguments(remote: SSHCommand.helper("stop \(runID)"))
        ActionJournal.record(.taskStopAsked, keys: [ActionJournal.sessionKey(runID)], computer: machine.title)
        Task {
            let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(20))
            if result?.exitCode != 0 {
                AppLog.error("Stopping run \(runID) on \(machine.host): \(result.map { SSHCommand.reason(stderr: $0.stderrText, exitCode: $0.exitCode) } ?? "no answer")")
            }
        }
    }

    private func decide(machineID: String, requestID: String, allow: Bool) {
        guard let machine = machine(machineID), ApprovalFiles.isValidID(requestID) else { return }
        let remote = SSHCommand.helper("decide \(requestID) \(allow ? "allow" : "deny")")
        let arguments = machine.sshArguments(remote: remote)
        Task {
            let result = try? await ProcessRunner.run(SSHCommand.executable, arguments, timeout: .seconds(20))
            if result?.exitCode != 0 {
                // The request is still open there: the agent's own dialog answers it, as with AI Hub Bar closed.
                AppLog.error("Permission answer not delivered to \(machine.host): \(result.map { SSHCommand.reason(stderr: $0.stderrText, exitCode: $0.exitCode) } ?? "no answer")")
            }
        }
    }

    nonisolated static func runInstall(host: String) async -> SetupResult {
        let arguments = SSHCommand.arguments(host: host, remote: "python3 -")
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments,
                                                     input: Data(RemoteScript.bootstrap().utf8), timeout: .seconds(60))
            return setupResult(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
        } catch {
            return SetupResult(isError: true, text: error.localizedDescription)
        }
    }

    /// The bootstrap's one JSON line, in words.
    nonisolated static func setupResult(exitCode: Int32, stdout: String, stderr: String) -> SetupResult {
        struct Reply: Decodable {
            var hook: String?
            var backup: String?
            var error: String?
            var claude: Bool?
            var codexHook: String?
            var copilotHook: String?

            enum CodingKeys: String, CodingKey {
                case hook, backup, error, claude
                case codexHook = "codex_hook", copilotHook = "copilot_hook"
            }
        }
        let line = stdout.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        guard exitCode == 0, let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)) else {
            let reason = SSHCommand.reason(stderr: stderr, exitCode: exitCode)
            return SetupResult(isError: true, text: SSHCommand.lacksPython(stderr: stderr + reason)
                ? String(localized: "На том компьютере нет python3: без него AI Hub Bar там не работает.") : reason)
        }
        if let error = reply.error { return SetupResult(isError: true, text: error) }
        var parts: [String] = [reply.hook == "kept"
            ? String(localized: "Там уже есть отслеживание AI Hub Bar — оставлено как есть.")
            : String(localized: "Отслеживание установлено на том компьютере (записи в ~/.claude/settings.json).")]
        if let backup = reply.backup { parts.append(String(localized: "Резервная копия: ~/.claude/\(backup)")) }
        if reply.claude == false { parts.append(String(localized: "Claude Code там не найден: сессии появятся, когда он будет установлен.")) }
        if reply.codexHook == "installed" {
            parts.append(String(localized: "Codex там тоже отслеживается (~/.codex/hooks.json): один раз доверьте хук в Codex командой /hooks."))
        }
        if reply.copilotHook == "installed" { parts.append(String(localized: "Copilot CLI там тоже отслеживается (~/.copilot/hooks).")) }
        return SetupResult(isError: false, text: parts.joined(separator: " "))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// One long-running `ssh` whose output is read line by line. The callbacks come on background threads.
final class RemoteStream: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var buffer = Data()
    private var errors = Data()

    init(arguments: [String], executable: String = SSHCommand.executable, environment: [String: String] = [:]) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let ssh = executable == "/usr/bin/ssh" ? AppSSHKey.askpassEnvironment : [:]
        process.environment = ProcessRunner.environment().merging(ssh) { $1 }.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
    }

    func start(onLine: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (Int32, String) -> Void) {
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in self.lines(adding: chunk) { onLine(line) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self.lock.withLock { self.errors = Data((self.errors + chunk).suffix(4000)) }
        }
        process.terminationHandler = { [weak self] process in
            // What ssh said last is often still in the pipe when it exits.
            let rest = (try? stderr.fileHandleForReading.readToEnd()) ?? Data()
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            let text = self?.lock.withLock { String(decoding: (self?.errors ?? Data()) + rest, as: UTF8.self) } ?? ""
            onEnd(process.terminationStatus, text)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            onEnd(-1, error.localizedDescription)
        }
    }

    func stop() {
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
    }

    /// Whole lines out of what has come so far; a line longer than 4 MB is dropped (never a session list).
    private func lines(adding chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var lines: [Data] = []
            while let end = buffer.firstIndex(of: 0x0A) {
                lines.append(Data(buffer[buffer.startIndex..<end]))
                buffer = Data(buffer[buffer.index(after: end)...])
            }
            if buffer.count > 4_000_000 { buffer.removeAll() }
            return lines
        }
    }
}

/// What a finished background task on another computer says: in a notification and in Telegram.
struct RemoteRunMessage: Equatable {
    var title: String
    var body: String
    var telegramHTML: String

    init(run: RemoteSnapshot.Run, computer: String) {
        title = switch run.state {
        case .succeeded: String(localized: "Готово на «\(computer)»: \(run.project)")
        case .stopped: String(localized: "Остановлено на «\(computer)»: \(run.project)")
        case .failed, .running: String(localized: "Ошибка на «\(computer)»: \(run.project)")
        }
        body = [run.summary, run.task].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        let lines = ["<b>\(RunMessage.escape(title))</b>", run.task.map { "<i>\(RunMessage.escape($0))</i>" }, run.summary.map(RunMessage.escape)]
        telegramHTML = lines.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private init(title: String, body: String) {
        self.title = title
        self.body = body
        telegramHTML = "<b>\(RunMessage.escape(title))</b>\n\(RunMessage.escape(body))"
    }

    /// A day before a run's untaken changes are tidied away on that computer.
    static func expiring(run: RemoteSnapshot.Run, computer: String) -> RemoteRunMessage {
        RemoteRunMessage(
            title: String(localized: "Завтра на «\(computer)» уберётся задача: \(run.project)"),
            body: String(localized: "Её изменения так и не забрали. Если они нужны — «Забрать ветку» в строке задачи.")
                + (run.task.map { "\n" + $0 } ?? "")
        )
    }
}
