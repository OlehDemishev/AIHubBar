import SwiftUI

/// The companion's window (SPEC-companion §2, §4): Lumen at its place and its bubble above it (below near the top
/// of the screen). Click — the bubble; double-click — «Быстрый запрос»; drag — move it; right-click — its menu.
struct CompanionView: View {
    let controller: CompanionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if controller.showsBubble {
                    CompanionBubble(controller: controller)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.measured($0) }
                        .offset(bubbleOffset(in: geometry.size))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: controller.bubbleBelow ? .top : .bottom)))
                }
                character
                    .offset(x: controller.characterOrigin.x, y: controller.characterOrigin.y)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: controller.showsBubble)
        }
    }

    private func bubbleOffset(in window: CGSize) -> CGSize {
        let size = controller.bubbleSize
        let middle = controller.characterOrigin.x + controller.side / 2
        let x = min(max(middle - size.width / 2, 0), max(window.width - size.width, 0))
        let y = controller.bubbleBelow
            ? controller.characterOrigin.y + controller.side + CompanionController.gap
            : controller.characterOrigin.y - CompanionController.gap - size.height
        return CGSize(width: x, height: y)
    }

    private var character: some View {
        LumenView(mood: controller.mood, animating: controller.isVisible && !reduceMotion && !controller.isDragging,
                  ear: controller.hearsName, glow: controller.glows, figure: controller.figure)
            .frame(width: controller.side, height: controller.side)
            // A file dragged over it: Lumen leans in to take it.
            .scaleEffect(controller.dropTarget ? 1.12 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.2), value: controller.dropTarget)
            .contentShape(Circle().scale(0.8))
            .onTapGesture(count: 2) { controller.openQuickPrompt() }
            .onTapGesture { controller.toggle() }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in controller.dragChanged() }
                .onEnded { _ in controller.dragEnded() })
            .contextMenu {
                Button("Спрятать на час", systemImage: "clock") { controller.hideForAnHour() }
                Button("Спрятать", systemImage: "eye.slash") { controller.hide() }
                if controller.answersToName {
                    Button("Не откликаться на имя", systemImage: "ear") { controller.setAnswersToName(false) }
                }
                Picker("Персонаж", selection: Binding(get: { controller.figure }, set: { controller.setFigure($0) })) {
                    ForEach(CompanionFigure.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Свечение", isOn: Binding(get: { controller.glows }, set: { controller.setGlows($0) }))
                Picker("Размер", selection: Binding(get: { controller.size }, set: { controller.setSize($0) })) {
                    ForEach(CompanionSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                Button("Настройки компаньона…", systemImage: "gearshape") { controller.openSettings() }
            }
            .help(controller.accessibilityText)
            .accessibilityElement()
            .accessibilityLabel(controller.accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { controller.toggle() }
    }
}

/// The bubble: the current event with its buttons, or — opened by a click with nothing happening — the sessions and
/// the limit (SPEC-companion §4). Glass on the design's ground, as the panel.
struct CompanionBubble: View {
    let controller: CompanionController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url = controller.dropped {
                CompanionDropCard(url: url, controller: controller)
            } else if let event = controller.bubbleEvent {
                header(event.title, state: event.kind == .request || event.kind == .waiting ? .waiting : controller.mood.state)
                if !event.body.isEmpty {
                    Text(event.body)
                        .font(.system(size: 13))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons(for: event)
            } else {
                header(controller.mood.title, state: controller.mood.state)
                let talk = controller.remembered
                if talk.isEmpty && !controller.thinking {
                    let lines = controller.sessionLines() + controller.summary()
                    if lines.isEmpty {
                        Text("Тихо: сессий нет")
                            .font(.system(size: 13))
                    } else {
                        ForEach(Array(lines.prefix(4).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                if controller.isOpen {
                    CompanionConversation(controller: controller)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: CompanionController.bubbleRoom.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Design.Base.separator.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 14, y: 6)
        .fixedSize()
    }

    private func header(_ title: String, state: Design.State) -> some View {
        HStack(spacing: 7) {
            Circle().fill(state.tint.color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func buttons(for event: NotchEvent) -> some View {
        let isRequest = if case .approval = event.target { true } else { false }
        let opens = if case .none = event.target { false } else { true }
        if isRequest || opens {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if opens { Button("Открыть") { controller.openTarget(of: event) } }
                if isRequest {
                    Button("Отклонить") { controller.answer(event, allow: false) }
                        .disabled(!controller.armed)
                    Button("Разрешить") { controller.answer(event, allow: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!controller.armed)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
    }
}

/// A file or folder dropped on Lumen (SPEC-companion §4, the island's card of SPEC-notch §9): the current profile's AI
/// commands and «Своя задача» for it, run the way a folder project's commands are; the result is a new file next to it.
struct CompanionDropCard: View {
    let url: URL
    let controller: CompanionController
    @Environment(ProfileStore.self) private var modes
    @Environment(CommandEngine.self) private var engine
    @Environment(AppSettings.self) private var settings
    @State private var asking: CommandTemplate?
    @State private var text = ""
    @FocusState private var focused: Bool

    private var mode: Profile { modes.current ?? Profile(name: String(localized: "Профиль")) }

    private func service(for command: CommandTemplate) -> AIService {
        (command.service ?? mode.service).flatMap(AIService.init(id:)) ?? .claudeCode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(PathText.tilde(url.deletingLastPathComponent().path))
                        .font(.system(size: 11))
                        .foregroundStyle(Design.Base.secondary.color)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 0)
                Button("Отмена") { controller.close() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            Text("Команды профиля «\(mode.name)» · \(service(for: .customTask).shortName(compatibleName: settings.aiServices.compatibleName))")
                .font(.system(size: 11))
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
            FlowLayout(spacing: 6) {
                ForEach(mode.commands + [.customTask]) { command in
                    Button(command.title) { start(command) }
                        .buttonStyle(.bordered)
                        .tint(asking == command ? .accentColor : nil)
                        .help(command.hint)
                }
            }
            .controlSize(.small)
            if let asking {
                HStack(spacing: 6) {
                    TextField(asking.asks ?? String(localized: "Текст"), text: $text)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit { perform(asking) }
                    Button("Запустить") { perform(asking) }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
            }
            Text("Результат — новый файл рядом; существующие файлы не меняются.")
                .font(.system(size: 11))
                .foregroundStyle(Design.Base.secondary.color)
        }
        .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "AI-команды для \(url.lastPathComponent)"))
    }

    private func start(_ command: CommandTemplate) {
        if command.asks != nil {
            asking = command
            text = ""
            focused = true
        } else {
            perform(command)
        }
    }

    private func perform(_ command: CommandTemplate) {
        let input = command.asks == nil ? nil : text
        if command.asks != nil, input?.trimmingCharacters(in: .whitespaces).isEmpty != false { return }
        let result = engine.run(command, project: .dropped(url), mode: mode, service: service(for: command), text: input)
        controller.started(command.title, file: "\(url.lastPathComponent) → \((result as NSString).lastPathComponent)")
    }
}

/// The bubble's conversation (SPEC-companion §5.2): the last answer, «Отправить как задачу…» when it proposes one, and
/// the field «Спросить…». Typed only; the voice comes in stage 4.
struct CompanionConversation: View {
    let controller: CompanionController
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if controller.listening {
                // The talk key is held: what it hears, as it hears it.
                Label {
                    Text(controller.heard.isEmpty ? String(localized: "Слушаю…") : controller.heard)
                        .font(.system(size: 13))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "mic.fill")
                        .foregroundStyle(Design.State.running.tint.color)
                }
                .accessibilityLabel(String(localized: "\(controller.name) слушает"))
            } else if let asking = controller.asking {
                // The question being answered, and the answer as far as it is written.
                Text(asking)
                    .font(.system(size: 11))
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(2)
                if !controller.partial.isEmpty {
                    ScrollView {
                        Text(controller.partial)
                            .font(.system(size: 13))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                    .defaultScrollAnchor(.bottom)
                }
            } else if let last = controller.remembered.last {
                Text(last.question)
                    .font(.system(size: 11))
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(2)
                ScrollView {
                    Text(last.answer)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let task = last.task {
                        Button("Отправить как задачу…") { controller.send(task: task) }
                            .help(task)
                    }
                    Spacer(minLength: 0)
                    Button("Подробнее") { controller.more() }
                        .buttonStyle(.borderless)
                        .disabled(controller.thinking)
                        .help("Спросить то же ещё раз у модели умнее и с более длинным ответом.")
                    Button("Забыть") { controller.forget() }
                        .buttonStyle(.borderless)
                        .help("Начать разговор заново: прошлые вопросы больше не отправляются.")
                }
                .controlSize(.small)
            }
            if let note = controller.talkNote {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Design.State.error.tint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                TextField("Спросить…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(send)
                    .disabled(controller.thinking || controller.listening)
                if controller.thinking {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(String(localized: "\(controller.name) думает"))
                }
            }
        }
        .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
        .padding(.top, 2)
    }

    private func send() {
        let text = question
        question = ""
        controller.ask(text)
    }
}
