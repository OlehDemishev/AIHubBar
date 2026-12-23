import SwiftUI

/// The moving picture on top of a help topic (docs/specs/SPEC-help.md §3): a short loop drawn from the app's own pieces —
/// the real menu bar renderer, module icons, the panel's colours. With Reduce Motion it shows its last frame, still.
struct HelpIllustration: View {
    let topic: HelpTopic
    @State private var replay = 0
    @State private var isReplayHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Design D: the card of a group — a shade over the ground, a hairline edge, light on its top — with the
        // topic's colour as a glow from above, not as the card's own colour.
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack(alignment: .bottomTrailing) {
            stage
                .id(replay)
                .foregroundStyle(Design.Base.text.color)
                .frame(maxWidth: .infinity)
                .frame(height: 210)
                .clipped()
            if !reduceMotion {
                Button { replay += 1 } label: {
                    Label("Ещё раз", systemImage: "arrow.counterclockwise")
                        .labelStyle(.iconOnly)
                        .scaledFont(size: 12, weight: .semibold)
                        .foregroundStyle(Design.Base.secondary.color)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Design.Base.text.color.opacity(isReplayHovered ? 0.12 : 0.07)))
                        .overlay(Circle().strokeBorder(Design.Base.text.color.opacity(0.09)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { isReplayHovered = $0 }
                .help("Показать ещё раз")
                .padding(10)
            }
        }
        .background {
            ZStack {
                shape.fill(Design.Base.text.color.opacity(0.03))
                RadialGradient(colors: [topic.tint.opacity(0.18), topic.tint.opacity(0.03)], center: .top, startRadius: 0, endRadius: 460)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.07)))
        .overlay(shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.06), .clear], startPoint: .top, endPoint: .center)))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var stage: some View {
        switch topic {
        case .start: StartScene()
        case .menuBar: MenuBarScene()
        case .panel: PanelScene()
        case .modules: ModulesScene()
        case .limits: LimitsScene()
        case .sessions: SessionsScene()
        case .computers: ComputersScene()
        case .services: ServicesScene()
        case .projects: ProjectsScene()
        case .calendar: CalendarScene()
        case .notch: NotchScene()
        case .companion: CompanionScene()
        case .layout: LayoutScene()
        case .utilities: UtilitiesScene()
        case .alerts: AlertsScene()
        case .commandLine: TerminalScene()
        }
    }
}

/// Steps through `count` frames every `interval` seconds while on screen, springing between them; Reduce Motion —
/// the last frame only.
private struct HelpLoop<Content: View>: View {
    let count: Int
    var interval: Double = 1.3
    @ViewBuilder let content: (Int) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0

    var body: some View {
        content(reduceMotion ? count - 1 : phase)
            .task(id: reduceMotion) {
                guard !reduceMotion else { return }
                phase = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(duration: 0.55, bounce: 0.22)) { phase = (phase + 1) % count }
                }
            }
    }
}

// MARK: - Pieces

/// A strip like the top of the screen: what's given on the right, then the clock.
private struct FakeMenuBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 14) {
            Spacer()
            content
            Text(verbatim: "12:04").font(.system(size: 13, weight: .medium)).monospacedDigit()
        }
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(Design.Base.text.color.opacity(0.05))
        .overlay(alignment: .bottom) { Rectangle().fill(Design.Base.text.color.opacity(0.08)).frame(height: 1) }
    }
}

/// A block of the panel in miniature.
private struct MiniCard: View {
    let symbol: String
    let title: String
    let tint: Color
    var trailing: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
            Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let trailing { Text(verbatim: trailing).font(.system(size: 10.5)).foregroundStyle(Design.Base.secondary.color) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .sceneCard(radius: 8)
    }
}

/// The caption under a scene: which state it shows.
private struct SceneCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .sceneChip()
            .contentTransition(.opacity)
            .id(text)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
}

private func moduleCard(_ kind: ModuleKind, _ trailing: String? = nil) -> MiniCard {
    MiniCard(symbol: kind.symbol, title: kind.title, tint: kind.group.tint, trailing: trailing)
}

// MARK: - Scenes

/// ✦ in the menu bar, a click, the panel drops down.
private struct StartScene: View {
    var body: some View {
        HelpLoop(count: 4, interval: 1.2) { phase in
            VStack(spacing: 0) {
                FakeMenuBar {
                    Image(systemName: "sparkle")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(5)
                        .background(Circle().fill(Design.Base.action.color.opacity(phase >= 1 ? 0.25 : 0)))
                        .scaleEffect(phase == 1 ? 1.2 : 1)
                }
                HStack {
                    Spacer()
                    if phase >= 2 {
                        VStack(spacing: 6) {
                            moduleCard(.limits, "34 %")
                            moduleCard(.sessions, "✋ 1")
                            moduleCard(.projects, "6")
                        }
                        .padding(8)
                        .frame(width: 230)
                        .scenePanel(radius: 12)
                        .transition(.scale(scale: 0.6, anchor: .topTrailing).combined(with: .opacity))
                    }
                }
                .padding(.trailing, 46)
                .padding(.top, 6)
                Spacer(minLength: 0)
            }
        }
    }
}

/// The real menu bar item, from a few icons to dividers to capsules.
private struct MenuBarScene: View {
    private var frames: [(MenuBarConfig, String)] {
        let minimum = MenuBarConfig.make(.minimum)
        let limits = MenuBarConfig.make(.limits)
        var dividers = limits
        dividers.addDivider(.line, after: .projectsAlert)
        dividers.addDivider(.slash, after: .session)
        var capsules = dividers
        capsules.dividers = []
        capsules.addDivider(.group, after: .projectsAlert)
        capsules.addDivider(.group, after: .week)
        capsules.look = .capsules
        return [(minimum, MenuBarConfig.Preset.minimum.title), (limits, MenuBarConfig.Preset.limits.title),
                (dividers, String(localized: "Разделители")), (capsules, MenuBarConfig.Look.capsules.title)]
    }

    var body: some View {
        HelpLoop(count: 4, interval: 1.6) { phase in
            let frame = frames[phase]
            VStack(spacing: 22) {
                FakeMenuBar {
                    MenuBarItemImage(config: frame.0.drawn, data: .sample)
                        .scaleEffect(1.6, anchor: .trailing)
                        .id(phase)
                        .transition(.opacity)
                }
                .padding(.top, 40)
                SceneCaption(text: frame.1)
                Spacer(minLength: 0)
            }
        }
    }
}

/// Blocks of the panel changing places.
private struct PanelScene: View {
    /// The fourth block is one that is always there: «Ресурсы Mac» goes with the Mac's utilities (`Availability.macTools`).
    private let orders: [[ModuleKind]] = {
        let fourth: ModuleKind = Availability.macTools ? .resources : .upcoming
        return [
            [.limits, .sessions, .projects, fourth],
            [.sessions, .limits, .projects, fourth],
            [.sessions, .limits, fourth, .projects],
            [.limits, .sessions, .projects, fourth],
        ]
    }()

    var body: some View {
        HelpLoop(count: 4, interval: 1.4) { phase in
            VStack(spacing: 6) {
                ForEach(orders[phase], id: \.self) { kind in
                    moduleCard(kind)
                }
            }
            .padding(10)
            .frame(width: 250)
            .scenePanel(radius: 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Module tiles switching with the ready-made sets.
private struct ModulesScene: View {
    // Without what is not AI (`Availability.macTools`): modules that stay, and no «Утилиты Mac» set.
    private let kinds: [ModuleKind] = Availability.macTools ? [.limits, .sessions, .projects, .resources, .keepAwake, .notch]
                                                            : [.limits, .sessions, .projects, .upcoming, .companion, .notch]
    private let frames: [ModuleCatalog.Preset] = Availability.macTools ? [.everything, .ai, .mac, .everything] : [.everything, .ai, .everything, .ai]

    var body: some View {
        HelpLoop(count: 4, interval: 1.5) { phase in
            VStack(spacing: 14) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 10), count: 3), spacing: 10) {
                    ForEach(kinds, id: \.self) { kind in
                        let on = frames[phase].includes(kind)
                        VStack(spacing: 6) {
                            HStack {
                                PaneIcon(pane: .module(kind), size: 26)
                                Spacer()
                                Capsule().fill(on ? Design.Base.action.color : Design.Base.secondary.color.opacity(0.35))
                                    .frame(width: 22, height: 13)
                                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                            }
                            Text(kind.title).font(.system(size: 10, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(8)
                        .sceneCard(radius: 10)
                        .opacity(on ? 1 : 0.4)
                    }
                }
                SceneCaption(text: frames[phase].title)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The session and the week filling up as the panel draws them — a big number over a bar; past 80 % a notification
/// comes.
private struct LimitsScene: View {
    private let frames: [(Double, Double)] = [(0, 0), (34, 58), (62, 71), (86, 74)]

    var body: some View {
        HelpLoop(count: 4, interval: 1.4) { phase in
            let (session, week) = frames[phase]
            ZStack(alignment: .topTrailing) {
                HStack(alignment: .bottom, spacing: 22) {
                    limit(session, String(localized: "Сессия"), main: true)
                    limit(week, String(localized: "Неделя"), main: false)
                        .frame(width: 96)
                }
                .padding(14)
                .scenePanel(radius: 12)
                .frame(width: 300)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if phase == 3 {
                    HStack(spacing: 8) {
                        Image(systemName: "bell.badge.fill").foregroundStyle(.attention)
                        Text("Сессия").font(.system(size: 11.5, weight: .semibold))
                        Text(verbatim: "86 %").font(.system(size: 11.5)).monospacedDigit()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .scenePanel(radius: 10)
                    .padding(14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    private func limit(_ value: Double, _ title: String, main: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            Text(verbatim: "\(Int(value)) %")
                .font(.system(size: main ? 26 : 16, weight: .semibold)).monospacedDigit()
                .foregroundStyle(UsageLevel(value) == .low ? Design.Base.text.color : UsageLevel(value).color)
                .contentTransition(.numericText(value: value))
            SampleLimitBar(value: value, height: main ? 7 : 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sessions working, one asking for permission, «Разрешить» — back to work.
/// A task goes from this Mac to the other one, runs there, and its result comes back.
private struct ComputersScene: View {
    var body: some View {
        HelpLoop(count: 4, interval: 1.3) { phase in
            HStack(spacing: 18) {
                computer(String(localized: "Этот Mac"), symbol: "macmini", busy: false)
                ZStack {
                    Capsule().fill(Design.Base.secondary.color.opacity(0.18)).frame(width: 110, height: 3)
                    Label(phase == 3 ? String(localized: "итог") : String(localized: "задача"), systemImage: phase == 3 ? "checkmark.circle.fill" : "paperplane.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(phase == 3 ? Color.success : Design.Base.action.color)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .sceneChip()
                        .offset(x: phase == 0 ? -40 : phase == 1 || phase == 2 ? 40 : -40)
                        .opacity(phase == 2 ? 0 : 1)
                }
                .frame(width: 120)
                computer("MacBook Air", symbol: "laptopcomputer", busy: phase == 2)
            }
            .padding(14)
            .scenePanel(radius: 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func computer(_ name: String, symbol: String, busy: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(Design.Base.secondary.color)
                .overlay(alignment: .topTrailing) {
                    if busy {
                        Image(systemName: "moon.zzz.fill").font(.system(size: 12)).foregroundStyle(.teal).offset(x: 8, y: -6)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            Text(verbatim: name).font(.system(size: 11, weight: .medium))
        }
        .frame(width: 84)
    }
}

private struct SessionsScene: View {
    private enum State { case running, waiting, done }

    var body: some View {
        HelpLoop(count: 4, interval: 1.4) { phase in
            VStack(spacing: 6) {
                row("my-app", phase == 1 || phase == 2 ? .waiting : .running, asks: phase == 2)
                row("api", .running, asks: false)
                row("site", .done, asks: false)
            }
            .padding(10)
            .frame(width: 330)
            .scenePanel(radius: 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ name: String, _ state: State, asks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol(state))
                    .foregroundStyle(color(state))
                    .symbolEffect(.pulse, isActive: state == .waiting)
                    .frame(width: 16)
                Text(verbatim: name).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(state == .done ? "✓" : String(localized: "\(12) мин")).font(.system(size: 10.5)).foregroundStyle(Design.Base.secondary.color)
            }
            if asks {
                HStack(spacing: 6) {
                    Spacer()
                    Text("Отклонить").font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Design.Base.secondary.color.opacity(0.15)))
                    Text("Разрешить").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Design.Base.action.color))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(state == .waiting ? Design.State.waiting.chip.color : Color.clear))
    }

    private func symbol(_ state: State) -> String {
        switch state {
        case .running: "bolt.fill"
        case .waiting: "hand.raised.fill"
        case .done: "checkmark.circle.fill"
        }
    }

    private func color(_ state: State) -> Color {
        switch state {
        // The panel's own colours (SessionsView): running is blue there.
        case .running: .activity
        case .waiting: .attention
        case .done: Design.Base.secondary.color
        }
    }
}

/// AI services found one by one.
private struct ServicesScene: View {
    var body: some View {
        HelpLoop(count: ServiceTab.allCases.count + 2, interval: 0.7) { phase in
            HStack(spacing: 18) {
                ForEach(Array(ServiceTab.allCases.enumerated()), id: \.element) { index, service in
                    VStack(spacing: 8) {
                        PaneIcon(pane: .service(service), size: 44)
                            .overlay(alignment: .bottomTrailing) {
                                if phase > index {
                                    Circle().fill(.success).frame(width: 11, height: 11)
                                        .overlay(Circle().stroke(Design.Base.background.color, lineWidth: 2))
                                        .offset(x: 3, y: 3)
                                        .transition(.scale)
                                }
                            }
                            .scaleEffect(phase == index + 1 ? 1.12 : 1)
                        Text(service.title).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                    }
                    .frame(width: 70)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Projects with their health; one opens to show the branch and its PR.
private struct ProjectsScene: View {
    private let projects: [(String, Color)] = [("my-app", .success), ("api", .attention), ("site", .success), ("docs", .failure)]

    var body: some View {
        HelpLoop(count: 3, interval: 1.6) { phase in
            VStack(spacing: 5) {
                ForEach(Array(projects.enumerated()), id: \.offset) { index, project in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Circle().fill(project.1).frame(width: 8, height: 8)
                            Text(verbatim: project.0).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Design.Base.secondary.color.opacity(0.6))
                                .rotationEffect(.degrees(index == 1 && phase >= 1 ? 90 : 0))
                        }
                        if index == 1, phase >= 1 {
                            HStack(spacing: 6) {
                                chip("arrow.triangle.branch", "feat/help")
                                chip("checkmark.seal.fill", "PR #206", tint: .success)
                                chip("doc", "3")
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .sceneCard(radius: 8)
                }
            }
            .padding(10)
            .frame(width: 300)
            .scenePanel(radius: 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func chip(_ symbol: String, _ text: String, tint: Color = Design.Base.secondary.color) -> some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            .font(.system(size: 10.5))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Design.Base.secondary.color.opacity(0.12)))
    }
}

/// A week; a deadline dragged to another day, then its reminder.
private struct CalendarScene: View {
    private var days: [String] {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let first = Calendar.current.firstWeekday - 1
        return (0..<7).map { symbols[(first + $0) % 7] }
    }

    var body: some View {
        HelpLoop(count: 3, interval: 1.5) { phase in
            VStack(spacing: 16) {
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { day in
                        VStack(spacing: 6) {
                            Text(verbatim: days[day]).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Design.Base.secondary.color)
                            ZStack(alignment: .top) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.05))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
                                    .frame(width: 46, height: 64)
                                if day == (phase == 0 ? 2 : 4) {
                                    RoundedRectangle(cornerRadius: 5).fill(Color.teal.opacity(0.85)).frame(width: 38, height: 16)
                                        .overlay(Image(systemName: "film").font(.system(size: 9)).foregroundStyle(.white))
                                        .padding(.top, 6)
                                        .matchedGeometryEffect(id: "event", in: namespace)
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "alarm.fill").foregroundStyle(.teal)
                    Text("Напоминания").font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .sceneChip()
                .opacity(phase == 2 ? 1 : 0)
                .scaleEffect(phase == 2 ? 1 : 0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @Namespace private var namespace
}

/// The notch grows ears, opens its card, shows a request.
private struct NotchScene: View {
    var body: some View {
        HelpLoop(count: 4, interval: 1.4) { phase in
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: phase >= 2 ? 22 : 12, bottomTrailingRadius: phase >= 2 ? 22 : 12)
                        .fill(.black)
                        .frame(width: phase >= 2 ? 330 : (phase >= 1 ? 250 : 150), height: phase >= 2 ? 128 : 30)
                    HStack {
                        Text(verbatim: "34%").foregroundStyle(.green)
                        Spacer()
                        Label { Text(verbatim: "2") } icon: { Image(systemName: "hand.raised.fill") }.foregroundStyle(.orange)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: phase >= 2 ? 300 : 222, height: 30)
                    .opacity(phase >= 1 ? 1 : 0)
                    if phase >= 2 {
                        VStack(spacing: 8) {
                            if phase == 3 {
                                HStack(spacing: 6) {
                                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                                    Text(verbatim: "my-app · Bash").foregroundStyle(.white)
                                    Spacer()
                                    Text("Разрешить").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Design.Base.action.color))
                                }
                            } else {
                                bar(34, String(localized: "Сессия"))
                                bar(58, String(localized: "Неделя"))
                            }
                        }
                        .font(.system(size: 11))
                        .frame(width: 290)
                        .padding(.top, 44)
                        .transition(.opacity)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func bar(_ value: Double, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.white.opacity(0.8)).frame(width: 64, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(UsageLevel(value).color).frame(width: geometry.size.width * value / 100)
                }
            }
            .frame(height: 6)
            Text(verbatim: "\(Int(value)) %").foregroundStyle(.white).monospacedDigit()
        }
    }
}

/// A question about the screen, the look, the answer; then a shortcut that waits for its «да».
private struct CompanionScene: View {
    var body: some View {
        HelpLoop(count: 5, interval: 1.6) { phase in
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .trailing, spacing: 8) {
                    if phase < 3 {
                        line(String(localized: "Что это за ошибка?"), mine: true)
                        if phase == 1 { line(CompanionSight.looking(at: "Xcode"), mine: false) }
                        if phase == 2 { line(String(localized: "В строке 12 не закрыта скобка."), mine: false) }
                    } else {
                        line(String(localized: "Запусти команду «Вечер»"), mine: true)
                        if phase == 4 { line(CompanionAction.runShortcut(name: String(localized: "Вечер")).question, mine: false) }
                    }
                }
                .frame(width: 250, height: 96, alignment: .bottomTrailing)
                Image(systemName: phase == 1 ? "eye" : ModuleKind.companion.symbol)
                    .font(.system(size: 34))
                    .foregroundStyle(phase == 1 || phase == 4 ? Color.attention : Design.Base.action.color)
                    .frame(width: 48, height: 48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func line(_ text: String, mine: Bool) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(mine ? Color.white : Design.Base.text.color)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(mine ? Design.Base.action.color : Design.Base.text.color.opacity(0.08)))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

/// «ghbdtn» typed in the wrong layout turns into «привет», the layout switches.
private struct LayoutScene: View {
    private let typed = Array("ghbdtn")

    var body: some View {
        HelpLoop(count: typed.count + 3, interval: 0.45) { phase in
            let fixed = phase > typed.count
            VStack(spacing: 18) {
                HStack(spacing: 0) {
                    Text(verbatim: fixed ? "привет" : String(typed.prefix(phase)))
                        .font(.system(size: 26, weight: .medium, design: .rounded))
                        .foregroundStyle(fixed ? Design.Base.action.color : Design.Base.text.color)
                        .contentTransition(.interpolate)
                    Rectangle().fill(Design.Base.action.color).frame(width: 2, height: 30).opacity(phase % 2 == 0 ? 1 : 0.3)
                }
                .padding(.horizontal, 18)
                .frame(width: 280, height: 56, alignment: .leading)
                .sceneCard(radius: 12)
                Text(verbatim: fixed ? "RU" : "EN")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(lineWidth: 1.5))
                    .foregroundStyle(fixed ? Color.attention : Design.Base.secondary.color)
                    .scaleEffect(fixed ? 1.15 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Quick toggles switching on, the CPU gauge moving.
private struct UtilitiesScene: View {
    private let symbols = ["moon.fill", "lock.fill", "cup.and.saucer.fill", "doc.on.clipboard.fill"]
    private let cpu: [Double] = [18, 46, 72, 31, 24]

    var body: some View {
        HelpLoop(count: symbols.count + 1, interval: 0.9) { phase in
            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                        let on = phase > index
                        Image(systemName: symbol)
                            .font(.system(size: 20))
                            .foregroundStyle(on ? .white : Design.Base.secondary.color)
                            .frame(width: 52, height: 52)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? Color.attention : Design.Base.secondary.color.opacity(0.15)))
                            .scaleEffect(phase == index + 1 ? 1.1 : 1)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "cpu").foregroundStyle(.attention)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Design.Base.secondary.color.opacity(0.2))
                            Capsule().fill(UsageLevel(cpu[phase]).color).frame(width: geometry.size.width * cpu[phase] / 100)
                        }
                    }
                    .frame(width: 180, height: 7)
                    Text(verbatim: "\(Int(cpu[phase])) %").font(.system(size: 12, weight: .medium)).monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A notification slides in, then the same in Telegram.
private struct AlertsScene: View {
    var body: some View {
        HelpLoop(count: 3, interval: 1.6) { phase in
            ZStack {
                if phase >= 1 {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkle").font(.system(size: 16, weight: .semibold)).frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 7).fill(.orange.gradient)).foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "AI Hub Bar").font(.system(size: 11.5, weight: .semibold))
                            Text(NotificationKind.waiting.title).font(.system(size: 11)).foregroundStyle(Design.Base.secondary.color).lineLimit(2)
                        }
                    }
                    .padding(10)
                    .frame(width: 280, alignment: .leading)
                    .scenePanel(radius: 14)
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(16)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if phase >= 2 {
                    HStack(spacing: 8) {
                        Image(systemName: "paperplane.fill").foregroundStyle(.white).frame(width: 26, height: 26).background(Circle().fill(.blue))
                        Text(NotificationKind.waiting.title).font(.system(size: 11))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.blue.opacity(0.14)))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }
}

/// A command typed in Terminal and its answer.
private struct TerminalScene: View {
    private let command = Array("AIHubBar --sessions")
    private let output = ["● my-app     running   12 min", "✋ api       waiting    3 min", "✓ site       done"]

    var body: some View {
        HelpLoop(count: 6, interval: 0.8) { phase in
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 9, height: 9) }
                }
                .padding(.bottom, 6)
                Text(verbatim: "$ " + String(command.prefix(min(command.count, phase * 7))))
                    .foregroundStyle(.green)
                ForEach(Array(output.enumerated()), id: \.offset) { index, line in
                    Text(verbatim: line).foregroundStyle(.white.opacity(0.85)).opacity(phase > index + 2 ? 1 : 0)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(14)
            .frame(width: 340, height: 150, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.85)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - The scenes' surfaces (design D)

private extension View {
    /// A piece of the panel or a notification in a scene: a card of the design with a hairline edge, lifted a little.
    func scenePanel(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(Design.Base.card.color).shadow(color: .black.opacity(0.16), radius: 10, y: 4))
            .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.08)))
    }

    /// A row or a tile: a quiet shade with a hairline edge, as a control of the design.
    func sceneCard(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(Design.Base.text.color.opacity(0.05)))
            .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.06)))
    }

    /// A caption or a small label over the picture.
    func sceneChip() -> some View {
        background(Capsule().fill(Design.Base.card.color))
            .overlay(Capsule().strokeBorder(Design.Base.text.color.opacity(0.1)))
    }
}
