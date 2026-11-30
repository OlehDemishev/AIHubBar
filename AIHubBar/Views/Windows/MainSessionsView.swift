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
            .font(.caption.weight(.semibold))
            .foregroundStyle(state.chipText.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(state.chip.color))
    }
}

/// «Сессии и задачи» in the main window (the agreed mock-up): permission requests on top, then each computer's
/// sessions and background tasks in its colour, and the selected session's details on the right.
struct MainSessionsView: View {
    @Environment(SessionStore.self) private var sessions
    @Environment(RunStore.self) private var runs
    @Environment(RemoteMachines.self) private var remote
    @Environment(AppSettings.self) private var settings
    @Environment(QuickPromptController.self) private var quickPrompt
    @State private var search = ""
    @State private var selectedID: String?

    /// One computer's part of the list.
    struct Group: Identifiable {
        let id: String
        let name: String
        let note: String
        let colorIndex: Int
        let items: [SessionStore.Item]
        let localRuns: [BackgroundRun]
        let remoteRuns: [RemoteSnapshot.Run]
    }

    private var thisMac: String { Host.current().localizedName ?? "Mac" }

    private func matches(_ texts: String?...) -> Bool {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let text = texts.compactMap { $0 }.joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    private func groups(now: Date) -> [Group] {
        let dayAgo = now.addingTimeInterval(-86_400)
        let runIDs = Set(runs.runs.map(\.id))
        let local = sessions.items.filter { $0.session.machine == nil && !runIDs.contains($0.id) }
            .filter { matches($0.session.displayProject, $0.session.task, $0.session.worktreeName) }
        let localRuns = runs.runs
            .filter { $0.state == .running || ($0.finishedAt ?? $0.startedAt) > dayAgo }
            .filter { matches($0.project, $0.task) }
            .sorted { $0.startedAt > $1.startedAt }
        var result = [Group(
            id: "self", name: thisMac, note: String(localized: "этот Mac"), colorIndex: 0, items: local,
            localRuns: localRuns, remoteRuns: [])]
        for machine in settings.remoteMachines where machine.isOn {
            let machineRuns = (remote.runs[machine.id] ?? [])
                .filter { $0.state == .running || ($0.finished ?? $0.started ?? now) > dayAgo }
                .filter { matches($0.project, $0.task) }
                .sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
            let ids = Set(machineRuns.map(\.id))
            let items = sessions.items.filter { $0.session.machine?.id == machine.id && !ids.contains($0.id) }
                .filter { matches($0.session.displayProject, $0.session.task, $0.session.worktreeName) }
            let link = remote.links[machine.id]
            result.append(Group(
                id: machine.id, name: machine.title,
                note: link == .connected ? String(localized: "через SSH") : link?.title ?? "",
                colorIndex: MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1, items: items,
                localRuns: [], remoteRuns: machineRuns))
        }
        return result
    }

    private var requests: [ApprovalRequest] {
        sessions.approvals.values.sorted { $0.created < $1.created }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 0) {
                header
                Divider()
                HStack(alignment: .top, spacing: 16) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(requests) { RequestCard(request: $0, computer: computerName($0.machineID), colorIndex: colorIndex($0.machineID), now: context.date) }
                            let all = groups(now: context.date)
                            ForEach(all) { group in
                                if !group.items.isEmpty || !group.localRuns.isEmpty || !group.remoteRuns.isEmpty {
                                    GroupCard(group: group, now: context.date, selectedID: $selectedID)
                                }
                            }
                            if all.allSatisfy({ $0.items.isEmpty && $0.localRuns.isEmpty && $0.remoteRuns.isEmpty }) {
                                ContentUnavailableView(
                                    search.isEmpty ? String(localized: "Сессий пока нет") : String(localized: "Ничего не нашлось"),
                                    systemImage: "rectangle.stack")
                                    .padding(.top, 60)
                            }
                        }
                        .padding(16)
                    }
                    .frame(minWidth: 320, maxWidth: .infinity)
                    SessionDetail(item: selectedItem, now: context.date, computer: computerName(selectedItem?.session.machine?.id),
                                  colorIndex: colorIndex(selectedItem?.session.machine?.id))
                        .frame(width: 300)
                        .padding(.vertical, 16)
                        .padding(.trailing, 16)
                }
            }
        }
        .background(Design.Base.background.color)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Сессии и задачи").font(.title2.weight(.semibold))
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Поиск по сессиям", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: 240)
            .background(RoundedRectangle(cornerRadius: Design.Radius.small).fill(Color.primary.opacity(0.07)))
            Button("Новая задача…") { quickPrompt.show() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    /// The one picked, else the first working one, else the newest.
    private var selectedItem: SessionStore.Item? {
        if let selectedID, let item = sessions.items.first(where: { $0.id == selectedID }) { return item }
        return sessions.items.first { $0.state == .running } ?? sessions.items.first
    }

    private func computerName(_ machineID: String?) -> String {
        guard let machineID else { return thisMac }
        return settings.remoteMachines.first { $0.id == machineID }?.title ?? machineID
    }

    private func colorIndex(_ machineID: String?) -> Int {
        guard let machineID else { return 0 }
        return MachineColor.index(for: machineID, in: settings.remoteMachines) + 1
    }
}

/// «Ждёт вас»: one open permission request with its two buttons.
private struct RequestCard: View {
    let request: ApprovalRequest
    let computer: String
    let colorIndex: Int
    let now: Date
    @Environment(SessionStore.self) private var sessions

    private var minutesLeft: Int {
        max(0, Int((request.created + Double(ApprovalFiles.waitSeconds) - now.timeIntervalSince1970) / 60))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ждёт вас", systemImage: "hand.raised.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Design.State.waiting.chipText.color)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(request.asksTitle): \(request.tool)").fontWeight(.semibold)
                    if !request.summary.isEmpty {
                        Text(verbatim: request.summary).font(.callout.monospaced()).textSelection(.enabled).lineLimit(4)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(Design.computer(colorIndex)).frame(width: 7, height: 7)
                        Text(verbatim: [computer, request.project].compactMap { $0 }.joined(separator: " · "))
                        Text("· осталось \(minutesLeft) мин")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Отклонить") { sessions.decide(requestID: request.id, allow: false) }
                Button("Разрешить") { sessions.decide(requestID: request.id, allow: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.State.waiting.chip.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.State.waiting.tint.color.opacity(0.35)))
    }
}

/// One computer: its sessions, then its background tasks.
private struct GroupCard: View {
    let group: MainSessionsView.Group
    let now: Date
    @Binding var selectedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: group.name).fontWeight(.semibold)
                Text(verbatim: group.note).foregroundStyle(.secondary)
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .overlay(alignment: .leading) { Rectangle().fill(Design.computer(group.colorIndex)).frame(width: 4) }
            Divider()
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, 14) }
                SessionLine(item: item, now: now, isSelected: selectedID == item.id)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedID = item.id }
                    .accessibilityAddTraits(.isButton)
            }
            ForEach(group.localRuns) { run in
                Divider().padding(.leading, 14)
                LocalRunLine(run: run, now: now)
            }
            ForEach(group.remoteRuns) { run in
                Divider().padding(.leading, 14)
                RemoteRunLine(run: run, machineID: group.id, now: now)
            }
        }
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
        .clipShape(RoundedRectangle(cornerRadius: Design.Radius.large))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
    }
}

private struct SessionLine: View {
    let item: SessionStore.Item
    let now: Date
    let isSelected: Bool

    private var state: Design.State { MainState.of(item, now: now) }

    private var detail: String? {
        let session = item.session
        var parts: [String] = []
        if item.state == .running, let action = session.actionText { parts.append(action) }
        if item.state == .waiting || item.state == .error, let message = session.message, !message.isEmpty {
            parts.append(Session.localizedMessage(message))
        }
        if let context = item.context { parts.append(String(localized: "контекст \(Int((context * 100).rounded())) %")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(state.tint.color).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: item.session.displayProject).fontWeight(.semibold)
                    if let worktree = item.session.worktreeName {
                        Text(verbatim: "· \(worktree)").foregroundStyle(.secondary)
                    }
                }
                if let task = item.session.task { Text(verbatim: task).lineLimit(1) }
                if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                StateChip(state: state)
                Text(verbatim: RelativeTime.ago(item.session.updatedAt, now: now)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isSelected ? Design.State.running.chip.color.opacity(0.6) : Color.clear)
    }
}

private struct LocalRunLine: View {
    let run: BackgroundRun
    let now: Date
    @Environment(RunStore.self) private var runs
    @Environment(\.openWindow) private var openWindow

    private var state: Design.State { MainState.of(run) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "moon.zzz.fill").foregroundStyle(.secondary).frame(width: 14).padding(.top, 2)
                .accessibilityLabel(String(localized: "фоновая задача"))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: run.project).fontWeight(.semibold)
                    Text("· фоновая задача").foregroundStyle(.secondary)
                }
                Text(verbatim: run.task).lineLimit(1)
                if let summary = run.summary { Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                StateChip(state: state, title: run.isPaused ? String(localized: "на паузе") : nil)
                HStack(spacing: 10) {
                    Button("Журнал") {
                        runs.selectedLogRunID = run.id
                        NSApp.activate()
                        openWindow(.runLog)
                    }
                    if run.state == .running { Button("Остановить") { runs.stop(run.id) } }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct RemoteRunLine: View {
    let run: RemoteSnapshot.Run
    let machineID: String
    let now: Date
    @Environment(RemoteMachines.self) private var remote
    @Environment(ProjectStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    private var state: Design.State { MainState.of(run) }

    /// The project here the branch can come back to: the one of the same name.
    private var localProject: Project? {
        guard run.state != .running, run.branch != nil, run.pending, !run.tidied else { return nil }
        return store.projects.first { $0.name == run.project }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "moon.zzz.fill").foregroundStyle(.secondary).frame(width: 14).padding(.top, 2)
                .accessibilityLabel(String(localized: "фоновая задача"))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: run.project).fontWeight(.semibold)
                    Text("· фоновая задача").foregroundStyle(.secondary)
                }
                if let task = run.task { Text(verbatim: task).lineLimit(1) }
                if let summary = run.summary { Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if case .failed(let text)? = remote.fetched[run.id] {
                    Text(verbatim: text).font(.caption).foregroundStyle(Design.State.error.tint.color).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                StateChip(state: state)
                HStack(spacing: 10) {
                    Button("Журнал") {
                        remote.logTarget = RemoteMachines.LogTarget(machineID: machineID, runID: run.id)
                        NSApp.activate()
                        openWindow(.remoteRunLog)
                    }
                    if run.state == .running {
                        Button("Остановить") { remote.stopRun(run.id, machineID: machineID) }
                    } else if let localProject {
                        if remote.fetched[run.id] == .fetching {
                            ProgressView().controlSize(.mini)
                        } else if case .done? = remote.fetched[run.id] {
                            Text("ветка здесь").foregroundStyle(.secondary)
                        } else {
                            Button("Забрать ветку") {
                                Task { await remote.fetchBranch(machineID: machineID, run: run, into: localProject.path) }
                            }
                        }
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// The selected session: its task, what it does now, how full its context is, what it changed.
private struct SessionDetail: View {
    let item: SessionStore.Item?
    let now: Date
    let computer: String
    let colorIndex: Int
    @Environment(SessionChangesStore.self) private var changesStore

    private var changes: SessionChanges? {
        guard let item else { return nil }
        if item.session.machine != nil { return item.remoteChanges }
        return changesStore.changes(folder: item.session.cwd, since: item.session.startedAt)
    }

    var body: some View {
        Group {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            StateChip(state: MainState.of(item, now: now))
                            HStack(spacing: 4) {
                                Text(verbatim: item.session.displayProject)
                                if let worktree = item.session.worktreeName { Text(verbatim: "· \(worktree)") }
                            }
                            .font(.headline)
                            HStack(spacing: 5) {
                                Circle().fill(Design.computer(colorIndex)).frame(width: 7, height: 7)
                                Text(verbatim: [computer, item.session.agent.title].joined(separator: " · "))
                                if let started = item.session.startedAt { Text(verbatim: "· \(RelativeTime.ago(started, now: now))") }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if let task = item.session.task {
                            section(String(localized: "Задача")) { Text(verbatim: task).textSelection(.enabled) }
                        }
                        if item.state == .running, let action = item.session.actionText {
                            section(String(localized: "Сейчас")) { Text(verbatim: action).font(.callout.monospaced()).lineLimit(3) }
                        }
                        if let context = item.context {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("Контекст").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(verbatim: "\(Int((context * 100).rounded())) %").font(.caption.weight(.semibold))
                                }
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Design.Base.separator.color)
                                        Capsule().fill(Design.limit(context * 100).color).frame(width: proxy.size.width * min(max(context, 0), 1))
                                    }
                                }
                                .frame(height: 6)
                                .accessibilityHidden(true)
                            }
                        }
                        if let changes, !changes.isEmpty {
                            section(String(localized: "Изменённые файлы · \(changes.files.count)")) {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(changes.files.prefix(12)) { file in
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
                                        .font(.caption.monospaced())
                                    }
                                    if changes.files.count > 12 {
                                        Text("и ещё \(changes.files.count - 12)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Button("Открыть в Терминале") { SessionActions.show(item.session) }
                            if item.session.machine == nil {
                                Button("Показать в Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.session.cwd)])
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: item.id) {
                    if item.session.machine == nil, item.state != .ended {
                        await changesStore.refresh(folder: item.session.cwd, since: item.session.startedAt)
                    }
                }
            } else {
                ContentUnavailableView(String(localized: "Выберите сессию"), systemImage: "sidebar.right")
            }
        }
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}
