import AppKit
import SwiftUI

/// The conversation as a transcript (docs/specs/SPEC-session-window.md, «Part 2»): one column of text with a margin that
/// says who wrote, from where and when. It opens at its end and follows it; scrolled up, it stays put.
struct ConversationTranscript: View {
    let blocks: [ConversationBlock]
    let agent: String
    /// The searched words, and where they are now (`ConversationFind`).
    var words = ""
    var matches: [ConversationBlock.Match] = []
    /// What the agent writes right now.
    var writing: String?
    var current: ConversationBlock.Match?
    @State private var followsEnd = true
    @State private var placed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelTextScale) private var scale

    private static let end = -2

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(blocks) { block in
                        ConversationBlockRow(block: block, agent: agent, words: words, current: current?.block == block.id ? current : nil)
                            .id(block.id)
                    }
                    if let writing {
                        ConversationWriting(text: writing, agent: agent).padding(.leading, ConversationBlockRow.margin(scale) + 16).padding(.top, 10)
                    }
                    // On screen only while the conversation is scrolled to its end.
                    Color.clear.frame(height: 18).id(Self.end)
                        .onAppear { followsEnd = true }
                        .onDisappear { followsEnd = false }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .frame(maxWidth: 900 * scale, alignment: .leading)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
            .overlay(alignment: .trailing) { marks }
            .overlay(alignment: .bottom) {
                if !followsEnd, placed {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                    } label: {
                        Label("К последнему", systemImage: "arrow.down")
                            .scaledFont(size: 12, weight: .medium)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Design.Base.card.color))
                            .overlay(Capsule().strokeBorder(Design.Base.separator.color))
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScale())
                    .padding(.bottom, 10)
                }
            }
            .onAppear {
                // Opened at its end: the latest is what one comes for.
                proxy.scrollTo(Self.end, anchor: .bottom)
                placed = true
            }
            .onChange(of: blocks) {
                if followsEnd, current == nil { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .onChange(of: writing) {
                if followsEnd, current == nil { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .onChange(of: current) { _, match in
                if let match { proxy.scrollTo(match.block, anchor: .center) }
            }
        }
    }

    /// Where the searched words are in the whole conversation, beside the scroller.
    @ViewBuilder private var marks: some View {
        if !matches.isEmpty {
            let places = Dictionary(blocks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            Canvas { context, size in
                for match in matches {
                    guard let place = places[match.block] else { continue }
                    let y = (CGFloat(place) + 0.5) / CGFloat(max(blocks.count, 1)) * size.height
                    context.fill(Path(CGRect(x: 0, y: y - 1, width: size.width, height: match == current ? 4 : 2)),
                                 with: .color(match == current ? Design.State.waiting.tint.color : Design.State.waiting.tint.color.opacity(0.5)))
                }
            }
            .frame(width: 6)
            .padding(.trailing, 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// One block: its margin and its text.
private struct ConversationBlockRow: View {
    let block: ConversationBlock
    let agent: String
    let words: String
    /// The match being shown, when it is here.
    let current: ConversationBlock.Match?
    @State private var whole = false
    @Environment(\.panelTextScale) private var scale

    /// The margin's width: «приложение» in the small font.
    static func margin(_ scale: CGFloat) -> CGFloat { 88 * min(scale, 1.3) }
    private var margin: CGFloat { Self.margin(scale) }

    var body: some View {
        switch block {
        case .said(let entry, let opens) where entry.kind == .note && entry.via != .session:
            note(entry)
                .padding(.top, opens ? 16 : 10)
        case .said(let entry, let opens):
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                who(entry, opens: opens)
                text(entry)
            }
            .padding(.top, opens ? 20 : 10)
            .background(alignment: .leading) { found }
        case .steps(let steps):
            HStack(alignment: .top, spacing: 16) {
                Color.clear.frame(width: margin, height: 1)
                ConversationSteps(steps: steps, words: words, current: current?.step)
            }
            .padding(.top, 8)
        }
    }

    @ViewBuilder private var found: some View {
        if current != nil {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.State.waiting.tint.color.opacity(0.08)).padding(.horizontal, -8)
        }
    }

    private func who(_ entry: SessionTranscript.Entry, opens: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            if opens {
                let author = entry.authorLines(agent: agent)
                Text(verbatim: author.who).scaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(entry.kind == .user ? Design.Base.text.color : Design.Base.secondary.color)
                    .lineLimit(2).multilineTextAlignment(.trailing)
                if let place = author.place {
                    Text(verbatim: place).scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color)
                        .lineLimit(2).multilineTextAlignment(.trailing)
                }
                if let at = entry.at {
                    Text(verbatim: at.formatted(date: .omitted, time: .shortened)).scaledFont(size: 11).monospacedDigit()
                        .foregroundStyle(Design.Base.secondary.color)
                        .help(at.formatted(date: .long, time: .standard))
                }
            }
        }
        .frame(width: margin, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func text(_ entry: SessionTranscript.Entry) -> some View {
        switch entry.kind {
        case .user:
            // The person's words are heavier, the agent's are plain.
            Text(ConversationText.marking(words, in: AttributedString(entry.text)))
                .scaledFont(size: 13.5, weight: .semibold)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .note:
            // Another session's words: quieter, and a long report only in part.
            VStack(alignment: .leading, spacing: 4) {
                Text(ConversationText.marking(words, in: AttributedString(entry.text)))
                    .scaledFont(size: 12.5).foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(whole || current != nil ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                if entry.text.count > 280 || entry.text.count(where: \.isNewline) > 3 {
                    Button(whole ? "Свернуть" : "Показать целиком") { whole.toggle() }
                        .buttonStyle(.plain).scaledFont(size: 12).foregroundStyle(Design.Base.action.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            Text(ConversationText.marking(words, in: MarkdownText.attributed(entry.text)))
                .scaledFont(size: 13.5)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func note(_ entry: SessionTranscript.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(verbatim: entry.at?.formatted(date: .omitted, time: .shortened) ?? "").scaledFont(size: 11).monospacedDigit()
                .frame(width: margin, alignment: .trailing)
            Text(ConversationText.marking(words, in: AttributedString(entry.text))).scaledFont(size: 12).italic()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Design.Base.secondary.color)
        .background { found }
    }
}

/// The agent's steps: one quiet line for a step or for a row of similar ones; a click opens what they did and gave.
struct ConversationSteps: View {
    let steps: ConversationBlock.Steps
    var words = ""
    /// The step a search shows now: open whatever the person folded.
    var current: Int?
    @State private var open = false
    @State private var opened: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if steps.steps.count > 1 {
                let isOpen = open || current != nil
                Button { toggle { open.toggle() } } label: {
                    line(chevron: isOpen) {
                        Text(verbatim: steps.group.title(steps.steps.count))
                        if steps.failures > 0 {
                            Text("ошибок: \(steps.failures)").foregroundStyle(Color.failure)
                        } else if !isOpen, let last = steps.steps.last?.call?.text {
                            Text(verbatim: Self.short(last)).foregroundStyle(Design.Base.secondary.color.opacity(0.75))
                                .lineLimit(1).truncationMode(.middle)
                        }
                        StepCounts(added: steps.added, removed: steps.removed)
                    }
                }
                .buttonStyle(.plain)
                if isOpen {
                    VStack(alignment: .leading, spacing: 5) { ForEach(steps.steps) { step($0) } }
                        .padding(.leading, 16)
                }
            } else if let only = steps.steps.first {
                step(only)
            }
        }
        .scaledFont(size: 12, design: .monospaced)
        .foregroundStyle(Design.Base.secondary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggle(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18), change)
    }

    /// The last parts of a path, or the command's first line.
    static func short(_ text: String) -> String {
        let first = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text
        guard first.hasPrefix("/"), !first.contains(" ") else { return first }
        return first.split(separator: "/").suffix(2).joined(separator: "/")
    }

    private func line(chevron open: Bool?, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "chevron.right").imageScale(.small)
                .rotationEffect(.degrees(open == true ? 90 : 0))
                .opacity(open == nil ? 0 : 0.8)
                .frame(width: 9)
            content()
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func step(_ step: ConversationBlock.Step) -> some View {
        let isOpen = opened.contains(step.id) || current == step.id
        let output = step.output?.text ?? ""
        let call = step.call?.text ?? ""
        let diffs = step.diffs
        let opens = !output.isEmpty || call.contains("\n") || call.count > 80
        Button { toggle { if opened.remove(step.id) == nil { opened.insert(step.id) } } } label: {
            line(chevron: opens ? isOpen : nil) {
                if let call = step.call {
                    Text(verbatim: call.tool ?? "").fontWeight(.medium)
                    Text(verbatim: Self.short(call.text)).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Вывод")
                }
                if step.failed { Text("ошибка").foregroundStyle(Color.failure) }
                StepCounts(added: diffs.reduce(0) { $0 + $1.added }, removed: diffs.reduce(0) { $0 + $1.removed })
            }
        }
        .buttonStyle(.plain)
        .disabled(!opens)
        .accessibilityValue(opens ? (isOpen ? Text("Открыто") : Text("Свёрнуто")) : Text(verbatim: ""))
        if isOpen {
            VStack(alignment: .leading, spacing: 8) {
                if call.contains("\n") || Self.short(call) != call { part(call) }
                if !output.isEmpty { part(output).foregroundStyle(step.failed ? Color.failure : Design.Base.secondary.color) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.035)))
            .padding(.leading, 16)
        } else if step.failed, let first = output.split(separator: "\n").first {
            // Why it failed is not a detail.
            Text(verbatim: String(first)).lineLimit(1).truncationMode(.tail).foregroundStyle(Color.failure).padding(.leading, 16)
        }
        ForEach(Array(diffs.enumerated()), id: \.offset) { _, diff in
            // The step's own line names its file already.
            StepDiffView(diff: diff, named: diffs.count > 1 || Self.short(call) != Self.short(diff.path))
                .padding(.leading, 16)
        }
    }

    /// Long output is drawn up to a limit: a text of a megabyte would stop the window.
    private static let drawn = 20_000

    private func part(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ConversationText.marking(words, in: AttributedString(String(text.prefix(Self.drawn)))))
                .fixedSize(horizontal: false, vertical: true)
            if text.count > Self.drawn {
                Button("Скопировать весь вывод") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .buttonStyle(.plain).foregroundStyle(Design.Base.action.color)
            }
        }
    }
}

/// «+21 −9» beside a step.
private struct StepCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        if added + removed > 0 {
            (Text(verbatim: added > 0 ? "+\(added)" : "").foregroundColor(Design.State.done.tint.color)
                + Text(verbatim: added > 0 && removed > 0 ? " " : "")
                + Text(verbatim: removed > 0 ? "−\(removed)" : "").foregroundColor(Design.State.error.tint.color))
                .monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}

/// What a step changed in one file: the first lines, the rest on a click.
private struct StepDiffView: View {
    let diff: StepDiff
    let named: Bool
    @State private var whole = false
    @State private var width: CGFloat = 0

    private static let folded = 12

    var body: some View {
        let lines = diff.text.split(separator: "\n", omittingEmptySubsequences: false)
        // A fold that hides a line or two only adds a click.
        let folds = lines.count > Self.folded + 2
        VStack(alignment: .leading, spacing: 0) {
            if named {
                HStack(spacing: 7) {
                    Text(verbatim: ConversationSteps.short(diff.path)).lineLimit(1).truncationMode(.middle).help(diff.path)
                    StepCounts(added: diff.added, removed: diff.removed)
                }
                .padding(.horizontal, 12).padding(.top, 7)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.prefix(folds && !whole ? Self.folded : lines.count).enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line.isEmpty ? " " : String(line.prefix(1000)))
                            .foregroundStyle(DiffText.color(line))
                            .padding(.horizontal, 12)
                            .frame(minWidth: width, maxWidth: .infinity, alignment: .leading)
                            .background(DiffText.background(line))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, 7)
            if folds || diff.cut {
                HStack(spacing: 10) {
                    if folds {
                        Button { whole.toggle() } label: {
                            Text(whole ? "Свернуть" : "Показать весь дифф, строк: \(lines.count)").foregroundStyle(Design.Base.action.color)
                        }
                        .buttonStyle(.plain)
                    }
                    if diff.cut, whole || !folds { Text("Дифф длинный: показано начало") }
                }
                .scaledFont(size: 11)
                .padding(.horizontal, 12).padding(.bottom, 7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.035)))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

enum ConversationText {
    /// The searched words on a mark.
    static func marking(_ words: String, in text: AttributedString) -> AttributedString {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return text }
        var text = text
        var from = text.startIndex
        while from < text.endIndex, let range = text[from...].range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].backgroundColor = Design.State.waiting.tint.color.opacity(0.35)
            from = range.upperBound
        }
        return text
    }
}

/// ⌘F over a conversation: the words, where they are, and the way between them.
struct ConversationFindBar: View {
    @Binding var words: String
    let count: Int
    /// Which one is shown, from 0.
    let index: Int
    let step: (Int) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Design.Base.secondary.color)
            TextField("Найти в переписке", text: $words)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { step(1) }
                .onKeyPress(.upArrow) { step(-1); return .handled }
                .onKeyPress(.downArrow) { step(1); return .handled }
            if !words.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(verbatim: count == 0 ? String(localized: "Ничего не нашлось") : "\(index + 1) / \(count)")
                    .monospacedDigit().foregroundStyle(Design.Base.secondary.color)
            }
            Button { step(-1) } label: { Image(systemName: "chevron.up").accessibilityLabel(Text("Предыдущее")) }
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(count == 0)
            Button { step(1) } label: { Image(systemName: "chevron.down").accessibilityLabel(Text("Следующее")) }
                .keyboardShortcut("g", modifiers: .command).disabled(count == 0)
            Button(action: close) { Image(systemName: "xmark").accessibilityLabel(Text("Закрыть поиск")) }
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .scaledFont(size: 12.5)
        .padding(.horizontal, 20)
        .frame(minHeight: 36)
        .background(Design.Base.text.color.opacity(0.025))
        .overlay(alignment: .bottom) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
        .onAppear { focused = true }
    }
}
