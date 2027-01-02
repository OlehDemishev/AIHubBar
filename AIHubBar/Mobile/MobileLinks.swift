import Foundation
import Observation

extension Mobile {
    /// `SessionMachine.id` of a linked computer's rows: its computer id after this prefix, so the panel groups them and
    /// an answer goes back through the link, never over SSH.
    static let linkMachinePrefix = "link:"

    static func linkMachineID(_ computer: String) -> String {
        linkMachinePrefix + computer.lowercased()
    }

    /// The hub's own sessions and requests from its state, as the panel shows another computer's (its workers' rows are
    /// left out: they come with the hub's own SSH, and this computer may have them itself).
    static func linkedItems(_ state: MobileLinkClient.HubState, hub: LinkRecord.Hub)
        -> (entries: [RemoteSnapshot.Entry], requests: [ApprovalRequest]) {
        let machine = SessionMachine(id: linkMachineID(hub.computer), name: hub.name, host: "")
        let own = { (item: [String: JSON]) in sameComputer(item["computer"]?.string, hub.computer) }
        let entries = (state.collections["sessions"] ?? [:]).values.compactMap(\.object).filter(own)
            .compactMap { linkedEntry($0, machine: machine) }
            .sorted { $0.session.id < $1.session.id }
        let requests = (state.collections["requests"] ?? [:]).values.compactMap(\.object).filter(own)
            .compactMap { item -> ApprovalRequest? in
                guard let id = item["id"]?.string, let session = item["session"]?.string,
                      let created = item["created_at"]?.safeInteger else { return nil }
                let questions = Mobile.questions(from: item["questions"])
                let plan = item["plan"]?.string.map(ApprovalQuestion.readable)
                // Questions this Mac can't read as such are answered there, never by a plain «Разрешить».
                let there = item["there_only"]?.bool == true || (questions == nil && item["questions"]?.array != nil)
                    || (plan == nil && questions == nil && item["tool"]?.string == ApprovalRequest.planTool)
                return ApprovalRequest(
                    id: id, sessionID: session, project: item["project"]?.string, tool: item["tool"]?.string ?? "?",
                    summary: item["summary"]?.string ?? "", created: Double(created), pid: nil,
                    agent: item["agent_id"]?.string ?? item["agent"]?.string, machineID: machine.id, questions: there ? nil : questions,
                    plan: there ? nil : plan, thereOnly: there)
            }
            .sorted { $0.created < $1.created }
        return (entries, requests)
    }

    /// One session of the hub's state as the hook would have written it, so it reads like any other session.
    static func linkedEntry(_ item: [String: JSON], machine: SessionMachine) -> RemoteSnapshot.Entry? {
        guard let id = item["id"]?.string, !id.isEmpty, let updated = item["updated_at"]?.safeInteger else { return nil }
        let wireState = item["state"]?.string ?? "running"
        let state = wireState == "stuck" ? "running" : wireState
        func iso(_ seconds: Int64) -> String {
            Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(.iso8601)
        }
        var file: [String: Any] = [
            "session_id": id, "cwd": "", "state": state, "updated_at": iso(updated),
            "agent": [item["agent_id"], item["agent"]].compactMap { $0?.string.flatMap(AgentKind.init(rawValue:)) }.first?.rawValue
                ?? AgentKind.claudeCode.rawValue,
        ]
        if let project = item["project"]?.string { file["project"] = project }
        if let started = item["started_at"]?.safeInteger { file["started_at"] = iso(started) }
        if let task = item["task"]?.string { file["first_prompt"] = task }
        if let doing = item["doing"]?.string { file["last_tool"] = doing }
        guard let data = try? JSONSerialization.data(withJSONObject: file),
              var session = try? JSONDecoder().decode(Session.self, from: data) else { return nil }
        session.machine = machine
        if let title = item["title"]?.string.flatMap(SessionMarks.title) { session.title = title }
        session.pinned = item["pinned"]?.bool == true
        // The hub already chose what to show: a session it sends is shown, an ended one by its age.
        let context: Double? = switch item["context_percent"] {
        case .number(let percent)?: min(max(percent / 100, 0), 1)
        default: nil
        }
        return RemoteSnapshot.Entry(session: session, alive: state == "ended" ? nil : true, context: context)
    }
}

extension Mobile {
    /// A page of `session.log`'s answer (README «Reading and working in a session»).
    struct SessionLogPage: Sendable, Equatable {
        var lines: [SessionTranscript.Line]
        var more: Bool
        var rev: Int64?
    }

    /// What a hub said to `session.log`: a page, or the code of its refusal (`not_allowed`, `not_found`, `unknown` from a
    /// hub too old to know the message).
    enum SessionLogAnswer: Sendable, Equatable {
        case page(SessionLogPage)
        case refused(String)
    }

    static func sessionLogAnswer(_ message: Message) -> SessionLogAnswer? {
        if message.t == .reply {
            return .refused(message.b["error"]?.object?["code"]?.string ?? "failed")
        }
        guard message.t == .sessionLog, let items = message.b["lines"]?.array else { return nil }
        let lines = items.compactMap { item -> SessionTranscript.Line? in
            guard let line = item.object, let n = line["n"]?.safeInteger, n >= 0,
                  let kind = line["kind"]?.string.flatMap(SessionTranscript.Kind.init(rawValue:)),
                  let text = line["text"]?.string else { return nil }
            return SessionTranscript.Line(
                n: Int(n), kind: kind, at: line["at"]?.safeInteger.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                text: text, tool: line["tool"]?.string, cont: line["cont"]?.bool ?? false,
                via: line["via"]?.string.flatMap(SessionTranscript.Via.init(rawValue:)),
                name: line["name"]?.string.map { String($0.prefix(SessionTranscript.nameLimit)) },
                of: line["of"]?.safeInteger.flatMap { $0 >= 0 && $0 < n ? Int($0) : nil },
                diffs: (line["diff"]?.array ?? []).prefix(5).compactMap { item in
                    guard let diff = item.object, let path = diff["path"]?.string else { return nil }
                    return StepDiff(path: path, added: Int(clamping: diff["added"]?.safeInteger ?? 0), removed: Int(clamping: diff["removed"]?.safeInteger ?? 0),
                                    text: diff["text"]?.string ?? "", cut: diff["cut"]?.bool ?? false)
                })
        }
        return .page(SessionLogPage(lines: lines, more: message.b["more"]?.bool ?? false, rev: message.b["rev"]?.safeInteger))
    }

    /// A linked computer's own month from its `economics`: Claude Code's tokens of the last 30 days and what they cost
    /// at the Anthropic API price set there — no days come when none is set (`cost` nil then). `byKind` — the same
    /// month's tokens by kind (`month_tokens`), to price it at any model here; nil from a computer on an older version.
    struct LinkedMonth: Equatable, Sendable {
        let tokens: Int64
        let cost: Double?
        let days: Int
        var byKind: TaskTokens? = nil
    }

    static func linkedMonth(_ message: Message) -> LinkedMonth? {
        guard message.t == .economics, let items = message.b["days"]?.array else { return nil }
        var tokens: Int64 = 0
        var cost = 0.0
        var days = 0
        for item in items {
            guard let day = item.object, let count = day["tokens"]?.safeInteger, count >= 0,
                  case .number(let usd)? = day["cost_usd"], usd.isFinite, usd >= 0 else { continue }
            tokens += count
            cost += usd
            days += 1
        }
        let byKind = message.b["month_tokens"]?.object.flatMap(taskTokens)
        let total = byKind.map { Int64($0.input + $0.output + $0.cacheRead + $0.cacheWrite) }
        return LinkedMonth(tokens: total ?? tokens, cost: days > 0 ? cost : nil, days: days, byKind: byKind)
    }

    /// `month_tokens`: all four kinds, each a whole number from 0 up, or nothing.
    private static func taskTokens(_ object: [String: JSON]) -> TaskTokens? {
        var value: [Int] = []
        for key in ["input", "output", "cache_read", "cache_write"] {
            guard let count = object[key]?.safeInteger, count >= 0 else { return nil }
            value.append(Int(count))
        }
        return TaskTokens(input: value[0], cacheRead: value[2], cacheWrite: value[3], output: value[1])
    }
}

/// The computers this one sees through the relay (SPEC-computers-relay stage 1): linking with a code, each link's
/// state in the panel beside the other computers' sessions, answers to their requests, unlinking.
@MainActor
@Observable
final class MobileLinks {
    enum Step: Equatable {
        case idle
        case connecting
        /// The request went out: the six digits to compare on the other computer, where «Привязать» is pressed.
        case digits(String)
        case linked(String)
        /// Linked, and that computer sees this one too («и наоборот»).
        case linkedBothWays(String)
        case failed(String)
    }

    /// «И наоборот»: a link made here offers the other computer to see this one too (README «Both ways in one step»).
    /// On by default; the person's last choice is kept.
    var alsoBack: Bool {
        get {
            access(keyPath: \.alsoBack)
            return UserDefaults.standard.object(forKey: Self.alsoBackKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.alsoBack) { UserDefaults.standard.set(newValue, forKey: Self.alsoBackKey) }
        }
    }
    static let alsoBackKey = "links.alsoBack"
    /// The computer the sheet's last link was made with, for «… видит этот Mac» when it pairs back.
    @ObservationIgnored private var linkedComputer: String?

    struct Link: Identifiable, Equatable {
        let id: String
        let name: String
        let computer: String
        let paired: Date
        var online: Bool
        var route: MobileLinkClient.Route?
        var lastSeen: Date?
        /// Also added over SSH and answering there: its rows come from SSH, not twice.
        var viaSSH: Bool
        /// A state came from it since this app started: until then its counts are unknown, not zero.
        var known = false

        /// Its sessions that aren't over, as the panel has them: from the link, or from SSH while it answers there.
        func openSessions(in items: [SessionStore.Item], sshMachine: String?) -> [SessionStore.Item] {
            var ids: Set<String> = [Mobile.linkMachineID(computer)]
            if viaSSH, let sshMachine { ids.insert(sshMachine) }
            return items.filter { $0.state != .ended && $0.session.machine.map { ids.contains($0.id) } == true }
        }
    }

    private(set) var links: [Link] = []
    private(set) var step: Step = .idle

    @ObservationIgnored private var client: MobileLinkClient?
    @ObservationIgnored private let phones: MobilePhones
    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored private let remote: RemoteMachines
    @ObservationIgnored private let store: Mobile.LinkStore
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var records: [String: Mobile.LinkRecord] = [:]
    @ObservationIgnored private var states: [String: MobileLinkClient.HubState] = [:]
    @ObservationIgnored private let cache: Mobile.LinkStateCache
    /// The last state of each link that came, live or from the cache, with its time.
    /// Set only by `refresh()`; a test sets it to see which reads a view is redrawn for.
    var lastStates: [String: MobileLinkClient.HubState] = [:]
    @ObservationIgnored private var announced: Set<String> = []
    /// MCP's side (`LinkTaskFiles`): what was written for it last, the requests being sent, the watch.
    @ObservationIgnored private var writtenForMCP: [LinkTaskFiles.Computer]?
    @ObservationIgnored private var mcpTaking: Set<String> = []
    @ObservationIgnored private var mcpWatch: Task<Void, Never>?
    /// «Забрать ветку» on a linked computer's task, by run id.
    private(set) var fetches: [String: RemoteMachines.FetchState] = [:]
    /// Found by the screen: the project here a linked computer's branch comes into, by its name.
    @ObservationIgnored var projectFolder: (String) -> String? = { _ in nil }
    /// A task there ended: its message for Telegram («Итоги фоновых задач»), as for a computer added over SSH.
    @ObservationIgnored var toTelegram: (String) -> Void = { _ in }

    init(phones: MobilePhones, sessions: SessionStore, remote: RemoteMachines, store: Mobile.LinkStore = .standard,
         cache: Mobile.LinkStateCache = .standard) {
        self.phones = phones
        self.sessions = sessions
        self.remote = remote
        self.store = store
        self.cache = cache
        sessions.decideLinked = { [weak self] machineID, requestID, decision in
            self?.decide(machineID: machineID, requestID: requestID, decision: decision)
        }
        phones.onLinkOffer = { [weak self] code, computer in self?.linkBack(code: code, computer: computer) }
        phones.onLinkedBack = { [weak self] computer, name, overSSH in
            self?.linkedBack(computer: computer, name: name, overSSH: overSSH)
        }
    }

    /// At launch: links made earlier connect again.
    func start() {
        guard MobileFeature.isOn, !store.isEmpty else { return }
        Task {
            await running().start()
            // What came last from each linked computer, before its first state now.
            await refresh()
        }
    }

    // MARK: Linking

    /// «Связать через интернет…»: pairs with the code (its `aihubbar://pair?…` link) copied on the other computer.
    /// `showsDigits`: false for a code approved for this computer, which the other side takes with no press.
    func link(code: String, showsDigits: Bool = true) {
        attempt?.cancel()
        step = .connecting
        let client = running()
        let show: @Sendable (String) -> Void = { [weak self] digits in
            guard showsDigits else { return }
            Task { @MainActor in self?.showDigits(digits) }
        }
        let reverse = alsoBack
        attempt = Task { [weak self] in
            do {
                let record = try await client.pair(url: code, reverse: reverse, digits: show)
                guard !Task.isCancelled, let self else { return }
                linkedComputer = record.hub.computer
                step = .linked(record.hub.name)
                await refresh()
                if await client.takeReverseAgreed(record.pairing), reverse { offerBack(record, client: client) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                failed(error)
            }
        }
    }

    /// Kept out of `link(code:)`'s task: there, `(error as? Failure) ?? .failed` crashed the Swift 6.4.2 optimizer
    /// (CopyPropagation) in the Release build of 0.17.0-beta.10.
    private func failed(_ error: any Error) {
        step = .failed(Self.describe((error as? MobileLinkClient.Failure) ?? .failed))
    }

    /// A computer of the person's own account (`MobileAccount`): it is asked for its code through the account, and the
    /// code then goes the same way as a pasted one — the six digits here, the press there.
    func link(knocking device: Mobile.AccountDevice, account: MobileAccount) {
        attempt?.cancel()
        step = .connecting
        attempt = Task { [weak self] in
            let code = await account.codeByKnock(device)
            guard !Task.isCancelled, let self else { return }
            guard let code else {
                step = .failed(String(localized: "«\(device.name)» не ответил. Убедитесь, что AI Hub Bar там запущен, и попробуйте ещё раз."))
                return
            }
            link(code: code)
        }
    }

    // MARK: Both ways

    /// The other computer agreed to see this one too: this Mac's own code, approved for that computer alone, goes to
    /// it inside the new link; it pairs back with no press here (README «Both ways in one step»).
    private func offerBack(_ record: Mobile.LinkRecord, client: MobileLinkClient) {
        let approval = Mobile.Approval(why: .offer, computer: record.hub.computer, device: record.hub.device)
        Task {
            guard let code = await phones.approvedCode(for: approval) else { return }
            let taken = await client.offer(code, on: record.pairing)
            AppLog.info("Links: this Mac's code offered to \(record.hub.name): \(taken ? "taken" : "not taken")")
        }
    }

    /// A computer that linked to this one sent its own code (`link.offer`), which its hub takes with no press: this Mac
    /// pairs with it as a controller, unless it already sees that computer.
    private func linkBack(code: String, computer: String) {
        guard !records.values.contains(where: { Mobile.sameComputer($0.hub.computer, computer) }) else { return }
        let client = running()
        Task {
            do {
                let record = try await client.pair(url: code, digits: { _ in })
                AppLog.info("Links: linked back with \(record.hub.name)")
            } catch {
                AppLog.error("Links: linking back failed: \((error as? MobileLinkClient.Failure).map(Self.describe) ?? "\(error)")")
            }
            await refresh()
        }
    }

    /// A computer paired on a code approved for it: the one this Mac linked to, back («и наоборот»), or one that added
    /// this Mac over SSH and linked in one click. It sees this Mac now.
    private func linkedBack(computer: String, name: String, overSSH: Bool) {
        if overSSH {
            Notifier.post(id: "link-ssh-\(computer.lowercased())", title: String(localized: "Связь через SSH-ключ"),
                          body: String(localized: "«\(name)» связан через SSH-ключ и видит этот Mac."))
            return
        }
        if case .linked(let shown) = step, Mobile.sameComputer(linkedComputer, computer) { step = .linkedBothWays(shown) }
        Notifier.post(id: "link-back-\(computer.lowercased())", title: String(localized: "Связь в обе стороны"),
                      body: String(localized: "«\(name)» теперь видит этот Mac."))
    }

    /// One click for a computer added over SSH (SPEC-computers-relay decision 1): its code comes over SSH, approved for
    /// this computer, so neither the six digits nor a press there.
    func link(overSSH machine: RemoteMachine) {
        attempt?.cancel()
        step = .connecting
        let remote = remote
        attempt = Task { [weak self] in
            guard let identity = try? await Mobile.IdentityStore.load() else {
                self?.step = .failed(String(localized: "Не получилось прочитать ключ этого Mac."))
                return
            }
            let answer = await remote.pairCode(machineID: machine.id, computer: identity.computer, name: ThisMac.name)
            guard !Task.isCancelled, let self else { return }
            switch answer {
            case .success(let code): link(code: code, showsDigits: false)
            case .failure(let failure): step = .failed(Self.describe(failure, on: machine.title))
            }
        }
    }

    private static func describe(_ failure: RemoteMachines.PairCodeFailure, on name: String) -> String {
        switch failure {
        case .gone: String(localized: "Этого компьютера больше нет в списке.")
        case .ownKey:
            String(localized: "«\(name)» добавлен с вашим ключом SSH, а не с ключом AI Hub Bar. Свяжите его кодом: на том компьютере «Привязать компьютер» → «Скопировать код».")
        case .noAnswer:
            String(localized: "AI Hub Bar на «\(name)» не ответил. Откройте его там и попробуйте ещё раз.")
        case .oldHelper:
            String(localized: "Помощник AI Hub Bar на «\(name)» старый. Подключитесь к нему снова, когда AI Hub Bar попросит, и попробуйте ещё раз.")
        case .refused(let reason): String(localized: "«\(name)» отказал: \(reason)")
        case .ssh(let reason): String(localized: "Не получилось связаться по SSH: \(reason)")
        }
    }

    private func showDigits(_ digits: String) {
        guard step == .connecting else { return }
        step = .digits(digits)
    }

    /// Whether this Mac already sees the hub with this device id: «В этой сети» doesn't offer it again.
    func isLinked(hub device: String) -> Bool {
        records.values.contains { $0.hub.device == device }
    }

    /// No link is being made: a code copied now may start one.
    var canStart: Bool {
        switch step {
        case .idle, .failed: true
        case .connecting, .digits, .linked, .linkedBothWays: false
        }
    }

    /// The sheet closed: a link still being made is given up here (the other computer's code expires by itself).
    func cancel() {
        attempt?.cancel()
        attempt = nil
        step = .idle
    }

    func unlink(_ pairing: String) {
        guard let client else { return }
        Task {
            await client.unpair(pairing)
            await refresh()
        }
    }

    /// The text of a pairing code on the clipboard, if that is what it holds.
    static func codeOnClipboard(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.hasPrefix(Mobile.pairingURLPrefix),
              text.count <= 2048 else { return nil }
        return text
    }

    // MARK: The client

    private func running() -> MobileLinkClient {
        if let client { return client }
        let phones = phones
        let made = MobileLinkClient(
            store: store,
            me: {
                guard let identity = try? await Mobile.IdentityStore.load() else { return nil }
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                return Mobile.ControllerInfo(device: identity.device, name: ThisMac.name, app: version,
                                             computer: identity.computer)
            },
            relayAuth: { await phones.relayAuthForLinks() },
            events: { [weak self] event in Task { @MainActor in await self?.handle(event) } })
        client = made
        return made
    }

    private func handle(_ event: MobileLinkClient.Event) async {
        switch event {
        case .lost(let ids):
            AppLog.info("Links: \(ids.count) link(s) lost")
        case .changed, .linked, .unpaired:
            break
        }
        await refresh()
    }

    /// The links and their state, into the list and the panel.
    private func refresh() async {
        guard let client else { return }
        let kept = await client.links
        states = await client.states
        records = Dictionary(kept.map { ($0.pairing, $0) }) { first, _ in first }
        var last: [String: MobileLinkClient.HubState] = [:]
        let ssh = sshComputers
        for record in kept {
            if let live = states[record.pairing], live.rev != nil {
                if live.rev != lastStates[record.pairing]?.rev {
                    cache.save(live, pairing: record.pairing)
                    // A computer added over SSH as well tells its tasks' ends from there.
                    if !ssh.contains(record.hub.computer.lowercased()) {
                        announce(Mobile.runChanges(before: lastStates[record.pairing], after: live, hub: record.hub), on: record.hub.name)
                    }
                }
                last[record.pairing] = live
            } else if let earlier = lastStates[record.pairing] ?? cache.load(record.pairing) {
                last[record.pairing] = earlier
            }
        }
        for gone in Set(lastStates.keys).subtracting(records.keys) { cache.remove(gone) }
        if last != lastStates { lastStates = last }
        links = kept.map { record in
            let state = states[record.pairing]
            return Link(id: record.pairing, name: record.hub.name, computer: record.hub.computer,
                        paired: Date(timeIntervalSince1970: TimeInterval(record.paired)), online: state?.online ?? false,
                        route: state?.route, lastSeen: state?.lastSeen,
                        viaSSH: ssh.contains(record.hub.computer.lowercased()), known: state?.rev != nil)
        }
        var entries: [RemoteSnapshot.Entry] = [], requests: [ApprovalRequest] = []
        for record in kept where !ssh.contains(record.hub.computer.lowercased()) {
            guard let state = states[record.pairing] else { continue }
            let items = Mobile.linkedItems(state, hub: record.hub)
            entries += items.entries
            requests += items.requests
        }
        sessions.setLinked(entries: entries, requests: requests)
        writeForMCP()
    }

    /// The linked computer's screen: its projects from its last state, live or kept.
    func computer(_ pairing: String) -> Mobile.LinkedComputer? {
        guard let record = records[pairing], let state = lastStates[pairing] else { return nil }
        return Mobile.LinkedComputer(state, hub: record.hub)
    }

    // MARK: Its background tasks

    /// A new background task there (`task.start`), as the phone sends it: by the project's key, with the answer to an
    /// earlier question when there was one (`whenLimit` `force` / `after_reset`, `worktree` `yes`). No project goes
    /// through the link: only one the hub has. Up to a minute and a quarter: the hub waits for its launcher.
    func startTask(on pairing: String, project key: String, agent: String, text: String, whenLimit: String? = nil,
                   worktree: String? = nil) async -> Mobile.TaskAnswer {
        guard let client, let record = records[pairing], let computer = computer(pairing), let id = computer.computerID else {
            return .failed(String(localized: "Тот компьютер не ответил."))
        }
        let project = computer.projects.first { $0.key == key }?.name ?? key
        var body: [(String, Mobile.JSONOut)] = [
            ("computer", .string(id)), ("project", .string(key)), ("agent", .string(agent)), ("text", .string(String(text.prefix(4000)))),
        ]
        if let whenLimit { body.append(("when_limit", .string(whenLimit))) }
        if let worktree { body.append(("worktree", .string(worktree))) }
        let reply = await client.request(.taskStart, body: .object(body), to: pairing, timeout: .seconds(75))
        let answer = Mobile.TaskAnswer(reply)
        switch answer {
        case let .started(run):
            AppLog.action("Links: task started on \(record.hub.name) in \(project) (run \(run ?? "?"))", says: String(localized: "Задача отправлена на \(record.hub.name), проект \(project)"))
            ActionJournal.record(.taskStarted, keys: run.map { [ActionJournal.sessionKey($0)] } ?? [], project: project,
                                 computer: record.hub.name, title: Session.taskTitle(text))
        case let .question(kind, _):
            AppLog.info("Links: \(record.hub.name) asks first (\(kind)) for a task in \(project)")
        case let .failed(text):
            AppLog.error("Links: task on \(record.hub.name) in \(project) did not start: \(text)")
        }
        return answer
    }

    /// A session there going on with `text` (`session.continue`): in place, or as a copy (`ifOpen: "fork"`) while it is
    /// open; the hub's note comes with a start («Продолжаю копией», «Продолжу после сброса лимита…»).
    func continueSession(on pairing: String, session: Session, text: String, whenLimit: String? = nil,
                         ifOpen: String? = nil) async -> (answer: Mobile.TaskAnswer, note: String?) {
        guard let client, let record = records[pairing] else { return (.failed(String(localized: "Тот компьютер не ответил.")), nil) }
        var body: [(String, Mobile.JSONOut)] = [("session", .string(session.id)), ("text", .string(String(text.prefix(4000))))]
        if let whenLimit { body.append(("when_limit", .string(whenLimit))) }
        if let ifOpen { body.append(("if_open", .string(ifOpen))) }
        let reply = await client.request(.sessionContinue, body: .object(body), to: pairing, timeout: .seconds(75))
        let answer = Mobile.TaskAnswer(reply, session: true)
        let project = session.displayProject
        switch answer {
        case let .started(run):
            AppLog.action("Links: session in \(project) goes on on \(record.hub.name) (run \(run ?? "later"))", says: String(localized: "Сессия в \(project) продолжается на \(record.hub.name)"))
            ActionJournal.record(.taskStarted, keys: [ActionJournal.sessionKey(session.id)] + (run.map { [ActionJournal.sessionKey($0)] } ?? []),
                                 project: project, computer: record.hub.name, title: Session.taskTitle(text))
        case let .question(kind, _):
            AppLog.info("Links: \(record.hub.name) asks first (\(kind)) to continue a session in \(project)")
        case let .failed(text):
            AppLog.error("Links: session in \(project) on \(record.hub.name) did not go on: \(text)")
        }
        return (answer, reply?.b["note"]?.string)
    }

    // MARK: Telegram

    /// The linked computers `/run` in Telegram may name; one that answers over SSH is named there.
    var runTargets: [RemoteMachines.RunTarget] {
        links.filter { !$0.viaSSH }.map { link in
            RemoteMachines.RunTarget(id: Mobile.linkMachineID(link.computer), name: link.name, pairing: link.id,
                                     projects: link.online ? computer(link.id)?.startable.map(\.name) : nil)
        }
    }

    /// `/run …` from Telegram on a linked computer: `task.start`, as an agent's task goes there; the reply in words.
    /// The hub's questions (the limit, a busy folder) are answered on the Mac, not in the chat.
    func startRun(fromTelegram pairing: String, project name: String, task: String) async -> String {
        guard let link = links.first(where: { $0.id == pairing }), let computer = computer(pairing),
              let key = computer.startable.first(where: { $0.name == name })?.key else {
            return String(localized: "Тот компьютер не ответил.")
        }
        let agent = computer.hasClaude ? "claude" : "codex"
        switch await startTask(on: pairing, project: key, agent: agent, text: task) {
        case .started:
            return "🚀 " + String(localized: "Задача ушла на «\(link.name)», проект \(name). Итог придёт, когда она закончится.")
        case let .question(_, text):
            return String(localized: "«\(link.name)» спрашивает: \(text) Ответить можно в AI Hub Bar на Mac.")
        case let .failed(text):
            return String(localized: "Не запустилась на «\(link.name)»: \(text)")
        }
    }

    func stop(run id: String, on pairing: String) {
        guard let client else { return }
        Task {
            let reply = await client.request(.runStop, body: .object([("id", .string(id))]), to: pairing)
            AppLog.info("Links: stop of a task on \(records[pairing]?.hub.name ?? "?"): \(reply?.b["ok"]?.bool == true ? "taken" : "not taken")")
        }
    }

    /// The link a linked computer's session row came through (its `SessionMachine.id` is `link:<computer>`).
    func pairing(forMachine machineID: String) -> String? {
        records.values.first { Mobile.linkMachineID($0.hub.computer) == machineID }?.pairing
    }

    /// A session's `log_rev` as that computer's last state gave it.
    func logRev(session: String, on pairing: String) -> Int64? {
        _ = lastStates[pairing]?.rev
        return states[pairing]?.collections["sessions"]?[session]?.object?["log_rev"]?.safeInteger
    }

    /// What a computer's last state says of one of its sessions.
    struct SessionRow: Equatable, Sendable {
        /// Its hub runs it itself.
        var writable = false
        /// It is answering now.
        var running = false
        /// Open elsewhere there, and it takes a message.
        var inbox = false
        /// Closed there: `session.resume` goes on with it.
        var resumable = false
        /// `session.field` says what its field offers.
        var field = false
        /// Open elsewhere and answering: «Стоп» there means after the step under way; `stopping` — asked already.
        var stopsAfterStep = false
        var stopping = false
    }

    /// A session there as that computer's last state gave it.
    func sessionRow(_ session: String, on pairing: String) -> SessionRow? {
        // `states` is not observed; `lastStates` is, and changes with every state that comes. Without this read a view
        // that shows the row («Стоп» while it answers) stayed as it was drawn until something else redrew it.
        _ = lastStates[pairing]?.rev
        return Self.sessionRow(states[pairing]?.collections["sessions"]?[session])
    }

    nonisolated static func sessionRow(_ row: Mobile.JSON?) -> SessionRow? {
        guard let row = row?.object else { return nil }
        return SessionRow(writable: row["writable"]?.bool == true, running: row["state"]?.string == "running",
                          inbox: row["inbox"]?.bool == true, resumable: row["resumable"]?.bool == true,
                          field: row["field"]?.bool == true,
                          stopsAfterStep: row["stops_after_step"]?.bool == true, stopping: row["stopping"]?.bool == true)
    }

    /// The closed sessions there that can go on, for the main list: those that left the panel's list too.
    func closed(on pairing: String) -> [RemoteSnapshot.Entry] {
        _ = lastStates[pairing]?.rev
        guard let record = records[pairing], let state = states[pairing] else { return [] }
        return Mobile.linkedItems(state, hub: record.hub).entries.filter {
            Self.sessionRow(state.collections["sessions"]?[$0.session.id])?.resumable == true
        }
    }

    /// The hub's answer to `session.resume`: as to `session.start`, with its own words for a session that is open and for
    /// a hub too old to know the message.
    nonisolated static func resumeAnswer(_ reply: Mobile.Message?) -> Mobile.TaskAnswer {
        switch reply?.b["error"]?.object?["code"]?.string {
        case "busy": .failed(String(localized: "Сессия там сейчас открыта: пишите в неё как в открытую."))
        case "unknown": .failed(String(localized: "На том компьютере AI Hub Bar старше: обновите его, чтобы продолжать сессии."))
        default: Mobile.TaskAnswer(reply, session: true)
        }
    }

    /// `session.resume` there: a closed session goes on as one its AI Hub Bar runs, with the message. Its limit question
    /// comes back as `.question`, answered by sending again with `whenLimit` `force`.
    func resumeSession(on pairing: String, session: Session, text: String, whenLimit: String? = nil) async -> Mobile.TaskAnswer {
        guard let client, let record = records[pairing] else { return .failed(String(localized: "Тот компьютер не ответил.")) }
        var body: [(String, Mobile.JSONOut)] = [("session", .string(session.id)), ("text", .string(String(text.prefix(16_000))))]
        if let whenLimit { body.append(("when_limit", .string(whenLimit))) }
        let answer = Self.resumeAnswer(await client.request(.sessionResume, body: .object(body), to: pairing, timeout: .seconds(30)))
        let project = session.displayProject
        switch answer {
        case .started:
            AppLog.action("Links: session \(session.id) goes on on \(record.hub.name)", says: String(localized: "Сессия в \(project) продолжается на \(record.hub.name)"))
            ActionJournal.record(.sessionStarted, keys: [ActionJournal.sessionKey(session.id)], project: project,
                                 computer: record.hub.name, title: Session.taskTitle(text))
        case let .question(kind, _):
            AppLog.info("Links: \(record.hub.name) asks first (\(kind)) to go on with a session in \(project)")
        case let .failed(why):
            AppLog.error("Links: session in \(project) on \(record.hub.name) did not go on: \(why)")
        }
        return answer
    }

    /// The hub's answer to `session.send` / `session.interrupt`: nil when it took it, else why not, in words.
    nonisolated static func intoSessionRefusal(_ reply: Mobile.Message?) -> String? {
        guard let reply else { return String(localized: "Тот компьютер не ответил.") }
        if reply.b["ok"]?.bool == true { return nil }
        return switch reply.b["error"]?.object?["code"]?.string {
        case "not_allowed": String(localized: "В эту сессию оттуда писать нельзя: её ведёт не AI Hub Bar.")
        case "not_found": String(localized: "Этой сессии там уже нет.")
        case "unknown": String(localized: "На том компьютере AI Hub Bar старше: обновите его, чтобы писать в сессии.")
        default: String(localized: "Тот компьютер не принял сообщение.")
        }
    }

    /// `session.send` (a text) into a session that computer runs itself or has open (`inbox`), or `session.interrupt`
    /// (nil) into one it runs: nil once it took it, else why not, in words.
    func intoSession(_ session: String, text: String?, on pairing: String) async -> String? {
        guard let client, let record = records[pairing] else { return String(localized: "Тот компьютер не ответил.") }
        var body: [(String, Mobile.JSONOut)] = [("session", .string(session))]
        if let text { body.append(("text", .string(String(text.prefix(16_000))))) }
        let reply = await client.request(text == nil ? .sessionInterrupt : .sessionSend, body: .object(body), to: pairing)
        let refusal = Self.intoSessionRefusal(reply)
        if refusal == nil {
            AppLog.action("Links: \(text == nil ? "answer stopped in" : "message sent into") session \(session) on \(record.hub.name)", says: (text == nil ? String(localized: "Ответ в сессии на \(record.hub.name) остановлен") : String(localized: "Сообщение отправлено в сессию на \(record.hub.name)")))
        }
        return refusal
    }

    /// What the field of a session that computer runs offers; nil — not known now. `modes` are those it lets another
    /// computer choose.
    func field(_ session: String, on pairing: String) async -> (field: HostedField, modes: [String])? {
        guard let client, let reply = await client.request(.sessionField, body: .object([("session", .string(session))]), to: pairing),
              reply.t == .sessionField else { return nil }
        return Self.field(reply)
    }

    nonisolated static func field(_ reply: Mobile.Message) -> (field: HostedField, modes: [String]) {
        let b = reply.b
        var field = HostedField(model: b["model"]?.string, effort: b["effort"]?.string, mode: b["mode"]?.string)
        field.models = (b["models"]?.array ?? []).compactMap(\.object).compactMap { item in
            item["id"]?.string.map { HostedField.Model(id: $0, resolved: nil, title: item["title"]?.string ?? $0, about: "",
                                                       efforts: (item["efforts"]?.array ?? []).compactMap(\.string)) }
        }
        field.sign = b["commands"]?.array?.first?.object?["sign"]?.string ?? "/"
        for name in (b["mode_names"]?.array ?? []).compactMap(\.object) {
            if let id = name["id"]?.string, let title = name["title"]?.string { field.modeNames[id] = title }
        }
        field.commands = (b["commands"]?.array ?? []).compactMap(\.object).compactMap { item in
            item["name"]?.string.map { HostedField.Command(id: $0, about: item["about"]?.string ?? "", hint: item["hint"]?.string ?? "") }
        }
        return (field, (b["modes"]?.array ?? []).compactMap(\.string))
    }

    /// The task list and the subagents and background commands of a session there; nil — not known.
    func work(_ session: String, on pairing: String) async -> (todos: [SessionTodo], work: [SessionWork.Item])? {
        guard let client, let reply = await client.request(.sessionWork, body: .object([("session", .string(session))]), to: pairing),
              reply.t == .sessionWork else { return nil }
        return Self.work(reply)
    }

    nonisolated static func work(_ reply: Mobile.Message) -> (todos: [SessionTodo], work: [SessionWork.Item]) {
        let todos = (reply.b["todos"]?.array ?? []).compactMap(\.object).compactMap { item in
            item["text"]?.string.map { SessionTodo(content: $0, status: item["state"]?.string.flatMap(SessionTodo.Status.init(rawValue:)) ?? .pending) }
        }
        let work = (reply.b["work"]?.array ?? []).compactMap(\.object).compactMap { item -> SessionWork.Item? in
            guard let id = item["id"]?.string, let title = item["title"]?.string else { return nil }
            return SessionWork.Item(id: id, kind: item["kind"]?.string.flatMap(SessionWork.Item.Kind.init(rawValue:)) ?? .command, title: title,
                                    since: item["since"]?.safeInteger.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                    stoppable: item["stoppable"]?.bool == true)
        }
        return (todos, work)
    }

    func stop(work: String, session: String, on pairing: String) async {
        _ = await client?.request(.sessionStopWork, body: .object([("session", .string(session)), ("id", .string(work))]), to: pairing)
    }

    /// `session.set` there: nil when it took it, else why not, in words.
    func choose(_ choice: HostedSessions.FieldChoice, session: String, on pairing: String) async -> String? {
        guard let client else { return String(localized: "Тот компьютер не ответил.") }
        let (key, value) = switch choice {
        case .model(let model): ("model", model)
        case .effort(let effort): ("effort", effort)
        case .mode(let mode): ("mode", mode)
        }
        return Self.intoSessionRefusal(await client.request(.sessionSet, body: .object([("session", .string(session)), (key, .string(value))]), to: pairing))
    }

    /// What can be done to a session of another computer from here (stage 3): rename, pin and hide any, end only one its
    /// hub runs itself. A Mac doesn't ask another to delete a conversation; the phone does.
    enum Manage: Sendable, Equatable {
        case rename(String)
        case end
        case hide
        case pin(Bool)
    }

    /// The hub's answer to `session.rename` / `end` / `hide`: nil when it took it, else why not, in words.
    nonisolated static func manageRefusal(_ reply: Mobile.Message?) -> String? {
        guard let reply else { return String(localized: "Тот компьютер не ответил.") }
        if reply.b["ok"]?.bool == true { return nil }
        return switch reply.b["error"]?.object?["code"]?.string {
        case "not_allowed": String(localized: "Эту сессию так не изменить: её ведёт не AI Hub Bar или она на другом компьютере.")
        case "not_found": String(localized: "Этой сессии там уже нет.")
        case "unknown": String(localized: "На том компьютере AI Hub Bar старше: обновите его, чтобы управлять сессиями.")
        default: String(localized: "Тот компьютер не принял команду.")
        }
    }

    /// Renames, ends or hides a session of that computer: nil once it took it, else why not, in words.
    func manage(_ session: String, _ action: Manage, on pairing: String) async -> String? {
        guard let client, let record = records[pairing] else { return String(localized: "Тот компьютер не ответил.") }
        var body: [(String, Mobile.JSONOut)] = [("session", .string(session))]
        let type: Mobile.MessageType
        switch action {
        case .rename(let title):
            type = .sessionRename
            body.append(("title", .string(SessionMarks.title(title) ?? "")))
        case .end: type = .sessionEnd
        case .hide: type = .sessionHide
        case .pin(let pinned):
            type = .sessionPin
            body.append(("pinned", .bool(pinned)))
        }
        let refusal = Self.manageRefusal(await client.request(type, body: .object(body), to: pairing))
        if refusal == nil {
            let what = switch action { case .rename: "renamed"; case .end: "ended"; case .hide: "hidden"; case .pin(let on): on ? "pinned" : "unpinned" }
            AppLog.action("Links: session \(session) on \(record.hub.name) \(what)", says: String(localized: "Сессия на \(record.hub.name) изменена"))
        }
        return refusal
    }

    /// `session.start` there: a session its AI Hub Bar runs, with the first message; `.started` carries the
    /// session's id. Its limit question comes back as `.question`, answered by sending again with `whenLimit`.
    func startSession(on pairing: String, project key: String, agent: String = "claude", text: String, whenLimit: String? = nil) async -> Mobile.TaskAnswer {
        guard let client, let record = records[pairing], let computer = computer(pairing), let id = computer.computerID else {
            return .failed(String(localized: "Тот компьютер не ответил."))
        }
        let project = computer.projects.first { $0.key == key }?.name ?? key
        var body: [(String, Mobile.JSONOut)] = [
            ("computer", .string(id)), ("project", .string(key)), ("agent", .string(agent)), ("text", .string(String(text.prefix(16_000)))),
        ]
        if let whenLimit { body.append(("when_limit", .string(whenLimit))) }
        let answer = Mobile.TaskAnswer(await client.request(.sessionStart, body: .object(body), to: pairing, timeout: .seconds(30)))
        switch answer {
        case let .started(session):
            AppLog.action("Links: session started on \(record.hub.name) in \(project) (\(session ?? "?"))", says: String(localized: "Сессия начата на \(record.hub.name), проект \(project)"))
            ActionJournal.record(.sessionStarted, keys: session.map { [ActionJournal.sessionKey($0)] } ?? [], project: project,
                                 computer: record.hub.name, title: Session.taskTitle(text))
        case let .question(kind, _):
            AppLog.info("Links: \(record.hub.name) asks first (\(kind)) for a session in \(project)")
        case let .failed(text):
            AppLog.error("Links: session on \(record.hub.name) in \(project) did not start: \(text)")
        }
        return answer
    }

    /// A page of a session's conversation there: the newest, older than line `before`, or newer than line `after`; nil
    /// when that computer doesn't answer.
    func sessionLog(_ session: String, on pairing: String, before: Int? = nil, after: Int? = nil) async -> Mobile.SessionLogAnswer? {
        guard let client else { return nil }
        var body: [(String, Mobile.JSONOut)] = [("session", .string(session))]
        if let before { body.append(("before", .integer(Int64(before)))) }
        if let after { body.append(("after", .integer(Int64(after)))) }
        guard let reply = await client.request(.sessionLog, body: .object(body), to: pairing) else { return nil }
        return Mobile.sessionLogAnswer(reply)
    }

    /// `session.diff` / `files.list` / `files.read` / `files.write` there (stage 4): its answer, a `reply` with a refusal,
    /// or nil when it doesn't answer.
    func files(_ type: Mobile.MessageType, body: [(String, Mobile.JSONOut)], on pairing: String) async -> Mobile.Message? {
        guard let client else { return nil }
        return await client.request(type, body: .object(body), to: pairing, timeout: .seconds(20))
    }

    /// That computer's month of Claude Code («Экономика AI»); nil when it doesn't answer.
    func month(on pairing: String) async -> Mobile.LinkedMonth? {
        guard let client else { return nil }
        let reply = await client.request(.economicsGet, body: .object([("size", .string("task"))]), to: pairing, timeout: .seconds(20))
        let month = reply.flatMap(Mobile.linkedMonth)
        let name = records[pairing]?.hub.name ?? "?"
        if let month { AppLog.info("Links: \(name)'s month read, \(month.days) days") }
        else { AppLog.info("Links: \(name)'s month not read (\(reply.map { "reply \($0.t.rawValue)" } ?? "no answer"))") }
        return month
    }

    /// A task's log from `after` on: its lines and whether more follow; nil when that computer doesn't answer.
    func log(run id: String, on pairing: String, after: Int) async -> (entries: [StreamJSON.Entry], more: Bool)? {
        guard let client else { return nil }
        let reply = await client.request(.runLog, body: .object([("id", .string(id)), ("after", .integer(Int64(after)))]), to: pairing)
        guard let reply, reply.t == .runLog, let lines = reply.b["lines"]?.array else { return nil }
        let entries = lines.enumerated().compactMap { index, line -> StreamJSON.Entry? in
            guard let object = line.object, let text = object["text"]?.string else { return nil }
            let kind: StreamJSON.Entry.Kind = switch object["kind"]?.string {
            case "tool": .tool
            case "result": .result
            case "error": .error
            default: .text
            }
            return StreamJSON.Entry(id: after + index, kind: kind, text: text)
        }
        return (entries, reply.b["more"]?.bool ?? false)
    }

    /// «Забрать ветку»: that computer pushes the task's branch to the project's remote (`run.fetch_branch`), then it
    /// is fetched from there into the project of the same name here.
    func fetchBranch(_ run: Mobile.LinkedRun, on pairing: String) {
        guard let client, let branch = run.branch, fetches[run.id] != .fetching else { return }
        guard let folder = projectFolder(run.project) else {
            fetches[run.id] = .failed(String(localized: "Проекта «\(run.project)» на этом Mac нет."))
            return
        }
        fetches[run.id] = .fetching
        Task {
            let reply = await client.request(.runFetchBranch, body: .object([("id", .string(run.id))]), to: pairing,
                                             timeout: .seconds(330))
            guard let reply else {
                fetches[run.id] = .failed(String(localized: "Тот компьютер не ответил."))
                return
            }
            guard reply.b["ok"]?.bool == true else {
                let code = reply.b["error"]?.object?["code"]?.string
                fetches[run.id] = .failed(code == "not_allowed"
                    ? String(localized: "У проекта там нет удалённого репозитория: забрать ветку можно, когда компьютеры в одной сети.")
                    : String(localized: "Тот компьютер не отправил ветку."))
                return
            }
            if let failure = await Mobile.fetchPushedBranch(branch, into: folder) {
                fetches[run.id] = .failed(String(localized: "git fetch здесь не прошёл: \(failure)"))
            } else {
                fetches[run.id] = .done(branch: branch, project: run.project)
            }
        }
    }

    // MARK: MCP

    /// The linked computers for MCP `list_computers` and `task_status`, and the watch for its `run_task`.
    private func writeForMCP() {
        guard !AgentTaskFiles.underTests else { return }
        let computers = links.filter { !$0.viaSSH }.compactMap { link in
            computer(link.id).map { LinkTaskFiles.Computer(link: link, computer: $0) }
        }
        if computers != writtenForMCP {
            writtenForMCP = computers
            LinkTaskFiles.writeComputers(computers)
        }
        guard mcpWatch == nil, !links.isEmpty else { return }
        mcpWatch = Task { [weak self] in
            while !Task.isCancelled {
                let requests = await Task.detached(priority: .utility) { LinkTaskFiles.requests() }.value
                guard let self else { return }
                for request in requests where !mcpTaking.contains(request.id) {
                    mcpTaking.insert(request.id)
                    Task { await self.take(request) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// An agent's task for a linked computer: the person's check here first (the one for every agent's task), then
    /// `task.start`. The hub's questions are not the agent's to answer: they come back as text for the person.
    private func take(_ request: LinkTaskFiles.Request) async {
        defer { mcpTaking.remove(request.id) }
        let thread = request.thread.map { [$0] } ?? []
        guard let record = records[request.pairing], let computer = computer(request.pairing),
              let project = computer.startable.first(where: { $0.name == request.project }), let key = project.key else {
            LinkTaskFiles.answer(request.id, .init(error: "That computer or project is no longer linked here."))
            return
        }
        let task = String(request.task.prefix(HubMCP.longestTask))
        let check = AgentTaskCheck.saved()
        let outcome = await AgentTaskFiles.passSaved(computer: record.hub.name, project: project.name, task: task)
        func decided(_ result: JournalEvent.Result, by origin: JournalEvent.Origin, _ detail: String? = nil) {
            ActionJournal.$thread.withValue(thread) {
                ActionJournal.record(.agentDecided, project: project.name, computer: record.hub.name, title: Session.taskTitle(task),
                                     detail: detail, result: result, origin: origin)
            }
        }
        switch outcome {
        case .go:
            if check != .none { decided(check == .ask ? .allowed : .notCancelled, by: check == .ask ? .mac : .app) }
        case .cancelled:
            decided(.denied, by: .mac)
            LinkTaskFiles.answer(request.id, .init(error: "The person stopped this task in AI Hub Bar. Don't start it again unless they ask."))
            return
        case let .refused(reason):
            decided(.denied, by: .app, reason)
            LinkTaskFiles.answer(request.id, .init(error: reason))
            return
        }
        let agent = computer.hasClaude ? "claude" : "codex"
        let answer = await ActionJournal.$thread.withValue(thread) {
            await ActionJournal.$origin.withValue(.agent) {
                await startTask(on: request.pairing, project: key, agent: agent, text: task)
            }
        }
        switch answer {
        case let .started(run):
            LinkTaskFiles.answer(request.id, .init(run: run ?? ""))
        case let .question(_, text):
            LinkTaskFiles.answer(request.id, .init(question: text))
        case let .failed(text):
            LinkTaskFiles.answer(request.id, .init(error: text))
        }
    }

    /// A notification here when a task there ends or stops for its limit: once each, from the state's changes (no push).
    private func announce(_ changes: Mobile.RunChanges, on computer: String) {
        for run in changes.finished where !announced.contains(run.id) {
            announced.insert(run.id)
            let notice = Mobile.RunNotice(finished: run, computer: computer)
            Notifier.post(id: "run-link-\(run.id)", title: notice.title, body: notice.body)
            toTelegram(notice.telegramHTML(run))
            ActionJournal.record(.taskFinished, keys: [ActionJournal.sessionKey(run.id)], project: run.project, computer: computer,
                                 title: Session.taskTitle(run.task), result: ActionJournal.result(run.state), origin: .app)
        }
        for run in changes.paused where !announced.contains(run.id + "/paused") {
            announced.insert(run.id + "/paused")
            let notice = Mobile.RunNotice(paused: run, computer: computer)
            Notifier.post(id: "run-link-paused-\(run.id)", title: notice.title, body: notice.body)
        }
    }

    /// Computer ids of the computers added over SSH that answer there now.
    private var sshComputers: Set<String> {
        Set(remote.computerIDs.filter { remote.links[$0.key] == .connected }.values.map { $0.lowercased() })
    }

    private func decide(machineID: String, requestID: String, decision: ApprovalDecision) {
        guard let client, let record = records.values.first(where: { Mobile.linkMachineID($0.hub.computer) == machineID })
        else { return }
        Task {
            let ok: Bool
            switch decision {
            case .allow, .deny: ok = await client.answer(request: requestID, allow: decision == .allow, on: record.pairing)
            case .answers(let answers): ok = await client.answer(request: requestID, allow: true, answers: answers, on: record.pairing)
            case .approvePlan: ok = await client.answer(request: requestID, allow: true, plan: true, on: record.pairing)
            case .returnPlan(let change): ok = await client.answer(request: requestID, allow: false, message: change, on: record.pairing)
            }
            AppLog.info("Links: request answered (\(decision.logWord)) on \(record.hub.name): \(ok ? "taken" : "not taken")")
        }
    }

    private static func describe(_ error: MobileLinkClient.Failure) -> String {
        switch error {
        case .badCode: String(localized: "Это не код привязки. Скопируйте его на том компьютере: «Привязать компьютер» → «Скопировать код».")
        case .expired: String(localized: "Код истёк. Сделайте новый на том компьютере.")
        case .itself: String(localized: "Это код этого же компьютера.")
        case .unreachable: String(localized: "Тот компьютер не отвечает ни в этой сети, ни через ретранслятор.")
        case .otherRelay: String(localized: "Тот компьютер работает через другой ретранслятор.")
        case .refused: String(localized: "Тот компьютер отказал в привязке. Сделайте новый код и попробуйте снова.")
        case .timeout: String(localized: "Тот компьютер не ответил за 5 минут. Нажмите там «Привязать», когда цифры совпадут.")
        case .failed: String(localized: "Не получилось связать компьютеры.")
        }
    }
}
