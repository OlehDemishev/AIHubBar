import AppKit
import SwiftUI

/// What «Компьютеры» can have chosen.
enum ComputerPick: Hashable {
    case thisMac
    case machine(String)
    case phone(String)
    /// A computer this one sees through the relay, by its link's pairing id.
    case link(String)

    /// The main window's sidebar names a computer as `computer:self`, `computer:<id>`, `phone:<pairing>` or
    /// `link:<pairing>`.
    init?(sidebar: String) {
        if sidebar == "computer:self" { self = .thisMac; return }
        if sidebar.hasPrefix("computer:") { self = .machine(String(sidebar.dropFirst("computer:".count))); return }
        if sidebar.hasPrefix("phone:") { self = .phone(String(sidebar.dropFirst("phone:".count))); return }
        if sidebar.hasPrefix("link:") { self = .link(String(sidebar.dropFirst("link:".count))); return }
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
    @Environment(MobileLinks.self) private var links
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(AppRequests.self) private var requests
    @Environment(\.panelTextScale) private var scale
    @AppStorage("mainWindowSection") private var sidebarSelection = MainSection.computers.rawValue
    @State private var search = ""
    @State private var picked: ComputerPick?
    @State private var addsDevice = false
    @State private var pairsPhone = false
    @State private var pairsComputer = false
    @State private var linksComputer = false
    /// A computer added over SSH with AI Hub Bar's key, linked through the relay in one click.
    @State private var linkingOverSSH: RemoteMachine?
    @State private var unpairing: Mobile.PairingRecord?
    @State private var unlinking: MobileLinks.Link?
    @FocusState private var searchFocused: Bool

    private var thisMac: String { ThisMac.name }

    private func matches(_ texts: String?...) -> Bool {
        SearchWords.matches(search, in: texts)
    }

    private var machines: [RemoteMachine] {
        settings.remoteMachines.filter { machine in
            let projects = remote.places[machine.id]?.projects.map(\.name).joined(separator: " ")
            return matches(machine.title, machine.host, projects)
        }
    }

    private var phoneList: [Mobile.PairingRecord] {
        MobileFeature.isOn ? phones.listed.filter { !$0.isComputer && matches($0.phone.name) } : []
    }

    /// Other computers' AI Hub Bar that see this Mac through the relay.
    private var watcherList: [Mobile.PairingRecord] {
        MobileFeature.isOn ? phones.listed.filter { $0.isComputer && matches($0.phone.name) } : []
    }

    private var linkList: [MobileLinks.Link] {
        MobileFeature.isOn ? links.links.filter { matches($0.name) } : []
    }

    /// The one picked, else the one the sidebar names; one that is gone falls back to this Mac.
    private var chosen: ComputerPick {
        let pick = picked ?? ComputerPick(sidebar: sidebarSelection) ?? .thisMac
        switch pick {
        case .thisMac: return pick
        case .machine(let id): return settings.remoteMachines.contains { $0.id == id } ? pick : .thisMac
        case .phone(let pairing): return phones.listed.contains { $0.pairing == pairing } ? pick : .thisMac
        case .link(let pairing): return links.links.contains { $0.id == pairing } ? pick : .thisMac
        }
    }

    var body: some View {
        if case .link(let pairing) = chosen, let link = links.links.first(where: { $0.id == pairing }) {
            // A computer seen through the relay has a screen of its own: its projects, sessions and tasks.
            LinkedComputerView(link: link) {
                picked = .thisMac
                sidebarSelection = MainSection.computers.rawValue
            }
            .id(link.id)
        } else {
            computersBody
        }
    }

    private var computersBody: some View {
        let connected = settings.remoteMachines.filter { remote.links[$0.id] == .connected }.count
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти компьютер или проект…", text: $search, focus: $searchFocused) {
                BarStat(title: "На связи", value: String(localized: "\(connected + 1) из \(settings.remoteMachines.count + 1)"))
                if MobileFeature.isOn, Availability.phoneApp {
                    BarStat(title: "Телефоны", value: "\(phones.phones.count)")
                }
                PrimaryBarButton(title: "Добавить устройство", keys: ["⌘", "N"]) { addsDevice = true }
                    .keyboardShortcut("n", modifiers: .command)
                    .padding(.leading, 4)
            }
            HStack(spacing: 0) {
                list
                    .sidePaneFrame()
                PaneDivider(side: .leading)
                ScrollView {
                    detail
                        .padding(.horizontal, 26)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Design.Base.text.color.opacity(0.015))
            }
            .sidePaneRow()
            ActionBar(note: note, actions: actions)
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .sheet(isPresented: $addsDevice) { AddDeviceSheet() }
        .sheet(isPresented: $pairsPhone) { PhonePairingSheet() }
        .sheet(isPresented: $pairsComputer) { PhonePairingSheet(forComputer: true) }
        .sheet(isPresented: $linksComputer) { LinkSheet() }
        .sheet(item: $linkingOverSSH) { machine in LinkSheet(overSSH: machine) }
        .modifier(UnlinkDialog(unlinking: $unlinking) { picked = .thisMac })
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
            Text(unpairing?.isComputer == true
                 ? String(localized: "Тот компьютер перестанет видеть этот Mac. Чтобы вернуть, свяжите их снова.")
                 : String(localized: "Телефон перестанет видеть этот Mac. Чтобы вернуть его, привяжите телефон снова."))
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
                ForEach(linkList) { link in
                    row(.link(link.id)) {
                        let color = Design.computer(MachineColor.index(for: Mobile.linkMachineID(link.computer), in: settings.remoteMachines) + 1)
                        GlassTile(symbol: "network", top: color.opacity(0.85), bottom: color, size: 30)
                        nameBlock(link.name, note: String(localized: "через интернет"))
                        status(LinkText.state(link), color: link.online || link.viaSSH ? Design.State.done.tint.color
                               : Design.State.ended.tint.color, live: link.online)
                    }
                }
                if !watcherList.isEmpty {
                    ListSectionTitle(title: String(localized: "Видят этот Mac"))
                    ForEach(watcherList, id: \.pairing) { watcher in
                        row(.phone(watcher.pairing)) {
                            GlassTile(symbol: "desktopcomputer", top: Color(white: 0.32), bottom: Color(white: 0.2), size: 30)
                            nameBlock(watcher.phone.name, note: String(localized: "привязан \(Self.date(watcher.paired))"))
                        }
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
            if let phone = phones.listed.first(where: { $0.pairing == pairing }) {
                phoneDetail(phone)
            } else {
                thisMacDetail
            }
        case .link(let pairing):
            if let link = links.links.first(where: { $0.id == pairing }) {
                linkDetail(link)
            } else {
                thisMacDetail
            }
        }
    }

    private func linkDetail(_ link: MobileLinks.Link) -> some View {
        let ssh = remote.computerIDs.first { Mobile.sameComputer($0.value, link.computer) }?.key
        let shown = link.openSessions(in: sessions.items, sshMachine: ssh)
        // Before its first state (just started, or that computer off since) the counts are unknown, not zero.
        let count = { (n: Int) in link.known || link.viaSSH ? "\(n)" : "—" }
        return VStack(alignment: .leading, spacing: 18) {
            DetailHeader(state: LinkText.state(link), stateColor: link.online || link.viaSSH ? Design.State.done.tint.color
                         : Design.State.ended.tint.color, live: link.online, title: link.name, colorIndex: nil)
            Text(link.viaSSH
                 ? String(localized: "Этот Mac видит тот компьютер через интернет. Пока он отвечает по SSH, его сессии приходят оттуда.")
                 : String(localized: "Этот Mac видит сессии того компьютера из любой сети и отвечает на его запросы. Всё шифруется на компьютерах, ретранслятор ничего не читает."))
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                DetailTile(title: "Сессии") { bigNumber(count(shown.count)) }
                DetailTile(title: "Ждут ответа") { bigNumber(count(shown.filter { $0.state == .waiting }.count)) }
                DetailTile(title: "Связан") { bigNumber(link.paired.formatted(date: .abbreviated, time: .omitted)) }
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
            Text(phone.isComputer
                 ? String(localized: "Тот компьютер видит сессии этого Mac из любой сети и отвечает на его запросы. Всё шифруется на компьютерах.")
                 : String(localized: "Телефон видит сессии, лимиты и задачи этого Mac и других компьютеров и отвечает на запросы. Всё шифруется на устройствах."))
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let note = phones.relayNote(for: phone.pairing) {
                Text(verbatim: note).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
            KeepSeenAwakeToggle()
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
        case .phone(let pairing): String(localized: "Выбрано: \(phones.listed.first { $0.pairing == pairing }?.phone.name ?? pairing)")
        case .link(let pairing): String(localized: "Выбрано: \(links.links.first { $0.id == pairing }?.name ?? pairing)")
        }
    }

    private var actions: [BarAction] {
        switch chosen {
        case .thisMac:
            var list: [BarAction] = []
            if MobileFeature.isOn {
                if Availability.phoneApp {
                    list.append(BarAction(id: "pair", title: String(localized: "Привязать телефон"), keys: ["⌘", "P"],
                                          shortcut: KeyboardShortcut("p", modifiers: .command)) { pairsPhone = true })
                }
                list.append(BarAction(id: "link", title: String(localized: "Связать через интернет"), keys: ["⌘", "L"],
                                      shortcut: KeyboardShortcut("l", modifiers: .command)) { linksComputer = true })
                list.append(BarAction(id: "pair-computer", title: String(localized: "Привязать компьютер"), keys: ["⇧", "⌘", "P"],
                                      shortcut: KeyboardShortcut("p", modifiers: [.command, .shift])) { pairsComputer = true })
            }
            list.append(BarAction(id: "task", title: String(localized: "Фоновая задача"), keys: ["⌘", "B"],
                                  shortcut: KeyboardShortcut("b", modifiers: .command), isMain: true) { quickPrompt.show() })
            return list
        case .machine(let id):
            guard let machine = settings.remoteMachines.first(where: { $0.id == id }) else { return [] }
            switch remote.links[id] {
            case .connected?:
                let canRun = remote.places[id]?.agents.claude == true
                var list = canRun ? [BarAction(id: "task", title: String(localized: "Фоновая задача"), keys: ["⌘", "B"],
                                               shortcut: KeyboardShortcut("b", modifiers: .command), isMain: true) { quickPrompt.show(computer: id) }] : []
                // One click (SPEC-computers-relay decision 1): seen from any network, not only while SSH answers.
                let computer = remote.computerIDs[id]
                if MobileFeature.isOn, machine.usesAppKey, computer != nil,
                   !links.links.contains(where: { Mobile.sameComputer($0.computer, computer) }) {
                    list.append(BarAction(id: "link-ssh", title: String(localized: "Связать через интернет"), keys: ["⌘", "L"],
                                          shortcut: KeyboardShortcut("l", modifiers: .command)) { linkingOverSSH = machine })
                }
                return list
            case .offline?:
                return [BarAction(id: "reconnect", title: String(localized: "Подключиться снова"), keys: ["⌘", "R"],
                                  shortcut: KeyboardShortcut("r", modifiers: .command), isMain: true) { remote.reconnect(machine) }]
            case .needsSetup?:
                return [BarAction(id: "setup", title: String(localized: "Открыть Настройки…"), isMain: true) { openSettings() }]
            default:
                return []
            }
        case .phone(let pairing):
            guard let phone = phones.listed.first(where: { $0.pairing == pairing }) else { return [] }
            return [BarAction(id: "unpair", title: String(localized: "Отвязать…"), keys: ["⌘", "⌫"],
                              shortcut: KeyboardShortcut(.delete, modifiers: .command), isDestructive: true) { unpairing = phone }]
        case .link(let pairing):
            guard let link = links.links.first(where: { $0.id == pairing }) else { return [] }
            return [BarAction(id: "unlink", title: String(localized: "Отвязать…"), keys: ["⌘", "⌫"],
                              shortcut: KeyboardShortcut(.delete, modifiers: .command), isDestructive: true) { unlinking = link }]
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
                Text("Проекты, где было движение").sectionCaption()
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
    @Environment(SessionStore.self) private var sessions
    @Environment(AppRequests.self) private var requests
    @State private var bringing: String?
    @State private var bringNote: (text: String, failed: Bool)?

    private var link: RemoteMachines.Link? { remote.links[machine.id] }
    private var colorIndex: Int { MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1 }
    private var runs: [RemoteSnapshot.Run] {
        remote.sortedRuns(machine.id)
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
        Text(verbatim: text).sectionCaption()
            .padding(.bottom, 6)
    }

    /// «Новая сессия», «Перенести проект» and the colour: menus, so they stay here rather than in the action bar.
    private func actionsRow(_ place: (projects: [RemoteSnapshot.Project], agents: RemoteSnapshot.Agents)) -> some View {
        HStack(spacing: 8) {
            NewRemoteSessionMenu(machine: machine, projects: place.projects, agents: place.agents)
            BringProjectMenu(machine: machine, there: place.projects, bringing: $bringing, note: $bringNote)
            Menu("Цвет") {
                MachineColorItems(machine: machine)
            }
            .fixedSize()
            .help(String(localized: "Цвет компьютера в панели"))
            if bringing != nil { ProgressView().controlSize(.small) }
        }
    }
}
