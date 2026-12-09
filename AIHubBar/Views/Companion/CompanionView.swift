import SwiftUI

/// The companion's window (SPEC-companion §2, §4): Lumen at its place and its bubble above it (below near the top
/// of the screen). Click — the bubble; double-click — «Быстрый запрос»; drag — move it; right-click — its menu.
struct CompanionView: View {
    let controller: CompanionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if controller.talksInBubble {
                    CompanionTail(controller: controller)
                        .transition(.opacity)
                }
                if controller.showsBubble {
                    CompanionBubble(controller: controller)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.measured($0) }
                        .offset(bubbleOffset(in: geometry.size))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: controller.bubbleBelow ? .top : .bottom)))
                }
                // The elevator (§12, stage 7): its cabin behind Lumen, its doors in front once Lumen is inside.
                if let walk = controller.walk, walk.walk.rides { ride(walk, .cabin) }
                character
                    .offset(x: controller.characterOrigin.x, y: controller.characterOrigin.y)
                if let walk = controller.walk, walk.walk.rides { ride(walk, .doors) }
                if let state = controller.action, CompanionGlass.draws(state.action), !reduceMotion {
                    CompanionGlass(state: state, origin: controller.characterOrigin, side: controller.side, tint: controller.mood.state.tint.color)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: controller.showsBubble)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: controller.talksInBubble)
        }
    }

    /// The elevator's cabin or doors over the figure's box, the middles together.
    private func ride(_ walk: CompanionWalkState, _ part: ElevatorModel.Part) -> some View {
        CompanionRideView(walk: walk, part: part, side: controller.side, tint: NSColor(hex: controller.mood.state.tint.dark))
            .offset(x: controller.characterOrigin.x,
                    y: controller.characterOrigin.y - controller.side * (ElevatorModel.tall - 1) / 2)
    }

    /// All of Lumen with its halo, or — peeking — only the half that sticks out from behind the window's edge.
    @ViewBuilder private var peekMask: some View {
        let side = controller.side, room = side * LumenDrawing.haloRoom
        if case .peeking(let fromLeft) = controller.stance, controller.walk == nil {
            Rectangle()
                .frame(width: side / 2 + room, height: side + 2 * room)
                .offset(x: (fromLeft ? 1 : -1) * (side / 4 + room / 2))
        } else {
            Rectangle().frame(width: side + 2 * room, height: side + 2 * room)
        }
    }

    private func bubbleOffset(in window: CGSize) -> CGSize {
        let size = controller.bubbleSize
        let middle = controller.characterOrigin.x + controller.side / 2
        let x = min(max(middle - size.width / 2, 0), max(window.width - size.width, 0))
        let y = controller.bubbleBelow
            ? controller.characterOrigin.y + controller.side + controller.bubbleGap
            : controller.characterOrigin.y - controller.bubbleGap - size.height
        return CGSize(width: x, height: y)
    }

    private var character: some View {
        // Carried, a 3D figure swings its legs; the flat ones hold still as before.
        LumenView(mood: controller.mood,
                  animating: controller.isVisible && !reduceMotion && (!controller.isDragging || controller.figure.is3D),
                  ear: controller.hearsName, glow: controller.glows, figure: controller.figure,
                  action: controller.action, look: controller.look, walk: controller.walk, carried: controller.isDragging,
                  stance: controller.stance, sign: controller.sign, saving: controller.savesEnergy,
                  level: controller.voice.level)
            .frame(width: controller.side, height: controller.side)
            // Peeking from behind a window (§4.В): the half of it on the window's side is not drawn — «behind» is
            // drawn, its panel still floats above.
            .mask { peekMask }
            // In the island (§4.Г): it is gone into the notch above it, and comes back out of it.
            .scaleEffect(controller.dived ? 0.05 : 1, anchor: .top)
            .opacity(controller.dived ? 0 : 1)
            .animation(reduceMotion ? nil : .easeIn(duration: 0.22), value: controller.dived)
            // A file dragged over it: Lumen leans in to take it.
            .scaleEffect(controller.dropTarget ? 1.12 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.2), value: controller.dropTarget)
            .contentShape(Circle().scale(0.8))
            .onTapGesture(count: 2) { controller.openQuickPrompt() }
            .onTapGesture { controller.toggle() }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in controller.dragChanged() }
                .onEnded { _ in controller.dragEnded() })
            .modifier(CompanionMenu(controller: controller))
            .help(controller.accessibilityText)
            .accessibilityElement()
            .accessibilityLabel(controller.accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { controller.toggle() }
    }
}

/// Lumen's right-click menu. A modifier of its own that reads only what the menu shows: the figure it hangs on is
/// drawn anew many times a second — its head follows the pointer, it acts, it walks — and a menu that SwiftUI rebuilds
/// with it closes the submenu under the pointer («Персонаж» could not be chosen in 0.17.0-beta.22).
private struct CompanionMenu: ViewModifier {
    let controller: CompanionController

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Спрятать на час", systemImage: "clock") { controller.hideForAnHour() }
                Button("Спрятать", systemImage: "eye.slash") { controller.hide() }
                if controller.answersToName {
                    Button("Не откликаться на имя", systemImage: "ear") { controller.setAnswersToName(false) }
                }
                Picker("Персонаж", selection: Binding(get: { controller.figure }, set: { controller.setFigure($0) })) {
                    ForEach(CompanionFigure.choices(current: controller.figure), id: \.self) { Text($0.title).tag($0) }
                }
                Menu("Поведение", systemImage: "figure.walk") {
                    Picker("Гуляет по экрану", selection: Binding(get: { controller.wander }, set: { controller.setWander($0) })) {
                        ForEach(CompanionWander.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if controller.wander == .lively {
                        Picker("Как часто", selection: Binding(get: { controller.pace }, set: { controller.setPace($0) })) {
                            ForEach(CompanionWalkPace.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    if controller.wander != .off {
                        Toggle("По окнам", isOn: Binding(get: { controller.walksWindows }, set: { controller.setWalksWindows($0) }))
                        Toggle("По значкам Dock и рабочего стола", isOn: Binding(get: { controller.walksIcons }, set: { controller.setWalksIcons($0) }))
                        if controller.hasIsland {
                            Toggle("В остров у чёлки", isOn: Binding(get: { controller.divesIntoIsland }, set: { controller.setDivesIntoIsland($0) }))
                        }
                        Toggle("Возвращаться на место", isOn: Binding(get: { controller.returnsHome }, set: { controller.setReturnsHome($0) }))
                    }
                    Picker("Напоминать о перерыве", selection: Binding(get: { controller.breakEvery }, set: { controller.setBreakEvery($0) })) {
                        ForEach(CompanionSettings.breakChoices, id: \.self) { Text(CompanionBreakClock.title(every: $0)).tag($0) }
                    }
                }
                Toggle("Свечение", isOn: Binding(get: { controller.glows }, set: { controller.setGlows($0) }))
                Picker("Размер", selection: Binding(get: { controller.size }, set: { controller.setSize($0) })) {
                    ForEach(CompanionSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                Button("Настройки компаньона…", systemImage: "gearshape") { controller.openSettings() }
            }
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
            } else if let minutes = controller.breakReminder {
                CompanionBreakCard(minutes: minutes, controller: controller)
            } else if let away = controller.awayOffer {
                CompanionAwayCard(away: away, controller: controller)
            } else if let offer = controller.habitOffer {
                VStack(alignment: .leading, spacing: 6) {
                    Text(offer.question)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        Button("Нет") { controller.answerHabit(yes: false) }
                        Button("Да") { controller.answerHabit(yes: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                }
                .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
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
            // In a conversation the edge takes its mood's colour (SPEC-companion-life §9).
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(controller.talksInBubble ? controller.mood.state.tint.color.opacity(0.55) : Design.Base.separator.color, lineWidth: 1)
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
        HStack(spacing: 6) {
            // A request stays until answered; any other bubble can be waved away, for now or for good.
            if !isRequest {
                Menu {
                    Button("Закрыть") { controller.dismiss(event) }
                    Button("Больше не показывать такое") { controller.mute(event) }
                } label: {
                    Image(systemName: "ellipsis")
                } primaryAction: {
                    controller.dismiss(event)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Закрыть. В меню — «Больше не показывать такое».")
                .accessibilityLabel(Text("Закрыть"))
            }
            Spacer(minLength: 0)
            if isRequest || opens {
                if opens { Button("Открыть") { controller.openTarget(of: event) } }
                if isRequest {
                    Button("Отклонить") { controller.answer(event, allow: false) }
                        .disabled(!controller.armed)
                    Button("Разрешить") { controller.answer(event, allow: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!controller.armed)
                }
            }
        }
        .controlSize(.small)
        .padding(.top, 2)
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
                if CompanionReading.readable(url) {
                    Button("Прочитать вслух") { controller.readFile(url) }
                        .buttonStyle(.borderless)
                        .help("Весь текст файла голосом компаньона. Esc — остановить. В ИИ текст не отправляется.")
                }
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

/// The comic bubble's tail (SPEC-companion-life §9): three circles, smaller towards the character's head, from the
/// bubble down to it (up to it when the bubble is below).
struct CompanionTail: View {
    let controller: CompanionController
    @Environment(\.colorScheme) private var colorScheme

    /// Each circle: how far along from the bubble to the head, and its size.
    private static let circles: [(along: CGFloat, size: CGFloat)] = [(0.12, 15), (0.5, 10), (0.84, 6)]

    var body: some View {
        let origin = controller.characterOrigin
        let side = controller.side
        let gap = controller.bubbleGap
        let middle = origin.x + side / 2
        // From just off the bubble's edge, a little to the right, to the top of the head (the bottom when below).
        let start = controller.bubbleBelow
            ? CGPoint(x: middle + 26, y: origin.y + side + gap - 4)
            : CGPoint(x: middle + 26, y: origin.y - gap + 4)
        let end = controller.bubbleBelow
            ? CGPoint(x: middle + 6, y: origin.y + side * 0.88)
            : CGPoint(x: middle + 6, y: origin.y + side * 0.12)
        ZStack(alignment: .topLeading) {
            ForEach(Array(Self.circles.enumerated()), id: \.offset) { _, circle in
                let x = start.x + (end.x - start.x) * circle.along
                let y = start.y + (end.y - start.y) * circle.along
                Circle()
                    .fill(.regularMaterial)
                    .overlay { Circle().strokeBorder(controller.mood.state.tint.color.opacity(0.7), lineWidth: 1.5) }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.12), radius: 3, y: 1)
                    .frame(width: circle.size, height: circle.size)
                    .offset(x: x - circle.size / 2, y: y - circle.size / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What Lumen does to the glass between it and the person (SPEC-companion-life §4.Д): a ripple from each knock, and a
/// fogged patch with a small face drawn in it by a finger, fading out. Drawn only while that action plays.
struct CompanionGlass: View {
    let state: FigureActionState
    let origin: CGPoint
    let side: CGFloat
    var tint: Color = .white

    static func draws(_ action: FigureAction) -> Bool { action == .knock || action == .drawOnGlass || action == .bitJump }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = state.elapsed(at: timeline.date)
            Canvas { context, _ in
                switch state.action {
                case .knock: ripples(&context, t: t)
                case .drawOnGlass: drawing(&context, t: t)
                case .bitJump: sparks(&context, t: t)
                default: break
                }
            }
        }
    }

    /// Where its hand meets the glass: in front of its chest, a little to the right.
    private var hand: CGPoint { CGPoint(x: origin.x + side * 0.62, y: origin.y + side * 0.45) }

    private func ripples(_ context: inout GraphicsContext, t: TimeInterval) {
        for knock in FigureAction.knocks where t > knock && t < knock + 0.7 {
            let k = (t - knock) / 0.7
            let radius = side * (0.08 + 0.5 * k)
            let ring = Path(ellipseIn: CGRect(x: hand.x - radius, y: hand.y - radius * 0.8, width: radius * 2, height: radius * 1.6))
            context.stroke(ring, with: .color(.white.opacity(0.55 * (1 - k))), lineWidth: 1.5)
        }
    }

    /// «Пиксель»'s eight-bit jump (§4.З): square sparks fly out from it in steps and fade.
    private func sparks(_ context: inout GraphicsContext, t: TimeInterval) {
        let pixel = max(3, (side * 0.05).rounded())
        for index in 0..<FigureAction.sparks {
            guard let spark = FigureAction.spark(index, at: t) else { continue }
            let x = origin.x + side * (0.5 + spark.offset.x), y = origin.y + side * (0.55 - spark.offset.y)
            context.fill(Path(CGRect(x: (x / pixel).rounded() * pixel, y: (y / pixel).rounded() * pixel, width: pixel, height: pixel)),
                         with: .color((index % 3 == 0 ? Color.white : tint).opacity(0.9 * spark.fade)))
        }
    }

    /// The fog comes, the face is drawn in it from 0.8 s to 2.4 s, then both fade.
    private func drawing(_ context: inout GraphicsContext, t: TimeInterval) {
        let center = CGPoint(x: origin.x + side * 0.95, y: origin.y + side * 0.3)
        let r = side * 0.26
        let fade = t > 2.6 ? max(0, 1 - (t - 2.6) / 0.8) : 1
        let fog = min(t / 0.6, 1) * fade
        context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r * 0.85, width: r * 2, height: r * 1.7)),
                     with: .radialGradient(Gradient(colors: [.white.opacity(0.28 * fog), .white.opacity(0)]), center: center,
                                           startRadius: 0, endRadius: r))
        let drawn = min(max((t - 0.8) / 1.6, 0), 1)
        guard drawn > 0 else { return }
        var face = Path()
        face.addEllipse(in: CGRect(x: center.x - r * 0.62, y: center.y - r * 0.55, width: r * 1.24, height: r * 1.1))
        face.addEllipse(in: CGRect(x: center.x - r * 0.3, y: center.y - r * 0.22, width: r * 0.12, height: r * 0.12))
        face.addEllipse(in: CGRect(x: center.x + r * 0.18, y: center.y - r * 0.22, width: r * 0.12, height: r * 0.12))
        face.move(to: CGPoint(x: center.x - r * 0.3, y: center.y + r * 0.15))
        face.addQuadCurve(to: CGPoint(x: center.x + r * 0.3, y: center.y + r * 0.15), control: CGPoint(x: center.x, y: center.y + r * 0.45))
        context.stroke(face.trimmedPath(from: 0, to: drawn), with: .color(.white.opacity(0.7 * fade)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

/// «Пора встать и пройтись» (SPEC-companion-life §10), with «Позже» and «Готово».
struct CompanionBreakCard: View {
    let minutes: Int
    let controller: CompanionController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "figure.walk")
                    .foregroundStyle(Design.State.done.tint.color)
                Text("Пора встать и пройтись")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(CompanionBreakClock.note(minutes: minutes))
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("Позже") { controller.restLater() }
                    .help("Напомнить через 15 минут.")
                Button("Готово") { controller.rested() }
                    .buttonStyle(.borderedProminent)
                    .help("Перерыв сделан: отсчёт начнётся заново.")
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// «Пока вас не было» and the morning (SPEC-companion-acts §5): what there is to tell, a line a kind with its count,
/// and the two answers. The telling itself comes only on «Рассказать».
struct CompanionAwayCard: View {
    let away: CompanionAway
    let controller: CompanionController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: away.morning ? "sun.horizon" : "clock.arrow.circlepath")
                    .foregroundStyle(Design.State.done.tint.color)
                Text(away.title)
                    .font(.system(size: 13, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(away.lines.prefix(6).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 13))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("Не надо") { controller.skipAway() }
                Button("Рассказать") { controller.tellAway() }
                    .buttonStyle(.borderedProminent)
                    .help("Покажет подробности в разговоре: какие задачи и сессии, без обращения к ИИ.")
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The bubble's conversation (SPEC-companion §5.2, SPEC-companion-life §8): the exchanges remembered as a short chat —
/// the person's lines on the right, its own on the left — the answer growing as it is written, three pulsing dots
/// while it thinks, what it hears while it listens; the buttons of the last answer and the field «Спросить…», which
/// keeps the focus after an answer so the next question is typed at once.
struct CompanionConversation: View {
    let controller: CompanionController
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        let talk = controller.remembered
        VStack(alignment: .leading, spacing: 6) {
            if !talk.isEmpty || controller.asking != nil || controller.listening {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(talk) { exchange in
                                CompanionLine(text: exchange.question, mine: true)
                                CompanionLine(text: exchange.answer, mine: false)
                            }
                            if let asking = controller.asking {
                                CompanionLine(text: asking, mine: true)
                                if controller.partial.isEmpty {
                                    CompanionThinkingDots()
                                        .accessibilityLabel(String(localized: "\(controller.name) думает"))
                                } else {
                                    CompanionLine(text: controller.partial, mine: false)
                                }
                            }
                            if controller.listening {
                                listeningLine
                            }
                            Color.clear.frame(height: 0).id(Self.end)
                        }
                    }
                    .frame(maxHeight: 240)
                    .fixedSize(horizontal: false, vertical: true)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: talk.count) { reader.scrollTo(Self.end, anchor: .bottom) }
                    .onChange(of: controller.partial) { reader.scrollTo(Self.end, anchor: .bottom) }
                    .onChange(of: controller.listening) { reader.scrollTo(Self.end, anchor: .bottom) }
                    .onChange(of: controller.asking) { reader.scrollTo(Self.end, anchor: .bottom) }
                }
                if let last = talk.last, controller.asking == nil, !controller.listening {
                    HStack(spacing: 6) {
                        if controller.pending != nil {
                            Button("Да") { controller.confirm() }
                                .buttonStyle(.borderedProminent)
                            Button("Нет") { controller.decline() }
                        } else if let task = last.task {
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
            }
            if let note = controller.talkNote {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Design.State.error.tint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if controller.readingAsk != nil {
                HStack(spacing: 6) {
                    Button("Читать") { controller.agreeToRead() }
                        .buttonStyle(.borderedProminent)
                    Button("Не надо") { controller.declineToRead() }
                }
                .controlSize(.small)
            }
            // Never disabled: a disabled field loses the focus, and the next question could not be typed at once.
            TextField("Спросить…", text: $question)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(send)
        }
        .frame(width: CompanionController.bubbleRoom.width - 28, alignment: .leading)
        .padding(.top, 2)
    }

    private static let end = "end"

    /// What it hears, as the person's line still being said.
    private var listeningLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Spacer(minLength: 28)
            Image(systemName: "mic.fill")
                .font(.system(size: 11))
                .foregroundStyle(Design.State.running.tint.color)
            Text(controller.heard.isEmpty ? String(localized: "Слушаю…") : controller.heard)
                .font(.system(size: 12))
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(controller.name) слушает"))
    }

    private func send() {
        guard !controller.thinking else { return }
        let text = question
        question = ""
        // Return with nothing typed answers «Да?» with a yes.
        if text.trimmingCharacters(in: .whitespaces).isEmpty, controller.pending != nil { return controller.confirmTyped() }
        if text.trimmingCharacters(in: .whitespaces).isEmpty, controller.readingAsk != nil { return controller.agreeToRead() }
        controller.ask(text)
        focused = true
    }
}

/// One line of the chat: the person's on the right in a tinted shape, its own on the left as plain text.
struct CompanionLine: View {
    let text: String
    let mine: Bool

    var body: some View {
        if mine {
            HStack(spacing: 0) {
                Spacer(minLength: 36)
                Text(text)
                    .font(.system(size: 12))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(text)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Three dots that pulse one after another while it thinks; still with «Уменьшить движение».
struct CompanionThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Design.Base.secondary.color)
                    .frame(width: 6, height: 6)
                    .opacity(reduceMotion ? 0.6 : (lit ? 1 : 0.25))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.5).repeatForever().delay(Double(index) * 0.18), value: lit)
            }
        }
        .padding(.vertical, 4)
        .onAppear { lit = true }
    }
}
