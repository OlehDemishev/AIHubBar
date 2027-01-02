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
/// working, done — the chosen session's conversation beside it (SPEC-session-window, stage 3), and its actions with their
/// keys at the bottom. ↑ ↓ move through the list, ⌘K finds, ⌘N starts a new session, ⌘L goes to the field.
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
    /// The session the main part shows: its row may turn into a request and back, and stays chosen.
    @State private var shown: String?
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
                                   linked: links.links.filter { !$0.viaSSH }.flatMap { links.closed(on: $0.id) }, listed: listed,
                                   keeping: [shown, MainRoute.shared.conversation].compactMap { $0 })
            .filter { matches($0.session.displayProject, $0.session.task, $0.session.worktreeName) }
            .map { item in
                let machine = item.session.machine
                return Row(pick: .session(item.id), kind: .session(item), computer: machine?.name ?? thisMac, colorIndex: colorIndex(machine?.id))
            }
        return parts
    }

    /// «Можно продолжить»: this Mac's closed sessions and the linked computers', those already in the list left out,
    /// newest first. `keeping` — the one being read or asked for stays however old it is.
    static func closed(local: [SessionStore.Item], linked: [RemoteSnapshot.Entry], listed: Set<String>, keeping: [String] = []) -> [SessionStore.Item] {
        let all = local + linked.map { SessionStore.Item(session: $0.session, state: .ended) }
        var seen = listed
        let newest = all.sorted { $0.session.updatedAt > $1.session.updatedAt }.filter { seen.insert($0.id).inserted }
        let rest = newest.filter { !$0.session.pinned }
        return newest.filter(\.session.pinned) + rest.prefix(SessionRules.closedCount)
            + rest.dropFirst(SessionRules.closedCount).filter { keeping.contains($0.id) }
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
                        .frame(width: Self.listWidth * min(scale, 1.2))
                    Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                    main(chosen)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .onChange(of: chosen?.pick, initial: true) { stay(on: chosen) }
                .sheet(isPresented: $startsNew) { NewSessionView() }
                .onChange(of: MainRoute.shared.conversation, initial: true) { openAsked(in: parts) }
                .onChange(of: parts.all.map(\.pick)) { openAsked(in: parts) }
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

    /// The list's width (SPEC-session-window, «Layout»).
    private static let listWidth: CGFloat = 292

    /// The session a row is about, with its conversation; nil for a task and for a session this Mac can't read.
    private func conversation(of row: Row?) -> (item: SessionStore.Item, target: ConversationTarget)? {
        let item: SessionStore.Item? = switch row?.kind {
        case .session(let item): item
        case .request(let request): sessions.items.first { $0.id == request.sessionID }
        default: nil
        }
        guard let item, let target = ConversationTarget.of(item.session, links: links) else { return nil }
        return (item, target)
    }

    @ViewBuilder private func main(_ row: Row?) -> some View {
        if let row, let open = conversation(of: row) {
            ConversationPane(target: open.target, item: open.item, computer: row.computer, now: now) { manageAsk = $0 }
                .id(open.target.id)
        } else {
            SessionInspector(row: row, now: now, manage: { manageAsk = $0 })
        }
    }

    /// What is read stays on screen while the list moves under it: the first choice is kept until the person's own.
    private func stay(on row: Row?) {
        guard let row else { return }
        picked = row.pick
        shown = Self.session(of: row)
    }

    static func session(of row: Row) -> String? {
        switch row.kind {
        case .session(let item): item.id
        case .request(let request): request.sessionID
        default: nil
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
        // Its session asked something, or was answered: the same conversation under another row.
        if let shown, let row = parts.all.first(where: { Self.session(of: $0) == shown }) { return row }
        return parts.waiting.first ?? parts.working.first ?? parts.done.first ?? parts.closed.first
    }

    // MARK: The action bar

    /// Whether a closed session can go on from its conversation (`ConversationComposer` offers it by the same rule).
    private func goesOn(_ target: ConversationTarget) -> Bool {
        switch target.source {
        case .file: target.session.machine == nil && [.claudeCode, .codex, .antigravity].contains(target.session.agent) && !target.session.isInAntigravityApp
        case .link(let pairing): links.sessionRow(target.session.id, on: pairing)?.resumable == true
        }
    }

    /// A conversation asked from outside (`MainRoute`), once its session is in the list.
    private func openAsked(in parts: Parts) {
        guard let id = MainRoute.shared.conversation else { return }
        // A search would hide it.
        if !search.isEmpty { search = "" }
        guard let row = parts.all.first(where: { Self.session(of: $0) == id }) else { return }
        MainRoute.shared.conversation = nil
        picked = row.pick
        shown = id
        ConversationDrafts.shared.focus = id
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

    private func sessionActions(_ item: SessionStore.Item) -> [BarAction] {
        var list: [BarAction] = []
        if item.session.machine == nil {
            list.append(BarAction(id: "finder", title: String(localized: "Показать в Finder"), keys: ["⇧", "⌘", "R"],
                                  shortcut: KeyboardShortcut("r", modifiers: [.command, .shift])) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.session.cwd)])
            })
        }
        let target = ConversationTarget.of(item.session, links: links)
        let goesOn = item.state == .ended && target.map(goesOn) == true
        let writes = goesOn || target?.writing(hosted: hosted, sessions: sessions, links: links) ?? .none != .none
        // A session AI Hub Bar runs has no terminal; an open one is worked in where it is open.
        if item.session.machine != nil || !hosted.isHosted(item.id) {
            list.append(BarAction(id: "terminal", title: item.session.isInAntigravityApp ? String(localized: "Открыть приложение") : String(localized: "Открыть в Терминале"), keys: ["⌘", "T"],
                                  shortcut: KeyboardShortcut("t", modifiers: .command), isMain: !writes) { SessionActions.show(item.session) })
        }
        if writes {
            list.append(BarAction(id: "write", title: goesOn ? String(localized: "Продолжить") : String(localized: "Написать"),
                                  keys: ["⌘", "L"], shortcut: KeyboardShortcut("l", modifiers: .command), isMain: true) {
                ConversationDrafts.shared.focus = item.id
            })
        }
        return list
    }

    private func actions(for row: Row?) -> [BarAction] {
        guard let row else { return [] }
        switch row.kind {
        case .request where conversation(of: row) != nil:
            // Answered on the card under the conversation, which has the keys.
            return conversation(of: row).map { sessionActions($0.item) } ?? []
        case .request(let request) where request.thereOnly || request.plan != nil:
            // Answered on its card, or where the session is open.
            return []
        case .request(let request) where request.questions != nil:
            // Answered on the card in the main part; the bar only declines.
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
        case .session(let item): return sessionActions(item)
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

/// A pinned session's mark in a list.
struct PinMark: View {
    var body: some View {
        Image(systemName: "pin.fill").scaledFont(size: 10).foregroundStyle(Design.Base.secondary.color)
            .accessibilityLabel(Text("Закреплено"))
    }
}

/// A session or a task in the list beside the conversation: its name and when, under it what it does and where.
private struct PultSessionRow: View {
    let row: MainSessionsView.Row
    let isSelected: Bool
    let now: Date
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        ListRowFrame(isSelected: isSelected, height: 52) {
            switch row.kind {
            case .request(let request):
                GlassTile.state(.waiting)
                lines(request.project ?? request.tool, time: String(localized: "\(minutesLeft(request)) мин"),
                      second: request.summary.isEmpty ? request.tool : request.summary, mono: !request.summary.isEmpty)
            case .session(let item):
                GlassTile.state(MainState.of(item, now: now))
                lines(item.session.displayProject, branch: item.session.worktreeName, pinned: item.session.pinned,
                      time: RelativeTime.ago(item.session.updatedAt, now: now), second: subtitle(item),
                      metric: item.context.map { "\(Int(($0 * 100).rounded())) %" }, help: String(localized: "Контекст"))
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

    private func lines(_ name: String, branch: String? = nil, pinned: Bool = false, time: String, second: String, mono: Bool = false,
                       metric: String? = nil, tint: Color? = nil, help: String = "") -> some View {
        var title = Text(verbatim: name).fontWeight(.semibold).foregroundColor(Design.Base.text.color)
        if let branch, !branch.isEmpty {
            title = title + Text(verbatim: " / " + branch).foregroundColor(Design.Base.secondary.color.opacity(0.7))
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if pinned { PinMark() }
                title.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: time).scaledFont(size: 11.5).monospacedDigit().foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(1).fixedSize()
            }
            HStack(spacing: 6) {
                Text(verbatim: second).scaledFont(size: 12, design: mono ? .monospaced : .default)
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                // Another computer's name on its colour; nothing for this Mac, which most rows are.
                if row.colorIndex != 0 { ComputerTag(name: row.computer, colorIndex: row.colorIndex).fixedSize().frame(maxWidth: 110 * scale) }
                if let metric {
                    Text(verbatim: metric).scaledFont(size: 11.5, weight: tint == nil ? .regular : .medium).monospacedDigit()
                        .foregroundStyle(tint ?? Design.Base.secondary.color).lineLimit(1).fixedSize().help(help)
                }
            }
        }
    }

    private func runCells(project: String, task: String, state: Design.State, paused: Bool, date: Date) -> some View {
        Group {
            GlassTile(symbol: "moon.zzz.fill", top: Color(white: 0.32), bottom: Color(white: 0.2))
            lines(project, time: RelativeTime.ago(date, now: now), second: String(localized: "в фоне") + (task.isEmpty ? "" : " · " + task),
                  metric: paused ? String(localized: "на паузе") : MainState.title(state), tint: state.tint.color)
        }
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
