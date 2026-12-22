import AppKit
import SwiftUI

/// The «Справка» window (docs/specs/SPEC-help.md), drawn in design D like Settings: topics in a sidebar of D's own
/// rows under a search field, each a page with a moving picture, the steps to set it up, what it can do, and a way
/// into its settings.
struct HelpView: View {
    @AppStorage(StorageKey.helpTopic) private var topic: HelpTopic = .start
    @State private var query = ""
    @FocusState private var focus: Focus?
    @Environment(\.panelTextScale) private var scale

    /// A topic saved before it was hidden (`HelpTopic.isShown`) opens as «Начало».
    private var current: HelpTopic { topic.isShown ? topic : .start }

    /// The rows on screen, top to bottom: what ↑ and ↓ walk and what Return in the search opens.
    private var shownRows: [HelpTopic] { HelpTopic.groups.flatMap(\.topics).filter { $0.matches(query) } }

    var body: some View {
        NavigationSplitView {
            // The sidebar's own rows on its glass, as in Settings: the chosen one on a quiet ground instead of the
            // system accent, the groups' names in small grey capitals.
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(HelpTopic.groups, id: \.title) { group in
                                let found = group.topics.filter { $0.matches(query) }
                                if !found.isEmpty {
                                    Text(group.title).sectionCaption()
                                        .padding(.horizontal, 10)
                                        .padding(.top, 14)
                                        .padding(.bottom, 6)
                                        .accessibilityAddTraits(.isHeader)
                                    ForEach(found) { topic in
                                        HelpTopicRow(topic: topic, isSelected: topic == current) {
                                            self.topic = topic
                                            focus = .topics
                                        }
                                        .id(topic)
                                    }
                                }
                            }
                            if shownRows.isEmpty {
                                Text("Ничего не найдено")
                                    .scaledFont(size: 13)
                                    .foregroundStyle(Design.Base.secondary.color)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 14)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 12)
                    }
                    .onChange(of: topic) { proxy.scrollTo(current) }
                }
                // Takes the keyboard like the list it replaces: ↑ and ↓ walk the topics.
                .focusable(interactions: .edit)
                .focused($focus, equals: .topics)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    switch direction {
                    case .up: step(-1)
                    case .down: step(1)
                    default: break
                    }
                }
                FeedbackFooter()
            }
            .defaultFocus($focus, .topics)
            .background {
                Button("") { focus = .search }.keyboardShortcut("f", modifiers: .command).hidden()
            }
            // The content's own minimum holds the column (see `SettingsView`); it grows with the interface scale, so
            // «Другие компьютеры» in semibold with its badge is not cut — 264 pt at 100 %.
            .frame(minWidth: 264 * scale)
            .navigationSplitViewColumnWidth(min: 264 * scale, ideal: 264 * scale, max: 340 * scale)
            .onChange(of: query) {
                // The first match opens as you type, so search reads like «go to».
                if !current.matches(query), let first = shownRows.first { topic = first }
            }
        } detail: {
            HelpPage(topic: current, query: query)
                .id(current)
                .navigationTitle(current.title)
        }
        // The page's header names the topic, as in Settings.
        .modifier(NoWindowToolbar())
        .frame(minWidth: 820, idealWidth: 960, minHeight: 600, idealHeight: 720)
    }

    private enum Focus { case search, topics }

    private func step(_ by: Int) {
        let rows = shownRows
        guard !rows.isEmpty else { return }
        guard let index = rows.firstIndex(of: current) else { return topic = by > 0 ? rows[0] : rows[rows.count - 1] }
        topic = rows[min(max(index + by, 0), rows.count - 1)]
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .scaledFont(size: 12, weight: .medium)
                .foregroundStyle(Design.Base.secondary.color)
                .accessibilityHidden(true)
            TextField("Поиск по справке", text: $query)
                .textFieldStyle(.plain)
                .scaledFont(size: 13)
                .focused($focus, equals: .search)
                // Return and ↓ go down into the topics found; Esc starts over.
                .onSubmit { focus = .topics }
                .onKeyPress(.downArrow) {
                    focus = .topics
                    return .handled
                }
                .onKeyPress(.escape) {
                    query = ""
                    focus = .topics
                    return .handled
                }
            if query.isEmpty { KeyCap(key: "⌘F") }
        }
        .padding(.horizontal, 9)
        .frame(height: 30 * scale)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture { focus = .search }
    }
}

/// A topic in the sidebar: its tile, its name — in semibold on a quiet ground when it is the one open.
private struct HelpTopicRow: View {
    let topic: HelpTopic
    let isSelected: Bool
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                IconTile(symbol: topic.symbol, tint: topic.tint, size: 20).litEdge(size: 20)
                Text(topic.title)
                    .scaledFont(size: 13, weight: isSelected ? .semibold : .regular)
                    .foregroundStyle(Design.Base.text.color.opacity(isSelected ? 1 : 0.82))
                    .lineLimit(1)
                if topic.isBeta { BetaBadge() }
            }
            .sidebarRowGround(isSelected: isSelected, isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// «Предложить идею» and «Сообщить о проблеме» under the topics: two quiet rows over a hairline.
private struct FeedbackFooter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            FooterRow(title: "Предложить идею…", symbol: "lightbulb") { Feedback.suggestIdea() }
            FooterRow(title: "Сообщить о проблеме…", symbol: "exclamationmark.bubble") { Feedback.reportProblem() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(Design.Base.text.color.opacity(0.07)).frame(height: 1)
        }
    }

    private struct FooterRow: View {
        let title: LocalizedStringKey
        let symbol: String
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .scaledFont(size: 12, weight: .medium)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text(title).scaledFont(size: 12.5).lineLimit(1)
                }
                .foregroundStyle(Design.Base.text.color.opacity(isHovered ? 0.9 : 0.62))
                .sidebarRowGround(isSelected: false, isHovered: isHovered)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        }
    }
}

/// One topic: its title over the page, then the picture, the steps, the facts.
private struct HelpPage: View {
    let topic: HelpTopic
    let query: String

    @Environment(\.openSettingsPage) private var openSettings
    @Environment(\.panelTextScale) private var scale
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 32)
                .padding(.top, 22)
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HelpIllustration(topic: topic)
                        .reveal(appeared, step: 0, reduceMotion: reduceMotion)
                    if topic == .start {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Готовность").sectionCaption().padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                            ReadinessSection(collapsesWhenReady: true)
                        }
                        .reveal(appeared, step: 1, reduceMotion: reduceMotion)
                    }
                    if !topic.steps.isEmpty {
                        steps.reveal(appeared, step: 1, reduceMotion: reduceMotion)
                    }
                    ForEach(topic.sections) { section in
                        facts(section).reveal(appeared, step: 2, reduceMotion: reduceMotion)
                    }
                    if topic == .commandLine {
                        Text("Команды для скриптов вызываются так: \(HelpTopic.binary) --sessions")
                            .scaledFont(size: 12, design: .monospaced)
                            .foregroundStyle(Design.Base.secondary.color)
                            .textSelection(.enabled)
                            .padding(.horizontal, 4)
                    }
                }
                // Two columns of facts at most: a wide window does not stretch the lines.
                .frame(maxWidth: 820 * scale, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // «Готовность»'s buttons, as a Settings page's.
            .buttonStyle(QuietButtonStyle())
        }
        .onAppear { appeared = true }
    }

    /// Design D, as a page of Settings: a large title with tight tracking, what the topic is about under it, the
    /// way into its settings on the right.
    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(topic.title).scaledFont(size: 26, weight: .semibold).tracking(-0.5)
                    if topic.isBeta { BetaBadge() }
                }
                Text(topic.summary)
                    .scaledFont(size: 13)
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let pane = topic.settings {
                Button("Открыть в настройках") { openSettings(pane) }
                    .buttonStyle(QuietButtonStyle())
                    .padding(.top, 2)
            }
        }
        .frame(minHeight: 56, alignment: .top)
    }

    private var steps: some View {
        DesignGroup("Как начать") {
            ForEach(Array(topic.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: "\(index + 1)")
                        .scaledFont(size: 12, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(Design.Base.secondary.color)
                        .frame(width: 22 * scale, height: 22 * scale)
                        .background(Circle().fill(Design.Base.text.color.opacity(0.06)))
                        .overlay(Circle().strokeBorder(Design.Base.text.color.opacity(0.09)))
                    Text(step)
                        .foregroundStyle(Design.Base.text.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .designRowFrame()
            }
        }
    }

    private func facts(_ section: HelpSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title ?? String(localized: "Что умеет")).sectionCaption()
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: (section.monospaced ? 520 : 300) * scale), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                ForEach(section.facts) { fact in
                    FactCard(fact: fact, tint: topic.tint, monospaced: section.monospaced, highlighted: matches(fact))
                }
            }
        }
    }

    private func matches(_ fact: HelpFact) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return !query.isEmpty && (fact.name.localizedCaseInsensitiveContains(query) || fact.detail.localizedCaseInsensitiveContains(query))
    }
}

/// One thing the topic can do: a card of design D — a shade over the ground, a hairline edge, light on its top —
/// with the topic's colour only in its symbol. The card a search found carries D's action blue on its edge.
private struct FactCard: View {
    let fact: HelpFact
    let tint: Color
    let monospaced: Bool
    let highlighted: Bool
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous)
        HStack(alignment: .top, spacing: 12) {
            if let symbol = fact.symbol {
                Image(systemName: symbol)
                    .scaledFont(size: 14, weight: .medium)
                    .foregroundStyle(tint)
                    .frame(width: 28 * scale, height: 28 * scale)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.13)))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: fact.name)
                    .scaledFont(size: monospaced ? 12.5 : 13.5, weight: .semibold, design: monospaced ? .monospaced : .default)
                    .foregroundStyle(Design.Base.text.color)
                    .textSelection(.enabled)
                Text(fact.detail)
                    .scaledFont(size: 12.5)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Design.Base.text.color.opacity(0.03)))
        .overlay {
            if highlighted {
                shape.strokeBorder(Design.Base.action.color.opacity(0.8), lineWidth: 1.5)
            } else {
                shape.strokeBorder(Design.Base.text.color.opacity(0.07))
                // Light catching the card's top edge.
                shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.05), .clear], startPoint: .top, endPoint: .center))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// Parts of a page fade and rise in one after another when it opens.
    func reveal(_ shown: Bool, step: Int, reduceMotion: Bool) -> some View {
        opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 10)
            .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.15).delay(Double(step) * 0.07), value: shown)
    }
}
