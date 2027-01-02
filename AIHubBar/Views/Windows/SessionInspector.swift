import AppKit
import SwiftUI

/// The chosen item where there is no conversation to read — a background task, a session this Mac can't read: what it
/// is, what it does now, its plan, its context and changes.
struct SessionInspector: View {
    let row: MainSessionsView.Row?
    let now: Date
    /// A session's menu asks the window for a title, a confirmation or shows a refusal.
    var manage: (SessionManageAsk) -> Void = { _ in }
    @Environment(SessionStore.self) private var sessions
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
            title("\(request.project ?? request.tool) — \(request.isPlain ? request.asksTitle : request.asksQuestionTitle)")
            meta([request.tool, row.computer])
        }
        if !request.isPlain {
            AskCard(request: request).id(request.id)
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
            SessionPlan(todos: item.session.todos)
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
        SessionDetails(item: item)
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
}

/// A session's plan, context and changes: the details pane beside a conversation, and the inspector's lower half.
struct SessionDetails: View {
    let item: SessionStore.Item
    /// Nil — the row's own list.
    var todos: [SessionTodo]?
    var work: [SessionWork.Item] = []
    var stop: ((SessionWork.Item) -> Void)?
    @Environment(SessionChangesStore.self) private var changesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SessionPlan(todos: todos ?? item.session.todos)
            SessionWorkList(work: work, stop: stop)
            let changes = changes(of: item)
            HStack(alignment: .top, spacing: 10) {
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
    }

    private func changes(of item: SessionStore.Item) -> SessionChanges? {
        if item.session.machine != nil { return item.remoteChanges }
        return changesStore.changes(folder: item.session.cwd, since: item.session.startedAt)
    }
}

/// Claude's own plan for the session (its todo list), as a line of steps: done, under way, still to do.
struct SessionPlan: View {
    let todos: [SessionTodo]

    var body: some View {
        if !todos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("План сессии").sectionCaption()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(todos.prefix(8).enumerated()), id: \.offset) { index, todo in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                planDot(todo.status)
                                if index < min(todos.count, 8) - 1 {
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
}

/// The details pane (SPEC-session-window, «Layout»): on a button, closed until asked for.
struct SessionDetailsPane: View {
    let item: SessionStore.Item
    var todos: [SessionTodo]?
    var work: [SessionWork.Item] = []
    var stop: ((SessionWork.Item) -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let task = item.session.task {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Задача сессии").sectionCaption()
                        Text(verbatim: task).scaledFont(size: 13).foregroundStyle(Design.Base.secondary.color).lineLimit(8).textSelection(.enabled)
                    }
                }
                SessionDetails(item: item, todos: todos, work: work, stop: stop)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Design.Base.text.color.opacity(0.015))
    }
}
