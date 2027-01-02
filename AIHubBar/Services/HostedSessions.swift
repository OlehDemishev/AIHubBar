import AppKit
import Darwin
import Foundation
import Observation

/// Claude Code, Codex and Antigravity sessions AI Hub Bar runs itself («в пульте», docs/specs/SPEC-remote-sessions.md stage 2): the
/// process stays, so any device can type into it (`session.send`), stop the answer in progress (`session.interrupt`)
/// and read it as it comes (`session.log`, from the same transcript file a terminal session writes). A Claude session's
/// row comes from the hooks as any session's; a Codex session's AI Hub Bar writes itself (`HostedRow`: its
/// `app-server` runs with hooks off). Permission requests and questions are written as the hook's own
/// (`ApprovalFiles`), so «Разрешить» / «Отклонить» and the answers work from the panel, a notification, the phone and
/// another Mac as they do now. Antigravity's part is in `HostedAntigravity.swift`.
@MainActor
@Observable
final class HostedSessions {
    struct Info: Equatable, Sendable {
        let id: String
        let folder: String
        let project: String
        /// A message went in and its answer hasn't ended yet.
        var answering: Bool
        var agent: AgentKind = .claudeCode
        /// What was chosen for it here: kept over a restart.
        var model: String?
        var effort: String?
        var mode: String?
    }

    var sessions: [String: Info] = [:]
    /// What each session's field offers, and its model, effort and mode (`HostedField`).
    var fields: [String: HostedField] = [:]
    /// Why the agent refused the last change of them.
    var fieldProblems: [String: String] = [:]
    /// Messages written while the agent answers, in order; each goes in when the answer before it ends.
    private(set) var queued: [String: [HostedQueued]] = [:]
    /// What the agent is writing now, before its transcript has it.
    private(set) var writing: [String: String] = [:]
    @ObservationIgnored private var unshown: [String: String] = [:]
    /// Which text of Codex's or Antigravity's the last piece belonged to.
    @ObservationIgnored private var writes: [String: String] = [:]
    /// The card of a plan Codex or Antigravity ended its turn with, by session.
    @ObservationIgnored private var plans: [String: String] = [:]
    /// Sessions `resume` is going on with right now.
    private(set) var resuming: Set<String> = []

    /// Why a session is not gone on with.
    enum Refusal: LocalizedError {
        case open, gone
        /// The agent's process says nobody is signed in.
        case signedOut
        var errorDescription: String? {
            switch self {
            case .open: String(localized: "Сессия сейчас открыта в другом месте: пишите в неё там.")
            case .gone: String(localized: "Папки этой сессии уже нет.")
            case .signedOut: String(localized: "Antigravity не выполнил вход: откройте agy в Терминале и войдите.")
            }
        }
    }

    /// Set by the app: whether a background run here is going on with this session.
    @ObservationIgnored var isRunElsewhere: (String) -> Bool = { _ in false }
    /// Where Claude Code's registry of live processes is; nil — by the session's record (`OpenSessions.registries`). The
    /// unit tests' host never reads the real one.
    @ObservationIgnored var registryDirectories: [URL]? = TestHost.isActive ? [] : nil
    @ObservationIgnored var isProcessAlive: @Sendable (Int32) -> Bool = { OpenSessions.isAlive($0) }
    /// How often the registry is read while a Claude Code session runs here.
    @ObservationIgnored var letGoInterval: Duration = .seconds(3)
    /// How long `restore` waits before it asks again about a session that looks open.
    @ObservationIgnored var restoreRetry: Duration = .seconds(3)
    @ObservationIgnored private var watching: Task<Void, Never>?

    /// The `claude` binary to run.
    @ObservationIgnored var claudePath: () -> String = { ClaudeLocator.resolve(configured: "") }
    /// The `codex` binary to run; nil — Codex is not installed.
    @ObservationIgnored var codexPath: () -> String? = { nil }
    /// The `agy` binary to run; nil — Antigravity is not installed.
    @ObservationIgnored var antigravityPath: () -> String? = { nil }
    /// Antigravity's folder: its conversations, their locks and settings.
    @ObservationIgnored var antigravityHome = AntigravityHome.live
    /// The tests' own answer to «is this conversation open elsewhere»; nil — `AntigravityHome.isOpen`.
    @ObservationIgnored var antigravityIsOpen: (@Sendable (String) -> Bool?)?
    /// Codex's own folder: its thread locks and its queue (`CodexQueue`).
    @ObservationIgnored var codexHome = CodexQueue.defaultHome
    /// The tests' own answer to «does this process have the thread open»; nil — `CodexQueue.holds`.
    @ObservationIgnored var codexHolds: ((Int32, String) -> Bool)?
    /// How often a queued message not read yet is looked at.
    @ObservationIgnored var queueWatchInterval: Duration = .seconds(3)
    /// Messages taken back from Codex's queue, by session: it closed before reading them.
    var withdrawn: [String: Set<String>] = [:]
    /// Queued messages that couldn't be taken back from a closed session, by session: each runs when it is opened again.
    var stuck: [String: Set<String>] = [:]
    static let queueDeleteAttempts = 4
    @ObservationIgnored var queueRetryInterval: Duration = .seconds(5)
    /// Which window shows a Codex thread, where Codex's background service holds it (`CodexDaemon`); the app gives the
    /// one `SessionStore` asks.
    @ObservationIgnored var codexWindows = CodexWindows()
    /// Messages for a Codex window that wait here until Codex is free, by session, in order (`CodexHeld`).
    var held: [String: [CodexHeld]] = [:]
    /// Those that never went, with the reason, until the person takes them away.
    var returned: [String: [CodexHeld]] = [:]
    @ObservationIgnored var heldPumps: [String: Task<Void, Never>] = [:]
    /// Who waits to hear whether a message went: the first of an idle session.
    @ObservationIgnored var heldAnswers: [UUID: CheckedContinuation<String?, Never>] = [:]
    /// How long the service's word about a window stands for the field and the phone's `inbox`.
    static let serviceWordLasts: TimeInterval = 60
    /// How long a message handed to an idle Codex is waited to leave its queue.
    static let settleLooks = 12
    @ObservationIgnored var settleInterval: Duration = .milliseconds(250)
    /// The mode read from a Codex session's file, by path (`codexAccess`).
    @ObservationIgnored var codexModes: [String: CodexAccess.Known] = [:]
    /// Where a Codex session's row goes (`HostedRow`).
    @ObservationIgnored var sessionsDirectory = SessionFiles.sessionsDirectory
    @ObservationIgnored var approvalsDirectory = ApprovalFiles.directory
    /// Where their list and their processes' stderr go (a test gives its own).
    @ObservationIgnored var directory = HostedSessions.logDirectory
    /// What went into which session from here, and for which device.
    @ObservationIgnored private(set) lazy var sent = SentMessages(url: directory.appending(path: "sent.json"))
    /// The sessions running here, kept so a quit or a crash of the app doesn't lose them: resumed at the next launch.
    private var listURL: URL { directory.appending(path: "sessions.json") }
    /// A crashed process is resumed in place, at most this many times in `restartWindow`.
    @ObservationIgnored var restartLimit = 3
    @ObservationIgnored var restartWindow: TimeInterval = 600
    @ObservationIgnored var restartDelay: Duration = .seconds(2)

    /// What `sessions.json` keeps of a session.
    struct Kept: Codable, Equatable, Sendable {
        let id: String
        let folder: String
        let project: String
        /// `codex` or `antigravity`; none — Claude Code (a list written before Codex).
        var agent: String?
        var model: String?
        var effort: String?
        var mode: String?
    }

    private struct Running {
        let process: Process
        let input: FileHandle
        let reader: Task<Void, Never>
        /// Claude's `request_id` → the approval card's id and the tool's input.
        var asked: [String: (approval: String, tool: String, input: Data)] = [:]
        var interrupts = 0
        /// A stop was asked and its answer has not ended yet: the row's `prompt_at` then (`HostedRow.answerStopped`).
        var stopped: String??
    }

    @ObservationIgnored private var running: [String: Running] = [:]

    private struct CodexRun {
        let connection: CodexConnection
        /// The answer in progress, once Codex named it.
        var turn: String?
        /// A message went in and its answer hasn't ended.
        var busy = false
        /// «Стоп» came before Codex named the answer: it is stopped once named.
        var stopAsked = false
        /// Messages sent while it answers: each goes in when the answer before it ends, as Claude's own queue.
        var queue: [String] = []
        /// The approval card's id → what Codex is told when it's answered.
        var asked: [String: CodexAsk] = [:]
        /// A file change's item → its files, for the card that may ask about it.
        var files: [String: [String]] = [:]
        /// «Стоп»: what waits in the line stays there until the person sends it.
        var stopped = false
        /// The plan this turn ends with.
        var plan: String?
        /// The person's own policy asks more than «on-request» does.
        var strict = false
        /// The effort each model works with when none is chosen.
        var efforts: [String: String] = [:]
        /// The pictures of the turn, as files Codex reads; gone when it ends.
        var pictures: [URL] = []
    }

    private enum CodexAsk {
        case approval(CodexAppServer.RequestID)
        case questions(CodexAppServer.RequestID, ids: [String])
    }

    @ObservationIgnored private var codex: [String: CodexRun] = [:]
    @ObservationIgnored var antigravity: [String: AntigravityRun] = [:]
    /// Ended on purpose («Завершить», the quit): not restarted.
    @ObservationIgnored var ending: Set<String> = []
    @ObservationIgnored private var restarts: [String: [Date]] = [:]
    /// The app is quitting: the list stays as `quit(keep:)` left it.
    @ObservationIgnored private(set) var quitting = false

    nonisolated static let logDirectory = SessionFiles.supportDirectory.appending(path: "hosted", directoryHint: .isDirectory)

    func isHosted(_ id: String) -> Bool { sessions[id] != nil }

    /// Runs here, or is being gone on with.
    func holds(_ id: String) -> Bool { sessions[id] != nil || resuming.contains(id) }

    /// `OpenSessions.isOpen` for one of this Mac's records, read away from the main actor.
    func isOpen(_ id: String, agent: AgentKind = .claudeCode) async -> Bool? {
        if agent == .antigravity {
            if let antigravityIsOpen { return antigravityIsOpen(id) }
            let home = antigravityHome
            return await Task.detached(priority: .userInitiated) { home.isOpen(id) }.value
        }
        let records = sessionsDirectory, registries = registryDirectories, isAlive = isProcessAlive
        return await Task.detached(priority: .userInitiated) {
            OpenSessions.isOpen(id, records: records, registries: registries, isAlive: isAlive)
        }.value
    }

    /// The only way to go on with a session: it starts here with the same id, and only when the session is known to be
    /// closed — a second process on an open session's file would write over it. One that runs here already takes the text.
    @discardableResult
    func resume(_ session: Session, text: String?) async throws -> String {
        let id = session.id
        if isHosted(id) { return try into(id, text) }
        // Another computer's session goes on there.
        guard session.machine == nil, [.claudeCode, .codex, .antigravity].contains(session.agent), !session.isInAntigravityApp else { throw Refusal.open }
        var isFolder: ObjCBool = false
        guard !session.cwd.isEmpty, FileManager.default.fileExists(atPath: session.cwd, isDirectory: &isFolder), isFolder.boolValue else {
            throw Refusal.gone
        }
        // Before the first await: a second request at the same time is refused.
        guard !resuming.contains(id) else { throw Refusal.open }
        resuming.insert(id)
        defer { resuming.remove(id) }
        guard !isRunElsewhere(id) else { throw Refusal.open }
        switch await isOpen(id, agent: session.agent) {
        case nil: throw Refusal.gone
        case true?: throw Refusal.open
        case false?: break
        }
        // What may have changed while it was read.
        guard !quitting else { throw ProcessError.launchFailed("claude", underlying: "AI Hub Bar is quitting") }
        if isHosted(id) { return try into(id, text) }
        guard !isRunElsewhere(id) else { throw Refusal.open }
        return try await start(session.agent, folder: session.cwd, project: session.displayProject, text: text, resume: id)
    }

    private func into(_ id: String, _ text: String?) throws -> String {
        if let text, !text.isEmpty, !send(id, text) { throw ProcessError.launchFailed("claude", underlying: "not taken") }
        return id
    }

    /// Starts a session in `folder`: a new one with its first message, or an existing one (`resume`) going on here in
    /// place. Returns the session's id. The caller makes sure no other process has that session open.
    @discardableResult
    func start(folder: String, project: String, text: String?, resume: String? = nil, as kept: Kept? = nil) throws -> String {
        let id = resume ?? UUID().uuidString.lowercased()
        guard running[id] == nil else { throw ProcessError.launchFailed("claude", underlying: "already running here") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath())
        process.arguments = HostedStream.arguments(session: id, resume: resume != nil, model: kept?.model, effort: kept?.effort, mode: kept?.mode)
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        var environment = ProcessRunner.environment()
        environment[HostedStream.environmentKey] = "1"
        if let resume, let config = OpenSessions.otherConfig(of: OpenSessions.record(resume, in: sessionsDirectory)) {
            environment["CLAUDE_CONFIG_DIR"] = config.path
        }
        process.environment = environment

        let stdin = Pipe(), stdout = Pipe()
        // A write after the process ended must fail, not raise SIGPIPE (also ignored app-wide).
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdin
        process.standardOutput = stdout
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let errorURL = directory.appending(path: "\(id).stderr.log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        process.standardError = (try? FileHandle(forWritingTo: errorURL)) ?? FileHandle.nullDevice

        let (lines, feed) = AsyncStream.makeStream(of: Data.self)
        let splitter = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                feed.finish()
            } else {
                for line in splitter.lines(chunk) { feed.yield(line) }
            }
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in self?.ended(id, status: status) }
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            feed.finish()
            throw ProcessError.launchFailed("claude", underlying: error.localizedDescription)
        }

        let reader = Task { @MainActor [weak self] in
            for await line in lines {
                self?.handle(id, HostedStream.event(Substring(String(decoding: line, as: UTF8.self))))
            }
        }
        running[id] = Running(process: process, input: stdin.fileHandleForWriting, reader: reader)
        sessions[id] = Info(id: id, folder: folder, project: project, answering: false,
                            model: kept?.model, effort: kept?.effort, mode: kept?.mode)
        // Lists what the field offers; no message, so it costs nothing.
        _ = write(HostedStream.control("aihubbar-list", "initialize"), to: stdin.fileHandleForWriting)
        _ = write(HostedStream.control("aihubbar-applied", "get_settings"), to: stdin.fileHandleForWriting)
        saveList()
        watchHolders()
        AppLog.info("Hosted session \(id) started in \(folder)\(resume == nil ? "" : " (resumed)")")
        ActionJournal.record(.sessionStarted, keys: [ActionJournal.sessionKey(id)], project: project,
                             detail: resume == nil ? "AI Hub Bar" : "AI Hub Bar, resumed")
        if let text, !text.isEmpty { _ = send(id, text) }
        return id
    }

    /// Types a message into the session; one sent while it answers waits in Claude's queue. False — not running here.
    /// `device` — the paired device that wrote it; a session started or resumed for one says so by the journal's origin.
    @discardableResult
    func send(_ id: String, _ text: String, fromDevice: Bool = false, device: String? = nil) -> Bool {
        guard isHosted(id) else { return false }
        var device = device
        switch ActionJournal.origin.place {
        case .phone where device == nil: device = ActionJournal.origin.name
        case .telegram where device == nil: device = "Telegram"
        default: break
        }
        sent.record(text, into: id, device: device)
        if antigravity[id] != nil { return sendAntigravity(id, text, fromDevice: fromDevice) }
        if var run = codex[id] {
            guard run.busy else { return startTurn(id, text) }
            run.queue.append(text)
            codex[id] = run
            return true
        }
        guard let session = running[id], write(HostedStream.userMessage(text), to: session.input) else { return false }
        sessions[id]?.answering = true
        return true
    }

    /// The person's own message from this Mac, with its pictures (encoded already). While the agent answers it waits in
    /// `queued`; a device's goes in as before (`send`).
    @discardableResult
    func say(_ id: String, _ message: HostedQueued) -> Bool {
        guard sessions[id]?.answering == true else { return deliver(id, message) }
        queued[id, default: []].append(message)
        return true
    }

    /// «Отправить сейчас»: the agent reads it after the step it is on.
    func sendNow(_ message: UUID, in id: String) {
        guard let entry = unqueue(message, in: id), !deliver(id, entry) else { return }
        queueFirst(entry, in: id)
    }

    private func queueFirst(_ entry: HostedQueued, in id: String) { queued[id, default: []].insert(entry, at: 0) }

    /// The next of the line, once an answer ended; false — nothing waits.
    @discardableResult
    func sendNext(in id: String) -> Bool {
        guard let next = queued[id]?.first else { return false }
        sendNow(next.id, in: id)
        return true
    }

    /// Taken out of the line: «Изменить» puts it back into the field, «Убрать» forgets it.
    @discardableResult
    func unqueue(_ message: UUID, in id: String) -> HostedQueued? {
        guard let index = queued[id]?.firstIndex(where: { $0.id == message }), let entry = queued[id]?.remove(at: index) else { return nil }
        if queued[id]?.isEmpty == true { queued[id] = nil }
        return entry
    }

    private func deliver(_ id: String, _ message: HostedQueued) -> Bool {
        if codex[id] != nil { return deliver(codex: id, message) }
        guard !message.pictures.isEmpty else { return send(id, message.text) }
        let pictures = message.pictures.compactMap { $0.encoded() }
        guard pictures.count == message.pictures.count else { return false }
        if antigravity[id] != nil {
            guard sendAntigravity(id, message.text, pictures: pictures, fromDevice: false) else { return false }
            sent.record(message.text, into: id, device: nil)
            return true
        }
        guard let session = running[id] else { return false }
        sent.record(message.text, into: id, device: nil)
        guard write(HostedStream.userMessage(message.text, pictures: pictures), to: session.input) else { return false }
        sessions[id]?.answering = true
        return true
    }

    /// What never went, once its session is over.
    func returnQueued(_ id: String) {
        for entry in queued.removeValue(forKey: id) ?? [] {
            returnUnsent(entry.text, to: id, fromDevice: false, reason: quitting ? .appQuit : .failed,
                         why: quitting ? nil : String(localized: "Не отправлено: сессия закрылась раньше."))
        }
    }

    enum FieldChoice: Equatable { case model(String), effort(String), mode(String) }

    /// Changes this session only: no settings file is written. False — not run here, or a mode AI Hub Bar doesn't turn on.
    @discardableResult
    func choose(_ choice: FieldChoice, in id: String) -> Bool {
        if case .mode(let mode) = choice, !HostedField.modes.contains(mode) { return false }
        if codex[id] != nil { return choose(codex: id, choice) }
        if antigravity[id] != nil { return choose(antigravity: id, choice) }
        guard let session = running[id] else { return false }
        fieldProblems[id] = nil
        switch choice {
        case .model(let model):
            guard write(HostedStream.control("aihubbar-model", "set_model", ["model": model]), to: session.input) else { return false }
            sessions[id]?.model = model
        case .effort(let effort):
            guard write(HostedStream.control("aihubbar-effort", "apply_flag_settings", ["settings": ["effortLevel": effort]]), to: session.input)
            else { return false }
            sessions[id]?.effort = effort
        case .mode(let mode):
            guard HostedField.modes.contains(mode),
                  write(HostedStream.control("aihubbar-mode", "set_permission_mode", ["mode": mode]), to: session.input) else { return false }
        }
        // What came of it, in Claude Code's own words: a model may not know the effort.
        _ = write(HostedStream.control("aihubbar-applied", "get_settings"), to: session.input)
        saveList()
        return true
    }

    private func field(_ id: String, _ change: HostedField.Change) {
        fields[id, default: HostedField()].apply(change)
        switch change {
        case .mode(let mode) where HostedField.modes.contains(mode) && sessions[id]?.mode != mode:
            sessions[id]?.mode = mode
            saveList()
        case let .refused(request, why) where request.hasPrefix("aihubbar-") && request != "aihubbar-list" && request != "aihubbar-applied":
            if request == "aihubbar-model" { sessions[id]?.model = nil }
            if request == "aihubbar-effort" { sessions[id]?.effort = nil }
            saveList()
            fieldProblems[id] = why
        default: break
        }
    }

    /// A piece of one of the agent's texts: another text starts the line afresh.
    func wrote(_ id: String, _ text: String, item: String) {
        if writes[id] != item {
            writes[id] = item
            (writing[id], unshown[id]) = (nil, nil)
        }
        wrote(id, text)
    }

    /// The session is over: nothing of its field stays.
    func forgetField(_ id: String) {
        (fields[id], fieldProblems[id], writing[id], unshown[id], writes[id]) = (nil, nil, nil, nil, nil)
        closePlan(id)
    }

    // MARK: A plan Codex or Antigravity ended its turn with

    static let goAhead = "The plan is approved. Implement it."

    /// The card Claude's plan has: approved, the work starts in the mode that asks; given back, what to change goes in as
    /// the next message. Nothing waits for the answer, so a message written meanwhile takes the card away.
    func offerPlan(_ id: String, _ text: String, pid: Int32) {
        guard let plan = HostedStream.readable(plan: text), let agent = sessions[id]?.agent else { return }
        closePlan(id)
        let approval = UUID().uuidString.lowercased()
        let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: ApprovalRequest.planTool,
                                      summary: HostedStream.planTitle(plan), created: Date.now.timeIntervalSince1970, pid: pid,
                                      agent: agent.rawValue, plan: plan)
        do {
            try ApprovalFiles.open(request, in: approvalsDirectory)
        } catch {
            AppLog.error("Hosted session \(id): plan not written: \(error.localizedDescription)")
            return
        }
        plans[id] = approval
        row(id, agent).apply(.waiting(tool: ApprovalRequest.planTool))
        watch(approval, asked: { [weak self] in self?.plans[id] == approval }) { [weak self] decision in
            guard let self else { return }
            closePlan(id)
            switch decision {
            case .approvePlan, .allow: goAhead(id, agent)
            case .returnPlan(let change): _ = send(id, change)
            case .deny, .answers, nil: break
            }
        }
    }

    func closePlan(_ id: String) {
        guard let approval = plans.removeValue(forKey: id) else { return }
        ApprovalFiles.close(approval, in: approvalsDirectory)
        if let info = sessions[id], !info.answering { row(id, info.agent).apply(.turnEnded(failed: false)) }
    }

    private func goAhead(_ id: String, _ agent: AgentKind) {
        guard fields[id]?.mode == "plan" else { _ = send(id, Self.goAhead); return }
        if agent == .antigravity {
            Task { @MainActor [weak self] in
                // Still planning, it would only plan again.
                guard let self, await set(antigravity: id, .mode("default")) else { return }
                _ = send(id, Self.goAhead)
            }
        } else if choose(.mode("default"), in: id) {
            _ = send(id, Self.goAhead)
        }
    }

    /// The text comes in pieces of a word: shown a few times a second.
    private func wrote(_ id: String, _ text: String) {
        let first = unshown[id] == nil
        unshown[id, default: ""] += text
        guard first else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, let text = unshown.removeValue(forKey: id), sessions[id] != nil else { return }
            writing[id, default: ""] += text
        }
    }

    /// Stops the answer in progress; the session stays and takes the next message.
    @discardableResult
    func interrupt(_ id: String) -> Bool {
        if antigravity[id] != nil { return interrupt(antigravity: id) }
        if var run = codex[id] {
            // «Стоп» stops what was queued too.
            run.queue.removeAll()
            run.stopped = run.busy
            codex[id] = run
            guard run.busy else { return false }
            guard let turn = run.turn else {
                codex[id]?.stopAsked = true
                return true
            }
            stop(codex: id, turn: turn)
            return true
        }
        guard var session = running[id] else { return false }
        session.interrupts += 1
        session.stopped = .some(row(id).promptStamp())
        running[id] = session
        return write(HostedStream.interrupt(requestID: "aihubbar-interrupt-\(session.interrupts)"), to: session.input)
    }

    /// Stops a subagent or a background command of a Claude session run here; its transcript says when it is over.
    @discardableResult func stop(work: String, in id: String) -> Bool {
        guard let session = running[id], sessions[id]?.agent == .claudeCode else { return false }
        return write(HostedStream.control("aihubbar-work-\(UUID().uuidString)", "stop_task", ["task_id": work]), to: session.input)
    }

    /// Ends the session's process: its conversation stays in its transcript, `claude --resume` opens it later.
    func end(_ id: String) {
        if let run = antigravity[id] {
            // Now, not when the process is gone: at a quit that may never be heard of.
            if quitting {
                returnWaiting(antigravity: id, reason: .appQuit)
            } else {
                returnWaiting(antigravity: id, why: String(localized: "Не отправлено: сессия закрылась раньше."))
            }
            returnQueued(id)
            ending.insert(id)
            row(id, .antigravity).apply(.ended)
            run.connection.close()
            return
        }
        if let run = codex[id] {
            ending.insert(id)
            returnQueued(id)
            row(id).apply(.ended)
            run.connection.close()
            return
        }
        guard let session = running[id] else { return }
        ending.insert(id)
        returnQueued(id)
        try? session.input.close()
        session.process.terminate()
    }

    func endAll() {
        for id in Array(running.keys) + Array(codex.keys) + Array(antigravity.keys) { end(id) }
    }

    /// The app quits: its sessions end; `keep` leaves them in the list, to be resumed at the next launch.
    func quit(keep: Bool) {
        if !keep {
            sessions.removeAll()
            saveList()
        }
        quitting = true
        endAll()
    }

    /// At launch: the sessions the app left running go on, each resumed in place; one whose folder is gone is dropped.
    func restore() {
        restoreHeld()
        let kept = (try? JSONDecoder().decode([Kept].self, from: Data(contentsOf: listURL))) ?? []
        var waiting = false
        for session in kept where sessions[session.id] == nil {
            guard FileManager.default.fileExists(atPath: session.folder) else { continue }
            // Someone went on with it meanwhile: it is theirs now. Or its old process is still ending (an update): asked again.
            let agent = session.agent.flatMap(AgentKind.init(rawValue:)) ?? .claudeCode
            let taken = agent == .antigravity ? antigravityOpen(session.id) == true
                : OpenSessions.isOpen(session.id, records: sessionsDirectory, registries: registryDirectories, isAlive: isProcessAlive) == true
            if isRunElsewhere(session.id) || taken {
                AppLog.info("Hosted session \(session.id) not resumed yet: open elsewhere")
                restoreLater(session.id)
                continue
            }
            if agent != .claudeCode {
                // Its conversation opens asynchronously: the list stays as it is until it did (or failed).
                waiting = true
                Task { @MainActor [weak self] in
                    do {
                        _ = try await self?.start(agent, folder: session.folder, project: session.project, text: nil, resume: session.id, as: session)
                    } catch {
                        AppLog.error("Hosted \(agent.rawValue) session \(session.id) not resumed: \(error.localizedDescription)")
                        self?.saveList()
                    }
                }
                continue
            }
            do {
                try start(folder: session.folder, project: session.project, text: nil, resume: session.id, as: session)
            } catch {
                AppLog.error("Hosted session \(session.id) not resumed: \(error.localizedDescription)")
            }
        }
        if !waiting { saveList() }
    }

    private func restoreLater(_ id: String) {
        guard let session = OpenSessions.record(id, in: sessionsDirectory) else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<5 {
                guard let delay = self?.restoreRetry else { return }
                try? await Task.sleep(for: delay)
                guard let self, !quitting, !holds(id) else { return }
                do {
                    try await resume(session, text: nil)
                    return
                } catch Refusal.open {
                    continue
                } catch {
                    AppLog.error("Hosted session \(id) not resumed: \(error.localizedDescription)")
                    return
                }
            }
        }
    }

    static func kept(_ info: Info) -> Kept {
        Kept(id: info.id, folder: info.folder, project: info.project, agent: info.agent == .claudeCode ? nil : info.agent.rawValue,
             model: info.model, effort: info.effort, mode: info.mode)
    }

    func saveList() {
        guard !quitting else { return }
        let kept = sessions.values.map(Self.kept).sorted { $0.id < $1.id }
        do {
            try FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(kept).write(to: listURL, options: .atomic)
        } catch {
            AppLog.error("Hosted sessions list not written: \(error.localizedDescription)")
        }
    }

    // MARK: - What Claude says

    private func handle(_ id: String, _ event: HostedStream.Event) {
        guard var session = running[id] else { return }
        switch event {
        case .permission(let asked):
            var questions: [ApprovalQuestion]?
            if asked.tool == HostedStream.questionTool {
                questions = HostedStream.questions(asked.input)
                guard questions != nil else {
                    _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input, message: HostedStream.questionRefusal),
                              to: session.input)
                    return
                }
            }
            let plan = asked.tool == ApprovalRequest.planTool ? HostedStream.plan(asked.input) : nil
            let approval = UUID().uuidString.lowercased()
            let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: asked.tool,
                                          summary: questions?.first?.question ?? plan.map(HostedStream.planTitle) ?? asked.summary, created: Date.now.timeIntervalSince1970,
                                          pid: session.process.processIdentifier, agent: "claude", questions: questions, plan: plan)
            do {
                try ApprovalFiles.open(request, in: approvalsDirectory)
            } catch {
                AppLog.error("Hosted session \(id): permission request not written: \(error.localizedDescription)")
                _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input), to: session.input)
                return
            }
            session.asked[asked.requestID] = (approval, asked.tool, asked.input)
            running[id] = session
            let requestID = asked.requestID
            watch(approval, asked: { [weak self] in self?.running[id]?.asked[requestID] != nil }) { [weak self] decision in
                self?.answer(id, requestID: requestID, decision: decision)
            }
        case .cancelled(let requestID):
            if let asked = session.asked.removeValue(forKey: requestID) {
                ApprovalFiles.close(asked.approval, in: approvalsDirectory)
                running[id] = session
            }
        case .turnEnded:
            sessions[id]?.answering = false
            if let prompt = session.stopped {
                session.stopped = nil
                running[id] = session
                // «Стоп» is about everything: what waits stays in its line until the person sends it.
                row(id).answerStopped(prompt: prompt)
            } else {
                sendNext(in: id)
            }
        case .field(let change): field(id, change)
        case .textBegan:
            unshown[id] = nil
            writing[id] = nil
        case .text(let text): wrote(id, text)
        case .other:
            break
        }
    }

    /// Waits for «Разрешить» / «Отклонить» or the answers on the card while it is still `asked`; past the card's time the
    /// agent is told no, so it doesn't wait for good.
    func watch(_ approval: String, asked: @escaping @MainActor () -> Bool,
                       then answer: @escaping @MainActor (ApprovalDecision?) -> Void) {
        let directory = approvalsDirectory
        Task { @MainActor in
            let deadline = Date.now.addingTimeInterval(Double(ApprovalFiles.waitSeconds))
            var decision: ApprovalDecision?
            while decision == nil, Date.now < deadline {
                guard asked() else { return }
                decision = ApprovalFiles.answer(approval, in: directory)
                if decision == nil { try? await Task.sleep(for: .milliseconds(400)) }
            }
            guard asked() else { return }
            answer(decision)
        }
    }

    private func answer(_ id: String, requestID: String, decision: ApprovalDecision?) {
        guard var session = running[id], let asked = session.asked.removeValue(forKey: requestID) else { return }
        running[id] = session
        ApprovalFiles.close(asked.approval, in: approvalsDirectory)
        _ = write(Self.reply(requestID, tool: asked.tool, input: asked.input, decision: decision), to: session.input)
    }

    /// What Claude is told: a permission allowed or denied; a question answered, declined, or (a plain «Разрешить»,
    /// answers that don't fit) turned down so the agent asks it in text.
    nonisolated static func reply(_ requestID: String, tool: String, input: Data, decision: ApprovalDecision?) -> Data {
        let question = tool == HostedStream.questionTool
        switch decision {
        case nil:
            return HostedStream.permission(requestID, allow: false, input: input, message: "No answer in AI Hub Bar in time")
        case .deny:
            return HostedStream.permission(requestID, allow: false, input: input, message: question ? HostedStream.questionDeclined : nil)
        case .allow:
            return question ? HostedStream.permission(requestID, allow: false, input: input, message: HostedStream.questionRefusal)
                : HostedStream.permission(requestID, allow: true, input: input)
        case .answers(let answers):
            guard question, let answered = HostedStream.answered(input, answers: answers) else {
                return HostedStream.permission(requestID, allow: false, input: input, message: HostedStream.questionRefusal)
            }
            return HostedStream.permission(requestID, allow: true, input: answered)
        case .approvePlan:
            return HostedStream.permission(requestID, allow: tool == ApprovalRequest.planTool, input: input)
        case .returnPlan(let change):
            return HostedStream.permission(requestID, allow: false, input: input, message: HostedStream.planReturned + change)
        }
    }

    private func openElsewhereNow(_ id: String) async -> Bool {
        if isRunElsewhere(id) { return true }
        guard await isOpen(id) == true else { return false }
        AppLog.info("Hosted session \(id) not resumed: open elsewhere")
        return true
    }

    // MARK: - Letting go of a session opened elsewhere

    func watchHolders() {
        guard watching == nil else { return }
        watching = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.letGoInterval else { return }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.letGoOfOpened()
            }
        }
    }

    /// A Claude Code session running here that another process has opened (Terminal, the Claude app, a background run)
    /// is let go at once, even mid-answer: two processes never share its file for longer than `letGoInterval`.
    func letGoOfOpened() async {
        for id in Array(antigravity.keys) where !ending.contains(id) {
            guard await isOpen(id, agent: .antigravity) == true, antigravity[id] != nil, !ending.contains(id) else { continue }
            letGoOfAntigravity(id)
        }
        let ours = running.mapValues(\.process.processIdentifier)
        guard !ours.isEmpty else { return }
        let records = sessionsDirectory, override = registryDirectories, isAlive = isProcessAlive
        let taken = await Task.detached(priority: .utility) {
            ours.filter { id, pid in
                let registries = override ?? OpenSessions.registries(for: OpenSessions.record(id, in: records))
                return OpenSessions.holders(of: id, in: registries, isAlive: isAlive).contains { !OpenSessions.isDescendant($0, of: pid) }
            }
        }.value
        for (id, pid) in taken where running[id]?.process.processIdentifier == pid && !ending.contains(id) {
            let project = sessions[id]?.project ?? "?"
            end(id)
            AppLog.action("Session \(id) is open elsewhere: let go", says: String(localized: "Сессия «\(project)» открыта в другом месте: AI Hub Bar отпустил её"))
        }
    }

    func stopWatchingHoldersIfNone() {
        guard running.isEmpty, antigravity.isEmpty else { return }
        watching?.cancel()
        watching = nil
    }

    private func ended(_ id: String, status: Int32) {
        guard let session = running.removeValue(forKey: id) else { return }
        stopWatchingHoldersIfNone()
        session.reader.cancel()
        for asked in session.asked.values { ApprovalFiles.close(asked.approval, in: approvalsDirectory) }
        let wanted = ending.remove(id) != nil
        let info = sessions.removeValue(forKey: id)
        forgetField(id)
        AppLog.info("Hosted session \(id) ended (status \(status))")
        // A process that died by itself goes on, in place (the spec's «Sessions in AI Hub Bar survive the app»).
        if !wanted, !quitting, status != 0, let info, restartAllowed(id) {
            AppLog.info("Hosted session \(id): resumed after it stopped")
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: restartDelay)
                guard !quitting, running[id] == nil else { return }
                guard await !openElsewhereNow(id), !quitting, running[id] == nil else {
                    returnQueued(id)
                    saveList()
                    return
                }
                do {
                    try start(folder: info.folder, project: info.project, text: nil, resume: id, as: Self.kept(info))
                } catch {
                    returnQueued(id)
                    AppLog.error("Hosted session \(id) not resumed: \(error.localizedDescription)")
                    saveList()
                }
            }
            return
        }
        returnQueued(id)
        saveList()
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: info?.project, detail: "AI Hub Bar")
    }

    // MARK: - Codex (`codex app-server`, CodexAppServer)

    /// Starts a Codex session in `folder`: a new thread with its first message, or an existing one (`resume`, a thread id)
    /// going on here. Returns the thread's id, which is the session's. The caller makes sure no other process has it open.
    @discardableResult
    func startCodex(folder: String, project: String, text: String?, resume: String? = nil, as kept: Kept? = nil) async throws -> String {
        if let resume, sessions[resume] != nil { throw ProcessError.launchFailed("codex", underlying: "already running here") }
        guard let executable = codexPath() else {
            throw ProcessError.launchFailed("codex", underlying: String(localized: "Codex не найден"))
        }
        var environment = ProcessRunner.environment()
        environment[HostedStream.environmentKey] = "1"
        let connection = try CodexConnection(executable: executable, folder: folder, environment: environment,
                                             errorURL: directory.appending(path: "codex-\(resume ?? UUID().uuidString.lowercased()).stderr.log"))
        let thread: CodexAppServer.Thread, settings: CodexAppServer.Settings?
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            _ = try await connection.call { CodexAppServer.initialize($0, version: version, experimental: true) }
            connection.send(CodexAppServer.notification("initialized"))
            let result = try await connection.call { id in
                resume.map { CodexAppServer.threadResume(id, thread: $0, folder: folder) } ?? CodexAppServer.threadStart(id, folder: folder)
            }
            guard let named = CodexAppServer.thread(result) else { throw CodexConnection.Failure(message: "Codex named no thread") }
            guard sessions[named.id] == nil, !quitting else { throw ProcessError.launchFailed("codex", underlying: "already running here") }
            thread = named
            settings = CodexAppServer.settings(result)
        } catch {
            connection.close()
            throw error
        }
        let id = thread.id
        connection.onEvent = { [weak self] event in self?.handle(codex: id, event) }
        connection.onExit = { [weak self] status in self?.ended(codex: id, status: status) }
        codex[id] = CodexRun(connection: connection, strict: settings?.strict ?? false)
        sessions[id] = Info(id: id, folder: folder, project: project, answering: false, agent: .codex,
                            model: kept?.model, effort: kept?.effort, mode: kept?.mode)
        // What was chosen here goes with the next message.
        fields[id] = HostedField(model: kept?.model ?? settings?.model, effort: kept?.effort ?? settings?.effort,
                                 mode: kept?.mode ?? settings?.mode, sign: "$")
        listField(codex: id, connection, folder: folder)
        row(id).apply(.started(folder: folder, project: project, transcript: thread.path, pid: connection.process.processIdentifier))
        saveList()
        AppLog.info("Hosted Codex session \(id) started in \(folder)\(resume == nil ? "" : " (resumed)")")
        ActionJournal.record(.sessionStarted, keys: [ActionJournal.sessionKey(id)], project: project,
                             detail: resume == nil ? "AI Hub Bar, Codex" : "AI Hub Bar, Codex, resumed")
        if let text, !text.isEmpty { _ = send(id, text) }
        return id
    }

    /// Starts a session of any of the three; Claude's id is there at once, the others' when their conversation opened.
    @discardableResult
    func start(_ agent: AgentKind, folder: String, project: String, text: String?, resume: String? = nil, as kept: Kept? = nil) async throws -> String {
        switch agent {
        case .codex: try await startCodex(folder: folder, project: project, text: text, resume: resume, as: kept)
        case .antigravity: try await startAntigravity(folder: folder, project: project, text: text, resume: resume, as: kept)
        default: try start(folder: folder, project: project, text: text, resume: resume, as: kept)
        }
    }

    /// What its field offers: the models, and the skills as commands.
    private func listField(codex id: String, _ connection: CodexConnection, folder: String) {
        Task { @MainActor [weak self] in
            guard let result = try? await connection.call(CodexAppServer.modelList) else { return }
            let (models, defaults) = CodexAppServer.models(result)
            guard let self, codex[id] != nil else { return }
            codex[id]?.efforts = defaults
            fields[id]?.models = models
            if let model = fields[id]?.model, fields[id]?.effort == nil { fields[id]?.effort = defaults[model] }
        }
        Task { @MainActor [weak self] in
            guard let result = try? await connection.call({ CodexAppServer.skillsList($0, folder: folder) }) else { return }
            self?.fields[id]?.commands = CodexAppServer.skills(result)
        }
    }

    /// Goes with the next message (`turn/start`) and stays for the thread.
    private func choose(codex id: String, _ choice: FieldChoice) -> Bool {
        guard var field = fields[id] else { return false }
        switch choice {
        case .model(let model):
            field.model = model
            // Not every model knows the effort.
            if let efforts = field.current?.efforts, !efforts.contains(field.effort ?? "") {
                field.effort = codex[id]?.efforts[model] ?? efforts.first
                sessions[id]?.effort = nil
            }
            sessions[id]?.model = model
        case .effort(let effort):
            field.effort = effort
            sessions[id]?.effort = effort
        case .mode(let mode):
            field.mode = mode
            sessions[id]?.mode = mode
        }
        fieldProblems[id] = nil
        fields[id] = field
        saveList()
        return true
    }

    private func codexSettings(_ id: String) -> [String: Any] {
        guard let info = sessions[id], info.model != nil || info.effort != nil || info.mode != nil else { return [:] }
        return CodexAppServer.settings(model: info.model ?? fields[id]?.model, effort: info.effort ?? fields[id]?.effort, mode: info.mode,
                                       strict: codex[id]?.strict ?? false)
    }

    /// The person's own message: a new turn, or into the one in progress («Отправить сейчас»).
    private func deliver(codex id: String, _ message: HostedQueued) -> Bool {
        guard let run = codex[id] else { return false }
        if run.busy, run.turn == nil { return false }
        var pictures: [URL] = []
        for picture in message.pictures {
            guard let encoded = picture.encoded() else { return false }
            let url = directory.appending(path: "pictures/\(UUID().uuidString.lowercased()).\(encoded.type.split(separator: "/").last ?? "png")")
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoded.data.write(to: url, options: .atomic)
            } catch {
                AppLog.error("Hosted Codex session \(id): picture not written: \(error.localizedDescription)")
                return false
            }
            pictures.append(url)
        }
        sent.record(message.text, into: id, device: nil)
        codex[id]?.pictures += pictures
        guard run.busy, let turn = run.turn else { return startTurn(id, message.text, pictures: pictures) }
        row(id).apply(.prompt(message.text))
        let connection = run.connection, text = message.text
        Task { @MainActor [weak self] in
            do {
                _ = try await connection.call { CodexAppServer.turnSteer($0, thread: id, turn: turn, text: text, pictures: pictures) }
            } catch {
                // The turn ended just before: it goes as the next one.
                guard let self, let run = codex[id] else { return }
                queueFirst(message, in: id)
                if !run.busy { sendNext(in: id) }
            }
        }
        return true
    }

    func row(_ id: String, _ agent: AgentKind = .codex) -> HostedRow { HostedRow(directory: sessionsDirectory, id: id, agent: agent) }

    private func stop(codex id: String, turn: String) {
        guard let connection = codex[id]?.connection else { return }
        codex[id]?.stopAsked = false
        Task { _ = try? await connection.call { CodexAppServer.turnInterrupt($0, thread: id, turn: turn) } }
    }

    /// Codex named the answer in progress (the `turn/start` result or `turn/started`).
    private func named(codex id: String, turn: String) {
        guard codex[id]?.busy == true, codex[id]?.turn == nil else { return }
        codex[id]?.turn = turn
        if codex[id]?.stopAsked == true { stop(codex: id, turn: turn) }
    }

    private func startTurn(_ id: String, _ text: String, pictures: [URL] = []) -> Bool {
        guard var run = codex[id] else { return false }
        run.busy = true
        run.stopped = false
        run.plan = nil
        run.turn = nil
        run.stopAsked = false
        codex[id] = run
        sessions[id]?.answering = true
        closePlan(id)
        row(id).apply(.prompt(text))
        let connection = run.connection
        Task { @MainActor [weak self] in
            do {
                let settings = self?.codexSettings(id) ?? [:]
                let result = try await connection.call { CodexAppServer.turnStart($0, thread: id, text: text, pictures: pictures, settings: settings) }
                if let turn = CodexAppServer.turn(result) { self?.named(codex: id, turn: turn) }
            } catch {
                AppLog.error("Hosted Codex session \(id): message not taken: \(error.localizedDescription)")
                if self?.codex[id] != nil { self?.fieldProblems[id] = String(error.localizedDescription.prefix(300)) }
                self?.turnEnded(codex: id, failed: true)
            }
        }
        return true
    }

    private func handle(codex id: String, _ event: CodexAppServer.Event) {
        guard var run = codex[id] else { return }
        switch event {
        case .approval(let asked):
            let files = run.files[asked.item].map(CodexAppServer.filesSummary) ?? ""
            let summary = asked.tool == CodexAppServer.patchTool && !files.isEmpty ? files : asked.summary
            open(codex: id, tool: asked.tool, summary: summary, questions: nil, ask: .approval(asked.id), into: &run)
        case .questions(let asked):
            guard let shown = asked.shown else {
                AppLog.info("Hosted Codex session \(id): a question that doesn't fit a card, sent back unanswered")
                run.connection.send(CodexAppServer.answers(asked.id, ids: asked.ids, nil))
                return
            }
            open(codex: id, tool: CodexAppServer.questionTool, summary: shown.first?.question ?? "", questions: shown,
                 ask: .questions(asked.id, ids: asked.ids), into: &run)
        case let .unsupported(requestID, method):
            AppLog.info("Hosted Codex session \(id): \(method) not answered here")
            run.connection.send(CodexAppServer.error(requestID, message: "AI Hub Bar doesn't answer \(method)"))
        case .turnStarted(let turn):
            named(codex: id, turn: turn)
        case .turnEnded(_, let failed):
            turnEnded(codex: id, failed: failed)
        case let .action(tool, target):
            row(id).apply(.action(tool: tool, target: target))
        case let .files(item, paths):
            run.files[item] = paths
            codex[id] = run
        case .settings(let settings):
            codex[id]?.strict = settings.strict
            if let model = settings.model { fields[id]?.model = model }
            if let effort = settings.effort ?? settings.model.flatMap({ run.efforts[$0] }) { fields[id]?.effort = effort }
            // One chosen here since goes with the next message.
            if sessions[id]?.mode == nil { fields[id]?.mode = settings.mode }
        case let .text(item, text):
            wrote(id, text, item: item)
        case .plan(let text):
            codex[id]?.plan = text
        case .response, .other:
            break
        }
    }

    /// An approval or a question as the hook's card; answered, it goes back to Codex.
    private func open(codex id: String, tool: String, summary: String, questions: [ApprovalQuestion]?, ask: CodexAsk,
                      into run: inout CodexRun) {
        let approval = UUID().uuidString.lowercased()
        let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: tool, summary: summary,
                                      created: Date.now.timeIntervalSince1970, pid: run.connection.process.processIdentifier,
                                      agent: AgentKind.codex.rawValue, questions: questions)
        do {
            try ApprovalFiles.open(request, in: approvalsDirectory)
        } catch {
            AppLog.error("Hosted Codex session \(id): request not written: \(error.localizedDescription)")
            run.connection.send(Self.reply(ask, decision: nil))
            return
        }
        run.asked[approval] = ask
        codex[id] = run
        row(id).apply(.waiting(tool: tool))
        watch(approval, asked: { [weak self] in self?.codex[id]?.asked[approval] != nil }) { [weak self] decision in
            guard let self, var run = codex[id], let ask = run.asked.removeValue(forKey: approval) else { return }
            codex[id] = run
            ApprovalFiles.close(approval, in: approvalsDirectory)
            run.connection.send(Self.reply(ask, decision: decision))
            if run.asked.isEmpty, run.busy { row(id).apply(.waiting(tool: nil)) }
        }
    }

    /// What Codex is told: a permission allowed or declined; a question's answers, or none when declined.
    private static func reply(_ ask: CodexAsk, decision: ApprovalDecision?) -> Data {
        switch ask {
        case .approval(let id): CodexAppServer.decision(id, decision)
        case let .questions(id, ids): CodexAppServer.answers(id, ids: ids, decision)
        }
    }

    private func turnEnded(codex id: String, failed: Bool) {
        guard var run = codex[id] else { return }
        // Whatever it still asked belonged to the answer that ended.
        for approval in run.asked.keys { ApprovalFiles.close(approval, in: approvalsDirectory) }
        run.asked.removeAll()
        run.files.removeAll()
        run.busy = false
        run.turn = nil
        run.stopAsked = false
        for picture in run.pictures { try? FileManager.default.removeItem(at: picture) }
        run.pictures = []
        let plan = run.plan
        run.plan = nil
        if run.queue.isEmpty {
            codex[id] = run
            sessions[id]?.answering = false
            row(id).apply(.turnEnded(failed: failed))
            // After a stop or a failure what waits stays in its line until the person sends it.
            guard !run.stopped, !failed else { return }
            if !sendNext(in: id), let plan { offerPlan(id, plan, pid: run.connection.process.processIdentifier) }
        } else {
            let next = run.queue.removeFirst()
            codex[id] = run
            _ = startTurn(id, next)
        }
    }

    private func ended(codex id: String, status: Int32) {
        guard let run = codex.removeValue(forKey: id) else { return }
        for approval in run.asked.keys { ApprovalFiles.close(approval, in: approvalsDirectory) }
        for picture in run.pictures { try? FileManager.default.removeItem(at: picture) }
        let wanted = ending.remove(id) != nil
        let info = sessions.removeValue(forKey: id)
        forgetField(id)
        AppLog.info("Hosted Codex session \(id) ended (status \(status))")
        if !wanted, !quitting, let info, restartAllowed(id) {
            AppLog.info("Hosted Codex session \(id): resumed after it stopped")
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: restartDelay)
                guard !quitting, sessions[id] == nil else { return }
                guard await !openElsewhereNow(id), !quitting, sessions[id] == nil else {
                    returnQueued(id)
                    row(id).apply(.ended)
                    saveList()
                    return
                }
                do {
                    try await startCodex(folder: info.folder, project: info.project, text: nil, resume: id, as: Self.kept(info))
                } catch {
                    returnQueued(id)
                    AppLog.error("Hosted Codex session \(id) not resumed: \(error.localizedDescription)")
                    row(id).apply(.ended)
                    saveList()
                }
            }
            return
        }
        returnQueued(id)
        if !quitting { row(id).apply(.ended) }
        saveList()
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: info?.project, detail: "AI Hub Bar, Codex")
    }

    func restartAllowed(_ id: String) -> Bool {
        let now = Date.now
        let recent = (restarts[id] ?? []).filter { now.timeIntervalSince($0) < restartWindow }
        guard recent.count < restartLimit else { return false }
        restarts[id] = recent + [now]
        return true
    }

    private func write(_ data: Data, to handle: FileHandle) -> Bool {
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            AppLog.error("Hosted session: write failed: \(error.localizedDescription)")
            return false
        }
    }
}

/// Splits a pipe's chunks into lines; the end of a line that has not come yet is kept for the next chunk.
final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var carry = Data()

    func lines(_ chunk: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        carry.append(chunk)
        var out: [Data] = []
        while let end = carry.firstIndex(of: 0x0A) {
            let line = carry[carry.startIndex..<end]
            if !line.isEmpty { out.append(Data(line)) }
            carry.removeSubrange(carry.startIndex...end)
        }
        return out
    }
}

/// The quit while sessions AI Hub Bar runs are going (SPEC-remote-sessions stage 2): asked when the person quits — ⌘Q,
/// the menu; an update or a logout is not asked and keeps them for the next launch.
@MainActor
enum HostedQuit {
    static func ask(_ hosted: HostedSessions) -> NSApplication.TerminateReply {
        guard !hosted.sessions.isEmpty, !hosted.quitting else { return .terminateNow }
        let byPerson: Set<NSEvent.EventType> = [.keyDown, .leftMouseDown, .leftMouseUp]
        guard let event = NSApp.currentEvent, byPerson.contains(event.type) else {
            hosted.quit(keep: true)
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Сессии в AI Hub Bar: \(hosted.sessions.count)")
        alert.informativeText = String(localized: "Без AI Hub Bar они не идут. Продолжить их при следующем запуске или завершить? Ответ, который идёт сейчас, прервётся.")
        alert.addButton(withTitle: String(localized: "Продолжить при запуске"))
        alert.addButton(withTitle: String(localized: "Завершить"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: hosted.quit(keep: true)
        case .alertSecondButtonReturn: hosted.quit(keep: false)
        default: return .terminateCancel
        }
        return .terminateNow
    }
}
