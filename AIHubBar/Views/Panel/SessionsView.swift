import SwiftUI

/// One line of the «Сессии» block: a hook-tracked session, a background run, or both (same id).
struct SessionRow: Identifiable, Equatable {
    var id: String
    var project: String
    var worktree: String?
    var task: String?
    var startedAt: Date?
    var endedAt: Date?
    var state: Session.State
    var context: Double?
    var message: String?
    var session: Session?
    var run: BackgroundRun?
    /// The other computer a session runs on (`Session.machine`); nil on this Mac.
    var machine: String?
    /// A remote session's changed files, read there by its helper.
    var remoteChanges: SessionChanges?
    /// The other computer's id (`RemoteMachine.id`): its colour and its group in «На других компьютерах».
    var machineID: String?

    /// When the person last gave this row work: the session's last turn, or a background run's start.
    var lastTurn: Date { session.map(SessionRules.lastTurn) ?? startedAt ?? .distantPast }

    /// Sessions from hooks, joined with background runs by id; runs without a session file (hooks off) are added.
    static func rows(sessions: [SessionStore.Item], runs: [BackgroundRun], now: Date = .now) -> [SessionRow] {
        // A Codex run's hook session is named by its thread id, Claude's by the run's own id.
        let runsByID = Dictionary(runs.flatMap { run in [run.id, run.threadID].compactMap { $0 }.map { ($0, run) } }, uniquingKeysWith: { first, _ in first })
        var rows = sessions.map { item -> SessionRow in
            let run = runsByID[item.id]
            let s = item.session
            return SessionRow(
                id: item.id, project: s.displayProject, worktree: s.worktreeName,
                task: run?.task ?? s.task, startedAt: run?.startedAt ?? s.startedAt,
                endedAt: run?.finishedAt ?? (item.state == .ended ? s.updatedAt : nil),
                // A run's own result (error, time limit) is more precise than the hook's «готово».
                state: run.map { $0.state == .running ? item.state : $0.state.sessionState } ?? item.state,
                context: item.context,
                message: item.state == .waiting ? s.message : run?.summary,
                session: s, run: run, machine: s.machine?.name, remoteChanges: item.remoteChanges, machineID: s.machine?.id
            )
        }
        let shown = Set(rows.map(\.id) + rows.compactMap { $0.run?.id })
        for run in runs where !shown.contains(run.id) {
            let recent = run.finishedAt.map { now.timeIntervalSince($0) < SessionRules.keepEndedFor } ?? true
            guard run.state == .running || recent else { continue }
            rows.append(SessionRow(
                id: run.id, project: run.project,
                worktree: run.worktreeBranch.map { _ in (run.folder as NSString).lastPathComponent },
                task: run.task, startedAt: run.startedAt, endedAt: run.finishedAt,
                state: run.state.sessionState, context: nil, message: run.summary, session: nil, run: run
            ))
        }
        // The same floating order as the sessions (`SessionRules.sorted`), with the background runs in it.
        let floating = rows.enumerated().sorted {
            let (a, b) = ($0.element, $1.element)
            if (a.state == .waiting) != (b.state == .waiting) { return a.state == .waiting }
            if a.state == .waiting { return $0.offset < $1.offset }
            return a.lastTurn != b.lastTurn ? a.lastTurn > b.lastTurn : $0.offset < $1.offset
        }.map(\.element)
        return SessionRules.pinnedFirst(floating, waits: { $0.state == .waiting }, pinned: { $0.session?.pinned == true })
    }
}

/// «Сессии» block at the top of the panel (docs/specs/SPEC.md §2.3).
struct SessionsView: View {
    @Environment(\.panelCalm) private var panelCalm
    let rows: [SessionRow]
    /// Recent Codex and Copilot conversations (SPEC-ai-services stages 5–6), under Claude's sessions.
    var others: [AgentThread] = []
    /// Finished Claude Code sessions that can be continued.
    var resumable: [Session] = []
    @AppStorage(StorageKey.recentSessionsExpanded) private var showsResumable = false
    @Environment(LaunchController.self) private var launcher
    @Environment(RunStore.self) private var runs
    @Environment(BatchRunner.self) private var batches
    @Environment(RemoteMachines.self) private var remote
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    @AppStorage("remoteSessionsCollapsed") private var remoteCollapsed = false
    /// «Остановить все» was pressed once and waits for the second click, as a row's own stop does.
    @State private var confirmingStopAll = false

    private var waiting: Int { rows.filter { $0.state == .waiting }.count }
    /// Finished rows stay listed for a while and aren't counted.
    private var working: Int { rows.filter { $0.state == .running }.count }
    @AppStorage(StorageKey.collapsedBlocks) private var collapsedRaw = ""

    /// «Новая сессия на …»: an agent started in a folder of another computer, in Terminal over ssh.
    private var startRemote: some View {
        Menu {
            ForEach(remote.startable, id: \.machine.id) { place in
                Menu {
                    ForEach(place.projects, id: \.self) { project in
                        if place.agents.claude && place.agents.codex {
                            Menu {
                                Button { SessionActions.startRemotely(on: place.machine, folder: project.path, agent: "claude") } label: { Text(verbatim: "Claude Code") }
                                Button { SessionActions.startRemotely(on: place.machine, folder: project.path, agent: "codex") } label: { Text(verbatim: "Codex") }
                            } label: { Text(verbatim: project.name) }
                        } else {
                            Button {
                                SessionActions.startRemotely(on: place.machine, folder: project.path, agent: place.agents.claude ? "claude" : "codex")
                            } label: { Text(verbatim: project.name) }
                        }
                    }
                } label: { Text(verbatim: place.machine.name.isEmpty ? place.machine.host : place.machine.name) }
            }
        } label: {
            Image(systemName: "plus.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Новая сессия на другом компьютере: Терминал откроет ssh в выбранной папке и запустит агента там"))
        .accessibilityLabel(String(localized: "Новая сессия на другом компьютере"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                BlockTitle(block: .sessions, title: "Сессии агентов")
                if working > 0 {
                    // Not a bare number: finished rows stay listed below, so «3» beside five rows reads as a mistake.
                    Text("работают: \(working)")
                        .scaledFont(.caption, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(Design.Base.secondary.color)
                }
                if waiting > 0 {
                    Text("ждут ответа: \(waiting)")
                        .scaledFont(.caption, weight: .medium)
                        .foregroundStyle(.attention)
                }
                Spacer(minLength: 0)
                // One task has its own stop button in its row; this is for stopping several at once.
                if runs.running.count >= 2 { stopAll }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)

            if !PanelBlock.collapsed(in: collapsedRaw).contains(.sessions) {
                ForEach(localRows) { row in
                    SessionRowView(row: row, waitingRows: waitingIDs)
                }
                // Waiting launches live here, with what is running: the menu bar counts them whatever else is shown.
                ForEach(launcher.queued) { item in
                    QueuedRow(item: item)
                        .padding(.horizontal, 8)
                }
                ForEach(others) { thread in
                    AgentThreadRow(thread: thread)
                }
                if !resumable.isEmpty {
                    Button {
                        withAnimation(panelCalm ? nil : .snappy(duration: 0.2)) { showsResumable.toggle() }
                    } label: {
                        // A part of the list, titled like the blocks (design D): grey, the arrow after the words.
                        HStack(spacing: 4) {
                            Text("Недавно завершённые")
                                .scaledFont(size: 11.5, weight: .semibold)
                            Image(systemName: "chevron.right")
                                .scaledFont(size: 8.5, weight: .bold)
                                .rotationEffect(.degrees(showsResumable ? 90 : 0))
                                .flipsForRightToLeftLayoutDirection(true)
                            Spacer()
                        }
                        .foregroundStyle(Design.Base.secondary.color)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    if showsResumable {
                        ForEach(resumable) { session in
                            ResumableSessionRow(session: session)
                        }
                    }
                }
                if showsRemoteSection { remoteSection }
            }
        }
        .padding(4)
    }

    // MARK: - On the other computers

    private var localRows: [SessionRow] { rows.filter { $0.machineID == nil } }
    private var remoteRows: [SessionRow] { rows.filter { $0.machineID != nil } }
    private var waitingIDs: [String] { rows.filter { $0.state == .waiting }.map(\.id) }

    /// There while a computer is added (or one still shows a session): nothing changes for one Mac alone.
    private var showsRemoteSection: Bool {
        settings.remoteMachines.contains(where: \.isOn) || !remoteRows.isEmpty || remote.runs.values.contains { !$0.isEmpty }
    }

    /// Background tasks on the other computers: running ones first, then by when they started, newest on top.
    private func remoteRuns(_ machineID: String) -> [RemoteSnapshot.Run] {
        (remote.runs[machineID] ?? []).sorted {
            if ($0.state == .running) != ($1.state == .running) { return $0.state == .running }
            return ($0.started ?? .distantPast) > ($1.started ?? .distantPast)
        }
    }

    private var remoteItemCount: Int { remoteRows.count + remote.runs.values.reduce(0) { $0 + $1.count } }

    /// The computers with sessions or background tasks, in Settings' order, each with its rows and tasks.
    private var remoteGroups: [(machine: RemoteMachine?, id: String, rows: [SessionRow], runs: [RemoteSnapshot.Run])] {
        // A background task's own session (its hook fires there too, under the run's id) is the task's row, not a second one.
        let runIDs = Set(remote.runs.flatMap { machine, runs in runs.map { machine + "/" + $0.id } })
        let sessions = remoteRows.filter { !runIDs.contains(($0.machineID ?? "") + "/" + $0.id) }
        let byID = Dictionary(grouping: sessions) { $0.machineID ?? "" }
        let ids = Set(byID.keys).union(remote.runs.filter { !$0.value.isEmpty }.keys)
        let known = settings.remoteMachines.filter { ids.contains($0.id) }.map { machine in
            (Optional(machine), machine.id, byID[machine.id] ?? [], remoteRuns(machine.id))
        }
        let others = ids.filter { id in !settings.remoteMachines.contains { $0.id == id } }.sorted().map {
            (RemoteMachine?.none, $0, byID[$0] ?? [], remoteRuns($0))
        }
        return known + others
    }

    private var remoteSection: some View {
        let waitingThere = remoteRows.filter { $0.state == .waiting }.count
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(panelCalm ? nil : .snappy(duration: 0.2)) { remoteCollapsed.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("На других компьютерах")
                        if remoteCollapsed, remoteItemCount > 0 {
                            Text(verbatim: "\(remoteItemCount)").monospacedDigit()
                        }
                        Image(systemName: "chevron.right")
                            .scaledFont(size: 8.5, weight: .bold)
                            .rotationEffect(.degrees(remoteCollapsed ? 0 : 90))
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                    .scaledFont(size: 11.5, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if waitingThere > 0 {
                    Text("ждут ответа: \(waitingThere)")
                        .scaledFont(.caption, weight: .medium)
                        .foregroundStyle(.attention)
                }
                Spacer(minLength: 0)
                if !remote.startable.isEmpty { startRemote }
                Button {
                    NSApp.activate()
                    openWindow(.computers)
                } label: {
                    Image(systemName: "desktopcomputer")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Компьютеры: состояние, проекты, задачи"))
                .accessibilityLabel(String(localized: "Компьютеры"))
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
            if !remoteCollapsed {
                if remoteItemCount == 0 {
                    Text("Сессий на других компьютерах сейчас нет.")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                        .padding(.horizontal, 8)
                }
                let groups = remoteGroups
                ForEach(groups, id: \.id) { group in
                    if groups.count > 1 {
                        HStack(spacing: 5) {
                            Circle().fill(MachineColor.color(for: group.id, in: settings.remoteMachines)).frame(width: 7, height: 7)
                            Text(verbatim: group.machine.map { $0.name.isEmpty ? $0.host : $0.name } ?? group.rows.first?.machine ?? "")
                            Text(verbatim: "· \(group.rows.count + group.runs.count)").monospacedDigit()
                        }
                        .scaledFont(.caption2)
                        .foregroundStyle(Design.Base.secondary.color)
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                    }
                    ForEach(group.rows) { row in
                        SessionRowView(row: row, waitingRows: waitingIDs,
                                       machineColor: MachineColor.color(for: group.id, in: settings.remoteMachines))
                    }
                    ForEach(group.runs) { run in
                        RemoteRunRow(run: run, machineID: group.id, computer: group.machine.map { $0.name.isEmpty ? $0.host : $0.name } ?? "",
                                     color: MachineColor.color(for: group.id, in: settings.remoteMachines))
                    }
                }
            }
        }
    }
}

/// A background task on another computer (SPEC-remote-tasks stage 1): what it was asked, where, how it went.
struct RemoteRunRow: View {
    let run: RemoteSnapshot.Run
    let machineID: String
    let computer: String
    let color: Color
    /// Inside the computer's own card («Компьютеры»): no computer tag, no colour strip of its own.
    var inCard = false
    @Environment(RemoteMachines.self) private var remote
    @Environment(ProjectStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false
    @State private var confirmingStop = false
    /// «Убрать с …» on a run whose changes were never fetched: asked in the row (a dialog would close the panel).
    @State private var confirmingTidy = false
    @State private var tidyFailure: String?

    private func stop() { remote.stopRun(run.id, machineID: machineID) }

    /// The worktree and the branch there can be removed: finished, not removed yet.
    private var canTidy: Bool { run.state != .running && run.branch != nil && !run.tidied }

    private func tidy() {
        confirmingTidy = false
        Task { tidyFailure = await remote.tidyRun(run.id, machineID: machineID) }
    }

    /// The project here the run's branch can come back to: the one of the same name.
    private var localProject: Project? {
        guard run.state != .running, run.branch != nil, !run.tidied else { return nil }
        return store.projects.first { $0.name == run.project }
    }

    private func fetch() {
        guard let local = localProject else { return }
        Task { await remote.fetchBranch(machineID: machineID, run: run, into: local.path) }
    }

    private func openLog() {
        remote.logTarget = RemoteMachines.LogTarget(machineID: machineID, runID: run.id)
        openWindow(.remoteRunLog)
    }

    private var symbol: (name: String, color: Color, title: String) {
        switch run.state {
        case .running: ("moon.zzz.fill", Session.State.running.color, String(localized: "в фоне"))
        case .succeeded: ("checkmark.circle.fill", Session.State.done.color, String(localized: "готово"))
        case .failed: ("xmark.circle.fill", Session.State.error.color, String(localized: "ошибка"))
        case .stopped: ("stop.circle.fill", .secondary, String(localized: "остановлено"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                StateMark(state: MainState.of(run), symbol: run.state == .running ? "moon.zzz.fill" : nil)
                    .accessibilityElement()
                    .accessibilityLabel(symbol.title)
                    .help(symbol.title)
                Text(verbatim: run.project).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                if !inCard {
                    Label(computer, systemImage: "network")
                        .scaledFont(.callout)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .frame(maxWidth: 96, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let task = run.task {
                    Text(verbatim: task).foregroundStyle(Design.Base.secondary.color).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if run.state == .running, isHovered || confirmingStop {
                    Button(confirmingStop ? String(localized: "Остановить?") : String(localized: "Остановить")) {
                        if confirmingStop {
                            confirmingStop = false
                            stop()
                        } else {
                            confirmingStop = true
                        }
                    }
                    .controlSize(.small)
                    .scaledFont(.caption)
                } else if isHovered, localProject != nil, remote.fetched[run.id] == nil {
                    Button("Забрать ветку", action: fetch)
                        .controlSize(.small)
                        .scaledFont(.caption)
                        .help(String(localized: "Ветка задачи — с тем, что она оставила незакоммиченным, — придёт в «\(run.project)» на этом Mac"))
                } else if let started = run.started {
                    Text(RelativeTime.ago(run.finished ?? started)).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).monospacedDigit()
                }
            }
            if run.state != .running, let summary = run.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(2)
                    .padding(.leading, 20)
            }
            switch remote.fetched[run.id] {
            case .fetching?:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Забираю ветку…")
                }
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                .padding(.leading, 20)
            case let .done(branch, project)?:
                Label("Ветка \(branch) — в «\(project)» на этом Mac", systemImage: "arrow.down.circle")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .padding(.leading, 20)
            case let .failed(message)?:
                Text(verbatim: message)
                    .scaledFont(.caption)
                    .foregroundStyle(.attention)
                    .lineLimit(3)
                    .padding(.leading, 20)
            case nil:
                if run.pending, let expires = run.expires {
                    Text("Ветка не забрана — там до \(expires.formatted(.dateTime.day().month(.abbreviated)))")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                        .padding(.leading, 20)
                }
            }
            if confirmingTidy {
                HStack(spacing: 6) {
                    Text("Убрать без ветки? Изменения задачи пропадут.")
                        .foregroundStyle(.attention)
                    Button("Убрать", role: .destructive, action: tidy)
                    Button("Отмена") { confirmingTidy = false }
                }
                .controlSize(.small)
                .scaledFont(.caption)
                .padding(.leading, 20)
            } else if let tidyFailure {
                Text(verbatim: tidyFailure)
                    .scaledFont(.caption)
                    .foregroundStyle(.attention)
                    .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 8)
        .densityPadding(4)
        .panelRowHover(isHovered)
        .overlay(alignment: .leading) { Capsule().fill(inCard ? Color.clear : color).frame(width: 3).padding(.vertical, 3) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0; if !$0 { confirmingStop = false } }
        .contextMenu {
            if run.state == .running { Button("Остановить", action: stop) }
            if let local = localProject, remote.fetched[run.id] != .fetching {
                Button("Забрать ветку в «\(local.name)»", action: fetch)
            }
            Button("Открыть журнал", action: openLog)
            if run.state != .running, !run.tidied, let folder = run.workdir, let machine = settings.remoteMachines.first(where: { $0.id == machineID }) {
                Button("Продолжить в Терминале") { SessionActions.continueRun(run.id, on: machine, folder: folder) }
            }
            if canTidy {
                // Taken (or nothing to take): removed at once; untaken changes: asked in the row first.
                let untaken = run.pending && remote.fetched[run.id].map { if case .done = $0 { false } else { true } } ?? true
                Button(untaken ? "Убрать с «\(computer)», не забирая ветку…" : "Убрать с «\(computer)»") {
                    if untaken { confirmingTidy = true } else { tidy() }
                }
            }
            if case let .done(branch, _)? = remote.fetched[run.id] {
                Button("Скопировать имя ветки") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(branch, forType: .string)
                }
            }
            if let summary = run.summary, !summary.isEmpty {
                Button("Скопировать итог") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                }
            }
        }
        .help([run.task, run.branch.map { String(localized: "ветка \($0)") }, run.cost.map { "≈ \(ModelPriceRow.money($0))" }]
            .compactMap { $0 }.joined(separator: " · "))
    }
}

/// Each other computer's colour in the panel: picked by its place in Settings, never orange, red or green (the
/// states' colours), the same for a computer while the list doesn't change.
enum MachineColor {
    /// The design's colours after this Mac's own (`Design.computers`): what the main window draws and the phone gets.
    static let palette: [Color] = (1...6).map { Design.computer($0) }
    static var names: [String] {
        [String(localized: "Бирюзовый"), String(localized: "Розовый"), String(localized: "Фиолетовый"),
         String(localized: "Голубой"), String(localized: "Коричневый"), String(localized: "Оливковый")]
    }

    /// The one picked in «Компьютеры», else by its place in Settings.
    static func index(for id: String, in machines: [RemoteMachine]) -> Int {
        if let picked = machines.first(where: { $0.id == id })?.color { return ((picked % palette.count) + palette.count) % palette.count }
        // A computer no longer in Settings: a colour from its id that stays the same between launches.
        let index = machines.firstIndex { $0.id == id } ?? id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return index % palette.count
    }

    static func color(for id: String, in machines: [RemoteMachine]) -> Color { palette[index(for: id, in: machines)] }
}

extension SessionsView {
    /// The first click asks, the second stops — no dialog: a sheet over the menu bar panel closes it.
    @ViewBuilder fileprivate var stopAll: some View {
        Group {
            if confirmingStopAll {
                Button {
                    confirmingStopAll = false
                    batches.cancelAll()
                    runs.stopAll()
                } label: {
                    Text("Остановить все?")
                        .scaledFont(.caption, weight: .semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.failure))
                }
                .help("Нажмите ещё раз, чтобы остановить все фоновые задачи и пакеты. Запуски в очереди останутся.")
            } else {
                Button {
                    withAnimation(panelCalm ? nil : .snappy(duration: 0.15)) { confirmingStopAll = true }
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        withAnimation(panelCalm ? nil : .snappy(duration: 0.15)) { confirmingStopAll = false }
                    }
                } label: {
                    Label("Остановить все фоновые задачи", systemImage: "stop.circle").labelStyle(.iconOnly)
                }
                .foregroundStyle(.failure)
                .help("Остановить все фоновые задачи")
            }
        }
        .buttonStyle(.borderless)
        .scaledFont(.callout)
    }
}

/// A finished Claude Code session: a click continues it in Terminal with `claude --resume`.
private struct ResumableSessionRow: View {
    let session: Session
    @Environment(AppSettings.self) private var settings
    @Environment(\.panelTextScale) private var scale
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.uturn.backward")
                .foregroundStyle(Design.Base.secondary.color)
                .frame(width: 20 * scale)
            Text(session.displayProject)
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(1)
            if let task = session.task {
                Text(task)
                    .scaledFont(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            Spacer(minLength: 4)
            Text(RelativeTime.ago(session.updatedAt))
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
        }
        .padding(.horizontal, 8)
        .densityPadding(4)
        .panelRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture { SessionActions.resume(session, claudePath: settings.claudePath) }
        .onHover { isHovered = $0 }
        .help([session.task, String(localized: "Продолжить в Терминале · \(session.cwd)")].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { SessionActions.resume(session, claudePath: settings.claudePath) }
    }
}

/// A recent conversation of another agent: project, title, when it was last updated, its context. A click continues
/// it in Terminal (`codex resume`, `copilot --resume`, `agy --conversation`). No state dot: without hooks the agents
/// don't say whether they wait; Antigravity says it is running and, with AI Hub Bar's status line, that it waits.
private struct AgentThreadRow: View {
    let thread: AgentThread
    @Environment(HostedSessions.self) private var hosted
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            StateMark(state: thread.isWaiting ? .waiting : thread.isWorking ? .running : .ended)
            Image(systemName: ServiceTab(agent: thread.agent).icon)
                .foregroundStyle(Design.Base.secondary.color)
            Text(thread.project)
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(1)
            Text(thread.title.isEmpty ? thread.agent.title : thread.title)
                .scaledFont(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(Design.Base.secondary.color)
            Spacer(minLength: 4)
            if thread.isWaiting {
                Text("ждёт ответа")
                    .scaledFont(.caption, weight: .semibold)
                    .foregroundStyle(Session.State.waiting.color)
            } else if thread.isWorking {
                Text("работает")
                    .scaledFont(.caption)
                    .foregroundStyle(Session.State.running.color)
            }
            if let context = thread.context, context >= ContextUsage.warnAt {
                Text("контекст \(Int((context * 100).rounded())) %")
                    .scaledFont(.caption)
                    .foregroundStyle(context >= ContextUsage.notifyAt ? .failure : .attention)
            }
            Text(RelativeTime.ago(thread.updatedAt))
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
        }
        // The same frame as Claude's rows.
        .padding(.horizontal, 8)
        .densityPadding(4)
        .panelRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { isHovered = $0 }
        .help(thread.title + "\n" + String(localized: "\(thread.agent.title) · \(thread.folder) — продолжить в Терминале"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(thread.agent.title), \(thread.project): \(thread.title)"))
        .accessibilityAddTraits(.isButton)
    }

    private func open() {
        Task {
            let agent = thread.agent
            // One AI Hub Bar runs is left first: agy would let both write into it.
            if agent == .antigravity { await hosted.leaveToTerminal(thread.id) }
            guard let path = await Task.detached(operation: { agent.detect() }).value else {
                AppLog.error("Resume: \(agent.binary) not found")
                return
            }
            do {
                try await TerminalLauncher.run(thread.resumeCommandLine(path: path))
                AppLog.action("Resumed \(agent.binary) conversation in Terminal: \(thread.folder)", says: String(localized: "Разговор \(agent.binary) продолжен в Терминале: \((thread.folder as NSString).lastPathComponent)"))
            } catch {
                AppLog.error("Resume \(agent.binary) failed: \(error.localizedDescription)")
            }
        }
    }
}

private struct SessionRowView: View {
    let row: SessionRow
    /// The rows that may show buttons, in order: when this changes, this row may have moved.
    var waitingRows: [String] = []
    /// The other computer's colour: a strip at the row's left edge and its name tag.
    var machineColor: Color?

    @Environment(RunStore.self) private var runs
    @Environment(SessionStore.self) private var sessions
    @Environment(LaunchController.self) private var launcher
    @Environment(SessionChangesStore.self) private var changesStore
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false
    @Environment(\.panelCalm) private var panelCalm
    @State private var showsChanges = false
    /// The stop button was pressed once and waits for the second click.
    @State private var confirmingStop = false
    /// «Разрешить» and «Отклонить» are live: the rows have stood still long enough to see what is under the pointer.
    @State private var requestArmed = false

    /// A folder on this Mac: a remote session has none here, so no changed files are read for it.
    private var folder: String? { row.session?.machine != nil ? nil : row.session?.cwd ?? row.run?.folder }
    private var changes: SessionChanges? {
        (row.machine != nil ? row.remoteChanges : folder.flatMap { changesStore.changes(folder: $0, since: row.startedAt) })
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private var inBackground: Bool { row.run != nil && row.state == .running }
    private var paused: Bool { row.run?.isPaused == true }
    private var request: ApprovalRequest? { row.state == .waiting ? sessions.approvals[row.id] : nil }
    /// Changes whenever a request comes or goes, that is whenever the rows with buttons move.
    private var requestLayout: [String] { sessions.approvals.values.map(\.id).sorted() + waitingRows }
    /// While Claude works, the last tool call says more than the task it was given.
    private var action: String? { row.state == .running ? row.session?.actionText : nil }
    /// Running with no tool call for this long looks stuck.
    static let quietAfter: TimeInterval = 10 * 60
    /// A request's text fits here whole: the hook keeps it to 200 characters.
    static let requestLines = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelIsShown) private var panelIsShown
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                // Design D: a dot while nothing is asked of you, a tile when something is.
                StateMark(state: paused ? .stuck : row.state.design, symbol: paused ? "pause.fill" : inBackground ? "moon.zzz.fill" : nil)
                    .modifier(SteppedPulse(isActive: row.state == .running && !paused && !reduceMotion && panelIsShown))
                    .accessibilityElement()
                    .accessibilityLabel(paused ? String(localized: "на паузе до сброса лимита") : inBackground ? String(localized: "в фоне") : row.state.title)
                    .help(paused ? String(localized: "на паузе до сброса лимита") : inBackground ? String(localized: "в фоне") : row.state.title)
                if row.session?.pinned == true { PinMark() }
                Text(row.project)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let agent = row.session?.agent, agent != .claudeCode {
                    Image(systemName: ServiceTab(agent: agent).icon)
                        .foregroundStyle(Design.Base.secondary.color)
                        .help(agent.title)
                        .accessibilityLabel(agent.title)
                }
                if let machine = row.machine {
                    Label(machine, systemImage: "network")
                        .scaledFont(.callout)
                        .foregroundStyle(machineColor ?? .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 96, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(0.5)
                        .help(row.machineID?.hasPrefix(Mobile.linkMachinePrefix) == true
                              ? String(localized: "Сессия на другом компьютере, через интернет")
                              : String(localized: "Сессия на другом компьютере, по SSH"))
                }
                if let worktree = row.worktree {
                    Label(worktree, systemImage: "arrow.triangle.branch")
                        .scaledFont(.callout)
                        .foregroundStyle(Design.Base.secondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        // The name comes before the task in a crowded row (the task is in the tooltip): a short one
                        // («charger») is shown whole, a long one is cut in the middle at this width.
                        .frame(maxWidth: 96, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(0.5)
                        .help("Отдельная рабочая копия git (worktree)")
                }
                Text(action ?? row.task ?? String(localized: "без задачи"))
                    .scaledFont(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(action == nil && row.task == nil ? .tertiary : .secondary)
                Spacer(minLength: 4)
                if let context = row.context, context >= ContextUsage.warnAt {
                    Text("контекст \(Int((context * 100).rounded())) %")
                        .scaledFont(.caption)
                        .foregroundStyle(context >= ContextUsage.notifyAt ? .failure : .attention)
                        .fixedSize()
                        .help("Насколько заполнен контекст сессии (по журналу Claude Code). Ближе к 100 %, Claude сжимает историю и часть деталей теряется.")
                }
                if row.state == .waiting || row.startedAt == nil {
                    if isHovered || row.state == .waiting { actions }
                } else if let startedAt = row.startedAt {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        if let quiet = quietMinutes(now: context.date) {
                            Text("тихо \(quiet) мин")
                                .scaledFont(.callout)
                                .foregroundStyle(.attention)
                                .help("Claude давно ничего не делал: возможно, сессия зависла или ждёт чего-то вне AI Hub Bar")
                        } else {
                            Text(DurationText.short(from: startedAt, to: row.endedAt ?? context.date))
                                .scaledFont(.callout)
                                .monospacedDigit()
                                .foregroundStyle(Design.Base.secondary.color)
                        }
                    }
                    .fixedSize()
                    .opacity(isHovered ? 0 : 1)
                    // Over the row's end, not instead of the time: the task beside it keeps its length.
                    .overlay(alignment: .trailing) {
                        if isHovered {
                            actions
                                .fixedSize()
                                .padding(.leading, 6)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            if let request, request.questions != nil {
                QuestionCard(request: request,
                             onAnswer: { sessions.answer(requestID: request.id, answers: $0) },
                             onDecline: { sessions.decide(requestID: request.id, allow: false) },
                             compact: true)
                    .disabled(!requestArmed)
                    .padding(.leading, 28)
                    .padding(.vertical, 2)
                    .id(request.id)
            } else if let request {
                // The whole command, on its own lines: it is what the person agrees to.
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.text)
                        .scaledFont(.callout, design: .monospaced)
                        .foregroundStyle(.attention)
                        .lineLimit(Self.requestLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Spacer()
                        Button("Отклонить") { sessions.decide(requestID: request.id, allow: false) }
                        Button("Разрешить") { sessions.decide(requestID: request.id, allow: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    .disabled(!requestArmed)
                }
                .controlSize(.small)
                .padding(.leading, 28)
                .help(request.text)
            } else if let message = row.message, row.state == .waiting || row.state == .error {
                Text(message)
                    .scaledFont(.callout)
                    .foregroundStyle(row.state == .waiting ? .attention : .failure)
                    .lineLimit(2)
                    .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 8)
        .densityPadding(4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(row.state == .waiting ? Design.State.waiting.tint.color.opacity(0.14) : Color.primary.opacity(isHovered ? 0.075 : 0))
        )
        .overlay(alignment: .leading) {
            if let machineColor {
                Capsule().fill(machineColor).frame(width: 3).padding(.vertical, 3)
            }
        }
        // The whole row opens the session (or a background run's log), not only the icon on hover.
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        // The buttons appear on hover: this is the way to them without a mouse, and for VoiceOver.
        .contextMenu {
            menuActions
            // What the session changed is not in the row any more: it took the room of the task.
            if let changes { Button(String(localized: "Изменения: \(changes.summary)")) { showsChanges = true } }
        }
        .popover(isPresented: $showsChanges, arrowEdge: .bottom) {
            if let changes { SessionChangesView(changes: changes, folder: folder, machine: row.machine) }
        }
        .accessibilityAction(named: Text("Показать"), open)
        .task(id: refreshKey) {
            guard let folder, row.state != .ended else { return }
            await changesStore.refresh(folder: folder, since: row.startedAt)
        }
        .task(id: requestLayout) {
            requestArmed = false
            try? await Task.sleep(for: .seconds(NotchClickGuard.delay))
            if !Task.isCancelled { requestArmed = true }
        }
        .onHover { isHovered = $0 }
        .onDisappear { isHovered = false }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(helpText)
    }

    /// When the row's changes are read again. Split out of `body`: older compilers (Xcode 26) time out on it.
    private var refreshKey: Date? { row.session?.updatedAt ?? row.run?.finishedAt ?? row.startedAt }

    private var helpText: String {
        var parts: [String] = [inBackground ? String(localized: "в фоне") : row.state.title]
        if let task = row.task { parts.append(task) }
        if let changes { parts.append(changes.summary) }
        if let folder = row.session?.cwd ?? row.run?.folder { parts.append(folder) }
        if row.session != nil || row.run != nil { parts.append(String(localized: "Клик — открыть")) }
        return parts.joined(separator: " · ")
    }

    /// A session comes to the front (its Terminal tab, the Claude app or the folder); a background run shows its log.
    private func open() {
        // A background run has no window of its own: its log, like the icon on hover.
        if let run = row.run {
            showLog(run)
        } else if let session = row.session {
            SessionActions.show(session)
        }
    }

    private func showLog(_ run: BackgroundRun) {
        runs.selectedLogRunID = run.id
        NSApp.activate()
        openWindow(.runLog)
    }

    private func quietMinutes(now: Date) -> Int? {
        guard row.state == .running, row.run == nil, let session = row.session else { return nil }
        let last = session.lastToolAt ?? session.updatedAt
        let quiet = now.timeIntervalSince(last)
        return quiet > Self.quietAfter ? Int(quiet / 60) : nil
    }

    /// Shows «Остановить?» in the row for a few seconds; without a second click the run goes on.
    private func askToStop() {
        withAnimation(panelCalm ? nil : .snappy(duration: 0.15)) { confirmingStop = true }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(panelCalm ? nil : .snappy(duration: 0.15)) { confirmingStop = false }
        }
    }

    @ViewBuilder
    private var menuActions: some View {
        if let run = row.run {
            Button("Журнал") { showLog(run) }
            if run.isPaused { Button("Продолжить сейчас") { launcher.resumeNow(run.id) } }
            if let partner = PairCompare.partner(of: run, runs: runs.runs) {
                Button {
                    runs.selectedPair = run.pair
                    NSApp.activate()
                    openWindow(.pairCompare)
                } label: { Text("Сравнить с \(partner.agentTitle)") + BetaBadge.suffix }
            }
            if launcher.canReview(run) {
                Button { launcher.review(run) } label: {
                    Text("Проверить в \(CrossReview.reviewerIsCodex(run) ? AgentKind.codex.title : AgentKind.claudeCode.title)") + BetaBadge.suffix
                }
            }
            if Handover.canHandOver(run), launcher.canHandOverPending {
                Button { launcher.handOver(run) } label: { Text("Передать \(AgentKind.codex.title)") + BetaBadge.suffix }
            }
            if run.state == .running { Button("Остановить…", role: .destructive) { askToStop() } }
        } else if let session = row.session {
            if row.state == .ended, session.agent == .claudeCode {
                Button("Продолжить в Терминале") { SessionActions.resume(session, claudePath: settings.claudePath) }
            } else {
                Button("Показать") { SessionActions.show(session) }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let run = row.run {
                Button { showLog(run) } label: { Label("Журнал", systemImage: "doc.text").labelStyle(.iconOnly) }
                .help("Журнал")
                if run.isPaused {
                    Button { launcher.resumeNow(run.id) } label: { Label("На паузе до сброса лимита. Продолжить сейчас", systemImage: "play.circle").labelStyle(.iconOnly) }
                        .help("На паузе до сброса лимита. Продолжить сейчас")
                }
                if run.state == .running {
                    // One click on a small icon must not end an hour of work: the first asks, the second stops. No dialog —
                    // a sheet over the menu bar panel closes it.
                    if confirmingStop {
                        Button { confirmingStop = false; runs.stop(run.id) } label: {
                            Text("Остановить?")
                                .scaledFont(.caption, weight: .semibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.failure))
                        }
                        .help("Нажмите ещё раз, чтобы остановить задачу")
                    } else {
                        Button { askToStop() } label: { Label("Остановить", systemImage: "stop.circle").labelStyle(.iconOnly) }
                            .foregroundStyle(.failure)
                            .help("Остановить")
                    }
                }
            } else if let session = row.session {
                Button { SessionActions.show(session) } label: { Label("Показать", systemImage: "macwindow").labelStyle(.iconOnly) }
                    .help("Показать")
            }
        }
        .buttonStyle(.borderless)
        .scaledFont(.callout)
    }
}

/// The files a session changed: click one to open it (on this Mac; a remote session's list is to read).
private struct SessionChangesView: View {
    let changes: SessionChanges
    let folder: String?
    /// The other computer's name for a remote session: its files are not here to open.
    var machine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Изменения сессии").scaledFont(.headline)
                Spacer()
                Text(changes.summary).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).monospacedDigit()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(changes.files) { file in
                        Button { open(file) } label: {
                            HStack(spacing: 6) {
                                Text(file.path)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer(minLength: 8)
                                if file.isNew {
                                    Text("новый").foregroundStyle(.success)
                                } else if let added = file.added, let removed = file.removed {
                                    Text("+\(added)").foregroundStyle(.success)
                                    Text("−\(removed)").foregroundStyle(.failure)
                                } else {
                                    Text("двоичный").foregroundStyle(Design.Base.secondary.color)
                                }
                            }
                            .scaledFont(.callout).monospacedDigit()
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(folder == nil)
                        .help(folder == nil ? "" : String(localized: "Открыть \(file.path)"))
                    }
                }
            }
            .frame(maxHeight: 260)
            if let folder {
                HStack {
                    Button("Показать папку") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                    Spacer()
                    Text(folder).scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).lineLimit(1).truncationMode(.head)
                }
                .controlSize(.small)
            } else if let machine {
                Text("На компьютере «\(machine)»: файлы там, отсюда их не открыть.").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    private func open(_ file: SessionChanges.File) {
        guard let folder else { return }
        let url = URL(fileURLWithPath: folder).appending(path: file.path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }
}

enum DurationText {
    /// «45 с», «12 мин», «2 ч 05 мин», «3 дн».
    static func short(from start: Date, to end: Date) -> String {
        let seconds = Int(max(0, end.timeIntervalSince(start)))
        switch seconds {
        case ..<60: return String(localized: "\(seconds) с")
        case ..<3600: return String(localized: "\(seconds / 60) мин")
        case ..<86_400: return String(format: String(localized: "%d ч %02d мин"), seconds / 3600, seconds % 3600 / 60)
        default: return String(localized: "\(seconds / 86_400) дн")
        }
    }
}

extension Session.State {
    var title: String {
        switch self {
        case .running: String(localized: "работает")
        case .waiting: String(localized: "ждёт ответа")
        case .done: String(localized: "готово")
        case .ended: String(localized: "завершена")
        case .error: String(localized: "ошибка")
        case .unknown: "—"
        }
    }

    var symbol: String {
        switch self {
        case .running: "circle.dotted.circle"
        case .waiting: "hand.raised.fill"
        case .done: "checkmark.circle.fill"
        case .ended: "stop.circle"
        case .error: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .running: .activity
        case .waiting: .attention
        case .done: .success
        case .ended, .unknown: .secondary
        case .error: .failure
        }
    }
}

/// «Работает»: the icon dims and comes back about once a second, in steps. A repeating symbol effect did the same
/// smoothly, but it made SwiftUI redraw the open panel on every frame — about 40 % of a core for as long as one
/// session worked (measured 2026-11-23).
private struct SteppedPulse: ViewModifier {
    let isActive: Bool
    static let step: TimeInterval = 0.8

    func body(content: Content) -> some View {
        if isActive {
            TimelineView(.periodic(from: .now, by: Self.step)) { context in
                content.opacity(Int(context.date.timeIntervalSinceReferenceDate / Self.step).isMultiple(of: 2) ? 1 : 0.45)
            }
        } else {
            content
        }
    }
}
