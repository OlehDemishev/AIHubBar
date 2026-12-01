import AppKit
import SwiftUI

/// What «Компьютеры» can have chosen.
enum ComputerPick: Hashable {
    case thisMac
    case machine(String)
    case phone(String)

    /// The main window's sidebar names a computer as `computer:self`, `computer:<id>` or `phone:<pairing>`.
    init?(sidebar: String) {
        if sidebar == "computer:self" { self = .thisMac; return }
        if sidebar.hasPrefix("computer:") { self = .machine(String(sidebar.dropFirst("computer:".count))); return }
        if sidebar.hasPrefix("phone:") { self = .phone(String(sidebar.dropFirst("phone:".count))); return }
        return nil
    }
}

/// «Компьютеры» in variant D: a search bar, this Mac, the other computers and the phones as a list, the chosen one
/// on the right — its agents, what runs on it, its projects — and its actions with keys at the bottom. The
/// stand-alone «Компьютеры» window keeps its cards.
struct MainComputersView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteMachines.self) private var remote
    @Environment(SessionStore.self) private var sessions
    @Environment(RunStore.self) private var runs
    @Environment(ProjectStore.self) private var store
    @Environment(MobilePhones.self) private var phones
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(AppRequests.self) private var requests
    @Environment(\.panelTextScale) private var scale
    @AppStorage("mainWindowSection") private var sidebarSelection = MainSection.computers.rawValue
    @State private var search = ""
    @State private var picked: ComputerPick?
    @State private var pairsPhone = false
    @State private var unpairing: Mobile.PairingRecord?
    @FocusState private var searchFocused: Bool

    private var thisMac: String { Host.current().localizedName ?? "Mac" }

    private func matches(_ texts: String?...) -> Bool {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let text = texts.compactMap { $0 }.joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    private var machines: [RemoteMachine] {
        settings.remoteMachines.filter { machine in
            let projects = remote.places[machine.id]?.projects.map(\.name).joined(separator: " ")
            return matches(machine.title, machine.host, projects)
        }
    }

    private var phoneList: [Mobile.PairingRecord] {
        MobileFeature.isOn ? phones.phones.filter { matches($0.phone.name) } : []
    }

    /// The one picked, else the one the sidebar names; one that is gone falls back to this Mac.
    private var chosen: ComputerPick {
        let pick = picked ?? ComputerPick(sidebar: sidebarSelection) ?? .thisMac
        switch pick {
        case .thisMac: return pick
        case .machine(let id): return settings.remoteMachines.contains { $0.id == id } ? pick : .thisMac
        case .phone(let pairing): return phones.phones.contains { $0.pairing == pairing } ? pick : .thisMac
        }
    }

    var body: some View {
        let connected = settings.remoteMachines.filter { remote.links[$0.id] == .connected }.count
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти компьютер или проект…", text: $search, focus: $searchFocused) {
                BarStat(title: "На связи", value: "\(connected + 1) из \(settings.remoteMachines.count + 1)")
                if MobileFeature.isOn {
                    BarStat(title: "Телефоны", value: "\(phones.phones.count)")
                }
                PrimaryBarButton(title: "Добавить компьютер", keys: ["⌘", "N"]) { openSettings() }
                    .keyboardShortcut("n", modifiers: .command)
                    .padding(.leading, 4)
            }
            HStack(spacing: 0) {
                list
                    .frame(width: 400 * min(scale, 1.15))
                Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                ScrollView {
                    detail
                        .padding(.horizontal, 26)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Design.Base.text.color.opacity(0.015))
            }
            ActionBar(note: note, actions: actions)
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .sheet(isPresented: $pairsPhone) { PhonePairingSheet() }
        .confirmationDialog(
            unpairing.map { String(localized: "Отвязать «\($0.phone.name)»?") } ?? "",
            isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } })
        ) {
            Button("Отвязать", role: .destructive) {
                if let unpairing { phones.unpair(unpairing.pairing) }
                unpairing = nil
                picked = .thisMac
            }
            Button("Отмена", role: .cancel) { unpairing = nil }
        } message: {
            Text("Телефон перестанет видеть этот Mac. Чтобы вернуть его, привяжите телефон снова.")
        }
    }

    // MARK: The list

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ListSectionTitle(title: String(localized: "Компьютеры"))
                if matches(thisMac, "Mac") {
                    row(.thisMac) {
                        GlassTile(symbol: "desktopcomputer", top: Design.computer(0).opacity(0.85), bottom: Design.computer(0), size: 30)
                        nameBlock(thisMac, note: String(localized: "этот Mac · главный"))
                        status(String(localized: "на связи"), color: Design.State.done.tint.color, live: true)
                    }
                }
                ForEach(machines) { machine in
                    let color = Design.computer(MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1)
                    row(.machine(machine.id)) {
                        GlassTile(symbol: "laptopcomputer", top: color.opacity(0.85), bottom: color, size: 30)
                        nameBlock(machine.title, note: machine.host, mono: true)
                        linkStatus(machine)
                    }
                }
                if !phoneList.isEmpty {
                    ListSectionTitle(title: String(localized: "Телефоны"))
                    ForEach(phoneList, id: \.pairing) { phone in
                        row(.phone(phone.pairing)) {
                            GlassTile(symbol: phone.phone.platform == "android" ? "candybarphone" : "iphone",
                                      top: Color(white: 0.32), bottom: Color(white: 0.2), size: 30)
                            nameBlock(phone.phone.name, note: String(localized: "привязан \(Self.date(phone.paired))"))
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func row<Content: View>(_ pick: ComputerPick, @ViewBuilder content: () -> Content) -> some View {
        let built = content()
        return ListRowFrame(isSelected: chosen == pick, height: 54) { built }
            .onTapGesture { picked = pick }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(chosen == pick ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { picked = pick }
    }

    private func nameBlock(_ name: String, note: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name).fontWeight(.semibold).lineLimit(1)
            Text(verbatim: note)
                .scaledFont(size: mono ? 11.5 : 12, design: mono ? .monospaced : nil)
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ text: String, color: Color, live: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7 * scale, height: 7 * scale).liveGlow(color, on: live)
            Text(verbatim: text).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
        }
        .fixedSize()
    }

    @ViewBuilder private func linkStatus(_ machine: RemoteMachine) -> some View {
        if !machine.isOn {
            status(String(localized: "выключен"), color: Design.State.ended.tint.color, live: false)
        } else {
            let link = remote.links[machine.id]
            let color = switch link {
            case .connected?: Design.State.done.tint.color
            case .connecting?, nil: Design.State.ended.tint.color
            case .offline?, .needsSetup?: Design.State.waiting.tint.color
            }
            status(link?.title ?? String(localized: "подключение…"), color: color, live: link == .connected)
        }
    }

    // MARK: The chosen one

    @ViewBuilder private var detail: some View {
        switch chosen {
        case .thisMac: thisMacDetail
        case .machine(let id):
            if let machine = settings.remoteMachines.first(where: { $0.id == id }) {
                MachineDetail(machine: machine)
            } else {
                thisMacDetail
            }
        case .phone(let pairing):
            if let phone = phones.phones.first(where: { $0.pairing == pairing }) {
                phoneDetail(phone)
            } else {
                thisMacDetail
            }
        }
    }

    private var thisMacDetail: some View {
        VStack(alignment: .leading, spacing: 18) {
            DetailHeader(state: String(localized: "на связи · главный"), stateColor: Design.State.done.tint.color, live: true,
                         title: thisMac, colorIndex: 0)
            ThisMacAgents()
            HStack(spacing: 10) {
                DetailTile(title: "Сессии") {
                    bigNumber("\(sessions.items.filter { $0.session.machine == nil && $0.state != .ended }.count)")
                }
                DetailTile(title: "В фоне") { bigNumber("\(runs.running.count)") }
                DetailTile(title: "Проекты") { bigNumber("\(store.projects.count)") }
                DetailTile(title: "Свободно") { bigNumber(DiskSpace.freeBytes().map(CommandStore.diskText) ?? "—") }
            }
            ActiveProjects()
        }
    }

    private func phoneDetail(_ phone: Mobile.PairingRecord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            DetailHeader(state: String(localized: "привязан \(Self.date(phone.paired))"), stateColor: Design.State.done.tint.color, live: false,
                         title: phone.phone.name, colorIndex: nil)
            Text("Телефон видит сессии, лимиты и задачи этого Mac и других компьютеров и отвечает на запросы. Всё шифруется на устройствах.")
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let note = phones.relayNote(for: phone.pairing) {
                Text(verbatim: note).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bigNumber(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(size: 20, weight: .semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    // MARK: The action bar

    private var note: String {
        switch chosen {
        case .thisMac: String(localized: "Выбрано: \(thisMac)")
        case .machine(let id): String(localized: "Выбрано: \(settings.remoteMachines.first { $0.id == id }?.title ?? id)")
        case .phone(let pairing): String(localized: "Выбрано: \(phones.phones.first { $0.pairing == pairing }?.phone.name ?? pairing)")
        }
    }

    private var actions: [BarAction] {
        switch chosen {
        case .thisMac:
            var list: [BarAction] = []
            if MobileFeature.isOn {
                list.append(BarAction(id: "pair", title: String(localized: "Привязать телефон"), keys: ["⌘", "P"],
                                      shortcut: KeyboardShortcut("p", modifiers: .command)) { pairsPhone = true })
            }
            list.append(BarAction(id: "task", title: String(localized: "Фоновая задача"), keys: ["⌘", "B"],
                                  shortcut: KeyboardShortcut("b", modifiers: .command), isMain: true) { quickPrompt.show() })
            return list
        case .machine(let id):
            guard let machine = settings.remoteMachines.first(where: { $0.id == id }) else { return [] }
            switch remote.links[id] {
            case .connected?:
                let canRun = remote.places[id]?.agents.claude == true
                return canRun ? [BarAction(id: "task", title: String(localized: "Фоновая задача"), keys: ["⌘", "B"],
                                           shortcut: KeyboardShortcut("b", modifiers: .command), isMain: true) { quickPrompt.show(computer: id) }] : []
            case .offline?:
                return [BarAction(id: "reconnect", title: String(localized: "Подключиться снова"), keys: ["⌘", "R"],
                                  shortcut: KeyboardShortcut("r", modifiers: .command), isMain: true) { remote.reconnect(machine) }]
            case .needsSetup?:
                return [BarAction(id: "setup", title: String(localized: "Открыть Настройки…"), isMain: true) { openSettings() }]
            default:
                return []
            }
        case .phone(let pairing):
            guard let phone = phones.phones.first(where: { $0.pairing == pairing }) else { return [] }
            return [BarAction(id: "unpair", title: String(localized: "Отвязать…"), keys: ["⌘", "⌫"],
                              shortcut: KeyboardShortcut(.delete, modifiers: .command), isDestructive: true) { unpairing = phone }]
        }
    }

    private func openSettings() {
        SettingsRoute.open(module: .sessions)
        requests.openWindow(.settings)
    }

    static func date(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .omitted)
    }
}

/// The top of the chosen one: its state, its name, its colour.
private struct DetailHeader: View {
    let state: String
    let stateColor: Color
    let live: Bool
    let title: String
    let colorIndex: Int?
    var subtitle: String?
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 7 * scale, height: 7 * scale).liveGlow(stateColor, on: live)
                Text(verbatim: state)
            }
            .scaledFont(size: 12, weight: .semibold)
            .foregroundStyle(stateColor)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: title).scaledFont(size: 24, weight: .semibold).tracking(-0.5)
                Spacer()
                if let colorIndex {
                    Circle().fill(Design.computer(colorIndex)).frame(width: 12 * scale, height: 12 * scale)
                        .accessibilityLabel(String(localized: "Цвет компьютера в панели"))
                }
            }
            if let subtitle {
                Text(verbatim: subtitle).scaledFont(size: 12, design: .monospaced).foregroundStyle(Design.Base.secondary.color)
                    .textSelection(.enabled)
            }
        }
    }
}

/// This Mac's agents with their versions, as chips.
private struct ThisMacAgents: View {
    @Environment(AIServiceStore.self) private var services

    var body: some View {
        let agents = [(AgentKind.claudeCode, "Claude Code"), (.codex, "Codex"), (.copilot, "Copilot"), (.gemini, "Gemini")]
            .compactMap { kind, name in services.agents[kind].map { (name, ThisMacCard.shortVersion($0.version)) } }
        FlowRow {
            ForEach(agents, id: \.0) { name, version in AgentChip(name: name, version: version, present: true) }
        }
    }
}

/// «Claude Code 2.1.330»: an agent there, or a quiet one that isn't.
private struct AgentChip: View {
    let name: String
    let version: String?
    let present: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name)
            if let version { Text(verbatim: version).foregroundStyle(Design.Base.secondary.color) }
            if !present { Text("нет").foregroundStyle(Design.Base.secondary.color) }
        }
        .scaledFont(size: 12)
        .foregroundStyle(present ? Design.Base.text.color : Design.Base.secondary.color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Design.Base.text.color.opacity(present ? 0.05 : 0.02)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Design.Base.text.color.opacity(0.07)))
    }
}

/// «Проекты, где было движение»: this Mac's projects, the most recent first, with what runs in them.
private struct ActiveProjects: View {
    @Environment(ProjectStore.self) private var store
    @Environment(SessionStore.self) private var sessions
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let recent = store.projects.filter { $0.lastActivity != nil }
            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            .prefix(6)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Проекты, где было движение").scaledFont(size: 11, weight: .semibold).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(Design.Base.secondary.color)
                    .padding(.bottom, 6)
                ForEach(Array(recent)) { project in
                    let working = sessions.items.contains { $0.session.machine == nil && $0.state == .running && $0.session.cwd.hasPrefix(project.path) }
                    HStack(spacing: 10) {
                        Circle().fill(working ? Design.State.running.tint.color : Design.Base.text.color.opacity(0.25))
                            .frame(width: 7 * scale, height: 7 * scale)
                            .liveGlow(Design.State.running.tint.color, on: working)
                        Text(verbatim: project.name).fontWeight(.semibold)
                        Spacer(minLength: 8)
                        if let branch = project.branch {
                            Text(verbatim: branch).scaledFont(size: 12, design: .monospaced).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                        }
                        if let last = project.lastActivity {
                            Text(verbatim: RelativeTime.ago(last)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                                .frame(minWidth: 70 * scale, alignment: .trailing)
                        }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .top) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
                }
            }
        }
    }
}

/// Another computer, chosen: its state and, when it answers, its agents, actions, projects and background tasks.
private struct MachineDetail: View {
    let machine: RemoteMachine
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteMachines.self) private var remote
    @Environment(ProjectStore.self) private var store
    @Environment(SessionStore.self) private var sessions
    @Environment(AppRequests.self) private var requests
    @State private var bringing: String?
    @State private var bringNote: (text: String, failed: Bool)?

    private var link: RemoteMachines.Link? { remote.links[machine.id] }
    private var colorIndex: Int { MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1 }
    private var runs: [RemoteSnapshot.Run] {
        (remote.runs[machine.id] ?? []).sorted { a, b in
            if (a.state == .running) != (b.state == .running) { return a.state == .running }
            return (a.finished ?? a.started ?? .distantPast) > (b.finished ?? b.started ?? .distantPast)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DetailHeader(state: stateText, stateColor: stateColor, live: link == .connected, title: machine.title,
                         colorIndex: colorIndex, subtitle: machine.host)
            if !machine.isOn {
                Text("Выключен в Настройках: его сессии и задачи не показываются.").foregroundStyle(Design.Base.secondary.color)
            } else if link == .connected, let place = remote.places[machine.id] {
                FlowRow {
                    AgentChip(name: "Claude Code", version: nil, present: place.agents.claude)
                    AgentChip(name: "Codex", version: nil, present: place.agents.codex)
                    if place.agents.claude {
                        if place.agents.background {
                            AgentChip(name: String(localized: "фоновые задачи разрешены"), version: nil, present: true)
                        } else {
                            Button("Разрешить фоновые задачи…") { SessionActions.allowBackground(on: machine) }
                        }
                    }
                }
                actionsRow(place)
                if let bringNote {
                    Text(verbatim: bringNote.text).scaledFont(.callout)
                        .foregroundStyle(bringNote.failed ? Design.State.error.tint.color : Design.Base.secondary.color)
                        .textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    DetailTile(title: "Сессии") {
                        Text(verbatim: "\(sessions.items.filter { $0.session.machine?.id == machine.id && $0.state != .ended }.count)")
                            .scaledFont(size: 20, weight: .semibold).monospacedDigit()
                    }
                    DetailTile(title: "В фоне") {
                        Text(verbatim: "\(runs.filter { $0.state == .running }.count)").scaledFont(size: 20, weight: .semibold).monospacedDigit()
                    }
                    DetailTile(title: "Проекты") {
                        Text(verbatim: "\(place.projects.filter { PathText.tilde($0.path) != "~" }.count)")
                            .scaledFont(size: 20, weight: .semibold).monospacedDigit()
                    }
                }
                // The home folder comes back as a «project» when a session ran there: not one to list.
                let projects = place.projects.filter { PathText.tilde($0.path) != "~" }
                if !projects.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        caption(String(localized: "Проекты там"))
                        ForEach(projects, id: \.path) { project in
                            HStack(spacing: 10) {
                                Text(verbatim: project.name).fontWeight(.semibold)
                                Spacer(minLength: 8)
                                Text(verbatim: PathText.tilde(project.path)).scaledFont(size: 12, design: .monospaced)
                                    .foregroundStyle(Design.Base.secondary.color).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.vertical, 7)
                            .overlay(alignment: .top) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
                        }
                    }
                }
                if !runs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        caption(String(localized: "Фоновые задачи"))
                        ForEach(runs.prefix(8)) {
                            RemoteRunRow(run: $0, machineID: machine.id, computer: machine.title, color: Design.computer(colorIndex), inCard: true)
                        }
                    }
                }
            } else if case let .offline(reason)? = link {
                Text(verbatim: reason).scaledFont(.callout).foregroundStyle(Design.Base.secondary.color).textSelection(.enabled)
            } else if link == .needsSetup {
                Text("Помощника AI Hub Bar там нет: «Установить» в Настройках.").foregroundStyle(Design.Base.secondary.color)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Подключаюсь…").foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
    }

    private var stateText: String {
        guard machine.isOn else { return String(localized: "выключен") }
        return link?.title ?? String(localized: "подключение…")
    }

    private var stateColor: Color {
        guard machine.isOn else { return Design.State.ended.tint.color }
        return switch link {
        case .connected?: Design.State.done.tint.color
        case .offline?, .needsSetup?: Design.State.waiting.tint.color
        default: Design.State.ended.tint.color
        }
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(size: 11, weight: .semibold).textCase(.uppercase).tracking(0.6)
            .foregroundStyle(Design.Base.secondary.color)
            .padding(.bottom, 6)
    }

    /// «Новая сессия», «Перенести проект» and the colour: menus, so they stay here rather than in the action bar.
    private func actionsRow(_ place: (projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> some View {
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
            Menu("Перенести проект") {
                ForEach(missing) { project in
                    Button { bring(project) } label: { Text(verbatim: project.name) }
                }
            }
            .fixedSize()
            .disabled(missing.isEmpty || bringing != nil)
            .help(String(localized: "Проект с этого Mac — с GitHub, а если там нет доступа, отсюда со всеми ветками, в папку Projects там"))
            Menu("Цвет") {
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
            }
            .fixedSize()
            .help(String(localized: "Цвет компьютера в панели"))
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
