import AppKit
import Darwin
import Observation
import UserNotifications

/// Claude Code sessions from the hook's files in Application Support, kept current by watching the folder.
@MainActor
@Observable
final class SessionStore {
    struct Item: Identifiable, Equatable {
        var session: Session
        var state: Session.State
        /// How full the context is (0…1), for sessions that aren't over.
        var context: Double?
        /// A session on another computer: whether its agent waits for a command of its own, as its helper saw.
        var busy: Bool?
        /// A session on another computer: what it changed in its folder there.
        var remoteChanges: SessionChanges?
        var id: String { session.id }
    }

    private(set) var items: [Item] = []
    /// This Mac's closed Claude Code sessions that left the list (`SessionRules.isResumable`) and Antigravity
    /// conversations (`AntigravityHome.closedSessions`), newest first, at most `closedCount` of each: the person's titles
    /// on them, hidden ones left out.
    private(set) var closedItems: [Item] = []
    /// The first of them, as the panel offers to continue them.
    var resumable: [Session] {
        // The panel's row goes on in Terminal with `claude --resume`: Claude Code's only.
        closedItems.filter { $0.session.agent == .claudeCode }.prefix(SessionRules.resumableCount).map(\.session)
    }
    /// All of them as loaded, hidden ones too.
    private var loadedClosed: [Session] = []
    /// Open permission requests, by session id (`ApprovalFiles`). Set from outside only by the tests.
    var approvals: [String: ApprovalRequest] = [:]
    /// Set by the app: whether permissions may be answered from AI Hub Bar («Отвечать из уведомлений»).
    var approvalsEnabled: () -> Bool = { true }

    var waitingCount: Int { items.filter { $0.state == .waiting }.count }

    /// Sessions and requests of other computers (`RemoteMachines`), as their last snapshots have them.
    private var remoteEntries: [RemoteSnapshot.Entry] = []
    private var remoteRequests: [ApprovalRequest] = []
    /// Set by the app: sends an answer to the computer that asked.
    var decideRemotely: (_ machineID: String, _ requestID: String, _ allow: Bool) -> Void = { _, _, _ in }
    /// Sessions and requests of the computers linked through the relay (`MobileLinks`), under `SessionMachine` ids
    /// that start with `Mobile.linkMachinePrefix`.
    private var linkedEntries: [RemoteSnapshot.Entry] = []
    private var linkedRequests: [ApprovalRequest] = []
    /// Set by the app: sends an answer to the linked computer that asked.
    var decideLinked: (_ machineID: String, _ requestID: String, _ decision: ApprovalDecision) -> Void = { _, _, _ in }

    /// The person's titles and hidden sessions (`SessionMarks`, stage 3 of SPEC-remote-sessions).
    private(set) var marks: SessionMarks
    /// This Mac's sessions hidden now; «Показать скрытые» brings them back.
    private(set) var hiddenItems: [Item] = []
    private let marksURL: URL
    /// Every session as loaded, hidden ones too: «Журнал» compares these, so hiding is not an end.
    private var loadedAll: [Item] = []

    private let directory: URL
    private let approvalsDirectory: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var ticker: Task<Void, Never>?
    private var reloadScheduled = false
    /// Sessions already announced for their current waiting episode (keyed by id + event time).
    private var notified: Set<String> = []
    /// Sessions already told about a nearly full context; kept across restarts (the last 200).
    private var contextNotified = Set(UserDefaults.standard.stringArray(forKey: "contextNotified") ?? []) {
        didSet { UserDefaults.standard.set(Array(contextNotified.suffix(200)), forKey: "contextNotified") }
    }

    /// Which window shows a Codex thread, where Codex's background service holds it: the service outlives the windows, so
    /// a row's recorded process says nothing about them.
    var codexWindows = CodexWindows()
    /// Where Antigravity keeps the closed conversations «Можно продолжить» offers; nil in tests, which never read the
    /// real `~/.gemini`.
    var antigravityHome: AntigravityHome?
    /// How often the service is asked while a Codex row is open.
    static let codexPoll: TimeInterval = 10

    /// Sessions that went quiet or keep repeating a command (`StuckWatch`).
    private var stuck = StuckWatch()
    /// The «мог застрять» alerts of sessions still working: the phone's `stuck` push.
    private(set) var stuckAlerts = StuckWatch.Kept()

    init(directory: URL = SessionFiles.sessionsDirectory, approvalsDirectory: URL = ApprovalFiles.directory, marksURL: URL? = nil) {
        self.directory = directory
        self.approvalsDirectory = approvalsDirectory
        let marksURL = marksURL ?? directory.deletingLastPathComponent().appending(path: "session-marks.json")
        self.marksURL = marksURL
        marks = SessionMarks.load(from: marksURL)
    }

    func start() {
        guard ticker == nil else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        watchDirectory()
        reload()
        // Liveness and age-based hiding change without file events.
        keepApprovalsAlive()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.keepApprovalsAlive()
                self?.reload()
            }
        }
        Task.detached(priority: .background) { [directory, pinned = marks.pinned] in
            SessionStore.deleteOldFiles(in: directory, now: .now, keeping: pinned)
        }
    }

    func reload() {
        guard !isDemo else { return }
        let directory = directory, windows = codexWindows, antigravity = antigravityHome
        Task {
            var look = windows.look
            var (loaded, finished, requests, open) = await Task.detached(priority: .utility) { [look] in
                let finished = SessionStore.loadResumable(from: directory, now: .now)
                    + (antigravity?.closedSessions(ran: SessionStore.antigravityRan(in: directory)) ?? [])
                return (SessionStore.loadItems(from: directory, now: .now, codex: look),
                        finished.sorted { $0.updatedAt > $1.updatedAt }, ApprovalFiles.requests(), antigravity?.openSessions() ?? [])
            }.value
            // Asked before the list is shown where the last word can't tell: else a closed window's session shows open for a
            // moment — the first list after a launch, or a hook of an answer the service finishes with no window.
            if loaded.contains(where: windows.cantTell) {
                await windows.refresh()
                look = windows.look
                loaded = await Task.detached(priority: .utility) { [look] in
                    SessionStore.loadItems(from: directory, now: .now, codex: look)
                }.value
            }
            if loaded.contains(where: Self.needsCodex) {
                Task { if await windows.refreshIfDue(Self.codexPoll) { reload() } }
            }
            loaded = Self.adding(open, to: loaded)
            loadedClosed = finished
            // Read after the wait: a snapshot that came meanwhile is not lost to an older one.
            // A session of this Mac is asked for by this Mac only, whatever another computer reports.
            let here = Set(loaded.map(\.id))
            let others = remoteRequests + linkedRequests
            apply(Self.merged(local: loaded, remote: remoteEntries + linkedEntries, now: .now),
                  requests: ApprovalFiles.bySession(requests + others.filter { !here.contains($0.sessionID) }))
        }
    }

    /// Antigravity conversations open outside AI Hub Bar, beside the sessions with a row of their own: one it ran and let go
    /// shows as it is now.
    nonisolated static func adding(_ open: [Session], to loaded: [Item]) -> [Item] {
        let going = Set(loaded.filter { $0.state != .ended }.map(\.id))
        let added = open.filter { !going.contains($0.id) }
        guard !added.isEmpty else { return loaded }
        let ids = Set(added.map(\.id))
        let all = loaded.filter { !ids.contains($0.id) } + added.map { Item(session: $0, state: $0.state) }
        let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        return SessionRules.sorted(all.map { ($0.session, $0.state) }).compactMap { byID[$0.session.id] }
    }

    /// What the other computers show now (`RemoteMachines`); an empty list when none is connected.
    func setRemote(entries: [RemoteSnapshot.Entry], requests: [ApprovalRequest]) {
        guard entries != remoteEntries || requests != remoteRequests else { return }
        remoteEntries = entries
        remoteRequests = requests
        reload()
    }

    /// What the linked computers show now (`MobileLinks`).
    func setLinked(entries: [RemoteSnapshot.Entry], requests: [ApprovalRequest]) {
        guard entries != linkedEntries || requests != linkedRequests else { return }
        linkedEntries = entries
        linkedRequests = requests
        reload()
    }

    /// This Mac's sessions with the other computers' ones, in the panel's order. A remote session is shown by the
    /// same rules, with its process checked there and how full its context is read from its journal there.
    nonisolated static func merged(local: [Item], remote: [RemoteSnapshot.Entry], now: Date) -> [Item] {
        let known = Set(local.map(\.id))
        let added = remote.filter { !known.contains($0.session.id) && SessionRules.isVisible($0.session, isAlive: $0.alive, now: now) }
            .map { entry in
                let state = SessionRules.effectiveState(entry.session, isAlive: entry.alive)
                return Item(session: entry.session, state: state, context: state == .ended ? nil : entry.context,
                            busy: entry.busy, remoteChanges: state == .ended ? nil : entry.changes)
            }
        guard !added.isEmpty else { return local }
        let all = Dictionary((local + added).map { ($0.id, $0) }) { first, _ in first }
        return SessionRules.sorted((local + added).map { ($0.session, $0.state) }).compactMap { all[$0.session.id] }
    }

    private func apply(_ all: [Item], requests: [String: ApprovalRequest]) {
        if !isDemo, all != loadedAll { Self.journal(from: loadedAll, to: all) }
        loadedAll = all
        let loaded = marked(all, requests: requests)
        if loaded != items { items = loaded }
        if !stopping.isEmpty, !isDemo { settleStops(loaded) }
        // A request only counts while its session still waits; answered in Claude, it is over.
        let open = requests.filter { id, _ in loaded.contains { $0.id == id && $0.state == .waiting } }
        if open != approvals {
            let known = Set(approvals.values.map(\.id))
            for request in open.values where !known.contains(request.id) && !isDemo {
                ActionJournal.record(.permissionAsked, keys: [ActionJournal.askKey(request.id), ActionJournal.sessionKey(request.sessionID)],
                                     project: request.project, computer: computerName(request), title: request.tool,
                                     detail: request.summary, origin: .agent, now: Date(timeIntervalSince1970: request.created))
            }
            approvals = open
        }
        announceWaiting(loaded)
        announceFullContext(loaded)
        announceStuck(loaded)
    }

    // MARK: - Managing (SPEC-remote-sessions stage 3)

    /// Titles on this Mac's sessions; hidden ones left out until they work again (they come back by themselves).
    private func marked(_ all: [Item], requests: [String: ApprovalRequest]) -> [Item] {
        var shown: [Item] = [], hidden: [Item] = [], cameBack = false
        for var item in all {
            if item.session.machine == nil {
                item.session.title = marks.titles[item.id]
                item.session.pinned = marks.pinned.contains(item.id)
                if let at = marks.hidden[item.id] {
                    if SessionMarks.staysHidden(item.session, state: item.state, hiddenAt: at, asks: requests[item.id] != nil) {
                        hidden.append(item)
                        continue
                    }
                    marks.hidden[item.id] = nil
                    cameBack = true
                }
            }
            shown.append(item)
        }
        if cameBack { marks.save(to: marksURL) }
        // Closed ones past the list: titled and hidden the same way.
        let listed = Set(all.map(\.id))
        var closed: [Item] = []
        for var session in loadedClosed where !listed.contains(session.id) {
            session.title = marks.titles[session.id]
            session.pinned = marks.pinned.contains(session.id)
            let item = Item(session: session, state: .ended)
            if marks.hidden[session.id] != nil {
                hidden.append(item)
            } else if session.pinned || closed.count(where: { $0.session.agent == session.agent }) < SessionRules.closedCount {
                closed.append(item)
            }
        }
        closed = SessionRules.pinnedFirst(closed, waits: { _ in false }, pinned: \.session.pinned)
        if closed != closedItems { closedItems = closed }
        if hidden != hiddenItems { hiddenItems = hidden }
        return SessionRules.pinnedFirst(shown, waits: { $0.state == .waiting }, pinned: \.session.pinned)
    }

    /// This Mac's session, shown or hidden.
    private func local(_ id: String) -> Item? {
        ((loadedAll.isEmpty ? items : loadedAll) + hiddenItems + closedItems).first { $0.id == id && $0.session.machine == nil }
    }

    /// The sessions whose marks are kept.
    private var known: Set<String> { Set(loadedAll.map(\.id) + loadedClosed.map(\.id)) }

    func isLocal(_ id: String) -> Bool { local(id) != nil }

    /// Gives one of this Mac's sessions the person's own title; an empty one takes it away. False — not this Mac's.
    @discardableResult
    func rename(_ id: String, to text: String) -> Bool {
        guard let item = local(id) else { return false }
        let title = SessionMarks.title(text)
        marks.titles[id] = title
        marks.keepOnly(known)
        marks.save(to: marksURL)
        AppLog.action("Session \(id) renamed", says: title.map { String(localized: "Сессия «\(item.session.displayProject)» названа «\($0)»") }
            ?? String(localized: "У сессии «\(item.session.displayProject)» убрано своё название"))
        reload()
        return true
    }

    /// Takes one of this Mac's sessions out of the lists, here and on every device, until it works again.
    @discardableResult
    func hide(_ id: String) -> Bool {
        guard let item = local(id) else { return false }
        marks.hidden[id] = .now
        marks.pinned.remove(id)
        marks.keepOnly(known)
        marks.save(to: marksURL)
        AppLog.action("Session \(id) hidden", says: String(localized: "Сессия «\(item.session.displayProject)» скрыта"))
        if !isDemo {
            items.removeAll { $0.id == id }
            closedItems.removeAll { $0.id == id }
        }
        reload()
        return true
    }

    /// Pins one of this Mac's sessions above the others, or lets it go.
    @discardableResult
    func pin(_ id: String, _ pinned: Bool) -> Bool {
        guard let item = local(id) else { return false }
        if pinned { marks.pinned.insert(id) } else { marks.pinned.remove(id) }
        marks.keepOnly(known)
        marks.save(to: marksURL)
        AppLog.action("Session \(id) \(pinned ? "pinned" : "unpinned")", says: pinned
            ? String(localized: "Сессия «\(item.session.displayProject)» закреплена")
            : String(localized: "Сессия «\(item.session.displayProject)» откреплена"))
        reload()
        return true
    }

    /// One hidden session back in the lists; true for one that is not hidden (it is there already).
    @discardableResult
    func restore(_ id: String) -> Bool {
        guard let item = local(id) else { return false }
        guard marks.hidden.removeValue(forKey: id) != nil else { return true }
        marks.save(to: marksURL)
        AppLog.action("Session \(id) shown again", says: String(localized: "Сессия «\(item.session.displayProject)» снова в списке"))
        reload()
        return true
    }

    /// «Показать скрытые»: every hidden session back in the lists.
    func showHidden() {
        guard !marks.hidden.isEmpty else { return }
        marks.hidden.removeAll()
        marks.save(to: marksURL)
        AppLog.action("Hidden sessions shown", says: String(localized: "Скрытые сессии снова в списке"))
        reload()
    }

    enum DeleteRefusal: LocalizedError {
        case notHere, running
        var errorDescription: String? {
            switch self {
            case .notHere: String(localized: "Переписку удаляют на том компьютере, где идёт сессия.")
            case .running: String(localized: "Сессия ещё идёт: сначала завершите её.")
            }
        }
    }

    /// Deletes an ended session of this Mac: its conversation file goes to the Trash and its row away (the person
    /// confirmed it first, here or on the paired device that asked: `session.delete`).
    func deleteConversation(_ id: String) throws {
        guard let item = local(id) else { throw DeleteRefusal.notHere }
        guard item.state == .ended, !item.session.isInAntigravityApp else { throw DeleteRefusal.running }
        if let transcript = SessionTranscript.file(of: item.session) {
            try FileManager.default.trashItem(at: transcript, resultingItemURL: nil)
        }
        try? FileManager.default.removeItem(at: directory.appending(path: "\(id).json"))
        marks.titles[id] = nil
        marks.hidden[id] = nil
        marks.pinned.remove(id)
        marks.save(to: marksURL)
        AppLog.action("Session \(id) conversation deleted", says: String(localized: "Переписка сессии «\(item.session.displayProject)» удалена в Корзину"))
        items.removeAll { $0.id == id }
        hiddenItems.removeAll { $0.id == id }
        closedItems.removeAll { $0.id == id }
        loadedClosed.removeAll { $0.id == id }
        // Gone at once: asked again before the next reload, it is not found.
        loadedAll.removeAll { $0.id == id }
        reload()
    }

    /// The demo copy (`DemoMode`) shows sample sessions; it never starts the watcher, so they stay as they are.
    private var isDemo = false

    func showDemo(items: [Item], approvals: [String: ApprovalRequest]) {
        isDemo = true
        self.items = items
        self.approvals = approvals
    }

    /// «Разрешить» / «Отклонить» from the panel or a notification.
    func decide(requestID: String, allow: Bool) {
        answer(requestID: requestID, decision: allow ? .allow : .deny)
    }

    /// Sessions asked to stop after the step under way, until it ends.
    private(set) var stopping: Set<String> = []

    /// A Claude Code session of this Mac that answers now. One AI Hub Bar runs has «Стоп» instead: the caller knows those.
    nonisolated static func stopsAfterStep(_ item: Item) -> Bool {
        item.session.agent == .claudeCode && item.session.machine == nil && item.state == .running
    }

    @discardableResult func stopAfterStep(_ id: String) -> Bool {
        guard let item = items.first(where: { $0.id == id }), Self.stopsAfterStep(item), isDemo || SessionStops.ask(id, in: stopsDirectory) else { return false }
        stopping.insert(id)
        AppLog.info("Session \(id) asked to stop after its step")
        return true
    }

    /// Changed their mind before the step ended.
    func goOnAfterStep(_ id: String) {
        SessionStops.withdraw(id, in: stopsDirectory)
        stopping.remove(id)
    }

    /// The hook takes the note away with the step; an answer that is over needs none.
    private func settleStops(_ items: [Item]) {
        let left = stopping.filter { id in
            guard SessionStops.isAsked(id, in: stopsDirectory) else { return false }
            return items.contains { $0.id == id && ($0.state == .running || $0.state == .waiting) }
        }
        for id in stopping.subtracting(left) { SessionStops.withdraw(id, in: stopsDirectory) }
        if left != stopping { stopping = left }
    }

    private var stopsDirectory: URL { directory.deletingLastPathComponent().appending(path: "stops", directoryHint: .isDirectory) }

    /// «Ответить» on a question with options: one text per question.
    func answer(requestID: String, answers: [String]) {
        answer(requestID: requestID, decision: .answers(answers))
    }

    /// «Утвердить» a plan, or «Вернуть» it with what to change (empty — just returned).
    func answerPlan(requestID: String, change: String?) {
        let change = change?.trimmingCharacters(in: .whitespacesAndNewlines)
        answer(requestID: requestID, decision: change.map { $0.isEmpty ? .deny : .returnPlan($0) } ?? .approvePlan)
    }

    private func answer(requestID: String, decision: ApprovalDecision) {
        // One its card doesn't show whole is answered where the session is open; a plain «Разрешить» is no answer to a
        // question of an open session or to a plan, whoever sent it (the hook refuses it too).
        if let request = approvals.values.first(where: { $0.id == requestID }),
           request.thereOnly || (decision == .allow && request.plan != nil)
            || (request.thisMac && [.phone, .telegram].contains(ActionJournal.origin.place)) {
            AppLog.info("Request not answered (\(decision.logWord)): it needs its own card or this Mac")
            return
        }
        let allow = decision != .deny
        if isDemo {
            // No hook waits for the answer: the sample session just goes on, as a real one would.
            guard let request = approvals.values.first(where: { $0.id == requestID }) else { return }
            approvals[request.sessionID] = nil
            if let index = items.firstIndex(where: { $0.id == request.sessionID }) { items[index].state = .running }
            return
        }
        let asked = approvals.values.first { $0.id == requestID }
        if let machineID = asked?.machineID, machineID.hasPrefix(Mobile.linkMachinePrefix) {
            decideLinked(machineID, requestID, decision)
        } else if let machineID = asked?.machineID {
            decideRemotely(machineID, requestID, allow)
        } else if case .answers(let answers) = decision {
            guard ApprovalFiles.answer(requestID, answers: answers, in: approvalsDirectory) else { return }
        } else if case .approvePlan = decision {
            guard ApprovalFiles.answerPlan(requestID, change: nil, in: approvalsDirectory) else { return }
        } else if case .returnPlan(let change) = decision {
            guard ApprovalFiles.answerPlan(requestID, change: change, in: approvalsDirectory) else { return }
        } else {
            guard ApprovalFiles.decide(requestID, allow: allow, in: approvalsDirectory) else { return }
        }
        if let request = asked {
            approvals[request.sessionID] = nil
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["waiting-\(request.sessionID)"])
        }
        AppLog.info("Request answered from AI Hub Bar (\(decision.logWord))")
        if let request = asked {
            ActionJournal.record(.permissionAnswered, keys: [ActionJournal.askKey(request.id), ActionJournal.sessionKey(request.sessionID)],
                                 project: request.project, computer: computerName(request), title: request.tool,
                                 result: decision.journal)
        }
    }

    /// «Журнал»: a session seen for the first time while it is open, and one seen going from open to over.
    nonisolated static func journal(from before: [Item], to after: [Item], in directory: URL? = nil, now: Date = .now) {
        let known = Dictionary(before.map { ($0.id, $0.state) }) { first, _ in first }
        for item in after {
            let session = item.session
            func record(_ kind: JournalEvent.Kind, at: Date) {
                ActionJournal.record(kind, keys: [ActionJournal.sessionKey(session.id)], project: session.project ?? (session.cwd as NSString).lastPathComponent,
                                     computer: session.machine?.name, title: session.firstPrompt.map(Session.taskTitle), detail: session.agent.title,
                                     origin: kind == .sessionStarted ? .mac : .app, in: directory, now: at)
            }
            if known[item.id] == nil, item.state != .ended { record(.sessionStarted, at: session.startedAt ?? now) }
            if let was = known[item.id], was != .ended, item.state == .ended { record(.sessionEnded, at: now) }
        }
    }

    /// The other computer a request came from, as its session names it.
    private func computerName(_ request: ApprovalRequest) -> String? {
        guard request.machineID != nil else { return nil }
        return items.first { $0.id == request.sessionID }?.session.machine?.name
    }

    private func keepApprovalsAlive() {
        if approvalsEnabled() { ApprovalFiles.touchAlive() } else { ApprovalFiles.stopAlive() }
    }

    // MARK: - Loading (off the main actor)

    /// This Mac's session as its file is now, for a click on a notification or a widget: with the window Codex's service
    /// names for it, as in the list.
    func sessionNow(_ id: String) -> Session? {
        Self.loadItems(from: directory, now: .now, codex: codexWindows.look).first { $0.id == id }?.session
    }

    /// An open Codex session of this Mac: the service is asked while there is one.
    nonisolated static func needsCodex(_ item: Item) -> Bool {
        item.session.agent == .codex && item.session.machine == nil && item.state != .ended
    }

    nonisolated static func loadItems(from directory: URL, now: Date, codex: CodexLook = CodexLook()) -> [Item] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        let entries: [(session: Session, state: Session.State)] = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let session = try? decoder.decode(Session.self, from: data) else { return nil }
                let alive = codex.alive(session, process: session.claudePID.map(isClaudeProcessAlive))
                guard SessionRules.isVisible(session, isAlive: alive, now: now) else { return nil }
                return (codex.placed(session), SessionRules.effectiveState(session, isAlive: alive))
            }
        return SessionRules.sorted(entries).map { entry in
            let context = entry.state == .ended ? nil : entry.session.transcriptPath
                .flatMap { ContextUsage.lastRecord(transcript: URL(fileURLWithPath: $0)) }
                .map(ContextUsage.fraction)
            return Item(session: entry.session, state: entry.state, context: context)
        }
    }

    nonisolated static func loadResumable(from directory: URL, now: Date) -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        let sessions = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> Session? in
                guard let data = try? Data(contentsOf: url), let session = try? decoder.decode(Session.self, from: data) else { return nil }
                let exists = FileManager.default.fileExists(atPath: session.cwd)
                return SessionRules.isResumable(session, isAlive: session.claudePID.map(isClaudeProcessAlive), now: now, folderExists: exists)
                    ? session : nil
            }
        return sessions.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The Antigravity conversations AI Hub Bar ran itself: only it writes a row for one (`HostedRow`).
    nonisolated static func antigravityRan(in directory: URL) -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let session = try? JSONDecoder().decode(Session.self, from: data),
                  session.agent == .antigravity else { return nil }
            return session.id
        })
    }

    /// True when `pid` has a child process that started after `date` and is still there: the agent is waiting for a
    /// command it ran. Helpers the agent keeps from its start (MCP servers) are older than its last sign of life.
    nonisolated static func hasChildProcess(of pid: Int32, startedAfter date: Date) -> Bool {
        guard pid > 0 else { return false }
        var children = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), &children, Int32(children.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return false }
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return children.prefix(Int(bytes) / MemoryLayout<pid_t>.size).contains { child in
            var info = proc_bsdinfo()
            guard child > 0, proc_pidinfo(child, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            // The start is kept in whole seconds, the hook's time too: the same second counts as after.
            return TimeInterval(info.pbi_start_tvsec) >= date.timeIntervalSince1970.rounded(.down)
        }
    }

    /// True when `pid` exists and is still an agent's executable — Claude Code, Copilot or Codex CLI (guards against PID reuse).
    nonisolated static func isClaudeProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let name = (path as NSString).lastPathComponent
        return RunningSessions.sessionExecutableNames.contains(name)
    }

    nonisolated static func deleteOldFiles(in directory: URL, now: Date, keeping pinned: Set<String> = []) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for url in files where !pinned.contains(url.deletingPathExtension().lastPathComponent) {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > SessionRules.deleteAfter {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Watching

    private func watchDirectory() {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else {
            AppLog.error("Cannot watch \(directory.path)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Hooks often fire in bursts (Stop right after Notification); coalesce them.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            reloadScheduled = false
            reload()
        }
    }

    // MARK: - Notifications

    /// Once per wait: a permission request comes as two hook events (PermissionRequest, then Claude's own
    /// «needs your permission» notification) and an idle reminder rewrites the file again — none of that is a new wait.
    private func announceWaiting(_ items: [Item]) {
        let waiting = items.filter { $0.state == .waiting }
        let keys = Set(waiting.map(\.id))
        // Forget waits that are over, so the next wait of the same session notifies again.
        notified.formIntersection(keys)
        for item in waiting {
            let key = item.id
            guard !notified.contains(key) else { continue }
            notified.insert(key)
            // Do not replay old waits after an app restart.
            if Date.now.timeIntervalSince(item.session.updatedAt) < 600 {
                post(item.session)
            }
        }
    }

    /// Once per session: the context is nearly full, Claude will soon compact the conversation.
    private func announceFullContext(_ items: [Item]) {
        for item in items where (item.context ?? 0) >= ContextUsage.notifyAt && !contextNotified.contains(item.id) {
            contextNotified.insert(item.id)
            Notifier.post(
                id: "context-\(item.id)",
                title: String(localized: "Контекст почти заполнен — \(item.session.placeTitle)"),
                body: String(localized: "≈ \(Int(((item.context ?? 0) * 100).rounded())) %: скоро Claude сожмёт историю. Если задача большая — лучше начать новую сессию с кратким итогом."),
                target: .session(id: item.id)
            )
        }
    }

    /// Once per quiet stretch and once per repeated command.
    private func announceStuck(_ items: [Item]) {
        // A remote agent's own command is checked there by its helper (`busy`); this Mac's by its child processes.
        let busy = Dictionary(items.map { ($0.id, $0.busy) }, uniquingKeysWith: { first, _ in first })
        let alerts = stuck.evaluate(items.map { ($0.session, $0.state) }) { session, last in
            if session.machine != nil { return busy[session.id].flatMap { $0 } ?? false }
            return session.claudePID.map { Self.hasChildProcess(of: $0, startedAfter: last) } ?? false
        }
        stuckAlerts.note(alerts, running: Set(items.filter { $0.state == .running }.map(\.id)))
        for alert in alerts {
            guard let session = items.first(where: { $0.id == alert.sessionID })?.session else { continue }
            Notifier.post(id: "stuck-\(session.id)", title: StuckWatch.title(session), body: StuckWatch.body(alert.reason),
                          target: .session(id: session.id))
        }
    }

    private func post(_ session: Session) {
        if let request = approvals[session.id], !request.isPlain {
            // Answered by choosing, in the panel or the main window: the banner has no «Разрешить / Отклонить».
            Notifier.post(id: "waiting-\(session.id)", title: "\(request.asksQuestionTitle) — \(session.placeTitle)",
                          body: request.summary, target: .session(id: session.id))
            return
        }
        if let request = approvals[session.id] {
            Notifier.post(
                id: "waiting-\(session.id)",
                title: request.otherAgent != nil ? "\(request.asksTitle) — \(session.displayProject)"
                    : String(localized: "Claude просит разрешение — \(session.placeTitle)"),
                body: request.text,
                target: .approval(sessionID: session.id, requestID: request.id)
            )
            return
        }
        Notifier.post(
            id: "waiting-\(session.id)",
            title: session.agent == .claudeCode ? String(localized: "Claude ждёт ответа — \(session.placeTitle)")
                : String(localized: "\(session.agentName) ждёт ответа — \(session.placeTitle)"),
            body: session.message ?? session.task ?? String(localized: "Нужно ваше решение."),
            target: .session(id: session.id)
        )
    }
}

// MARK: - «Показать»

@MainActor
enum SessionActions {
    /// Set by the app: opens the conversation of a session AI Hub Bar runs itself (it has no terminal); false for
    /// any other session.
    static var openConversation: (_ sessionID: String) -> Bool = { _ in false }

    /// A finished Claude Code session goes on in Terminal, in its own folder.
    static func resume(_ session: Session, claudePath: String) {
        if let machine = session.machine {
            openRemotely(session, on: machine, run: SSHCommand.withKeychain("claude --resume \(SSHCommand.quote(session.id))"))
            return
        }
        let commandLine = ShellQuote.claudeResumeCommandLine(folder: session.cwd, claude: ClaudeLocator.resolve(configured: claudePath), sessionID: session.id)
        Task {
            do {
                try await TerminalLauncher.run(commandLine)
            } catch {
                AppLog.error("Resume session \(session.id): \(error.localizedDescription)")
            }
        }
    }

    /// Terminal.app sessions: bring the tab with the session's tty forward. Desktop-app sessions: open that session
    /// in Claude (just Claude if the app has no record of it); `claude` started in the Claude app's own terminal
    /// lives in Claude too, so Claude comes forward rather than Finder. Otherwise (or if the tab is gone): the folder.
    static func show(_ session: Session) {
        AppLog.info("Show session \(session.id) (\(session.entrypoint ?? "-"))")
        if session.machine == nil, openConversation(session.id) { return }
        if let machine = session.machine {
            openRemotely(session, on: machine, run: nil)
            return
        }
        Task {
            if session.isInTerminalApp, let tty = session.tty, await focusTerminalTab(tty: tty) {
                return
            }
            if session.entrypoint == "claude-desktop" || session.termProgram == "claude-desktop",
               let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
                if let link = desktopLink(cliSessionID: session.id) {
                    AppLog.info("Show session: Claude app link \(link.absoluteString)")
                    NSWorkspace.shared.open([link], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                } else {
                    AppLog.info("Show session: no Claude app record for \(session.id), opening Claude")
                    NSWorkspace.shared.openApplication(at: claude, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                }
                return
            }
            if session.isInAntigravityApp {
                // The one that is running; both keep the same conversations.
                let apps = ["com.google.GeminiMacOS", "com.google.antigravity"]
                let id = apps.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? apps[1]
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                    return
                }
            }
            ProjectActions.openInFinder(session.cwd)
        }
    }

    /// The shell line behind «Разрешить фоновые задачи»: `claude setup-token` exits with an error even after it showed
    /// the token, so the paste is asked for whatever its exit code. A long token can come pasted over several lines (the
    /// way Claude wrapped it): the lines that arrive within a second are joined.
    nonisolated static func allowBackgroundScript() -> String {
        // In single quotes for the shell there: a straight quote in a translation would end them.
        func note(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "’") + "'" }
        let ask = note(String(localized: "AI Hub Bar: скопируйте токен, который показал Claude, вставьте его сюда и нажмите Enter. Он останется только на этом компьютере."))
        let done = note(String(localized: "Готово: фоновые задачи на этом компьютере разрешены. Окно можно закрыть."))
        let failed = note(String(localized: "Токен не подошёл: нажмите «Разрешить фоновые задачи…» ещё раз."))
        // Claude's screen leaves Terminal in bracketed paste: a paste would come as ESC[200~…ESC[201~. It is switched off,
        // and the markers are dropped from what was read all the same. The paste stays visible — the token is on that
        // screen already, and with hidden input people paste again and again: only the first copy is kept.
        return "claude setup-token; printf '\\033[?2004l'; echo; echo \(ask); IFS= read -r token; "
            + "while IFS= read -r -t 1 more; do token=\"$token$more\"; done; "
            + "if printf '%s\\n' \"$token\" | tr -d ' \\r\\033' | sed -e 's/\\[20[01]~//g' -e 's/\\(.\\)sk-ant-.*/\\1/' "
            + "| python3 ~/\(RemoteScript.helperPath) save-token >/dev/null; "
            + "then echo; echo \(done); else echo; echo \(failed); fi"
    }

    /// «Разрешить фоновые задачи»: Terminal on that computer runs `claude setup-token` (the sign-in in that Mac's browser)
    /// and asks the person to paste the token it shows; the helper keeps it there only (`save-token`). This Mac never
    /// sees it.
    static func allowBackground(on machine: RemoteMachine) {
        let commandLine = SSHCommand.terminalCommandLine(host: machine.host, folder: "", run: allowBackgroundScript())
        Task {
            do {
                try await TerminalLauncher.run(commandLine)
            } catch {
                AppLog.error("Allow background on \(machine.name): \(error.localizedDescription)")
            }
        }
    }

    /// A new agent on another computer: Terminal opens `ssh -t` in the folder and starts it in the person's login
    /// shell there, so it is found on the PATH their own Terminal has.
    static func startRemotely(on machine: RemoteMachine, folder: String, agent: String) {
        guard ["claude", "codex"].contains(agent) else { return }
        let commandLine = SSHCommand.terminalCommandLine(host: machine.host, folder: folder, run: SSHCommand.withKeychain(agent))
        AppLog.action("Start \(agent) on \(machine.name)", says: String(localized: "Запуск \(agent) на \(machine.name)"))
        Task {
            do {
                try await TerminalLauncher.run(commandLine)
            } catch {
                AppLog.error("Start \(agent) on \(machine.name): \(error.localizedDescription)")
            }
        }
    }

    /// A session on another computer has no window here: Terminal opens `ssh` in its folder — with `claude --resume`
    /// for a finished one. A running one keeps its own terminal there; this is a second shell beside it.
    /// «Продолжить в Терминале» on a finished background task of another computer: its session (the run's id) resumed
    /// in Terminal over ssh, in the folder it worked in, after the keychain step a Mac needs over ssh.
    static func continueRun(_ runID: String, on machine: RemoteMachine, folder: String) {
        guard runID.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else { return }
        let commandLine = SSHCommand.terminalCommandLine(host: machine.host, folder: folder,
                                                         run: SSHCommand.withKeychain("claude --resume \(SSHCommand.quote(runID))"))
        Task {
            do {
                try await TerminalLauncher.run(commandLine)
            } catch {
                AppLog.error("Continue run \(runID): \(error.localizedDescription)")
            }
        }
    }

    private static func openRemotely(_ session: Session, on machine: SessionMachine, run command: String?) {
        // A computer seen through the relay has no ssh address here: its sessions are only looked at.
        guard !machine.host.isEmpty, !machine.id.hasPrefix(Mobile.linkMachinePrefix) else {
            AppLog.info("Open remote session \(session.id): \(machine.name) is linked through the relay, no ssh")
            return
        }
        let commandLine = SSHCommand.terminalCommandLine(host: machine.host, folder: session.cwd, run: command)
        Task {
            do {
                try await TerminalLauncher.run(commandLine)
            } catch {
                AppLog.error("Open remote session \(session.id): \(error.localizedDescription)")
            }
        }
    }

    /// Where the Claude desktop app keeps its Code sessions: `<account>/<org>/local_<id>.json`, each with the CLI's `cliSessionId`.
    nonisolated static let desktopSessionsDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Claude/claude-code-sessions")

    /// `claude://code/continue?session=local_…` for the desktop session that runs this CLI session, if the app knows it.
    nonisolated static func desktopLink(cliSessionID: String, in directory: URL = desktopSessionsDirectory) -> URL? {
        guard let id = desktopSessionID(cliSessionID: cliSessionID, in: directory) else { return nil }
        var link = URLComponents(string: "claude://code/continue")!
        link.queryItems = [URLQueryItem(name: "session", value: id)]
        return link.url
    }

    nonisolated static func desktopSessionID(cliSessionID: String, in directory: URL) -> String? {
        struct Record: Decodable {
            var sessionId: String
            var cliSessionId: String?
            var previousCliSessionIds: [String]?
            var isArchived: Bool?
        }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.isArchived != true,
                  record.cliSessionId == cliSessionID || record.previousCliSessionIds?.contains(cliSessionID) == true
            else { continue }
            return record.sessionId
        }
        return nil
    }

    nonisolated static let focusScript = [
        "on run argv",
        "set targetTTY to item 1 of argv",
        "if application \"Terminal\" is not running then return \"missing\"",
        "tell application \"Terminal\"",
        "repeat with w in windows",
        "repeat with t in tabs of w",
        "if tty of t is targetTTY then",
        "set selected tab of w to t",
        "set index of w to 1",
        "activate",
        "return \"found\"",
        "end if",
        "end repeat",
        "end repeat",
        "end tell",
        "return \"missing\"",
        "end run",
    ]

    nonisolated static func focusTerminalTab(tty: String) async -> Bool {
        let args = focusScript.flatMap { ["-e", $0] } + [tty]
        guard let result = try? await ProcessRunner.run("/usr/bin/osascript", args, timeout: .seconds(30)) else { return false }
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "found"
    }
}
