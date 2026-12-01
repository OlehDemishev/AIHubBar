import SwiftUI

/// «Компьютеры» (docs/specs/SPEC-remote-tasks.md, stage 4): a card per other computer — whether it answers, which agents
/// are there, its projects and background tasks, and what can be started there. Opened from the panel's «Ещё» menu,
/// the «На других компьютерах» heading and Settings; meant to become a section of the app's main window later.
struct ComputersWindow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppRequests.self) private var requests
    @Environment(MobilePhones.self) private var phones
    @State private var pairsPhone = false
    /// Inside the main window: this Mac's card first (the agreed mock-up), and no window-sized minimum.
    var embedded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Компьютеры").scaledFont(.title2, weight: .semibold)
                    Text("Другие Mac и серверы, куда этот Mac входит по SSH: их сессии, фоновые задачи и проекты.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if MobileFeature.isOn {
                    Button("Привязать телефон…") { pairsPhone = true }
                }
                Button("Добавить компьютер…", action: openSettings)
            }
            .padding(16)
            Divider()
            if MobileFeature.isOn, !phones.phones.isEmpty {
                PhonesSection().padding([.horizontal, .top], 16)
            }
            if embedded {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ThisMacCard()
                        ForEach(settings.remoteMachines) { ComputerCard(machine: $0) }
                        if settings.remoteMachines.isEmpty {
                            Text("«Добавить компьютер…» найдёт Mac в сети и подключит его за пару шагов.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
            } else if settings.remoteMachines.isEmpty {
                ContentUnavailableView {
                    Label("Других компьютеров пока нет", systemImage: "desktopcomputer")
                } description: {
                    Text("«Добавить компьютер…» найдёт Mac в сети и подключит его за пару шагов.")
                } actions: {
                    Button("Добавить компьютер…", action: openSettings)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(settings.remoteMachines) { ComputerCard(machine: $0) }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: embedded ? 0 : 560, minHeight: embedded ? 0 : 420)
        // The design's base: white cards on grey, in both themes and both places.
        .background(Design.Base.background.color)
        .sheet(isPresented: $pairsPhone) { PhonePairingSheet() }
    }

    private func openSettings() {
        SettingsRoute.open(module: .sessions)
        requests.openWindow(.settings)
    }
}

private struct ComputerCard: View {
    let machine: RemoteMachine
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteMachines.self) private var remote
    @Environment(ProjectStore.self) private var store
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(AppRequests.self) private var requests
    @State private var bringing: String?
    @State private var bringNote: (text: String, failed: Bool)?
    @State private var showsAllRuns = false
    /// Tasks shown before «Показать все».
    private static let shownRuns = 5

    private var title: String { machine.name.isEmpty ? machine.host : machine.name }
    private var link: RemoteMachines.Link? { remote.links[machine.id] }
    private var color: Color { MachineColor.color(for: machine.id, in: settings.remoteMachines) }
    private var runs: [RemoteSnapshot.Run] {
        (remote.runs[machine.id] ?? []).sorted { a, b in
            if (a.state == .running) != (b.state == .running) { return a.state == .running }
            return (a.finished ?? a.started ?? .distantPast) > (b.finished ?? b.started ?? .distantPast)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !machine.isOn {
                Text("Выключен в Настройках: его сессии и задачи не показываются.")
                    .foregroundStyle(.secondary)
            } else if link == .connected, let place = remote.places[machine.id] {
                agents(place.agents)
                actions(place)
                if let bringNote {
                    Text(verbatim: bringNote.text)
                        .scaledFont(.callout)
                        .foregroundStyle(bringNote.failed ? .red : .secondary)
                        .textSelection(.enabled)
                }
                if !place.projects.isEmpty {
                    DisclosureGroup("Проекты: \(place.projects.count)") {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(place.projects, id: \.path) { project in
                                HStack(spacing: 6) {
                                    Text(verbatim: project.name).fontWeight(.medium)
                                    Text(verbatim: PathText.tilde(project.path)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                .scaledFont(.callout)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                if !runs.isEmpty {
                    Text("Фоновые задачи").scaledFont(.callout, weight: .medium).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(showsAllRuns ? runs : Array(runs.prefix(Self.shownRuns))) {
                            RemoteRunRow(run: $0, machineID: machine.id, computer: title, color: color, inCard: true)
                        }
                        if runs.count > Self.shownRuns {
                            Button(showsAllRuns ? String(localized: "Свернуть") : String(localized: "Показать все (\(runs.count))")) { showsAllRuns.toggle() }
                                .buttonStyle(.link)
                                .padding(.leading, 8)
                        }
                    }
                }
            } else if case let .offline(reason)? = link {
                Text(verbatim: reason)
                    .scaledFont(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Подключиться снова") { remote.reconnect(machine) }
            } else if link == .needsSetup {
                Text("Помощника AI Hub Bar там нет: «Установить» в Настройках.").foregroundStyle(.secondary)
                Button("Открыть Настройки…") {
                    SettingsRoute.open(module: .sessions)
                    requests.openWindow(.settings)
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Подключаюсь…").foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
        .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 4).padding(.vertical, 12).padding(.leading, 4) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(MachineColor.palette.indices, id: \.self) { index in
                    Button {
                        if let at = settings.remoteMachines.firstIndex(where: { $0.id == machine.id }) { settings.remoteMachines[at].color = index }
                    } label: {
                        if MachineColor.index(for: machine.id, in: settings.remoteMachines) == index {
                            Label(MachineColor.names[index], systemImage: "checkmark")
                        } else {
                            Text(MachineColor.names[index])
                        }
                    }
                }
            } label: {
                // The label on the image itself: on the menu it was lost after the first pick.
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(color)
                    .accessibilityLabel(String(localized: "Цвет компьютера в панели"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "Цвет компьютера в панели"))
            Text(verbatim: title).scaledFont(.headline)
            Text(verbatim: machine.host).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            let running = runs.filter { $0.state == .running }.count
            if running > 0 {
                Label("в фоне: \(running)", systemImage: "moon.zzz.fill").scaledFont(.callout).foregroundStyle(.secondary)
            }
            if let link {
                Text(link.title)
                    .scaledFont(.callout)
                    .foregroundStyle(link == .connected ? .green : link == .connecting ? .secondary : .orange)
            }
        }
    }

    private func agents(_ agents: RemoteSnapshot.Agents) -> some View {
        HStack(spacing: 12) {
            mark("Claude Code", agents.claude)
            mark("Codex", agents.codex)
            if agents.claude {
                if agents.background {
                    Label("фоновые задачи разрешены", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Button("Разрешить фоновые задачи…") { SessionActions.allowBackground(on: machine) }
                        .controlSize(.small)
                }
            }
        }
        .scaledFont(.callout)
    }

    private func mark(_ name: String, _ present: Bool) -> some View {
        Label(name, systemImage: present ? "checkmark.circle.fill" : "minus.circle")
            .foregroundStyle(present ? Color.primary : Color.secondary)
            .help(present ? String(localized: "\(name) есть на этом компьютере") : String(localized: "\(name) там не найден"))
    }

    private func actions(_ place: (projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> some View {
        let missing = store.projects.filter { local in !place.projects.contains { $0.name == local.name } }
        return HStack(spacing: 8) {
            Menu("Новая сессия") {
                ForEach(place.projects, id: \.path) { project in
                    if place.agents.claude && place.agents.codex {
                        Menu {
                            Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: "claude") } label: { Text(verbatim: "Claude Code") }
                            Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: "codex") } label: { Text(verbatim: "Codex") }
                        } label: { Text(verbatim: project.name) }
                    } else {
                        Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: place.agents.claude ? "claude" : "codex") } label: {
                            Text(verbatim: project.name)
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(!(place.agents.claude || place.agents.codex) || place.projects.isEmpty)
            .help(String(localized: "Терминал откроет ssh в выбранной папке и запустит агента там"))
            Button("Фоновая задача…") { quickPrompt.show(computer: machine.id) }
                .disabled(!place.agents.claude)
                .help(String(localized: "«Быстрый запрос» сразу с этим компьютером"))
            Menu("Перенести проект") {
                ForEach(missing) { project in
                    Button { bring(project) } label: { Text(verbatim: project.name) }
                }
            }
            .fixedSize()
            .disabled(missing.isEmpty || bringing != nil)
            .help(String(localized: "Проект с этого Mac — с GitHub, а если там нет доступа, отсюда со всеми ветками, в папку Projects там"))
            if bringing != nil { ProgressView().controlSize(.small) }
        }
    }

    private func bring(_ project: Project) {
        bringing = project.path
        bringNote = (String(localized: "Переношу «\(project.name)»…"), false)
        Task {
            switch await remote.transfer(machineID: machine.id, project: project.path) {
            case let .success(folder): bringNote = (String(localized: "«\(project.name)» перенесён: \(PathText.tilde(folder))."), false)
            case let .failure(error): bringNote = (error.message, true)
            }
            bringing = nil
        }
    }
}

/// This Mac in «Компьютеры» of the main window: its agents, what runs on it, its projects, «Фоновая задача…».
struct ThisMacCard: View {
    @Environment(AIServiceStore.self) private var services
    @Environment(SessionStore.self) private var sessions
    @Environment(RunStore.self) private var runs
    @Environment(ProjectStore.self) private var store
    @Environment(QuickPromptController.self) private var quickPrompt

    private var agents: [String] {
        [(AgentKind.claudeCode, "Claude Code"), (.codex, "Codex"), (.copilot, "Copilot"), (.gemini, "Gemini")]
            .compactMap { kind, name in
                guard let info = services.agents[kind] else { return nil }
                return ThisMacCard.shortVersion(info.version).map { "\(name) \($0)" } ?? name
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer").scaledFont(.title3).foregroundStyle(Design.computer(0))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: Host.current().localizedName ?? "Mac").scaledFont(.headline)
                    Text("этот Mac · главный").scaledFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StateChip(state: .done, title: String(localized: "на связи"))
            }
            if !agents.isEmpty {
                HStack(spacing: 6) {
                    ForEach(agents, id: \.self) { agent in
                        Text(verbatim: agent)
                            .scaledFont(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: Design.Radius.small).fill(Color.primary.opacity(0.06)))
                    }
                }
            }
            HStack(spacing: 8) {
                stat(sessions.items.filter { $0.session.machine == nil && $0.state != .ended }.count, String(localized: "сессии"))
                stat(runs.running.count, String(localized: "в фоне"))
                stat(store.projects.count, String(localized: "проектов"))
            }
            Button("Фоновая задача…") { quickPrompt.show() }
        }
        .padding(14)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
        .overlay(alignment: .leading) { Capsule().fill(Design.computer(0)).frame(width: 4).padding(.vertical, 12).padding(.leading, 4) }
    }

    /// «2.1.330» out of «codex-cli 0.166.0-alpha.5.1» or «GitHub Copilot CLI 1.0.105.»: the first dotted number.
    static func shortVersion(_ version: String?) -> String? {
        guard let version, let match = version.firstMatch(of: /[0-9]+(\.[0-9]+)+/) else { return nil }
        return String(match.output.0)
    }

    private func stat(_ value: Int, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: "\(value)").scaledFont(.title3, weight: .semibold)
            Text(verbatim: title).scaledFont(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.medium).fill(Color.primary.opacity(0.05)))
    }
}
