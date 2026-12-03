import SwiftUI

/// A computer seen through the relay, on a screen of its own (variant D, «Mac mini на Air» on the design canvas,
/// agreed 2026-12-03): its projects on the left — those waiting for you first — and the chosen project on the right,
/// its open sessions and then its background tasks, with «Разрешить / Отклонить», «Лог», «Остановить», «Забрать ветку».
/// While that computer is away the last state stays, with its time, and the actions are off.
struct LinkedComputerView: View {
    let link: MobileLinks.Link
    let onBack: () -> Void
    @Environment(MobileLinks.self) private var links
    @Environment(SessionStore.self) private var sessions
    @Environment(AppSettings.self) private var settings
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(\.panelTextScale) private var scale
    @State private var search = ""
    @State private var picked: String?
    @State private var logRun: Mobile.LinkedRun?
    @State private var showsAllDone = false
    @State private var now = Date()
    @FocusState private var searchFocused: Bool

    /// How many finished tasks show before «показать все».
    static let doneShown = 5

    private var colorIndex: Int { MachineColor.index(for: Mobile.linkMachineID(link.computer), in: settings.remoteMachines) + 1 }
    private var color: Color { Design.computer(colorIndex) }
    /// Actions go through the link only while that computer answers.
    private var live: Bool { link.online }

    var body: some View {
        let computer = links.computer(link.id)
        let projects = (computer?.projects ?? []).filter { project in
            SearchWords.matches(search, in: [project.name] + project.sessions.map(\.session.task) + project.runs.map(\.task))
        }
        let chosen = projects.first { $0.name == picked } ?? projects.first
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти проект на этом компьютере…", text: $search, focus: $searchFocused) {
                HStack(spacing: 6) {
                    Circle().fill(live ? Design.State.done.tint.color : Design.State.ended.tint.color)
                        .frame(width: 7 * scale, height: 7 * scale).liveGlow(Design.State.done.tint.color, on: live)
                    Text(verbatim: LinkText.state(link, now: now)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
                .fixedSize()
                if computer?.keepsAwake == true {
                    Label("не спит", systemImage: "moon.zzz").scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
            }
            HStack(spacing: 0) {
                projectList(projects, chosen: chosen, empty: computer == nil)
                    .frame(width: Design.sidePane * 0.9 * min(scale, 1.15))
                Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                ScrollView {
                    detail(chosen, at: links.lastStates[link.id]?.lastSeen)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Design.Base.text.color.opacity(0.015))
            }
            ActionBar(note: note(chosen), actions: [
                BarAction(id: "back", title: String(localized: "Все компьютеры"), keys: ["⌘", "["],
                          shortcut: KeyboardShortcut("[", modifiers: .command), perform: onBack),
                BarAction(id: "task", title: String(localized: "Новая задача…"), keys: ["⌘", "N"],
                          shortcut: KeyboardShortcut("n", modifiers: .command), isMain: true) {
                    quickPrompt.show(computer: "link:" + link.id, project: chosen?.name)
                },
            ])
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sheet(item: $logRun) { run in LinkedRunLogView(run: run, pairing: link.id, computer: link.name) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
            }
        }
    }

    // MARK: The projects

    private func projectList(_ projects: [Mobile.LinkedProject], chosen: Mobile.LinkedProject?, empty: Bool) -> some View {
        let waiting = projects.filter(\.waits)
        let rest = projects.filter { !$0.waits }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if empty {
                    ContentUnavailableView(String(localized: "Пока ничего не пришло"), systemImage: "network",
                                           description: Text("Проекты появятся, когда тот компьютер ответит."))
                        .padding(.top, 60)
                }
                if !waiting.isEmpty {
                    ListSectionTitle(title: String(localized: "Ждёт вас"))
                    ForEach(waiting) { projectRow($0, chosen: chosen) }
                }
                if !rest.isEmpty {
                    ListSectionTitle(title: String(localized: "Проекты · \(rest.count)"))
                    ForEach(rest) { projectRow($0, chosen: chosen) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func projectRow(_ project: Mobile.LinkedProject, chosen: Mobile.LinkedProject?) -> some View {
        let state: Design.State? = if project.waits { .waiting }
            else if project.runningRuns > 0 || project.openSessions.contains(where: { $0.session.state == .running }) { .running }
            else if !project.openSessions.isEmpty || !project.runs.isEmpty { .done }
            else { nil }
        let selected = chosen?.name == project.name
        return ListRowFrame(isSelected: selected, height: 50) {
            Circle().fill(state?.tint.color ?? Design.Base.text.color.opacity(0.25))
                .frame(width: 7 * scale, height: 7 * scale)
                .liveGlow(state?.tint.color ?? .clear, on: state == .waiting || state == .running)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: project.name).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: Self.summary(project)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if project.latest != .distantPast {
                Text(verbatim: RelativeTime.ago(project.latest, now: now)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
            }
        }
        .onTapGesture { picked = project.name; showsAllDone = false }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { picked = project.name }
    }

    /// «2 сессии · задача идёт», «ничего не открыто».
    static func summary(_ project: Mobile.LinkedProject) -> String {
        var parts: [String] = []
        let open = project.openSessions.count
        if open > 0 { parts.append(String(localized: "сессий: \(open)")) }
        if project.runningRuns > 0 { parts.append(String(localized: "задач идёт: \(project.runningRuns)")) }
        let fetchable = project.runs.filter { $0.state == .succeeded && $0.branch != nil }.count
        if fetchable > 0, project.runningRuns == 0 { parts.append(String(localized: "ветку можно забрать")) }
        return parts.isEmpty ? String(localized: "ничего не открыто") : parts.joined(separator: " · ")
    }

    // MARK: The chosen project

    @ViewBuilder private func detail(_ project: Mobile.LinkedProject?, at: Date?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(color).frame(width: 7 * scale, height: 7 * scale)
                        Text(verbatim: link.name)
                    }
                    .scaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(color)
                    Text(verbatim: project?.name ?? link.name).scaledFont(size: 24, weight: .semibold).tracking(-0.5)
                }
                Spacer()
                if let at {
                    Text(verbatim: live ? String(localized: "обновлено \(RelativeTime.ago(at, now: now))")
                         : String(localized: "состояние на \(at.formatted(date: .omitted, time: .shortened))"))
                        .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
            }
            if !live { awayNotice(at) }
            if let project {
                sessionsPart(project)
                runsPart(project)
            }
        }
    }

    private func awayNotice(_ at: Date?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.slash").scaledFont(size: 16).foregroundStyle(Design.Base.secondary.color)
            Text(at.map { String(localized: "\(link.name) не на связи. Показано, что было в \($0.formatted(date: .omitted, time: .shortened)); ответить, остановить или забрать ветку можно, когда он вернётся.") }
                 ?? String(localized: "\(link.name) не на связи. Действия вернутся, когда он ответит."))
                .scaledFont(size: 13)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Design.Base.text.color.opacity(0.04)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func sessionsPart(_ project: Mobile.LinkedProject) -> some View {
        let open = project.openSessions
        if !open.isEmpty || !project.requests.isEmpty {
            Text("Сессии").sectionCaption()
            ForEach(project.requests, id: \.id) { request in requestCard(request) }
            ForEach(open.filter { entry in !project.requests.contains { $0.sessionID == entry.session.id } }, id: \.session.id) { entry in
                sessionRow(entry)
            }
        }
    }

    private func requestCard(_ request: ApprovalRequest) -> some View {
        let tint = Design.State.waiting.tint.color
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(tint).frame(width: 7 * scale, height: 7 * scale).liveGlow(tint, on: live)
                Text(verbatim: request.asksTitle).fontWeight(.semibold)
                Text(verbatim: "· \(request.tool)").foregroundStyle(Design.Base.secondary.color)
                Spacer()
                Text(verbatim: RelativeTime.ago(Date(timeIntervalSince1970: request.created), now: now))
                    .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
            }
            .scaledFont(size: 13)
            if !request.summary.isEmpty {
                Text(verbatim: request.summary).scaledFont(size: 12.5, design: .monospaced).lineLimit(4).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button { sessions.decide(requestID: request.id, allow: true) } label: { Text("Разрешить").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
                Button("Отклонить") { sessions.decide(requestID: request.id, allow: false) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
            .disabled(!live)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.3)))
    }

    private func sessionRow(_ entry: RemoteSnapshot.Entry) -> some View {
        let session = entry.session
        let state: Design.State = switch session.state {
        case .waiting: .waiting
        case .done: .done
        case .error: .error
        case .ended: .ended
        case .running, .unknown: .running
        }
        let doing = session.lastTool.map { [$0, session.lastTarget].compactMap { $0 }.joined(separator: " ") }
        return card {
            Circle().fill(state.tint.color).frame(width: 7 * scale, height: 7 * scale).liveGlow(state.tint.color, on: live && state == .running)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: session.task ?? session.agent.title).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: [MainState.title(state), doing].compactMap { $0 }.joined(separator: " · "))
                    .scaledFont(size: 11.5, design: .monospaced).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: [entry.context.map { String(localized: "контекст \(Int(($0 * 100).rounded())) %") },
                            RelativeTime.ago(session.updatedAt, now: now)].compactMap { $0 }.joined(separator: " · "))
                .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
        }
    }

    @ViewBuilder private func runsPart(_ project: Mobile.LinkedProject) -> some View {
        if !project.runs.isEmpty {
            let running = project.runs.filter { $0.state == .running }
            let done = project.runs.filter { $0.state != .running }
            let shown = showsAllDone ? done : Array(done.prefix(Self.doneShown))
            Text("Фоновые задачи").sectionCaption().padding(.top, 4)
            ForEach(running + shown) { runRow($0) }
            if done.count > shown.count {
                Button(String(localized: "Ещё завершённых: \(done.count - shown.count) — показать")) { showsAllDone = true }
                    .buttonStyle(.link)
                    .scaledFont(size: 12.5)
                    .padding(.horizontal, 12)
            }
        }
    }

    private func runRow(_ run: Mobile.LinkedRun) -> some View {
        let state = Self.state(run)
        let fetch = links.fetches[run.id]
        return VStack(alignment: .leading, spacing: 6) {
            card {
                Circle().fill(state.tint.color).frame(width: 7 * scale, height: 7 * scale).liveGlow(state.tint.color, on: live && state == .running)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: run.title ?? run.task).fontWeight(.semibold).lineLimit(1)
                    Text(verbatim: Self.runLine(run, now: now)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Лог") { logRun = run }.buttonStyle(.bordered).disabled(!live)
                if run.state == .running {
                    Button("Остановить") { links.stop(run: run.id, on: link.id) }.buttonStyle(.bordered).disabled(!live)
                } else if run.branch != nil, run.state == .succeeded {
                    Button(fetch == .fetching ? String(localized: "Забираю…") : String(localized: "Забрать ветку")) {
                        links.fetchBranch(run, on: link.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!live || fetch == .fetching || RemoteFetchText.isDone(fetch))
                }
            }
            if let text = RemoteFetchText.text(fetch) {
                Text(verbatim: text).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).padding(.horizontal, 12)
            }
        }
        .controlSize(.small)
    }

    static func state(_ run: Mobile.LinkedRun) -> Design.State {
        switch run.state {
        case .running: .running
        case .succeeded: .done
        case .failed, .timedOut: .error
        case .stopped: .ended
        }
    }

    /// «идёт 6 мин», «готово · 0,42 $ · aihubbar/…».
    static func runLine(_ run: Mobile.LinkedRun, now: Date) -> String {
        let state: String = switch run.state {
        case .running: run.pausedByLimit ? String(localized: "на паузе по лимиту")
            : String(localized: "идёт \(max(1, Int(now.timeIntervalSince(run.started) / 60))) мин")
        case .succeeded: String(localized: "готово")
        case .failed, .timedOut: String(localized: "ошибка")
        case .stopped: String(localized: "остановлена")
        }
        return [state, run.cost.map { ModelPriceRow.money($0) }, run.branch, run.summary].compactMap { $0 }.joined(separator: " · ")
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .scaledFont(size: 13)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
    }

    private func note(_ project: Mobile.LinkedProject?) -> String {
        guard let project else { return link.name }
        return live ? String(localized: "Выбрано: \(project.name) на \(link.name)")
            : String(localized: "Выбрано: \(project.name) на \(link.name) · действия вернутся, когда он ответит")
    }
}

/// What «Забрать ветку» came to, in words, for a linked computer's task as for an SSH one.
enum RemoteFetchText {
    static func isDone(_ state: RemoteMachines.FetchState?) -> Bool {
        if case .done? = state { return true }
        return false
    }

    static func text(_ state: RemoteMachines.FetchState?) -> String? {
        switch state {
        case .done(let branch, let project)?: String(localized: "Ветка \(branch) теперь в «\(project)» на этом Mac.")
        case .failed(let text)?: text
        case .fetching?, nil: nil
        }
    }
}

/// A linked computer's task log, read through the link a page at a time while the sheet is open.
struct LinkedRunLogView: View {
    let run: Mobile.LinkedRun
    let pairing: String
    let computer: String
    @Environment(MobileLinks.self) private var links
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [StreamJSON.Entry] = []
    @State private var unreadable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(run.project): \(run.title ?? run.task)").scaledFont(.headline).lineLimit(2)
                    Text(verbatim: [computer, run.branch.map { String(localized: "ветка \($0)") }].compactMap { $0 }.joined(separator: " · "))
                        .scaledFont(.callout).foregroundStyle(Design.Base.secondary.color)
                }
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
            Divider()
            if unreadable, entries.isEmpty {
                Text("Журнал не читается: тот компьютер не на связи.")
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                StreamLogList(entries: entries)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .task {
            var after = 0
            while !Task.isCancelled {
                if let page = await links.log(run: run.id, on: pairing, after: after) {
                    unreadable = false
                    entries += page.entries
                    after += page.entries.count
                    if page.more { continue }
                } else {
                    unreadable = true
                }
                // A running task's log grows: read on every few seconds while the sheet is open.
                try? await Task.sleep(for: .seconds(run.state == .running ? 4 : 30))
            }
        }
    }
}
