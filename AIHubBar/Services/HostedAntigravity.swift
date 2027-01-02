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
        /// «Стоп» presses, to tell a message refused before one from a message it took back.
        var stops = 0
        /// The turn was stopped: what waits in the line stays there until the person sends it.
        var stopped = false
        /// The plan this turn ends with.
        var plan: String?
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
        guard info.agent == .antigravity else { return true }
        return ["default", "plan"].contains(fields[id]?.mode ?? "default") && antigravityAccess(id, folder: info.folder) == .limited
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
    func startAntigravity(folder: String, project: String, text: String?, resume: String? = nil, as kept: Kept? = nil) async throws -> String {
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
        var options: AntigravityACP.Options?, commands: [HostedField.Command] = []
        // It lists its commands before anyone here waits for what it says.
        connection.onEvent = { if case .commands(let listed) = $0 { commands = listed } }
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            _ = try await connection.call { AntigravityACP.initialize($0, version: version) }
            if let resume {
                options = AntigravityACP.options(try await connection.call { AntigravityACP.loadSession($0, session: resume, folder: folder) })
                id = resume
            } else {
                let result = try await connection.call { AntigravityACP.newSession($0, folder: folder) }
                guard let named = AntigravityACP.session(result) else { throw AgentFailure(message: "Antigravity named no conversation") }
                id = named
                options = AntigravityACP.options(result)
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
            // What was chosen for it here, the model first: it sets the thinking anew.
            for (config, value) in [("model", kept?.model), ("thought_level", kept?.effort), ("mode", kept?.mode.map(AntigravityACP.modeValue))] {
                guard let value, config != "mode" || HostedField.modes.contains(AntigravityACP.mode(value)) else { continue }
                do {
                    let result = try await connection.call { AntigravityACP.setOption($0, session: id, config: config, value: value) }
                    options = AntigravityACP.options(result) ?? options
                } catch {
                    AppLog.info("Hosted Antigravity session \(id): \(config) not set again: \(error.localizedDescription)")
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
        sessions[id] = Info(id: id, folder: folder, project: project, answering: false, agent: .antigravity,
                            model: kept?.model, effort: kept?.effort, mode: kept?.mode)
        fields[id] = HostedField(commands: commands, mode: AntigravityACP.mode)
        if let options { show(options, antigravity: id, mode: kept?.mode != nil) }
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

    // MARK: The field

    /// `mode` false: what the conversation had is not it — every session starts in the one that asks.
    private func show(_ options: AntigravityACP.Options, antigravity id: String, mode: Bool = true) {
        let commands = fields[id]?.commands ?? []
        fields[id]?.apply(.listed(models: options.models, commands: commands, mode: mode ? options.mode : nil))
        fields[id]?.apply(.applied(model: options.model, effort: options.effort))
    }

    func choose(antigravity id: String, _ choice: FieldChoice) -> Bool {
        guard antigravity[id] != nil else { return false }
        Task { @MainActor [weak self] in _ = await self?.set(antigravity: id, choice) }
        return true
    }

    /// True — agy took it.
    func set(antigravity id: String, _ choice: FieldChoice) async -> Bool {
        guard let connection = antigravity[id]?.connection else { return false }
        fieldProblems[id] = nil
        let (config, value) = switch choice {
        case .model(let model): ("model", model)
        case .effort(let effort): ("thought_level", effort)
        case .mode(let mode): ("mode", AntigravityACP.modeValue(mode))
        }
        do {
            let result = try await connection.call { AntigravityACP.setOption($0, session: id, config: config, value: value) }
            guard antigravity[id] != nil else { return false }
            switch choice {
            case .model(let model):
                sessions[id]?.model = model
                sessions[id]?.effort = nil
            case .effort(let effort): sessions[id]?.effort = effort
            case .mode(let mode):
                sessions[id]?.mode = mode
                fields[id]?.mode = mode
            }
            if let options = AntigravityACP.options(result) { show(options, antigravity: id) }
            saveList()
            return true
        } catch {
            if antigravity[id] != nil { fieldProblems[id] = String(error.localizedDescription.prefix(300)) }
            return false
        }
    }

    // MARK: Messages

    /// False — not running here, or the conversation is open elsewhere (then it is let go).
    func sendAntigravity(_ id: String, _ text: String, pictures: [(type: String, data: Data)] = [], fromDevice: Bool) -> Bool {
        guard let run = antigravity[id] else { return false }
        let open = antigravityOpen(id)
        guard open == false else {
            if open == true { letGoOfAntigravity(id) }
            return false
        }
        // agy takes none while a card waits: it is held, in sight in the session's window, until the answer.
        if !run.asked.isEmpty {
            // With pictures it stays in the line it was written into.
            guard pictures.isEmpty else { return false }
            keepHeld(text, for: id, fromDevice: fromDevice)
            return true
        }
        prompt(antigravity: id, text, pictures: pictures, fromDevice: fromDevice)
        return true
    }

    /// What waits for a card is given back to the person: it will not go.
    func returnWaiting(antigravity id: String, reason: CodexHeld.Reason = .failed, why: String? = nil) {
        for message in takeHeld(id) { returnUnsent(message.text, to: id, fromDevice: message.fromDevice, reason: reason, why: why) }
    }

    private func prompt(antigravity id: String, _ text: String, pictures: [(type: String, data: Data)] = [], fromDevice: Bool) {
        guard var run = antigravity[id] else { return }
        run.turns += 1
        (run.stopped, run.plan) = (false, nil)
        antigravity[id] = run
        sessions[id]?.answering = true
        closePlan(id)
        row(id, .antigravity).apply(.prompt(text))
        let connection = run.connection, stops = run.stops
        Task { @MainActor [weak self] in
            do {
                _ = try await connection.call(timeout: nil) { AntigravityACP.prompt($0, session: id, text: text, pictures: pictures) }
                self?.answered(antigravity: id, failed: false)
            } catch let failure as AgentFailure where failure.code == AntigravityACP.notTaken
                && self?.antigravity[id]?.stops == stops && self?.antigravity[id]?.asked.isEmpty == false {
                // agy asked something just before the message got to it: it goes after the answer.
                self?.antigravity[id]?.turns -= 1
                self?.keepHeld(text, for: id, fromDevice: fromDevice, first: true)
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
        antigravity[id]?.plan = nil
        sessions[id]?.answering = false
        row(id, .antigravity).apply(.turnEnded(failed: failed))
        sendWaiting(antigravity: id)
        // After a stop or a failure what waits stays in its line until the person sends it.
        guard antigravity[id]?.turns == 0, !run.stopped, !failed else { return }
        if !sendNext(in: id), let plan = run.plan { offerPlan(id, plan, pid: run.connection.process.processIdentifier) }
    }

    private func sendWaiting(antigravity id: String) {
        guard antigravity[id] != nil else { return }
        while let message = held[id]?.first {
            // A setting may have changed while it waited.
            if message.fromDevice, !takesMessageFromDevice(hosted: id) {
                AppLog.info("Hosted Antigravity session \(id): a device's message is not sent, agy may run without asking now")
                dropHeld(message.id, in: id)
                returnUnsent(message.text, to: id, fromDevice: true, why: String(localized: "Не отправлено: Antigravity теперь может действовать без вопросов, писать с устройства нельзя."))
                continue
            }
            let open = antigravityOpen(id)
            guard open == false else {
                // This one and those behind it go back.
                if open == true { return letGoOfAntigravity(id) }
                return returnWaiting(antigravity: id, why: String(localized: "Не отправлено: Antigravity не принял сообщение."))
            }
            dropHeld(message.id, in: id)
            prompt(antigravity: id, message.text, fromDevice: message.fromDevice)
        }
    }

    func interrupt(antigravity id: String) -> Bool {
        guard var run = antigravity[id] else { return false }
        // «Стоп» stops what waited too.
        _ = takeHeld(id)
        run.stops += 1
        run.stopped = run.turns > 0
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
        case .options(let options): show(options, antigravity: id)
        case .mode(let mode): fields[id]?.mode = mode
        case .commands(let commands): fields[id]?.commands = commands
        case let .text(item, text): wrote(id, text, item: item)
        case .plan(let text): antigravity[id]?.plan = text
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
        forgetField(id)
        AppLog.info("Hosted Antigravity session \(id) ended (status \(status))")
        if !wanted, !quitting, let info, restartAllowed(id) {
            AppLog.info("Hosted Antigravity session \(id): resumed after it stopped")
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: restartDelay)
                guard !quitting, sessions[id] == nil else { return }
                guard antigravityOpen(id) == false else {
                    returnQueued(id)
                    row(id, .antigravity).apply(.ended)
                    saveList()
                    return
                }
                do {
                    try await startAntigravity(folder: info.folder, project: info.project, text: nil, resume: id, as: Self.kept(info))
                } catch {
                    returnQueued(id)
                    AppLog.error("Hosted Antigravity session \(id) not resumed: \(error.localizedDescription)")
                    row(id, .antigravity).apply(.ended)
                    saveList()
                }
            }
            return
        }
        returnQueued(id)
        if !quitting { row(id, .antigravity).apply(.ended) }
        saveList()
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: info?.project, detail: "AI Hub Bar, Antigravity")
    }
}
