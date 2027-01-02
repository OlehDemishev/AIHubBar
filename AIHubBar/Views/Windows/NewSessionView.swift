import SwiftUI

/// «Новая сессия» (docs/specs/SPEC-session-window.md, stage 2): the computer first — this Mac or a linked one — then the
/// project there, the agent and the first message. A session that computer's AI Hub Bar runs, written to from any device.
struct NewSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettingsPage) private var openSettings
    @Environment(AppSettings.self) private var settings
    @Environment(ProjectStore.self) private var store
    @Environment(AIServiceStore.self) private var services
    @Environment(LaunchController.self) private var launcher
    @Environment(SessionStore.self) private var sessions
    @Environment(MobileLinks.self) private var links
    @Environment(HostedSessions.self) private var hosted
    @Environment(QuickPromptController.self) private var quickPrompt
    @Environment(\.panelTextScale) private var scale
    /// "" — this Mac, else a link's pairing.
    @State private var computer = ""
    /// This Mac: the folder; a linked computer: the project's key there.
    @State private var picked: String?
    @State private var agent: AgentKind = .claudeCode
    @State private var text = ""
    /// What the computer asked before starting (its limit).
    @State private var question: String?
    @State private var failure: String?
    @State private var sending = false
    @FocusState private var focused: Bool

    private struct Computer: Identifiable {
        let id: String
        let name: String
        let color: Int
        let detail: String
        let online: Bool
    }

    private struct Place: Identifiable {
        let id: String
        let name: String
        let detail: String?
        let latest: Date?
    }

    private static let longest = 16_000

    private var computers: [Computer] {
        let here = sessions.items.filter { $0.session.machine == nil && [.running, .waiting, .unknown].contains($0.state) }.count
        let mac = Computer(id: "", name: ThisMac.name, color: 0,
                           detail: here > 0 ? String(localized: "этот · работают \(here)") : String(localized: "этот · свободен"), online: true)
        return [mac] + links.links.filter(\.known).map { link in
            let working = links.computer(link.id)?.projects.flatMap(\.sessions)
                .filter { [.running, .waiting, .unknown].contains($0.session.state) }.count ?? 0
            let detail = !link.online ? String(localized: "не на связи")
                : working > 0 ? String(localized: "на связи · работают \(working)") : String(localized: "на связи · свободен")
            return Computer(id: link.id, name: link.name,
                            color: MachineColor.index(for: Mobile.linkMachineID(link.computer), in: settings.remoteMachines) + 1,
                            detail: detail, online: link.online)
        }
    }

    private var chosen: Computer { computers.first { $0.id == computer } ?? computers[0] }

    /// The last used first.
    private var places: [Place] {
        if computer.isEmpty {
            let last = settings.quickPrompt.lastProject
            return store.projects.sorted {
                if ($0.path == last) != ($1.path == last) { return $0.path == last }
                return ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
            }.map { project in
                Place(id: project.path, name: project.name,
                      detail: [(project.path as NSString).abbreviatingWithTildeInPath, project.branch].compactMap { $0 }.joined(separator: " · "),
                      latest: project.lastActivity)
            }
        }
        return (links.computer(computer)?.startable ?? []).sorted { $0.latest > $1.latest }.compactMap { project in
            project.key.map { Place(id: $0, name: project.name, detail: nil, latest: project.latest == .distantPast ? nil : project.latest) }
        }
    }

    private var agents: [AgentKind] {
        if computer.isEmpty {
            return AgentKind.conversational.filter { services.agents[$0] != nil }
        }
        guard let there = links.computer(computer) else { return [] }
        return (there.hasClaude ? [.claudeCode] : []) + (there.hasCodex ? [.codex] : []) + (there.hasAntigravity ? [.antigravity] : [])
    }

    private var task: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canStart: Bool {
        !sending && !task.isEmpty && task.unicodeScalars.count <= Self.longest && chosen.online
            && places.contains { $0.id == picked } && agents.contains(agent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Новая сессия").scaledFont(size: 17, weight: .semibold).tracking(-0.2)
                Text("Агент работает на выбранном компьютере, сессия видна на всех")
                    .scaledFont(size: 12, design: .monospaced)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            computerPart
            placePart
            agentPart
            field
            if let question { questionView(question) }
            if let failure {
                Text(verbatim: failure).scaledFont(size: 12).foregroundStyle(Color.failure)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(20)
        .frame(width: 640)
        .sectionBackground()
        .onAppear {
            focused = true
            pick()
        }
        .onChange(of: computer) { pick() }
        .onChange(of: places.map(\.id)) { if !places.contains(where: { $0.id == picked }) { picked = places.first?.id } }
        // The question was about what stood there when it was asked.
        .onChange(of: [computer, picked ?? "", agent.rawValue]) {
            question = nil
            failure = nil
        }
    }

    private func pick() {
        picked = places.first?.id
        // The last one started with, where it is there.
        let last = settings.quickPrompt.lastSessionAgent
        if let last, agents.contains(last) { agent = last } else if !agents.contains(agent) { agent = agents.first ?? .claudeCode }
    }

    private var computerPart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Компьютер").sectionCaption()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(computers) { item in card(item) }
            }
        }
    }

    private func card(_ item: Computer) -> some View {
        let selected = item.id == chosen.id
        return Button {
            computer = item.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(Design.computer(item.color)).frame(width: 8 * scale, height: 8 * scale)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name).scaledFont(size: 13, weight: .semibold).lineLimit(1)
                    Text(verbatim: item.detail).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Design.Base.action.color.opacity(0.14) : Design.Base.text.color.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Design.Base.action.color : Design.Base.text.color.opacity(0.08)))
            .contentShape(Rectangle())
            .opacity(item.online ? 1 : 0.5)
        }
        .buttonStyle(PressScale())
        .disabled(!item.online)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var placePart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Проект на \(chosen.name)").sectionCaption()
            ScrollView {
                LazyVStack(spacing: 2) {
                    if places.isEmpty {
                        Text("Проектов там пока нет").scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(places) { row($0) }
                }
                .padding(6)
            }
            .frame(height: 180 * scale)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
        }
    }

    private func row(_ place: Place) -> some View {
        let selected = place.id == picked
        return Button {
            picked = place.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").imageScale(.small).frame(width: 14).opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: place.name).scaledFont(size: 13, weight: .semibold).lineLimit(1)
                    if let detail = place.detail {
                        Text(verbatim: detail).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if let latest = place.latest {
                    Text(verbatim: RelativeTime.ago(latest, now: .now)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(selected ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var agentPart: some View {
        if agents.count > 1 {
            Picker("Агент", selection: $agent) {
                ForEach(agents, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } else if let only = agents.first {
            Text(verbatim: only.title).scaledFont(size: 12, weight: .semibold).foregroundStyle(Design.Base.secondary.color)
        } else if computer.isEmpty, services.hasScanned {
            HStack(spacing: 10) {
                Text("На этом Mac нет Claude Code, Codex или Antigravity. Сессии нужен любой из них.")
                    .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Сервисы AI…") {
                    dismiss()
                    openSettings(.service(.claude))
                }
            }
        }
    }

    private var field: some View {
        TextField("Что сделать?", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .scaledFont(size: 13.5)
            .lineLimit(3...8)
            .focused($focused)
            .disabled(sending)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Design.Base.text.color.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
    }

    private func questionView(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: question).scaledFont(size: 12, weight: .semibold).foregroundStyle(Design.State.waiting.chipText.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Начать сейчас") { start(whenLimit: "force") }
                Button("Отмена") { self.question = nil }
            }
            .disabled(sending)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Фоновая задача…") {
                dismiss()
                quickPrompt.show()
            }
            if sending { ProgressView().controlSize(.small) }
            Spacer()
            Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            PrimaryBarButton(title: "Начать на \(chosen.name)", keys: ["⌘", "↩"]) { start() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canStart || question != nil)
                .opacity(!canStart || question != nil ? 0.45 : 1)
        }
    }

    private func start(whenLimit: String? = nil) {
        guard canStart, let picked else { return }
        let task = task, agent = agent, computer = computer
        sending = true
        question = nil
        failure = nil
        Task {
            defer { sending = false }
            if computer.isEmpty {
                guard let project = store.projects.first(where: { $0.path == picked }) else { return }
                // Antigravity has no limit AI Hub Bar holds a start for.
                if whenLimit != "force", agent != .antigravity, let limit = launcher.limitHold(codex: agent == .codex) {
                    question = limit.text
                    return
                }
                do {
                    let id = try await hosted.start(agent, folder: project.path, project: project.name, text: task)
                    settings.quickPrompt.lastProject = picked
                    opened(id)
                } catch {
                    failure = error.localizedDescription
                }
                return
            }
            switch await links.startSession(on: computer, project: picked, agent: agent.rawValue,
                                            text: task, whenLimit: whenLimit) {
            case let .started(id): opened(id)
            case let .question(_, asked): question = asked
            case let .failed(why): failure = why
            }
        }
    }

    /// The window closes; the conversation opens once the session's row comes (`MainSessionsView.openAsked`).
    private func opened(_ id: String?) {
        settings.quickPrompt.lastSessionAgent = agent
        MainRoute.shared.conversation = id
        dismiss()
    }
}
