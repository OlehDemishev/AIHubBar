import AppKit
import SwiftUI

/// What a session or a task shows, in the 1.0 tokens (docs/design/tokens.json).
enum MainState {
    /// A session working with no tool call for this long looks stuck (as the panel says).
    static let quietAfter: TimeInterval = 10 * 60

    static func of(_ item: SessionStore.Item, now: Date) -> Design.State {
        switch item.state {
        case .running, .unknown:
            let last = item.session.lastToolAt ?? item.session.updatedAt
            return now.timeIntervalSince(last) >= quietAfter ? .stuck : .running
        case .waiting: return .waiting
        case .done: return .done
        case .ended: return .ended
        case .error: return .error
        }
    }

    /// The time beside the state. A session that works shows how long it has been going («работает · 57 мин»): «57 мин
    /// назад» there read as if it had stopped then. One that stopped shows when it did, not when it began.
    static func time(_ state: Design.State, started: Date?, stopped: Date?, now: Date) -> String? {
        guard state == .running || state == .waiting else { return (stopped ?? started).map { RelativeTime.ago($0, now: now) } }
        guard let started else { return nil }
        let seconds = now.timeIntervalSince(started)
        switch seconds {
        case ..<60: return nil
        case ..<3600: return String(localized: "\(Int(seconds / 60)) мин")
        case ..<86_400: return String(localized: "\(Int(seconds / 3600)) ч")
        default: return String(localized: "\(Int(seconds / 86_400)) дн")
        }
    }

    static func of(_ run: BackgroundRun) -> Design.State {
        switch run.state {
        case .running: .running
        case .succeeded: .done
        case .failed, .timedOut: .error
        case .stopped: .ended
        }
    }

    static func of(_ run: RemoteSnapshot.Run) -> Design.State {
        switch run.state {
        case .running: .running
        case .succeeded: .done
        case .failed: .error
        case .stopped: .ended
        }
    }

    static func title(_ state: Design.State) -> String {
        switch state {
        case .running: String(localized: "работает")
        case .waiting: String(localized: "ждёт вас")
        case .done: String(localized: "готово")
        case .ended: String(localized: "завершена")
        case .error: String(localized: "ошибка")
        case .stuck: String(localized: "застряла?")
        }
    }
}

/// A state's word on its colour: never the colour alone.
struct StateChip: View {
    let state: Design.State
    var title: String?

    var body: some View {
        Text(verbatim: title ?? MainState.title(state))
            .scaledFont(.caption, weight: .semibold)
            .foregroundStyle(state.chipText.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(state.chip.color))
    }
}

/// What the list can have chosen.
enum SessionPick: Hashable {
    case request(String)
    case session(String)
    case run(String)
    case remoteRun(machine: String, id: String)
    case linkedRun(pairing: String, id: String)
}

/// «Сессии и задачи» in variant D (chosen 2026-11-30): a search bar, the list in three parts — waiting for you,
/// working, done — the chosen item on the right, and its actions with their keys at the bottom. ↑ ↓ move through
/// the list, ⌘K finds, ⌘N starts a new session.
struct MainSessionsView: View {
    @Environment(SessionStore.self) private var sessions
    @Environment(RunStore.self) private var runs
    @Environment(RemoteMachines.self) private var remote
    @Environment(MobileLinks.self) private var links
    @Environment(HostedSessions.self) private var hosted
    @Environment(AppSettings.self) private var settings
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(ProjectStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""
    @State private var picked: SessionPick?
    /// A linked computer's task whose log is open, with the link it came through.
    @State private var linkedLog: LinkedLog?
    /// A local session whose conversation is open.
    @State private var conversation: ConversationTarget?
    /// A session's menu waiting on a title, a confirmation or a refusal.
    @State private var manageAsk: SessionManageAsk?
    /// «Новая сессия» is open.
    @State private var startsNew = false
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    /// «2 мин назад» moves on: the body reads this, and a task steps it every 30 seconds. The list itself is built in
    /// the body, so a session's change shows at once (inside a `TimelineView` it waited for the next tick).
    @State private var now = Date()
    @Environment(\.panelTextScale) private var scale

    private var thisMac: String { ThisMac.name }

    private func matches(_ texts: String?...) -> Bool {
        SearchWords.matches(search, in: texts)
    }

    // MARK: The list

    /// One row of the list, whatever it shows.
    struct Row: Identifiable {
        enum Kind {
            case request(ApprovalRequest)
            case session(SessionStore.Item)
            case run(BackgroundRun)
            case remoteRun(RemoteSnapshot.Run, machineID: String)
            /// A task of a computer seen through the relay, from its last state.
            case linkedRun(Mobile.LinkedRun, link: MobileLinks.Link)
        }

        let pick: SessionPick
        let kind: Kind
        let computer: String
        let colorIndex: Int
        var id: SessionPick { pick }
    }

    /// A row in its part of the list. The part is in the id: a lazy stack goes on drawing a row that moved to another
    /// `ForEach` under the same id as it last looked in the first (a finished session kept «работает»'s icon).
    struct PlacedRow: Identifiable {
        enum Part: Hashable { case waiting, working, done, closed }
        struct ID: Hashable {
            let part: Part
            let pick: SessionPick
        }

        let part: Part
        let row: Row
        var id: ID { ID(part: part, pick: row.pick) }
    }

    struct LinkedLog: Identifiable {
        let run: Mobile.LinkedRun
        let link: MobileLinks.Link
        var id: String { run.id }
    }

    struct Parts {
        var waiting: [Row] = []
        var working: [Row] = []
        var done: [Row] = []
        var doneToday = 0
        /// Closed sessions of this Mac and of the linked ones that can go on.
        var closed: [Row] = []
        var all: [Row] { waiting + working + done + closed }
    }

    private func parts(now: Date) -> Parts {
        var parts = Parts()
        let dayAgo = now.addingTimeInterval(-86_400)
        let requests = sessions.approvals.values.sorted { $0.created < $1.created }
            .filter { matches($0.project, $0.tool, $0.summary) }
        parts.waiting = requests.map { Row(pick: .request($0.id), kind: .request($0), computer: computerName($0.machineID), colorIndex: colorIndex($0.machineID)) }
        let asking = Set(requests.map(\.sessionID))

        let runIDs = Set(runs.runs.map(\.id))
        // Linked computers added over SSH as well bring their tasks from there.
        let linked = links.links.filter { !$0.viaSSH }.compactMap { link in links.computer(link.id).map { (link, $0) } }
        let linkedRuns = linked.flatMap { link, computer in computer.projects.flatMap(\.runs).map { (link, $0) } }
        let remoteRunIDs = Set(remote.runs.values.flatMap { $0 }.map(\.id) + linkedRuns.map(\.1.id))
        for item in sessions.items where !runIDs.contains(item.id) && !remoteRunIDs.contains(item.id) && !asking.contains(item.id) {
            guard matches(item.session.displayProject, item.session.task, item.session.worktreeName) else { continue }
            let machine = item.session.machine?.id
            let row = Row(pick: .session(item.id), kind: .session(item), computer: computerName(machine), colorIndex: colorIndex(machine))
            switch item.state {
            case .running, .waiting, .unknown: parts.working.append(row)
            case .done, .ended, .error:
                parts.done.append(row)
                if item.session.updatedAt > dayAgo { parts.doneToday += 1 }
            }
        }
        for run in runs.runs where run.state == .running || (run.finishedAt ?? run.startedAt) > dayAgo {
            guard matches(run.project, run.task) else { continue }
            let row = Row(pick: .run(run.id), kind: .run(run), computer: thisMac, colorIndex: 0)
            if run.state == .running { parts.working.append(row) } else { parts.done.append(row); parts.doneToday += 1 }
        }
        for machine in settings.remoteMachines where machine.isOn {
            for run in remote.runs[machine.id] ?? [] where run.state == .running || (run.finished ?? run.started ?? now) > dayAgo {
                guard matches(run.project, run.task) else { continue }
                let row = Row(pick: .remoteRun(machine: machine.id, id: run.id), kind: .remoteRun(run, machineID: machine.id),
                              computer: machine.title, colorIndex: colorIndex(machine.id))
                if run.state == .running { parts.working.append(row) } else { parts.done.append(row); parts.doneToday += 1 }
            }
        }
        for (link, run) in linkedRuns where run.state == .running || run.latest > dayAgo {
            guard matches(run.project, run.title, run.task) else { continue }
            let row = Row(pick: .linkedRun(pairing: link.id, id: run.id), kind: .linkedRun(run, link: link),
                          computer: link.name, colorIndex: colorIndex(Mobile.linkMachineID(link.computer)))
            if run.state == .running { parts.working.append(row) } else { parts.done.append(row); parts.doneToday += 1 }
        }
        parts.working.sort { Self.updated($0) > Self.updated($1) }
        parts.done.sort { Self.updated($0) > Self.updated($1) }
        parts.working = SessionRules.pinnedFirst(parts.working, waits: { _ in false }, pinned: Self.pinned)
        parts.done = SessionRules.pinnedFirst(parts.done, waits: { _ in false }, pinned: Self.pinned)
        let listed = Set(sessions.items.map(\.id)).union(runIDs).union(remoteRunIDs).union(asking)
        parts.closed = Self.closed(local: sessions.closedItems,
                                   linked: links.links.filter { !$0.viaSSH }.flatMap { links.closed(on: $0.id) }, listed: listed)
            .filter { matches($0.session.displayProject, $0.session.task, $0.session.worktreeName) }
            .map { item in
                let machine = item.session.machine
                return Row(pick: .session(item.id), kind: .session(item), computer: machine?.name ?? thisMac, colorIndex: colorIndex(machine?.id))
            }
        return parts
    }

    /// «Можно продолжить»: this Mac's closed sessions and the linked computers', those already in the list left out,
    /// newest first.
    static func closed(local: [SessionStore.Item], linked: [RemoteSnapshot.Entry], listed: Set<String>) -> [SessionStore.Item] {
        let all = local + linked.map { SessionStore.Item(session: $0.session, state: .ended) }
        var seen = listed
        let newest = all.sorted { $0.session.updatedAt > $1.session.updatedAt }.filter { seen.insert($0.id).inserted }
        return newest.filter(\.session.pinned) + newest.filter { !$0.session.pinned }.prefix(SessionRules.closedCount)
    }

    static func pinned(_ row: Row) -> Bool {
        if case .session(let item) = row.kind { item.session.pinned } else { false }
    }

    static func updated(_ row: Row) -> Date {
        switch row.kind {
        case .request(let request): Date(timeIntervalSince1970: request.created)
        case .session(let item): item.session.updatedAt
        case .run(let run): run.finishedAt ?? run.startedAt
        case .remoteRun(let run, _): run.finished ?? run.started ?? .distantPast
        case .linkedRun(let run, _): run.latest
        }
    }

    // MARK: The view

    var body: some View {
        let parts = parts(now: now)
        let chosen = chosenRow(in: parts)
        return VStack(spacing: 0) {
                SectionSearchBar(prompt: "Найти сессию, проект или задачу…", text: $search, focus: $searchFocused) {
                    BarStat(title: "Ждут вас", value: "\(parts.waiting.count)", tint: parts.waiting.isEmpty ? nil : Design.State.waiting.tint.color)
                    BarStat(title: "Работают", value: "\(parts.working.count)")
                    BarStat(title: "Готово сегодня", value: "\(parts.doneToday)")
                    PrimaryBarButton(title: "Новая", keys: ["⌘", "N"]) { startsNew = true }
                        .keyboardShortcut("n", modifiers: .command)
                        .padding(.leading, 4)
                }
                HStack(spacing: 0) {
                    list(parts, chosen: chosen, now: now)
                        .frame(maxWidth: .infinity)
                    PaneDivider(side: .trailing)
                    SessionInspector(row: chosen, now: now, openConversation: { conversation = $0 }, manage: { manageAsk = $0 })
                        .sidePaneFrame()
                }
                .sidePaneRow()
                .sheet(item: $conversation) { SessionConversationView(target: $0) }
                .sheet(isPresented: $startsNew) { NewSessionView() }
                .onChange(of: MainRoute.shared.conversation, initial: true) { openAsked() }
                .onChange(of: sessions.items.contains { $0.id == MainRoute.shared.conversation }) { openAsked() }
                ActionBar(note: note(for: chosen), actions: actions(for: chosen))
            }
            .background {
                // ⌘K: find.
                Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
            }
            .sectionBackground()
            .sessionManageSheets($manageAsk)
            .sheet(item: $linkedLog) { log in LinkedRunLogView(run: log.run, pairing: log.link.id, computer: log.link.name) }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    now = Date()
                }
            }
    }

    private func list(_ parts: Parts, chosen: Row?, now: Date) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !parts.waiting.isEmpty {
                    ListSectionTitle(title: String(localized: "Ждут вас"))
                    rows(parts.waiting, in: .waiting, chosen: chosen, now: now)
                }
                if !parts.working.isEmpty {
                    ListSectionTitle(title: String(localized: "Работают · \(parts.working.count)"))
                    rows(parts.working, in: .working, chosen: chosen, now: now)
                }
                if !parts.done.isEmpty {
                    ListSectionTitle(title: String(localized: "Готово · \(parts.done.count)"))
                    rows(parts.done, in: .done, chosen: chosen, now: now)
                }
                if !parts.closed.isEmpty {
                    ListSectionTitle(title: String(localized: "Можно продолжить · \(parts.closed.count)"))
                    rows(parts.closed, in: .closed, chosen: chosen, now: now)
                }
                if !sessions.hiddenItems.isEmpty {
                    Button("Показать скрытые · \(sessions.hiddenItems.count)") { sessions.showHidden() }
                        .buttonStyle(.plain)
                        .scaledFont(size: 12)
                        .foregroundStyle(Design.Base.secondary.color)
                        .padding(.horizontal, 12)
                        .padding(.top, 14)
                        .help("Скрытые сессии возвращаются и сами, когда снова работают или ждут вас")
                }
                if parts.all.isEmpty {
                    ContentUnavailableView(
                        search.isEmpty ? String(localized: "Сессий пока нет") : String(localized: "Ничего не нашлось"),
                        systemImage: "rectangle.stack")
                        .padding(.top, 80)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1, in: parts.all, from: chosen); return .handled }
        .onKeyPress(.upArrow) { move(-1, in: parts.all, from: chosen); return .handled }
    }

    private func move(_ step: Int, in rows: [Row], from chosen: Row?) {
        guard !rows.isEmpty else { return }
        let index = chosen.flatMap { row in rows.firstIndex { $0.pick == row.pick } } ?? -1
        picked = rows[min(max(index + step, 0), rows.count - 1)].pick
    }

    private func rows(_ rows: [Row], in part: PlacedRow.Part, chosen: Row?, now: Date) -> some View {
        ForEach(rows.map { PlacedRow(part: part, row: $0) }) { rowView($0.row, chosen: chosen, now: now) }
    }

    private func rowView(_ row: Row, chosen: Row?, now: Date) -> some View {
        PultSessionRow(row: row, isSelected: row.pick == chosen?.pick, now: now)
            .onTapGesture {
                picked = row.pick
                listFocused = true
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(row.pick == chosen?.pick ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { picked = row.pick }
            .contextMenu {
                if case .session(let item) = row.kind { SessionManageItems(item: item) { manageAsk = $0 } }
            }
    }

    /// The one picked; else what waits for you, else the first working one, else the newest.
    private func chosenRow(in parts: Parts) -> Row? {
        if let picked, let row = parts.all.first(where: { $0.pick == picked }) { return row }
        return parts.waiting.first ?? parts.working.first ?? parts.done.first ?? parts.closed.first
    }

    // MARK: The action bar

    /// Whether a closed session can go on from its conversation (`ConversationComposer` offers it by the same rule).
    private func goesOn(_ target: ConversationTarget) -> Bool {
        switch target.source {
        case .file: target.session.machine == nil && [.claudeCode, .codex, .antigravity].contains(target.session.agent)
        case .link(let pairing): links.sessionRow(target.session.id, on: pairing)?.resumable == true
        }
    }

    /// A conversation asked from outside the window (`MainRoute`), once its session is in the list.
    private func openAsked() {
        guard let id = MainRoute.shared.conversation,
              let item = sessions.items.first(where: { $0.id == id }) ?? sessions.closedItems.first(where: { $0.id == id }),
              let target = ConversationTarget.of(item.session, links: links) else { return }
        MainRoute.shared.conversation = nil
        conversation = target
    }

    private func note(for row: Row?) -> String {
        guard let row else { return "" }
        switch row.kind {
        case .request(let request): return String(localized: "Выбрано: запрос \(request.project ?? request.tool)")
        case .session(let item): return String(localized: "Выбрано: \(item.session.displayProject)")
        case .run(let run): return String(localized: "Выбрано: фоновая задача \(run.project)")
        case .remoteRun(let run, _): return String(localized: "Выбрано: фоновая задача \(run.project)")
        case .linkedRun(let run, let link):
            return link.online ? String(localized: "Выбрано: фоновая задача \(run.project)")
                : String(localized: "Выбрано: \(run.project) на \(link.name) · действия вернутся, когда он ответит")
        }
    }

    private func actions(for row: Row?) -> [BarAction] {
        guard let row else { return [] }
        switch row.kind {
        case .request(let request) where request.questions != nil:
            // Answered on the card in the side pane; the bar only declines.
            return [
                BarAction(id: "deny", title: String(localized: "Отклонить"), keys: ["⌘", "⌫"], shortcut: KeyboardShortcut(.delete, modifiers: .command),
                          isDestructive: true) { sessions.decide(requestID: request.id, allow: false) },
            ]
        case .request(let request):
            return [
                BarAction(id: "deny", title: String(localized: "Отклонить"), keys: ["⌘", "⌫"], shortcut: KeyboardShortcut(.delete, modifiers: .command),
                          isDestructive: true) { sessions.decide(requestID: request.id, allow: false) },
                BarAction(id: "allow", title: String(localized: "Разрешить"), keys: ["⌘", "↩"], shortcut: KeyboardShortcut(.return, modifiers: .command),
                          isMain: true) { sessions.decide(requestID: request.id, allow: true) },
            ]
        case .session(let item) where item.session.machine == nil && hosted.isHosted(item.id):
            // A session AI Hub Bar runs has no terminal: its conversation is where it is written to.
            var list = [BarAction(id: "finder", title: String(localized: "Показать в Finder"), keys: ["⇧", "⌘", "R"],
                                  shortcut: KeyboardShortcut("r", modifiers: [.command, .shift])) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.session.cwd)])
            }]
            if let target = ConversationTarget.of(item.session, links: links) {
                list.append(BarAction(id: "conversation", title: String(localized: "Переписка"), keys: ["⌘", "L"],
                                      shortcut: KeyboardShortcut("l", modifiers: .command), isMain: true) { conversation = target })
            }
            return list
        case .session(let item):
            let target = ConversationTarget.of(item.session, links: links)
            // A closed one goes on from its conversation; an open one is worked in where it is open.
            let goesOn = item.state == .ended && target.map(goesOn) == true
            var list = [BarAction(id: "terminal", title: String(localized: "Открыть в Терминале"), keys: ["⌘", "T"],
                                  shortcut: KeyboardShortcut("t", modifiers: .command), isMain: !goesOn) { SessionActions.show(item.session) }]
            if item.session.machine == nil {
                list.insert(BarAction(id: "finder", title: String(localized: "Показать в Finder"), keys: ["⇧", "⌘", "R"],
                                      shortcut: KeyboardShortcut("r", modifiers: [.command, .shift])) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.session.cwd)])
                }, at: 0)
            }
            if let target {
                list.insert(BarAction(id: "conversation", title: goesOn ? String(localized: "Продолжить") : String(localized: "Переписка"),
                                      keys: ["⌘", "L"], shortcut: KeyboardShortcut("l", modifiers: .command), isMain: goesOn) {
                    conversation = target
                }, at: goesOn ? list.count : list.count - 1)
            }
            return list
        case .run(let run):
            var list: [BarAction] = []
            if run.state == .running {
                list.append(BarAction(id: "stop", title: String(localized: "Остановить"), keys: ["⌘", "."],
                                      shortcut: KeyboardShortcut(".", modifiers: .command), isDestructive: true) { runs.stop(run.id) })
            }
            list.append(BarAction(id: "log", title: String(localized: "Журнал"), keys: ["⌘", "L"], shortcut: KeyboardShortcut("l", modifiers: .command),
                                  isMain: true) {
                runs.selectedLogRunID = run.id
                NSApp.activate()
                openWindow(.runLog)
            })
            return list
        case .remoteRun(let run, let machineID):
            var list: [BarAction] = []
            if run.state == .running {
                list.append(BarAction(id: "stop", title: String(localized: "Остановить"), keys: ["⌘", "."],
                                      shortcut: KeyboardShortcut(".", modifiers: .command), isDestructive: true) { remote.stopRun(run.id, machineID: machineID) })
            } else if run.branch != nil, run.pending, !run.tidied, let local = store.projects.first(where: { $0.name == run.project }),
                      remote.fetched[run.id] != .fetching, !Self.isFetched(remote.fetched[run.id]) {
                list.append(BarAction(id: "fetch", title: String(localized: "Забрать ветку"), keys: ["⌘", "B"], shortcut: KeyboardShortcut("b", modifiers: .command)) {
                    Task { await remote.fetchBranch(machineID: machineID, run: run, into: local.path) }
                })
            }
            list.append(BarAction(id: "log", title: String(localized: "Журнал"), keys: ["⌘", "L"], shortcut: KeyboardShortcut("l", modifiers: .command),
                                  isMain: true) {
                remote.logTarget = RemoteMachines.LogTarget(machineID: machineID, runID: run.id)
                NSApp.activate()
                openWindow(.remoteRunLog)
            })
            return list
        case .linkedRun(let run, let link):
            // Away: what it showed last, without actions — they go through it.
            guard link.online else { return [] }
            var list: [BarAction] = []
            if run.state == .running {
                list.append(BarAction(id: "stop", title: String(localized: "Остановить"), keys: ["⌘", "."],
                                      shortcut: KeyboardShortcut(".", modifiers: .command), isDestructive: true) { links.stop(run: run.id, on: link.id) })
            } else if run.branch != nil, run.state == .succeeded, links.fetches[run.id] != .fetching,
                      !RemoteFetchText.isDone(links.fetches[run.id]) {
                list.append(BarAction(id: "fetch", title: String(localized: "Забрать ветку"), keys: ["⌘", "B"], shortcut: KeyboardShortcut("b", modifiers: .command)) {
                    links.fetchBranch(run, on: link.id)
                })
            }
            list.append(BarAction(id: "log", title: String(localized: "Журнал"), keys: ["⌘", "L"], shortcut: KeyboardShortcut("l", modifiers: .command),
                                  isMain: true) { linkedLog = LinkedLog(run: run, link: link) })
            return list
        }
    }

    /// The branch is here already.
    static func isFetched(_ state: RemoteMachines.FetchState?) -> Bool {
        if case .done? = state { return true }
        return false
    }

    private func computerName(_ machineID: String?) -> String {
        guard let machineID else { return thisMac }
        if let added = settings.remoteMachines.first(where: { $0.id == machineID }) { return added.title }
        // A computer linked through the relay: the name its rows carry.
        return sessions.items.lazy.compactMap(\.session.machine).first { $0.id == machineID }?.name ?? machineID
    }

    private func colorIndex(_ machineID: String?) -> Int {
        guard let machineID else { return 0 }
        return MachineColor.index(for: machineID, in: settings.remoteMachines) + 1
    }
}

/// One row: its tile, what it is, the computer, how far along, when.
/// A pinned session's mark in a list.
struct PinMark: View {
    var body: some View {
        Image(systemName: "pin.fill").scaledFont(size: 10).foregroundStyle(Design.Base.secondary.color)
            .accessibilityLabel(Text("Закреплено"))
    }
}

private struct PultSessionRow: View {
    let row: MainSessionsView.Row
    let isSelected: Bool
    let now: Date
    @Environment(SessionStore.self) private var sessions
    @Environment(\.panelTextScale) private var scale

    /// The name in bold, then the rest in one line that ends in «…» when it runs out of room (separate pieces each
    /// squeezed to a few points showed broken letters at large scales).
    /// `branch` is the worktree, quieter than the rest; `mono` is a command, the only thing in the fixed-width font.
    private func nameLine(_ name: String, branch: String? = nil, mono: String? = nil, rest: String) -> some View {
        var text = Text(verbatim: name).fontWeight(.semibold).foregroundColor(Design.Base.text.color)
        if let branch, !branch.isEmpty {
            text = text + Text(verbatim: " / " + branch).foregroundColor(Design.Base.secondary.color.opacity(0.7))
        }
        if let mono, !mono.isEmpty {
            text = text + Text(verbatim: "  " + mono).font(.system(size: (12 * scale).rounded(), design: .monospaced))
                .foregroundColor(Design.Base.secondary.color)
        }
        if !rest.isEmpty { text = text + Text(verbatim: "  " + rest).foregroundColor(Design.Base.secondary.color) }
        // The figures and the computer's tag are laid out first; the name keeps a few letters whatever is left.
        return text.lineLimit(1).truncationMode(.tail)
            .frame(minWidth: 56 * scale, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
    }

    /// Another computer's name on its colour; nothing for this Mac, which most rows are.
    @ViewBuilder private var computer: some View {
        // Its own width, up to the tag's limit: the tag alone would take the whole limit from the text beside it.
        // In a narrow row only its colour, the dot the sidebar shows beside the computer, instead of pushing the
        // time out of the row.
        if row.colorIndex != 0 {
            ViewThatFits(in: .horizontal) {
                ComputerTag(name: row.computer, colorIndex: row.colorIndex).fixedSize()
                Circle().fill(Design.computer(row.colorIndex)).frame(width: 8 * scale, height: 8 * scale)
                    .help(row.computer)
                    .accessibilityLabel(Text(verbatim: row.computer))
            }
        }
    }

    /// The trailing columns, the same width in every row so the figures and the times stand under each other.
    private func metric(_ text: String, tint: Color? = nil, help: String? = nil) -> some View {
        Text(verbatim: text).scaledFont(size: 12, weight: tint == nil ? .regular : .medium).monospacedDigit()
            .foregroundStyle(tint ?? Design.Base.secondary.color)
            .lineLimit(1)
            .frame(width: 64 * scale, alignment: .trailing)
            .help(help ?? "")
    }

    private func time(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(size: 12).monospacedDigit()
            .foregroundStyle(Design.Base.secondary.color)
            .lineLimit(1)
            .frame(width: 88 * scale, alignment: .trailing)
    }

    var body: some View {
        ListRowFrame(isSelected: isSelected) {
            switch row.kind {
            case .request(let request):
                GlassTile.state(.waiting)
                nameLine(request.project ?? request.tool, mono: request.summary.isEmpty ? request.tool : request.summary, rest: "")
                computer
                Text("\(minutesLeft(request)) мин").scaledFont(size: 12).monospacedDigit().foregroundStyle(Design.Base.secondary.color)
                    .frame(width: 88 * scale, alignment: .trailing)
            case .session(let item):
                let state = MainState.of(item, now: now)
                GlassTile.state(state)
                if item.session.pinned { PinMark() }
                nameLine(item.session.displayProject, branch: item.session.worktreeName, rest: subtitle(item))
                computer
                metric(item.context.map { "\(Int(($0 * 100).rounded())) %" } ?? "", help: item.context == nil ? nil : String(localized: "Контекст"))
                time(RelativeTime.ago(item.session.updatedAt, now: now))
            case .run(let run):
                runCells(project: run.project, task: run.task, state: MainState.of(run), paused: run.isPaused,
                         date: run.finishedAt ?? run.startedAt)
            case .remoteRun(let run, _):
                runCells(project: run.project, task: run.task ?? "", state: MainState.of(run), paused: false,
                         date: run.finished ?? run.started ?? now)
            case .linkedRun(let run, _):
                runCells(project: run.project, task: run.title ?? run.task, state: LinkedComputerView.state(run),
                         paused: run.pausedByLimit, date: run.latest)
            }
        }
    }

    @ViewBuilder private func runCells(project: String, task: String, state: Design.State, paused: Bool, date: Date) -> some View {
        GlassTile(symbol: "moon.zzz.fill", top: Color(white: 0.32), bottom: Color(white: 0.2))
        nameLine(project, rest: String(localized: "в фоне") + (task.isEmpty ? "" : " · " + task))
        computer
        metric(paused ? String(localized: "на паузе") : MainState.title(state), tint: state.tint.color)
        time(RelativeTime.ago(date, now: now))
    }

    private func subtitle(_ item: SessionStore.Item) -> String {
        if item.state == .running || item.state == .unknown, let action = item.session.actionText { return action }
        if item.state == .waiting || item.state == .error, let message = item.session.message, !message.isEmpty {
            return Session.localizedMessage(message)
        }
        return item.session.task ?? ""
    }

    private func minutesLeft(_ request: ApprovalRequest) -> Int {
        max(0, Int((request.created + Double(ApprovalFiles.waitSeconds) - now.timeIntervalSince1970) / 60))
    }
}

/// The chosen item, on the right: what it is, what it does now, its plan, its context and changes.
private struct SessionInspector: View {
    let row: MainSessionsView.Row?
    let now: Date
    /// Opens a local session's whole conversation.
    var openConversation: (ConversationTarget) -> Void = { _ in }
    /// A session's menu asks the window for a title, a confirmation or shows a refusal.
    var manage: (SessionManageAsk) -> Void = { _ in }
    @Environment(SessionStore.self) private var sessions
    @Environment(SessionChangesStore.self) private var changesStore
    @Environment(RemoteMachines.self) private var remote
    @Environment(MobileLinks.self) private var links

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let row {
                    switch row.kind {
                    case .request(let request): requestDetail(request, row: row)
                    case .session(let item): sessionDetail(item, row: row)
                    case .run(let run):
                        runDetail(project: run.project, task: run.task, summary: run.summary, state: MainState.of(run),
                                  started: run.startedAt, finished: run.finishedAt, branch: run.worktreeBranch, row: row, failure: nil)
                    case .remoteRun(let run, _):
                        let failure: String? = if case .failed(let text)? = remote.fetched[run.id] { text } else { nil }
                        runDetail(project: run.project, task: run.task ?? "", summary: run.summary, state: MainState.of(run),
                                  started: run.started, finished: run.finished, branch: run.branch, row: row, failure: failure)
                    case .linkedRun(let run, _):
                        let failure: String? = if case .failed(let text)? = links.fetches[run.id] { text } else { nil }
                        runDetail(project: run.project, task: run.task, summary: run.summary, state: LinkedComputerView.state(run),
                                  started: run.started, finished: run.finished, branch: run.branch, row: row, failure: failure)
                    }
                } else {
                    ContentUnavailableView(String(localized: "Выберите сессию"), systemImage: "sidebar.right")
                        .padding(.top, 80)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Design.Base.text.color.opacity(0.015))
    }

    private func stateLine(_ text: String, _ state: Design.State, live: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(state.tint.color).frame(width: 7, height: 7).liveGlow(state.tint.color, on: live)
            Text(verbatim: text)
        }
        .scaledFont(size: 12, weight: .semibold)
        .foregroundStyle(state == .ended ? Design.Base.secondary.color : state.chipText.color)
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(size: 21, weight: .semibold).tracking(-0.4).fixedSize(horizontal: false, vertical: true)
    }

    private func mono(_ text: String) -> some View {
        Text(verbatim: text)
            .scaledFont(size: 12.5, design: .monospaced)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Design.Base.window.color.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).sectionCaption()
    }

    private func meta(_ parts: [String]) -> some View {
        Text(verbatim: parts.filter { !$0.isEmpty }.joined(separator: " · "))
            .scaledFont(size: 12, design: .monospaced)
            .foregroundStyle(Design.Base.secondary.color)
    }

    @ViewBuilder private func requestDetail(_ request: ApprovalRequest, row: MainSessionsView.Row) -> some View {
        let left = max(0, Int((request.created + Double(ApprovalFiles.waitSeconds) - now.timeIntervalSince1970) / 60))
        VStack(alignment: .leading, spacing: 8) {
            stateLine(String(localized: "Ждёт вашего ответа · осталось \(left) мин"), .waiting, live: true)
            title("\(request.project ?? request.tool) — \(request.questions == nil ? request.asksTitle : request.asksQuestionTitle)")
            meta([request.tool, row.computer])
        }
        if request.questions != nil {
            QuestionCard(request: request,
                         onAnswer: { sessions.answer(requestID: request.id, answers: $0) },
                         onDecline: { sessions.decide(requestID: request.id, allow: false) })
                .id(request.id)
        } else if !request.summary.isEmpty {
            mono(request.summary)
        }
        if let item = sessions.items.first(where: { $0.id == request.sessionID }) {
            if let task = item.session.task {
                VStack(alignment: .leading, spacing: 6) {
                    caption(String(localized: "Задача сессии"))
                    Text(verbatim: task).scaledFont(size: 13).foregroundStyle(Design.Base.secondary.color).lineLimit(4)
                }
            }
            plan(item)
        }
    }

    @ViewBuilder private func sessionDetail(_ item: SessionStore.Item, row: MainSessionsView.Row) -> some View {
        let state = MainState.of(item, now: now)
        VStack(alignment: .leading, spacing: 8) {
            stateLine(MainState.title(state) + (MainState.time(state, started: item.session.startedAt,
                                                             stopped: item.session.updatedAt == .distantPast ? nil : item.session.updatedAt,
                                                             now: now).map { " · " + $0 } ?? ""), state,
                      live: state == .running || state == .waiting)
            HStack(alignment: .firstTextBaseline) {
                title(item.session.displayProject)
                Spacer(minLength: 8)
                if SessionManageItems.manageable(item, links: links) {
                    Menu {
                        SessionManageItems(item: item, ask: manage)
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel(Text("Действия с сессией"))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Переименовать, завершить, скрыть")
                }
            }
            meta([item.session.worktreeName ?? "", item.session.agent.title, row.computer])
        }
        if let task = item.session.task {
            Text(verbatim: task).scaledFont(size: 13.5).foregroundStyle(Design.Base.secondary.color).lineLimit(5)
                .textSelection(.enabled)
        }
        if (item.state == .running || item.state == .unknown), let action = item.session.actionText {
            VStack(alignment: .leading, spacing: 6) {
                caption(String(localized: "Сейчас"))
                mono(action)
            }
        }
        if let target = ConversationTarget.of(item.session, links: links) {
            ConversationPreview(target: target) { openConversation(target) }
                .id(item.id)
        }
        plan(item)
        let changes = changes(of: item)
        HStack(spacing: 10) {
            DetailTile(title: "Контекст") {
                Text(verbatim: item.context.map { "\(Int(($0 * 100).rounded())) %" } ?? "—")
                    .scaledFont(size: 18, weight: .semibold).monospacedDigit()
                ThinBar(fraction: item.context ?? 0)
            }
            DetailTile(title: "Изменения") {
                if let changes, !changes.isEmpty {
                    let added = changes.files.compactMap(\.added).reduce(0, +)
                    let removed = changes.files.compactMap(\.removed).reduce(0, +)
                    // One line in a narrow pane: smaller figures rather than «+21» over «9».
                    (Text(verbatim: "+\(added)").foregroundColor(Design.State.done.tint.color)
                        + Text(verbatim: "  −\(removed)").foregroundColor(Design.State.error.tint.color))
                        .scaledFont(size: 18, weight: .semibold).monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("файлов: \(changes.files.count)").scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color)
                } else {
                    Text(verbatim: "—").scaledFont(size: 18, weight: .semibold)
                }
            }
        }
        if let changes, !changes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(changes.files.prefix(8)) { file in
                    HStack {
                        Text(verbatim: (file.path as NSString).lastPathComponent).lineLimit(1)
                        Spacer()
                        if file.isNew {
                            Text("новый").foregroundStyle(Design.State.done.tint.color)
                        } else {
                            Text(verbatim: "+\(file.added ?? 0)").foregroundStyle(Design.State.done.tint.color)
                            Text(verbatim: "−\(file.removed ?? 0)").foregroundStyle(Design.State.error.tint.color)
                        }
                    }
                    .scaledFont(size: 12, design: .monospaced)
                }
                if changes.files.count > 8 {
                    Text("и ещё \(changes.files.count - 8)").scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
        Color.clear.frame(height: 0)
            .task(id: item.id) {
                if item.session.machine == nil, item.state != .ended {
                    await changesStore.refresh(folder: item.session.cwd, since: item.session.startedAt)
                }
            }
    }

    /// Claude's own plan for the session (its todo list), as a line of steps: done, under way, still to do.
    @ViewBuilder private func plan(_ item: SessionStore.Item) -> some View {
        if !item.session.todos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                caption(String(localized: "План сессии"))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(item.session.todos.prefix(8).enumerated()), id: \.offset) { index, todo in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                planDot(todo.status)
                                if index < min(item.session.todos.count, 8) - 1 {
                                    Rectangle().fill(Design.Base.text.color.opacity(0.08)).frame(width: 1).frame(maxHeight: .infinity)
                                }
                            }
                            .frame(width: 10)
                            Text(verbatim: todo.content)
                                .scaledFont(size: 12.5)
                                .foregroundStyle(todo.status == .completed ? Design.Base.secondary.color : Design.Base.text.color)
                                .strikethrough(todo.status == .completed, color: Design.Base.secondary.color.opacity(0.6))
                                .padding(.bottom, 10)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func planDot(_ status: SessionTodo.Status) -> some View {
        Group {
            switch status {
            case .completed: Circle().fill(Design.State.done.tint.color)
            case .inProgress: Circle().fill(Design.State.running.tint.color).liveGlow(Design.State.running.tint.color)
            case .pending: Circle().strokeBorder(Design.Base.secondary.color, lineWidth: 1.5)
            }
        }
        .frame(width: 9, height: 9)
        .padding(.top, 4)
    }

    @ViewBuilder private func runDetail(project: String, task: String, summary: String?, state: Design.State, started: Date?, finished: Date?,
                                        branch: String?, row: MainSessionsView.Row, failure: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            stateLine(MainState.title(state) + (MainState.time(state, started: started, stopped: finished, now: now).map { " · " + $0 } ?? ""),
                      state, live: state == .running)
            title(project)
            meta([String(localized: "фоновая задача"), branch ?? "", row.computer])
        }
        if !task.isEmpty {
            Text(verbatim: task).scaledFont(size: 13.5).foregroundStyle(Design.Base.secondary.color).lineLimit(6).textSelection(.enabled)
        }
        if let summary, !summary.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                caption(String(localized: "Итог"))
                Text(verbatim: summary).scaledFont(size: 13).textSelection(.enabled)
            }
        }
        if let failure {
            Text(verbatim: failure).scaledFont(size: 12).foregroundStyle(Design.State.error.tint.color)
        }
    }

    private func changes(of item: SessionStore.Item) -> SessionChanges? {
        if item.session.machine != nil { return item.remoteChanges }
        return changesStore.changes(folder: item.session.cwd, since: item.session.startedAt)
    }
}

/// The end of a local session's conversation in the inspector: the last things said, and the way to all of it.
private struct ConversationPreview: View {
    let target: ConversationTarget
    let open: () -> Void
    @Environment(MobileLinks.self) private var links
    @State private var feed = ConversationFeed()

    private var last: [SessionTranscript.Entry] {
        Array(feed.entries.filter { $0.kind == .user || $0.kind == .assistant }.suffix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Переписка").sectionCaption()
                Spacer()
                Button(action: open) {
                    HStack(spacing: 4) {
                        Text("Вся переписка")
                        Text(verbatim: "⌘L").foregroundStyle(Design.Base.secondary.color)
                    }
                    .scaledFont(size: 12, weight: .medium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Design.Base.action.color)
            }
            if last.isEmpty {
                Text(verbatim: feed.problem ?? String(localized: "Пока ничего не сказано"))
                    .scaledFont(size: 12.5).foregroundStyle(Design.Base.secondary.color)
            }
            ForEach(last) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.kind == .user ? "Вы" : "Агент").sectionCaption()
                    Text(verbatim: entry.text)
                        .scaledFont(size: 12.5)
                        .foregroundStyle(entry.kind == .user ? Design.Base.text.color : Design.Base.secondary.color)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: open)
        .task(id: target.id) { await feed.follow(target, links: links, whole: false, every: .seconds(2)) }
    }
}
