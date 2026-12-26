import Foundation

/// Antigravity sessions AI Hub Bar runs itself, through `agy acp` (`AntigravityACP`;
/// docs/specs/SPEC-session-window.md, «Antigravity»). Its row AI Hub Bar writes, as Codex's; its conversation is read
/// from agy's own transcript. agy refuses nobody a conversation another process has open, so AI Hub Bar looks before it
/// goes on, before each message and every few seconds (`AntigravityHome.isOpen`).
extension HostedSessions {
    struct AntigravityRun {
        let connection: AgentConnection<AntigravityACP.Event>
        /// Requests of `session/prompt` not answered yet. One sent during a turn gets the earlier one answered at once,
        /// so the turn is over only when none is left.
        var turns = 0
        /// The approval card's id → what agy is told when it's answered.
        var asked: [String: AntigravityAsk] = [:]
        /// Messages written while a card waits: agy takes none meanwhile.
        var waiting: [(text: String, fromDevice: Bool)] = []
        /// «Стоп» presses, to tell a message refused before one from a message it took back.
        var stops = 0
    }

    enum AntigravityAsk {
        case permission(AntigravityACP.Permission)
        case form(AntigravityACP.Form)

        func reply(_ decision: ApprovalDecision?) -> Data {
            switch self {
            case .permission(let asked): AntigravityACP.decision(asked, decision)
            case .form(let form): AntigravityACP.answers(form, decision)
            }
        }

        /// What a stopped turn is told: nothing is allowed.
        var cancelled: Data {
            switch self {
            case .permission(let asked): AntigravityACP.cancelled(asked.id)
            case .form(let form): AntigravityACP.answers(form, nil)
            }
        }
    }

    // MARK: Whose it is

    /// Whether another process has the conversation open; nil — it can't be told, so it is not touched.
    func antigravityOpen(_ id: String) -> Bool? {
        if let antigravityIsOpen { return antigravityIsOpen(id) }
        return antigravityHome.isOpen(id)
    }

    /// May agy act without asking in this conversation (`AntigravityAccess`).
    func antigravityAccess(_ id: String?, folder: String) -> AntigravityAccess {
        AntigravityAccess.read(home: antigravityHome, conversation: id, folder: folder)
    }

    /// Whether a paired device may write into a session run here: any, but Antigravity's only while it asks before it
    /// runs a command or writes a file.
    func takesMessageFromDevice(hosted id: String) -> Bool {
        guard let info = sessions[id] else { return false }
        return info.agent != .antigravity || antigravityAccess(id, folder: info.folder) == .limited
    }

    /// Opened somewhere else: agy would let both write, so AI Hub Bar's process goes.
    func letGoOfAntigravity(_ id: String) {
        let project = sessions[id]?.project ?? "?"
        returnWaiting(antigravity: id, why: String(localized: "Не отправлено: эту сессию открыли в другом месте."))
        end(id)
        AppLog.action("Session \(id) is open elsewhere: let go", says: String(localized: "Сессия «\(project)» открыта в другом месте: AI Hub Bar отпустил её"))
    }

    /// Before the conversation is opened in Terminal: AI Hub Bar's process ends first.
    func leaveToTerminal(_ id: String) async {
        guard antigravity[id] != nil else { return }
        end(id)
        for _ in 0..<60 where sessions[id] != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // MARK: Starting

    /// Starts an Antigravity session in `folder`: a new conversation with its first message, or a closed one (`resume`,
    /// its id) going on here. Returns the conversation's id, which is the session's. The caller makes sure no other
    /// process has it open; it is looked at once more when agy has loaded it.
    @discardableResult
    func startAntigravity(folder: String, project: String, text: String?, resume: String? = nil) async throws -> String {
        if let resume, sessions[resume] != nil { throw ProcessError.launchFailed("agy", underlying: "already running here") }
        guard let executable = antigravityPath() else {
            throw ProcessError.launchFailed("agy", underlying: String(localized: "Antigravity не найден"))
        }
        var environment = ProcessRunner.environment()
        environment[HostedStream.environmentKey] = "1"
        for key in AntigravityACP.removedEnvironment { environment[key] = nil }
        // Read before agy goes on with it: the model it was last answered by, set back below.
        let model = resume.flatMap { antigravityHome.lastModel($0) }
        let connection = try AgentConnection<AntigravityACP.Event>(
            .antigravity, executable: executable, folder: folder, environment: environment,
            errorURL: directory.appending(path: "agy-\(resume ?? UUID().uuidString.lowercased()).stderr.log"))
        let id: String
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            _ = try await connection.call { AntigravityACP.initialize($0, version: version) }
            if let resume {
                _ = try await connection.call { AntigravityACP.loadSession($0, session: resume, folder: folder) }
                id = resume
            } else {
                let result = try await connection.call { AntigravityACP.newSession($0, folder: folder) }
                guard let named = AntigravityACP.session(result) else { throw AgentFailure(message: "Antigravity named no conversation") }
                id = named
            }
            // Ask before commands and edits, whatever the conversation had: a session without that is not run.
            _ = try await connection.call { AntigravityACP.setMode($0, session: id) }
            if let model {
                do {
                    _ = try await connection.call { AntigravityACP.setModel($0, session: id, model: model) }
                } catch {
                    AppLog.info("Hosted Antigravity session \(id): its model is not offered any more, the default stays")
                }
            }
            guard sessions[id] == nil, !quitting else { throw ProcessError.launchFailed("agy", underlying: "already running here") }
            if resume != nil, antigravityOpen(id) != false { throw Refusal.open }
        } catch let failure as AgentFailure where failure.code == AntigravityACP.authRequired {
            connection.close()
            throw Refusal.signedOut
        } catch {
            connection.close()
            throw error
        }
        connection.onEvent = { [weak self] event in self?.handle(antigravity: id, event) }
        connection.onExit = { [weak self] status in self?.ended(antigravity: id, status: status) }
        antigravity[id] = AntigravityRun(connection: connection)
        sessions[id] = Info(id: id, folder: folder, project: project, answering: false, agent: .antigravity)
        row(id, .antigravity).apply(.started(folder: folder, project: project, transcript: antigravityHome.transcript(id).path,
                                             pid: connection.process.processIdentifier))
        saveList()
        watchHolders()
        AppLog.info("Hosted Antigravity session \(id) started in \(folder)\(resume == nil ? "" : " (resumed)")")
        ActionJournal.record(.sessionStarted, keys: [ActionJournal.sessionKey(id)], project: project,
                             detail: resume == nil ? "AI Hub Bar, Antigravity" : "AI Hub Bar, Antigravity, resumed")
        if let text, !text.isEmpty { _ = send(id, text) }
        return id
    }

    // MARK: Messages

    /// False — not running here, or the conversation is open elsewhere (then it is let go).
    func sendAntigravity(_ id: String, _ text: String, fromDevice: Bool) -> Bool {
        guard var run = antigravity[id] else { return false }
        let open = antigravityOpen(id)
        guard open == false else {
            if open == true { letGoOfAntigravity(id) }
            return false
        }
        if !run.asked.isEmpty {
            run.waiting.append((text, fromDevice))
            antigravity[id] = run
            return true
        }
        prompt(antigravity: id, text, fromDevice: fromDevice)
        return true
    }

    /// What waits for a card is given back to the person: it will not go.
    func returnWaiting(antigravity id: String, reason: CodexHeld.Reason = .failed, why: String? = nil) {
        guard let waiting = antigravity[id]?.waiting, !waiting.isEmpty else { return }
        antigravity[id]?.waiting.removeAll()
        for message in waiting { returnUnsent(message.text, to: id, fromDevice: message.fromDevice, reason: reason, why: why) }
    }

    private func prompt(antigravity id: String, _ text: String, fromDevice: Bool) {
        guard var run = antigravity[id] else { return }
        run.turns += 1
        antigravity[id] = run
        sessions[id]?.answering = true
        row(id, .antigravity).apply(.prompt(text))
        let connection = run.connection, stops = run.stops
        Task { @MainActor [weak self] in
            do {
                _ = try await connection.call(timeout: nil) { AntigravityACP.prompt($0, session: id, text: text) }
                self?.answered(antigravity: id, failed: false)
            } catch let failure as AgentFailure where failure.code == AntigravityACP.notTaken
                && self?.antigravity[id]?.stops == stops && self?.antigravity[id]?.asked.isEmpty == false {
                // agy asked something just before the message got to it: it goes after the answer.
                self?.antigravity[id]?.turns -= 1
                self?.antigravity[id]?.waiting.insert((text, fromDevice), at: 0)
            } catch {
                AppLog.error("Hosted Antigravity session \(id): prompt failed: \(error.localizedDescription)")
                // agy refused it, or it never got there. A process that stopped mid-answer had already taken it.
                if let failure = error as? AgentFailure, failure.code != nil || failure.unsent {
                    self?.returnUnsent(text, to: id, fromDevice: fromDevice,
                                       why: String(localized: "Не отправлено: Antigravity не принял сообщение."))
                }
                guard self?.antigravity[id] != nil else { return }
                self?.answered(antigravity: id, failed: true)
            }
        }
    }

    /// One request of a turn is answered; with none left the turn is over.
    private func answered(antigravity id: String, failed: Bool) {
        guard var run = antigravity[id], run.turns > 0 else { return }
        run.turns -= 1
        antigravity[id] = run
        guard run.turns == 0 else { return }
        // Whatever it still asked belonged to the turn that ended.
        for approval in run.asked.keys { ApprovalFiles.close(approval, in: approvalsDirectory) }
        antigravity[id]?.asked.removeAll()
        sessions[id]?.answering = false
        row(id, .antigravity).apply(.turnEnded(failed: failed))
        sendWaiting(antigravity: id)
    }

    private func sendWaiting(antigravity id: String) {
        guard let waiting = antigravity[id]?.waiting, !waiting.isEmpty else { return }
        antigravity[id]?.waiting.removeAll()
        for (index, message) in waiting.enumerated() {
            // A setting may have changed while it waited.
            if message.fromDevice, !takesMessageFromDevice(hosted: id) {
                AppLog.info("Hosted Antigravity session \(id): a device's message is not sent, agy may run without asking now")
                returnUnsent(message.text, to: id, fromDevice: true, why: String(localized: "Не отправлено: Antigravity теперь может действовать без вопросов, писать с устройства нельзя."))
                continue
            }
            let open = antigravityOpen(id)
            guard open == false else {
                // This one and those behind it go back.
                antigravity[id]?.waiting = Array(waiting[index...])
                if open == true { return letGoOfAntigravity(id) }
                return returnWaiting(antigravity: id, why: String(localized: "Не отправлено: Antigravity не принял сообщение."))
            }
            prompt(antigravity: id, message.text, fromDevice: message.fromDevice)
        }
    }

    func interrupt(antigravity id: String) -> Bool {
        guard var run = antigravity[id] else { return false }
        // «Стоп» stops what waited too.
        run.waiting.removeAll()
        run.stops += 1
        for (approval, ask) in run.asked {
            ApprovalFiles.close(approval, in: approvalsDirectory)
            run.connection.send(ask.cancelled)
        }
        run.asked.removeAll()
        antigravity[id] = run
        guard run.turns > 0 else { return false }
        return run.connection.send(AntigravityACP.cancel(session: id))
    }

    // MARK: What agy says

    private func handle(antigravity id: String, _ event: AntigravityACP.Event) {
        guard let run = antigravity[id] else { return }
        switch event {
        case .permission(let asked):
            open(antigravity: id, tool: asked.tool, summary: asked.summary, questions: nil, ask: .permission(asked))
        case .form(let form):
            guard let shown = form.shown else {
                AppLog.info("Hosted Antigravity session \(id): a question that doesn't fit a card, sent back unanswered")
                run.connection.send(AntigravityACP.answers(form, nil))
                return
            }
            open(antigravity: id, tool: "ask_question", summary: shown.first?.question ?? "", questions: shown, ask: .form(form))
        case let .unsupported(requestID, method):
            AppLog.info("Hosted Antigravity session \(id): \(method) not answered here")
            run.connection.send(CodexAppServer.error(requestID, message: "AI Hub Bar doesn't answer \(method)"))
        case let .action(tool, target):
            if run.turns > 0, run.asked.isEmpty { row(id, .antigravity).apply(.action(tool: tool, target: target)) }
        case .response, .other:
            break
        }
    }

    private func open(antigravity id: String, tool: String, summary: String, questions: [ApprovalQuestion]?, ask: AntigravityAsk) {
        guard var run = antigravity[id] else { return }
        let approval = UUID().uuidString.lowercased()
        let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: tool, summary: summary,
                                      created: Date.now.timeIntervalSince1970, pid: run.connection.process.processIdentifier,
                                      agent: AgentKind.antigravity.rawValue, questions: questions)
        do {
            try ApprovalFiles.open(request, in: approvalsDirectory)
        } catch {
            AppLog.error("Hosted Antigravity session \(id): request not written: \(error.localizedDescription)")
            run.connection.send(ask.reply(nil))
            return
        }
        run.asked[approval] = ask
        antigravity[id] = run
        row(id, .antigravity).apply(.waiting(tool: tool))
        watch(approval, asked: { [weak self] in self?.antigravity[id]?.asked[approval] != nil }) { [weak self] decision in
            guard let self, var run = antigravity[id], let ask = run.asked.removeValue(forKey: approval) else { return }
            antigravity[id] = run
            ApprovalFiles.close(approval, in: approvalsDirectory)
            run.connection.send(ask.reply(decision))
            guard run.asked.isEmpty else { return }
            if run.turns > 0 { row(id, .antigravity).apply(.waiting(tool: nil)) }
            sendWaiting(antigravity: id)
        }
    }

    private func ended(antigravity id: String, status: Int32) {
        // Before the run goes: what waited is given back.
        returnWaiting(antigravity: id, why: String(localized: "Не отправлено: сессия закрылась раньше."))
        guard let run = antigravity.removeValue(forKey: id) else { return }
        for approval in run.asked.keys { ApprovalFiles.close(approval, in: approvalsDirectory) }
        stopWatchingHoldersIfNone()
        let wanted = ending.remove(id) != nil
        let info = sessions.removeValue(forKey: id)
        AppLog.info("Hosted Antigravity session \(id) ended (status \(status))")
        if !wanted, !quitting, let info, restartAllowed(id) {
            AppLog.info("Hosted Antigravity session \(id): resumed after it stopped")
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: restartDelay)
                guard !quitting, sessions[id] == nil else { return }
                guard antigravityOpen(id) == false else {
                    row(id, .antigravity).apply(.ended)
                    saveList()
                    return
                }
                do {
                    try await startAntigravity(folder: info.folder, project: info.project, text: nil, resume: id)
                } catch {
                    AppLog.error("Hosted Antigravity session \(id) not resumed: \(error.localizedDescription)")
                    row(id, .antigravity).apply(.ended)
                    saveList()
                }
            }
            return
        }
        if !quitting { row(id, .antigravity).apply(.ended) }
        saveList()
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: info?.project, detail: "AI Hub Bar, Antigravity")
    }
}
