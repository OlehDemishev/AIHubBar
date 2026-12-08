import AppKit
import SwiftUI

/// «Быстрый запрос» (docs/specs/SPEC-quick-prompt.md): a small window over every other one — the task, the project,
/// the agent and where it runs. ⌘↩ sends, Esc closes; it closes by itself once the task is on its way.
struct QuickPromptWindow: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(ProjectStore.self) private var store
    @Environment(AIServiceStore.self) private var services
    @Environment(LaunchController.self) private var launcher
    @Environment(AppRequests.self) private var requests
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(RemoteMachines.self) private var remote
    @Environment(MobileLinks.self) private var links
    @Environment(HostedSessions.self) private var hosted
    @Environment(UsageStore.self) private var usage
    @Environment(\.panelTextScale) private var scale
    /// The project of the window in front when this one opened, for «тот, что в окне впереди».
    @State private var frontPath: String?
    /// Where it runs: "" — this Mac, else a computer's id (SPEC-remote-tasks stage 1: a background task there).
    @State private var computer = ""
    @State private var remoteTarget: RemoteTarget?
    @State private var remoteFailure: String?
    @State private var sendingRemote = false
    /// What is happening while it is sent: «Переношу проект…».
    @State private var remoteStep: String?
    /// A project to bring there has changes not in a commit (they stay here).
    @State private var uncommitted = false
    /// Projects already brought there in this window: this Mac's folder → the folder there.
    @State private var brought: [String: String] = [:]
    /// What the project there needs before work (part 3b), the step being installed, why the last one failed.
    @State private var needs: ProjectNeeds?
    @State private var installing: String?
    @State private var installFailure: String?
    /// The project's ignored configuration files here, and the ones ticked to go there (remembered per project and computer).
    @State private var secretFiles: [String] = []
    @State private var secretTicked: Set<String> = []
    /// A computer linked through the relay (`computer` is "link:" and its pairing): the project there by its key, the
    /// agent, and what its hub asked before starting.
    @State private var linkedProject: String?
    @State private var linkedAgent = "claude"
    @State private var linkedQuestion: LinkedQuestion?

    private struct LinkedQuestion: Equatable {
        let kind: String
        let text: String
    }

    /// A project there, or one of this Mac's to bring there first (SPEC-remote-tasks stage 2).
    private enum RemoteTarget: Hashable {
        case there(String)
        case bring(String)
    }
    @State private var text = ""
    @State private var projectPath: String?
    @State private var agent: AgentKind = .claudeCode
    @State private var mode: LaunchMode = .background
    /// «Как» → «Сессия»: a Claude Code session AI Hub Bar runs (SPEC-remote-sessions stage 2) instead of a run that ends.
    @State private var asSession = false
    /// The same task to Codex as well, each service in its own worktree.
    @State private var alsoCodex = false
    /// The project a Claude Code launch went to: the window waits for its answer there.
    @State private var sentPath: String?
    /// Files dropped on the window: their paths go to the agent with the task.
    @State private var files: [URL] = []
    @FocusState private var focused: Bool

    private var project: Project? { store.projects.first { $0.path == projectPath } }
    private var agents: [AgentKind] { QuickPrompt.agents(installed: Set(services.agents.keys)) }
    private var isLaunching: Bool { sentPath.map(launcher.working.contains) ?? false }
    private var isBringing: Bool {
        if place != nil, case let .bring(path)? = remoteTarget, brought[path] == nil { return true }
        return false
    }

    private var canSend: Bool {
        if let linked {
            let task = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !task.isEmpty && task.count <= HubMCP.longestTask && linkedProject != nil && linked.link.online
                && linked.computer.backgroundAllowed && !sendingRemote && linkedQuestion == nil
        }
        if let place {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && remoteTarget != nil && place.agents.background && !sendingRemote
        }
        return QuickPrompt.canSend(text, project: project?.path) && !isLaunching && !sendingRemote && !launcher.working.contains(projectPath ?? "")
    }

    /// The chosen computer, when it is not this Mac.
    private var place: (machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)? {
        computer.isEmpty ? nil : remote.startable.first { $0.machine.id == computer && $0.agents.claude }
    }

    private func name(_ machine: RemoteMachine) -> String { machine.name.isEmpty ? machine.host : machine.name }

    private static let linkPrefix = "link:"

    /// Computers linked through the relay that a task can go to: a state came from them, and they are not also added
    /// over SSH and answering there (then the SSH entry is the one).
    private var linkedTargets: [(link: MobileLinks.Link, computer: Mobile.LinkedComputer)] {
        links.links.filter { !$0.viaSSH }.compactMap { link in
            links.computer(link.id).flatMap { $0.hasClaude || $0.hasCodex ? (link, $0) : nil }
        }
    }

    /// The chosen computer, when it is one linked through the relay.
    private var linked: (link: MobileLinks.Link, computer: Mobile.LinkedComputer)? {
        guard computer.hasPrefix(Self.linkPrefix) else { return nil }
        let pairing = String(computer.dropFirst(Self.linkPrefix.count))
        return linkedTargets.first { $0.link.id == pairing }
    }

    private func linkColor(_ link: MobileLinks.Link) -> Color {
        Design.computer(MachineColor.index(for: Mobile.linkMachineID(link.computer), in: settings.remoteMachines) + 1)
    }

    /// The project's folder on the chosen computer, when it is there (brought already counts).
    private var folderThere: String? {
        switch remoteTarget {
        case let .there(path)?: path
        case let .bring(path)?: brought[path]
        case nil: nil
        }
    }

    /// This Mac's folder of the chosen project: the one being brought, or the one of the same name.
    private var localFolder: String? {
        switch remoteTarget {
        case let .bring(path)?: path
        case let .there(path)?: store.projects.first { $0.name == URL(fileURLWithPath: path).lastPathComponent }?.path
        case nil: nil
        }
    }

    private func install(on machine: RemoteMachine, folder: String, steps: [ProjectNeeds.Step]) {
        installFailure = nil
        Task {
            for step in steps where step.toolFound {
                installing = step.key
                if let failure = await remote.prepare(machineID: machine.id, folder: folder, step: step) {
                    installFailure = failure
                    break
                }
            }
            installing = nil
            needs = await remote.needs(machineID: machine.id, folder: folder)
        }
    }

    /// This Mac's projects the computer has no project of that name for.
    private func missing(on place: (machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> [Project] {
        store.projects.filter { local in !place.projects.contains { $0.name == local.name } }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            taskField
            chips
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                if store.projects.isEmpty {
                    Label("Нет git-проектов: укажите папку с проектами в профиле — Настройки → «Профили».", systemImage: "folder.badge.questionmark")
                        .scaledFont(.callout)
                        .foregroundStyle(Design.Base.secondary.color)
                }
                if let linked {
                    linkedDetails(linked)
                } else if let place {
                    remoteDetails(place)
                } else {
                    localDetails
                }
                answer
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            footer
        }
        .frame(width: 660 * scale)
        .background(Design.Base.window.color)
        .dropDestination(for: URL.self) { urls, _ in
            let joined = QuickPrompt.adding(urls, to: files)
            guard joined != files else { return false }
            files = joined
            return true
        }
        .background(WindowReader { window in
            // Over every app, on whichever Space is current, also next to a full-screen app.
            window?.level = .floating
            window?.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
        })
        .onAppear(perform: reset)
        .onChange(of: quickPrompt.opened) { reset() }
        .onChange(of: agent) {
            mode = QuickPrompt.mode(for: agent, last: mode, preferred: settings.defaultLaunchMode)
        }
        .onChange(of: computer) {
            remoteFailure = nil
            linkedQuestion = nil
            pickLinked()
            // The same project there when it has one by that name, else the newest.
            // Not there: this Mac's project is brought there — the task is meant for it.
            let local = project
            remoteTarget = place.flatMap { place in
                if let same = place.projects.first(where: { $0.name == local?.name }) { return .there(same.path) }
                if let local { return .bring(local.path) }
                return place.projects.first.map { .there($0.path) }
            }
        }
        .task(id: (place == nil ? "" : computer) + "|" + (localFolder ?? "")) {
            secretFiles = []
            secretTicked = []
            guard let place, let local = localFolder else { return }
            let found = await RemoteMachines.secretCandidates(in: local)
            secretFiles = found
            secretTicked = remote.secretChoice(machineID: place.machine.id, project: local).intersection(found)
        }
        .task(id: (place == nil ? "" : computer) + "|" + (folderThere ?? "")) {
            needs = nil
            installFailure = nil
            guard let place, let folder = folderThere else { return }
            needs = await remote.needs(machineID: place.machine.id, folder: folder)
        }
        .onChange(of: isLaunching) {
            if !isLaunching { closeIfLaunched() }
        }
        .task(id: quickPrompt.note) {
            // Another agent opened in Terminal: long enough to read where the task is.
            guard let note = quickPrompt.note, !note.isError else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { dismiss() }
        }
    }

    // MARK: Parts (design D, 2026-11-30: a command palette — the big field, the chips, the limit, the bar with keys)

    private static var thisMacName: String { ThisMac.name }

    /// Computers a task can go to: Claude Code there.
    private var remoteComputers: [(machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)] {
        remote.startable.filter { $0.agents.claude }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Новая задача")
                .scaledFont(size: 11, weight: .semibold)
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(Design.Base.secondary.color)
            Spacer()
            if settings.quickPrompt.hotKey != .off {
                Text("\(settings.quickPrompt.hotKey.title) из любой программы").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
            }
        }
        // Right under the row of the window's buttons (its title bar is hidden).
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    /// Opened before the projects were read (right after launch): one is picked once they are there.
    private func pickLoadedProject() {
        guard project == nil else { return }
        let candidates = store.projects.map { QuickPrompt.Candidate(name: $0.name, path: $0.path, lastActivity: $0.lastActivity) }
        projectPath = QuickPrompt.defaultProject(candidates, front: quickPrompt.front, last: settings.quickPrompt.lastProject)
        frontPath = quickPrompt.front.flatMap { QuickPrompt.frontProject(candidates, front: $0) }
    }

    private func dictate() {
        // macOS' own dictation, into the field: no microphone permission of the app's own.
        focused = true
        Task { @MainActor in NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) }
    }

    private var taskField: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                TextField("Что сделать?", text: $text, axis: .vertical)
                    .lineLimit(1...7)
                    .textFieldStyle(.plain)
                    .scaledFont(size: 20)
                    .focused($focused)
                    .accessibilityLabel("Задача")
                    .onChange(of: store.projects.count) { pickLoadedProject() }
                Button(action: dictate) {
                    Image(systemName: "mic").scaledFont(size: 15, weight: .medium).foregroundStyle(Design.Base.secondary.color)
                }
                .buttonStyle(.borderless)
                .padding(.top, 3)
                .help("Диктовка macOS: говорите — текст появится в поле. Включается в Системных настройках → «Клавиатура».")
                .accessibilityLabel("Диктовка")
            }
            if !files.isEmpty {
                FlowRow {
                    ForEach(files, id: \.self) { file in
                        HStack(spacing: 4) {
                            Image(systemName: "paperclip").foregroundStyle(Design.Base.secondary.color)
                            Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                            Button {
                                files.removeAll { $0 == file }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Design.Base.secondary.color)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Убрать файл")
                        }
                        .scaledFont(.caption)
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Design.Base.text.color.opacity(0.06)))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    // MARK: The chips: «Где · Проект · Агент · Как»

    @ViewBuilder private var chips: some View {
        FlowRow {
            if !remoteComputers.isEmpty || !linkedTargets.isEmpty { whereChip }
            if let linked {
                linkedChips(linked)
            } else if let place {
                remoteProjectChip(place)
                TaskChip(label: "Агент", value: AgentKind.claudeCode.title, isMenu: false) { EmptyView() }
                TaskChip(label: "Как", value: LaunchMode.background.title, isMenu: false) { EmptyView() }
            } else {
                TaskChip(label: "Проект", value: project?.name ?? "—", isMenu: !store.projects.isEmpty) {
                    Picker("Проект", selection: $projectPath) {
                        ForEach(store.projects) { Text($0.name).tag(Optional($0.path)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                TaskChip(label: "Агент", value: agent.title, isMenu: agents.count > 1) {
                    Picker("Агент", selection: $agent) {
                        ForEach(agents, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                let modes = QuickPrompt.modes(for: agent).map(\.rawValue) + (Self.sessionAgents.contains(agent) ? [Self.sessionChoice] : [])
                TaskChip(label: "Как", value: how.wrappedValue == Self.sessionChoice ? Self.sessionTitle : mode.title, isMenu: modes.count > 1) {
                    Picker("Как", selection: how) {
                        ForEach(modes, id: \.self) { Text(Self.howTitle($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        }
    }

    private var whereChip: some View {
        let items = [(id: "", title: Self.thisMacName + " · " + String(localized: "этот"), color: Design.computer(0))]
            + remoteComputers.map { (id: $0.machine.id, title: name($0.machine),
                                     color: Design.computer(MachineColor.index(for: $0.machine.id, in: settings.remoteMachines) + 1)) }
            + linkedTargets.map { (id: Self.linkPrefix + $0.link.id, title: $0.link.name + " · " + String(localized: "через интернет"),
                                   color: linkColor($0.link)) }
        let chosen = items.first { $0.id == computer } ?? items[0]
        return TaskChip(label: "Где", value: chosen.id.isEmpty ? Self.thisMacName : chosen.title, dot: chosen.color) {
            Picker("Где выполнить", selection: $computer) {
                ForEach(items, id: \.id) { Text(verbatim: $0.title).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .help(String(localized: "Другой компьютер: задача уйдёт туда в фон — Claude Code с правами фоновых задач; итог придёт уведомлением сюда"))
    }

    private func remoteProjectChip(_ place: (machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> some View {
        let value: String = switch remoteTarget {
        case let .there(path)?: URL(fileURLWithPath: path).lastPathComponent
        case let .bring(path)?: URL(fileURLWithPath: path).lastPathComponent
        case nil: "—"
        }
        return TaskChip(label: "Проект", value: value) {
            Picker("Проект", selection: $remoteTarget) {
                Section("На «\(name(place.machine))»") {
                    ForEach(place.projects, id: \.path) { Text(verbatim: $0.name).tag(Optional(RemoteTarget.there($0.path))) }
                }
                let missing = missing(on: place)
                if !missing.isEmpty {
                    Section("Перенести с этого Mac") {
                        ForEach(missing) { Text(verbatim: $0.name).tag(Optional(RemoteTarget.bring($0.path))) }
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    /// A computer linked through the relay: its projects (none carried there), Claude Code or Codex if it has it, in
    /// the background.
    @ViewBuilder private func linkedChips(_ linked: (link: MobileLinks.Link, computer: Mobile.LinkedComputer)) -> some View {
        let startable = linked.computer.startable
        TaskChip(label: "Проект", value: startable.first { $0.key == linkedProject }?.name ?? "—", isMenu: !startable.isEmpty) {
            Picker("Проект", selection: $linkedProject) {
                Section("На «\(linked.link.name)»") {
                    ForEach(startable) { Text(verbatim: $0.name).tag($0.key) }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        let agents = (linked.computer.hasClaude ? ["claude"] : []) + (linked.computer.hasCodex ? ["codex"] : [])
        TaskChip(label: "Агент", value: (linkedAgent == "codex" ? AgentKind.codex : AgentKind.claudeCode).title, isMenu: agents.count > 1) {
            Picker("Агент", selection: $linkedAgent) {
                ForEach(agents, id: \.self) { Text((($0 == "codex") ? AgentKind.codex : AgentKind.claudeCode).title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        let choices = [LaunchMode.background.rawValue, Self.sessionChoice]
        let chosen = asSession
        TaskChip(label: "Как", value: chosen ? Self.sessionTitle : LaunchMode.background.title, isMenu: choices.count > 1) {
            Picker("Как", selection: Binding(get: { chosen ? Self.sessionChoice : LaunchMode.background.rawValue },
                                             set: { asSession = $0 == Self.sessionChoice })) {
                ForEach(choices, id: \.self) { Text(Self.howTitle($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    // MARK: «Как» with «Сессия»

    private static let sessionChoice = "session"
    private static var sessionTitle: String { String(localized: "Сессия") }
    /// The agents AI Hub Bar runs a session of (`HostedSessions`).
    private static let sessionAgents: Set<AgentKind> = [.claudeCode, .codex]

    private static func howTitle(_ choice: String) -> String {
        choice == sessionChoice ? sessionTitle : (LaunchMode(rawValue: choice)?.title ?? choice)
    }

    /// This Mac's «Как»: a launch mode, or «Сессия» for Claude Code and Codex.
    private var how: Binding<String> {
        Binding(get: { asSession && Self.sessionAgents.contains(agent) ? Self.sessionChoice : mode.rawValue },
                set: { choice in
                    asSession = choice == Self.sessionChoice
                    if let launch = LaunchMode(rawValue: choice) { mode = launch }
                })
    }

    @ViewBuilder private func linkedDetails(_ linked: (link: MobileLinks.Link, computer: Mobile.LinkedComputer)) -> some View {
        Text(asSession
             ? Availability.phoneApp
                 ? String(localized: "Сессия на «\(linked.link.name)» через интернет: писать в неё можно отсюда, с телефона и с самого компьютера")
                 : String(localized: "Сессия на «\(linked.link.name)» через интернет: писать в неё можно отсюда и с самого компьютера")
             : String(localized: "В фоне на «\(linked.link.name)» через интернет, в своей ветке · итог придёт уведомлением сюда"))
            .scaledFont(.caption)
            .foregroundStyle(Design.Base.secondary.color)
            .fixedSize(horizontal: false, vertical: true)
        if !linked.link.online {
            Label("«\(linked.link.name)» сейчас не на связи: задачу можно будет отправить, когда он ответит.", systemImage: "wifi.slash")
                .scaledFont(.callout)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if !linked.computer.backgroundAllowed {
            Label("На «\(linked.link.name)» фоновые задачи ещё не разрешены: это включается там, в настройках AI Hub Bar.", systemImage: "key")
                .scaledFont(.callout)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if linked.computer.startable.isEmpty {
            Label("На «\(linked.link.name)» нет проектов. Проект отсюда через интернет не переносится: склонируйте его там.", systemImage: "folder.badge.questionmark")
                .scaledFont(.callout)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count > HubMCP.longestTask {
            Label("Через интернет уходит не больше \(HubMCP.longestTask) знаков: сократите задачу.", systemImage: "text.badge.xmark")
                .scaledFont(.callout)
                .foregroundStyle(Design.State.error.tint.color)
        }
    }

    /// The hub asked before starting, as it asks the phone: the limit is nearly used up, or the folder is busy.
    private func linkedQuestionView(_ question: LinkedQuestion) -> some View {
        let state = Design.State.waiting
        return VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(verbatim: question.text).fontWeight(.semibold).foregroundStyle(state.chipText.color).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(state.chipText.color)
            }
            HStack(spacing: 8) {
                if question.kind == "limit" {
                    Button("Запустить после сброса") { sendLinked(whenLimit: "after_reset") }
                        .buttonStyle(.borderedProminent)
                    Button("Запустить сейчас") { sendLinked(whenLimit: "force") }
                } else {
                    Button("Запустить всё равно") { sendLinked(worktree: "yes") }
                        .buttonStyle(.borderedProminent)
                }
                Button("Отмена") { linkedQuestion = nil }
            }
            .disabled(sendingRemote)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(state.chip.color))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(state.tint.color.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }

    // MARK: Under the chips: what the choice means, the limit

    @ViewBuilder private var localDetails: some View {
        let note = [project.map(projectNote) ?? "", modeNote].filter { !$0.isEmpty }.joined(separator: " · ")
        Text(verbatim: note)
            .scaledFont(.caption)
            .foregroundStyle(Design.Base.secondary.color)
            .fixedSize(horizontal: false, vertical: true)
        if agent == .claudeCode, mode == .background, launcher.canLaunchBoth {
            HStack(spacing: 6) {
                Toggle("И в Codex — сравнить", isOn: $alsoCodex)
                    .toggleStyle(.checkbox)
                    .help("Ту же задачу получат Claude и Codex, каждый в своём worktree проекта; итог придёт, когда закончат оба")
                BetaBadge()
            }
        }
        if let limit = limitLine {
            QuickPromptLimit(line: limit)
        }
    }

    /// «тот, что в окне впереди · ветка main».
    private func projectNote(_ project: Project) -> String {
        var parts: [String] = []
        if frontPath == project.path { parts.append(String(localized: "тот, что в окне впереди")) }
        if let branch = project.branch { parts.append(String(localized: "ветка \(branch)")) }
        return parts.joined(separator: " · ")
    }

    private var modeNote: String {
        switch agent {
        case .claudeCode: String(localized: "Фон — claude -p без окна, итог уведомлением; Терминал — новое окно, можно отвечать Claude")
        case .codex: String(localized: "Фон — codex exec без окна, пишет только в папке проекта, итог уведомлением; Терминал — задача в буфере обмена, вставьте ⌘V")
        default: String(localized: "Другие агенты — только в Терминале: задача в буфере обмена, вставьте ⌘V")
        }
    }

    /// The limit the task would spend, before it is sent: Claude's session, or Codex's first window.
    private var limitLine: QuickPromptLimit.Line? {
        switch agent {
        case .claudeCode:
            guard let session = usage.snapshot?.session else { return nil }
            return .init(title: String(localized: "Claude · сессия"), percent: session.utilization, resetsAt: session.resetsAt)
        case .codex:
            guard let window = launcher.codexLimits().first, let percent = window.percent else { return nil }
            return .init(title: "\(AgentKind.codex.title) · \(window.title)", percent: percent, resetsAt: window.resetsAt)
        default:
            return nil
        }
    }

    @ViewBuilder private func remoteDetails(_ place: (machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> some View {
        HStack(spacing: 4) {
            Text(remoteStep ?? String(localized: "Claude Code в фоне на «\(name(place.machine))»"))
            Text("· итог придёт уведомлением сюда")
        }
        .scaledFont(.caption)
        .foregroundStyle(Design.Base.secondary.color)
        if case let .bring(path)? = remoteTarget {
            Label {
                Text("«\(URL(fileURLWithPath: path).lastPathComponent)» на «\(name(place.machine))» ещё нет: он будет скачан там с GitHub, а если доступа нет — перенесён отсюда со всеми ветками, в папку Projects.")
                    + Text(uncommitted ? " " + String(localized: "Незакоммиченные изменения остаются здесь: там будет последний коммит.") : "")
            } icon: {
                Image(systemName: "shippingbox")
            }
            .scaledFont(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Design.Base.background.color))
            .task(id: path) { uncommitted = await RemoteMachines.hasUncommittedChanges(path) }
        }
        if !secretFiles.isEmpty, let local = localFolder {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(secretFiles, id: \.self) { file in
                        Toggle(isOn: Binding(
                            get: { secretTicked.contains(file) },
                            set: { on in
                                if on { secretTicked.insert(file) } else { secretTicked.remove(file) }
                                remote.setSecretChoice(secretTicked, machineID: place.machine.id, project: local)
                            }
                        )) {
                            Text(verbatim: file).scaledFont(.callout, design: .monospaced)
                        }
                        .toggleStyle(.checkbox)
                    }
                    Text("Отмеченные уходят на «\(name(place.machine))» перед каждой задачей и запоминаются для этого проекта; там их читаете только вы.")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            } label: {
                Label("Файлы с настройками: \(secretTicked.count) из \(secretFiles.count)", systemImage: "key")
                    .scaledFont(.callout)
            }
            .padding(10)
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Design.Base.separator.color.opacity(0.7)))
            .help(String(localized: "Файлы проекта, которых нет в git и которые похожи на настройки: .env, ключи, GoogleService-Info.plist…"))
        }
        if let folder = folderThere, let needs, !needs.isEmpty {
            RemoteNeedsSection(needs: needs, computer: name(place.machine), installing: installing, failure: installFailure) {
                install(on: place.machine, folder: folder, steps: needs.pending)
            }
        }
        if !place.agents.background {
            HStack(spacing: 8) {
                Label("На «\(name(place.machine))» фоновые задачи ещё не разрешены: нужен вход Claude для работы без окна.", systemImage: "key")
                    .scaledFont(.callout)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Разрешить…") { SessionActions.allowBackground(on: place.machine) }
                    .controlSize(.small)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if isLaunching || sendingRemote { ProgressView().controlSize(.small) }
            Text(verbatim: remoteStep ?? (files.isEmpty ? String(localized: "Файлы и снимки — перетащите в окно") : String(localized: "файлов: \(files.count)")))
                .scaledFont(size: 12.5)
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
            Spacer(minLength: 8)
            Menu("Ещё") {
                Button("Прикрепить файлы…", action: attachFiles)
                Button("Диктовка", action: dictate)
                Divider()
                Button("Настройки быстрого запроса") {
                    SettingsRoute.open(module: .quickPrompt)
                    requests.openWindow(.settings)
                    dismiss()
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .scaledFont(size: 13)
            Button { dismiss() } label: {
                HStack(spacing: 8) {
                    Text("Отмена").foregroundStyle(Design.Base.text.color)
                    KeyCaps(keys: ["esc"])
                }
                .scaledFont(size: 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .keyboardShortcut(.cancelAction)
            PrimaryBarButton(title: isBringing ? "Перенести и запустить" : "Запустить", keys: ["⌘", "↩"]) { send() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
        }
        .padding(.horizontal, 16)
        .frame(height: 50 * scale)
        .background(Design.Base.text.color.opacity(0.02))
        .overlay(alignment: .top) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        files = QuickPrompt.adding(panel.urls, to: files)
        focused = true
    }

    /// How the request went, and the launcher's questions («Запустить всё равно», the limit).
    @ViewBuilder private var answer: some View {
        if let linkedQuestion {
            linkedQuestionView(linkedQuestion)
        } else if let remoteFailure {
            messageLabel(LaunchController.Message(text: remoteFailure, isError: true))
        } else if let path = sentPath, !isLaunching, let message = launcher.messages[path], let project {
            if let pending = launcher.pendingLimit[path] {
                limitQuestion(message, codex: pending.codexPath != nil, project: project)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    messageLabel(message)
                    if launcher.pendingConfirmation[path] != nil {
                        Button("Запустить всё равно") { followUp { launcher.confirmPending(in: project) } }
                            .controlSize(.small)
                    }
                }
            }
        } else if let note = quickPrompt.note {
            messageLabel(note)
        }
    }

    /// The limit is nearly used up (the mock-up's «Лимит почти исчерпан»): wait for the reset — the first choice —,
    /// start now, or give it to Codex.
    private func limitQuestion(_ message: LaunchController.Message, codex: Bool, project: Project) -> some View {
        let state = Design.State.waiting
        let codexLimit = launcher.codexLimits().first
        return VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(message.text).fontWeight(.semibold).foregroundStyle(state.chipText.color).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(state.chipText.color)
            }
            HStack(spacing: 8) {
                Button("Запустить после сброса") { followUp { launcher.launchAfterReset(in: project) } }
                    .buttonStyle(.borderedProminent)
                Button("Запустить сейчас") { followUp { launcher.launchDespiteLimit(in: project) } }
                if !codex, launcher.canHandOverPending {
                    Button("Отдать Codex") { followUp { launcher.handOverPending(in: project) } }
                        .help("Claude близок к лимиту: ту же задачу выполнит Codex в фоне")
                }
            }
            Text(limitNote(codex: codex, codexLimit: codexLimit))
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(state.chip.color))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(state.tint.color.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }

    private func limitNote(codex: Bool, codexLimit: LimitWindow?) -> String {
        let wait = String(localized: "«После сброса» — задача подождёт и запустится сама.")
        guard !codex, launcher.canHandOverPending, let codexLimit, let percent = codexLimit.percent else { return wait }
        return wait + " " + String(localized: "\(AgentKind.codex.title): \(codexLimit.title) — \(Int(percent.rounded())) %.")
    }

    private func messageLabel(_ message: LaunchController.Message) -> some View {
        Label {
            Text(message.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(message.isError ? .failure : .secondary)
        }
        .scaledFont(.callout)
    }

    /// A new request: empty text, Claude Code, the project in front (or the last one).
    private func reset() {
        text = quickPrompt.presetText ?? ""
        files = []
        sentPath = nil
        agent = .claudeCode
        let candidates = store.projects.map { QuickPrompt.Candidate(name: $0.name, path: $0.path, lastActivity: $0.lastActivity) }
        projectPath = QuickPrompt.defaultProject(candidates, front: quickPrompt.front, last: settings.quickPrompt.lastProject)
        frontPath = quickPrompt.front.flatMap { QuickPrompt.frontProject(candidates, front: $0) }
        mode = QuickPrompt.mode(for: agent, last: settings.quickPrompt.lastMode.flatMap(LaunchMode.init(rawValue:)),
                                preferred: settings.defaultLaunchMode)
        if let preset = quickPrompt.presetComputer { computer = preset }
        linkedQuestion = nil
        pickLinked()
        focused = true
    }

    /// The project there: the one asked for, else the one by this project's name, else the first; nothing is carried
    /// through the link.
    private func pickLinked() {
        guard let linked else { return }
        let startable = linked.computer.startable
        let wanted = quickPrompt.presetProject ?? project?.name
        if linkedProject == nil || quickPrompt.presetProject != nil || !startable.contains(where: { $0.key == linkedProject }) {
            linkedProject = (startable.first { $0.name == wanted } ?? startable.first)?.key
        }
        if !(linked.computer.hasClaude && linkedAgent == "claude") && !(linked.computer.hasCodex && linkedAgent == "codex") {
            linkedAgent = linked.computer.hasClaude ? "claude" : "codex"
        }
    }

    /// To a computer linked through the relay: `task.start`, then the same task again with the answer to its question.
    private func sendLinked(whenLimit: String? = nil, worktree: String? = nil) {
        guard let linked, let key = linkedProject else { return }
        let task = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, task.count <= HubMCP.longestTask else { return }
        sendingRemote = true
        remoteFailure = nil
        let session = asSession
        Task {
            defer { sendingRemote = false }
            let answer = session
                ? await links.startSession(on: linked.link.id, project: key, agent: linkedAgent, text: task, whenLimit: whenLimit)
                : await links.startTask(on: linked.link.id, project: key, agent: linkedAgent, text: task, whenLimit: whenLimit, worktree: worktree)
            switch answer {
            case .started:
                linkedQuestion = nil
                dismiss()
            case let .question(kind, text):
                linkedQuestion = LinkedQuestion(kind: kind, text: text)
            case let .failed(text):
                linkedQuestion = nil
                remoteFailure = text
            }
        }
    }

    private func send() {
        if linked != nil {
            guard canSend else { return }
            sendLinked()
            return
        }
        if let place, let target = remoteTarget {
            guard canSend else { return }
            let task = QuickPrompt.task(text, files: [])
            sendingRemote = true
            remoteFailure = nil
            Task {
                defer { sendingRemote = false; remoteStep = nil }
                let folder: String
                switch target {
                case let .there(path):
                    folder = path
                case let .bring(path) where brought[path] != nil:
                    folder = brought[path] ?? path
                case let .bring(path):
                    remoteStep = String(localized: "Переношу проект на «\(name(place.machine))»…")
                    switch await remote.transfer(machineID: place.machine.id, project: path) {
                    case let .success(there): folder = there
                    case let .failure(error):
                        remoteFailure = error.message
                        return
                    }
                    // Sent again (the run refused), it is not brought twice.
                    brought[path] = folder
                    // A project just brought: what it needs is shown first, the task waits for «Запустить» again.
                    if let found = await remote.needs(machineID: place.machine.id, folder: folder), !found.isEmpty {
                        needs = found
                        return
                    }
                }
                if !secretTicked.isEmpty, let local = localFolder {
                    remoteStep = String(localized: "Отправляю файлы с настройками…")
                    if let failure = await remote.sendSecrets(machineID: place.machine.id, from: local, to: folder, files: Array(secretTicked)) {
                        remoteFailure = failure
                        return
                    }
                }
                remoteStep = nil
                if let failure = await remote.startRun(machineID: place.machine.id, folder: folder, task: task) {
                    remoteFailure = failure
                } else {
                    dismiss()
                }
            }
            return
        }
        guard canSend, let project else { return }
        let task = QuickPrompt.task(text, files: files)
        if asSession, Self.sessionAgents.contains(agent) {
            sendingRemote = true
            Task {
                defer { sendingRemote = false }
                do {
                    try await hosted.start(agent, folder: project.path, project: project.name, text: task)
                    dismiss()
                } catch {
                    remoteFailure = error.localizedDescription
                }
            }
            return
        }
        quickPrompt.send(task, project: project, agent: agent, mode: mode, alsoCodex: alsoCodex)
        guard agent == .claudeCode || (agent == .codex && mode == .background) else { return }
        sentPath = project.path
        if !isLaunching { closeIfLaunched() }
    }

    private func followUp(_ action: () -> Void) {
        action()
        if !isLaunching { closeIfLaunched() }
    }

    /// The launch is under way and asks nothing: the window has done its job (its message shows in the project too).
    private func closeIfLaunched() {
        guard let path = sentPath else { return }
        let asks = launcher.pendingConfirmation[path] != nil || launcher.pendingLimit[path] != nil
        if !asks, launcher.messages[path]?.isError != true { dismiss() }
    }
}

/// A chip of «Новая задача» (design D): what the task gets — «Где», «Проект», «Агент», «Как» — and its value; a click
/// opens the choices.
private struct TaskChip<Choices: View>: View {
    let label: LocalizedStringKey
    let value: String
    var dot: Color?
    var isMenu = true
    @ViewBuilder var choices: () -> Choices
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        if isMenu {
            Menu { choices() } label: { face }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text(label))
                .accessibilityValue(Text(verbatim: value))
        } else {
            face
                .accessibilityElement(children: .combine)
        }
    }

    private var face: some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Design.Base.secondary.color)
            if let dot {
                Circle().fill(dot).frame(width: 7 * scale, height: 7 * scale).accessibilityHidden(true)
            }
            Text(verbatim: value).fontWeight(.semibold).foregroundStyle(Design.Base.text.color).lineLimit(1)
            if isMenu {
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(size: 9, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
                    .accessibilityHidden(true)
            }
        }
        .scaledFont(size: 12.5)
        .padding(.horizontal, 10)
        .frame(height: 28 * scale)
        .background(Capsule().fill(Design.Base.text.color.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Design.Base.separator.color.opacity(0.8)))
        .contentShape(Capsule())
    }
}

/// «Перед работой на …»: what a project on another computer needs, with «Установить» (SPEC-remote-tasks stage 2 part 3b).
private struct RemoteNeedsSection: View {
    let needs: ProjectNeeds
    let computer: String
    let installing: String?
    let failure: String?
    let install: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Перед работой на «\(computer)»", systemImage: "wrench.and.screwdriver")
                .scaledFont(.callout, weight: .medium)
            ForEach(needs.pending) { step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if installing == step.key {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: step.toolFound ? "arrow.down.circle" : "exclamationmark.triangle")
                            .foregroundStyle(step.toolFound ? Design.Base.secondary.color : Color.attention)
                    }
                    Text(verbatim: step.command).scaledFont(.callout, design: .monospaced)
                    Text("по \(step.dir.isEmpty ? step.why : step.dir + "/" + step.why)").foregroundStyle(Design.Base.secondary.color)
                    if !step.toolFound {
                        Text("нет \(step.tool): \(step.install)").foregroundStyle(.attention).textSelection(.enabled)
                    }
                }
                .scaledFont(.callout)
            }
            ForEach(needs.missingTools, id: \.name) { tool in
                Label {
                    Text("Нет \(tool.name) (для \(tool.why)): \(tool.install)").textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .scaledFont(.callout)
                .foregroundStyle(.attention)
            }
            if needs.nodeMismatch, let node = needs.node {
                Text(node.have.map { String(localized: "Проект просит node \(node.want), а там \($0).") }
                     ?? String(localized: "Проект просит node \(node.want), а node там нет."))
                    .scaledFont(.callout)
                    .foregroundStyle(.attention)
            }
            if let failure {
                Text(verbatim: failure)
                    .scaledFont(.caption, design: .monospaced)
                    .foregroundStyle(.failure)
                    .lineLimit(5)
                    .textSelection(.enabled)
            }
            if needs.pending.contains(where: \.toolFound) {
                Button("Установить", action: install)
                    .controlSize(.small)
                    .disabled(installing != nil)
                    .help(String(localized: "Команды выше выполнятся там по очереди; ничего другого не запускается"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Design.Base.separator.color.opacity(0.7)))
    }
}

/// A row of choices as one control, the chosen one raised (the mock-up's «Где», «Агент», «Как»): unlike a segmented
/// picker it can show a computer's colour and a note.
struct ChoiceBar<ID: Hashable>: View {
    struct Item: Identifiable {
        let id: ID
        let title: String
        var note: String?
        var color: Color?
    }

    @Binding var selection: ID
    let items: [Item]
    /// In a section's search bar with no room: a menu with the chosen item's name.
    @Environment(\.barCompact) private var compact

    var body: some View {
        if compact {
            Picker(selection: $selection) {
                ForEach(items) { Text(verbatim: $0.title).tag($0.id) }
            } label: {
                EmptyView()
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        } else {
            tabs
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let on = item.id == selection
                Button {
                    selection = item.id
                } label: {
                    HStack(spacing: 6) {
                        if let color = item.color {
                            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                        }
                        Text(verbatim: item.title).fontWeight(on ? .semibold : .regular).lineLimit(1)
                        if let note = item.note {
                            Text(verbatim: note).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Design.Base.card.color)
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Design.Base.separator.color.opacity(0.45)))
        .fixedSize()
    }
}

/// The limit a task would spend, shown before it is sent: its bar in the limit colours and the reset.
struct QuickPromptLimit: View {
    struct Line: Equatable {
        let title: String
        let percent: Double
        let resetsAt: Date?
    }

    let line: Line

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: line.title).foregroundStyle(Design.Base.secondary.color)
                Spacer()
                Text(verbatim: Self.detail(line, now: .now))
                    .fontWeight(.semibold)
                    .foregroundStyle(line.percent > 50 ? Design.limit(line.percent).color : Design.Base.text.color)
            }
            .scaledFont(.caption)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Base.separator.color)
                    Capsule().fill(Design.limit(line.percent).color)
                        .frame(width: proxy.size.width * min(max(line.percent, 0), 100) / 100)
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Design.Base.background.color))
        .accessibilityElement(children: .combine)
    }

    /// «56 % · сброс через 2 ч 46 мин».
    static func detail(_ line: Line, now: Date) -> String {
        let percent = "\(Int(line.percent.rounded())) %"
        guard let reset = UsageText.resetText(line.resetsAt, now: now) else { return percent }
        return "\(percent) · \(reset)"
    }
}
