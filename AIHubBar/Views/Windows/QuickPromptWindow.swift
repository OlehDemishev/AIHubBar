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

    /// A project there, or one of this Mac's to bring there first (SPEC-remote-tasks stage 2).
    private enum RemoteTarget: Hashable {
        case there(String)
        case bring(String)
    }
    @State private var text = ""
    @State private var projectPath: String?
    @State private var agent: AgentKind = .claudeCode
    @State private var mode: LaunchMode = .background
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
        if let place {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && remoteTarget != nil && place.agents.background && !sendingRemote
        }
        return QuickPrompt.canSend(text, project: project?.path) && !isLaunching && !launcher.working.contains(projectPath ?? "")
    }

    /// The chosen computer, when it is not this Mac.
    private var place: (machine: RemoteMachine, projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)? {
        computer.isEmpty ? nil : remote.startable.first { $0.machine.id == computer && $0.agents.claude }
    }

    private func name(_ machine: RemoteMachine) -> String { machine.name.isEmpty ? machine.host : machine.name }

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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Быстрый запрос", systemImage: ModuleKind.quickPrompt.symbol)
                    .font(.headline)
                Spacer()
                Button {
                    SettingsRoute.open(module: .quickPrompt)
                    requests.openWindow(.settings)
                    dismiss()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Настройки быстрого запроса")
                .accessibilityLabel("Настройки быстрого запроса")
            }
            HStack(alignment: .top, spacing: 6) {
                TextField("Что сделать?", text: $text, axis: .vertical)
                    .lineLimit(3...8)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityLabel("Задача")
                Button {
                    // macOS' own dictation, into the field: no microphone permission of the app's own.
                    focused = true
                    Task { @MainActor in NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) }
                } label: {
                    Image(systemName: "mic")
                }
                .buttonStyle(.borderless)
                .help("Диктовка macOS: говорите — текст появится в поле. Включается в Системных настройках → «Клавиатура».")
                .accessibilityLabel("Диктовка")
            }
            if files.isEmpty {
                Text("Файлы и снимки экрана можно перетащить в это окно — агент получит их пути.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(files, id: \.self) { file in
                        HStack(spacing: 4) {
                            Image(systemName: "paperclip").foregroundStyle(.secondary)
                            Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                            Button {
                                files.removeAll { $0 == file }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Убрать файл")
                        }
                        .font(.callout)
                    }
                }
            }
            if store.projects.isEmpty {
                Label("Нет git-проектов: укажите папку с проектами в профиле — Настройки → «Профили».", systemImage: "folder.badge.questionmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !remote.startable.filter({ $0.agents.claude }).isEmpty {
                Picker("Где выполнить", selection: $computer) {
                    Text("Этот Mac").tag("")
                    ForEach(remote.startable.filter { $0.agents.claude }, id: \.machine.id) { Text(verbatim: name($0.machine)).tag($0.machine.id) }
                }
                .help(String(localized: "Другой компьютер: задача уйдёт туда в фон — Claude Code с правами фоновых задач; итог придёт уведомлением сюда"))
            }
            if let place {
                Picker("Проект", selection: $remoteTarget) {
                    ForEach(place.projects, id: \.path) { Text(verbatim: $0.name).tag(Optional(RemoteTarget.there($0.path))) }
                    let missing = missing(on: place)
                    if !missing.isEmpty {
                        Section("Перенести с этого Mac") {
                            ForEach(missing) { Text(verbatim: $0.name).tag(Optional(RemoteTarget.bring($0.path))) }
                        }
                    }
                }
                if case let .bring(path)? = remoteTarget {
                    Label {
                        Text("«\(URL(fileURLWithPath: path).lastPathComponent)» на «\(name(place.machine))» ещё нет: он будет скачан там с GitHub, а если доступа нет — перенесён отсюда со всеми ветками, в папку Projects.")
                            + Text(uncommitted ? " " + String(localized: "Незакоммиченные изменения остаются здесь: там будет последний коммит.") : "")
                    } icon: {
                        Image(systemName: "shippingbox")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                                    Text(verbatim: file).font(.callout.monospaced())
                                }
                                .toggleStyle(.checkbox)
                            }
                            Text("Отмеченные уходят на «\(name(place.machine))» перед каждой задачей и запоминаются для этого проекта; там их читаете только вы.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 4)
                    } label: {
                        Label("Файлы с настройками: \(secretTicked.count) из \(secretFiles.count)", systemImage: "key")
                            .font(.callout)
                    }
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
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Разрешить…") { SessionActions.allowBackground(on: place.machine) }
                            .controlSize(.small)
                    }
                }
            } else {
            HStack(spacing: 10) {
                Picker("Проект", selection: $projectPath) {
                    ForEach(store.projects) { Text($0.name).tag(Optional($0.path)) }
                }
                .disabled(store.projects.isEmpty)
                Picker("Агент", selection: $agent) {
                    ForEach(agents, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
            }
            if place == nil, agent == .claudeCode, mode == .background, launcher.canLaunchBoth {
                HStack(spacing: 6) {
                    Toggle("И в Codex — сравнить", isOn: $alsoCodex)
                        .toggleStyle(.checkbox)
                        .help("Ту же задачу получат Claude и Codex, каждый в своём worktree проекта; итог придёт, когда закончат оба")
                    BetaBadge()
                }
            }
            HStack(spacing: 8) {
                if let place {
                    Text(remoteStep ?? String(localized: "Claude Code в фоне на «\(name(place.machine))»")).font(.callout).foregroundStyle(.secondary)
                } else {
                Picker("Как запустить", selection: $mode) {
                    ForEach(QuickPrompt.modes(for: agent), id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help(agent == .claudeCode
                    ? String(localized: "Фон — claude -p без окна, итог уведомлением; Терминал — новое окно, можно отвечать Claude")
                    : agent == .codex
                    ? String(localized: "Фон — codex exec без окна, пишет только в папке проекта, итог уведомлением; Терминал — задача в буфере обмена, вставьте ⌘V")
                    : String(localized: "Другие агенты — только в Терминале: задача в буфере обмена, вставьте ⌘V"))
                }
                if isLaunching || sendingRemote { ProgressView().controlSize(.small) }
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isBringing ? "Перенести и запустить" : "Запустить") { send() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)
            }
            answer
        }
        .padding(16)
        .frame(width: 540)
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

    /// How the request went, and the launcher's questions («Запустить всё равно», the limit).
    @ViewBuilder private var answer: some View {
        if let remoteFailure {
            messageLabel(LaunchController.Message(text: remoteFailure, isError: true))
        } else if let path = sentPath, !isLaunching, let message = launcher.messages[path], let project {
            VStack(alignment: .leading, spacing: 6) {
                messageLabel(message)
                HStack(spacing: 6) {
                    if launcher.pendingConfirmation[path] != nil {
                        Button("Запустить всё равно") { followUp { launcher.confirmPending(in: project) } }
                    }
                    if launcher.pendingLimit[path] != nil {
                        Button("Запустить после сброса") { followUp { launcher.launchAfterReset(in: project) } }
                        Button("Запустить сейчас") { followUp { launcher.launchDespiteLimit(in: project) } }
                        if launcher.pendingLimit[path]?.codexPath == nil, launcher.canHandOverPending {
                            Button("В \(AgentKind.codex.title)") { followUp { launcher.handOverPending(in: project) } }
                                .help("Claude близок к лимиту: ту же задачу выполнит Codex в фоне")
                        }
                    }
                }
                .controlSize(.small)
            }
        } else if let note = quickPrompt.note {
            messageLabel(note)
        }
    }

    private func messageLabel(_ message: LaunchController.Message) -> some View {
        Label {
            Text(message.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(message.isError ? .red : .secondary)
        }
        .font(.callout)
    }

    /// A new request: empty text, Claude Code, the project in front (or the last one).
    private func reset() {
        text = ""
        files = []
        sentPath = nil
        agent = .claudeCode
        let candidates = store.projects.map { QuickPrompt.Candidate(name: $0.name, path: $0.path, lastActivity: $0.lastActivity) }
        projectPath = QuickPrompt.defaultProject(candidates, front: quickPrompt.front, last: settings.quickPrompt.lastProject)
        mode = QuickPrompt.mode(for: agent, last: settings.quickPrompt.lastMode.flatMap(LaunchMode.init(rawValue:)),
                                preferred: settings.defaultLaunchMode)
        if let preset = quickPrompt.presetComputer { computer = preset }
        focused = true
    }

    private func send() {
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
                .font(.callout.weight(.medium))
            ForEach(needs.pending) { step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if installing == step.key {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: step.toolFound ? "arrow.down.circle" : "exclamationmark.triangle")
                            .foregroundStyle(step.toolFound ? Color.secondary : Color.orange)
                    }
                    Text(verbatim: step.command).font(.callout.monospaced())
                    Text("по \(step.dir.isEmpty ? step.why : step.dir + "/" + step.why)").foregroundStyle(.secondary)
                    if !step.toolFound {
                        Text("нет \(step.tool): \(step.install)").foregroundStyle(.orange).textSelection(.enabled)
                    }
                }
                .font(.callout)
            }
            ForEach(needs.missingTools, id: \.name) { tool in
                Label {
                    Text("Нет \(tool.name) (для \(tool.why)): \(tool.install)").textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.callout)
                .foregroundStyle(.orange)
            }
            if needs.nodeMismatch, let node = needs.node {
                Text(node.have.map { String(localized: "Проект просит node \(node.want), а там \($0).") }
                     ?? String(localized: "Проект просит node \(node.want), а node там нет."))
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let failure {
                Text(verbatim: failure)
                    .font(.caption.monospaced())
                    .foregroundStyle(.red)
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
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}
