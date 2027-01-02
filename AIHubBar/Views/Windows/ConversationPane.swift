import SwiftUI

/// What is written into a conversation's field and what was sent and not seen yet, by session: going through the list
/// loses neither.
@MainActor
@Observable
final class ConversationDrafts {
    static let shared = ConversationDrafts()
    var texts: [String: String] = [:]
    var pictures: [String: [HostedPicture]] = [:]
    var pending: [String: PendingMessages] = [:]
    /// The session whose field takes the keyboard next (⌘L).
    var focus: String?

    func isEmpty(_ session: String) -> Bool {
        texts[session, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures[session] == nil
    }
}

/// The main part of «Сессии и задачи»: the chosen session's conversation, its files, its details on a button, and the
/// field to write into it (docs/specs/SPEC-session-window.md, stage 3).
struct ConversationPane: View {
    let target: ConversationTarget
    /// The session's row as it is now.
    let item: SessionStore.Item
    let computer: String
    let now: Date
    var manage: (SessionManageAsk) -> Void = { _ in }
    @Environment(MobileLinks.self) private var links
    @Environment(SessionStore.self) private var sessions
    @Environment(HostedSessions.self) private var hosted
    @Environment(\.panelTextScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sessionDetailsShown") private var showsDetails = false
    @State private var feed = ConversationFeed()
    @State private var showsFiles = false
    @State private var finds = false
    @State private var words = ""
    @State private var matches: [ConversationBlock.Match] = []
    @State private var index = 0
    @State private var width: CGFloat = 0

    private static let details: CGFloat = 268
    /// The conversation's least width beside the details; with less they lie over it.
    private static let beside: CGFloat = 440

    private var session: Session { item.session }
    private var files: FilesSource? { FilesSource.of(session, links: links) }

    var body: some View {
        let detailsWidth = Self.details * min(scale, 1.2)
        let fits = width - detailsWidth >= Self.beside * min(scale, 1.2)
        VStack(spacing: 0) {
            header
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if showsFiles, let files {
                        SessionFilesPane(session: session, source: files)
                    } else {
                        conversation
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsDetails, fits {
                    Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                    detailsPane.frame(width: detailsWidth)
                }
            }
            .overlay(alignment: .trailing) {
                if showsDetails, !fits {
                    detailsPane
                        .frame(width: min(detailsWidth, max(0, width - 40)))
                        .background(Design.Base.background.color)
                        .overlay(alignment: .leading) { Rectangle().fill(Design.Base.separator.color).frame(width: 1) }
                        .shadow(color: .black.opacity(0.18), radius: 14, x: -4)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipped()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background {
            Button("") { finds = true; showsFiles = false }.keyboardShortcut("f", modifiers: .command).hidden()
        }
        .task(id: target.id) { await feed.follow(target, links: links, sent: hosted.sent) }
        .task(id: Search(words: finds ? words : "", size: feed.entries.count)) { await search() }
    }

    private var todos: [SessionTodo] { feed.todos ?? (session.todos.isEmpty ? feed.listed : session.todos) }
    /// Nothing runs beside a session that is closed.
    private var work: [SessionWork.Item] { item.state == .ended ? [] : feed.work }

    private var detailsPane: some View {
        let stops: ((SessionWork.Item) -> Void)? = canStop ? { stop($0) } : nil
        return SessionDetailsPane(item: item, todos: todos, work: work, stop: stops)
    }

    /// Only a session AI Hub Bar runs takes it (`stop_task`), here or on a linked computer.
    private var canStop: Bool {
        if case .link(let pairing) = target.source { return links.sessionRow(session.id, on: pairing)?.writable == true }
        return hosted.isHosted(session.id)
    }

    private func stop(_ work: SessionWork.Item) {
        guard case .link(let pairing) = target.source else {
            hosted.stop(work: work.id, in: session.id)
            return
        }
        Task { await links.stop(work: work.id, session: session.id, on: pairing) }
    }

    // MARK: Search

    private struct Search: Equatable {
        let words: String
        let size: Int
    }

    private func search() async {
        let words = finds ? words : ""
        guard !words.trimmingCharacters(in: .whitespaces).isEmpty else {
            matches = []
            return
        }
        // The next key may come before a long conversation is looked through.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let blocks = feed.blocks
        let before = matches.indices.contains(index) ? matches[index] : nil
        let found = await Task.detached(priority: .userInitiated) { ConversationBlock.matches(words, in: blocks) }.value
        guard !Task.isCancelled else { return }
        // The newest first, as in the conversation; a live one that grows keeps the place.
        index = before.flatMap { found.firstIndex(of: $0) } ?? max(0, found.count - 1)
        matches = found
    }

    private func step(_ by: Int) {
        guard !matches.isEmpty else { return }
        index = (index + by + matches.count) % matches.count
    }

    // MARK: Parts

    @ViewBuilder private var conversation: some View {
        if finds {
            ConversationFindBar(words: $words, count: matches.count, index: index, step: step) {
                finds = false
                matches = []
            }
        }
        if feed.entries.isEmpty, let problem = feed.problem {
            ContentUnavailableView(problem, systemImage: "exclamationmark.bubble").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if feed.loaded, feed.entries.isEmpty {
            ContentUnavailableView(String(localized: "В переписке пока ничего нет"), systemImage: "text.bubble")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !feed.loaded, feed.entries.isEmpty {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ConversationTranscript(blocks: feed.blocks, agent: session.agent.title, words: finds ? words : "", matches: matches, writing: ConversationWriting.shown(hosted.writing[session.id], entries: feed.entries),
                                   current: matches.indices.contains(index) ? matches[index] : nil)
        }
        if SessionStrip.shows(todos: todos, work: work) {
            SessionStrip(todos: todos, work: work) {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showsDetails.toggle() }
            }
        }
        if let request = sessions.approvals[session.id] {
            RequestCard(request: request, now: now, keys: ConversationDrafts.shared.isEmpty(session.id))
                .id(request.id)
        }
        ConversationComposer(target: target, feed: feed)
    }

    private var header: some View {
        let state = MainState.of(item, now: now)
        let time = MainState.time(state, started: session.startedAt, stopped: session.updatedAt == .distantPast ? nil : session.updatedAt, now: now)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: session.displayProject).scaledFont(size: 15, weight: .semibold).tracking(-0.2)
                    if let task = session.task {
                        Text(verbatim: task).scaledFont(size: 12.5).foregroundStyle(Design.Base.secondary.color).help(task)
                    }
                }
                .lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(state.tint.color).frame(width: 7, height: 7).liveGlow(state.tint.color, on: state == .running || state == .waiting)
                    Text(verbatim: [MainState.title(state), time].compactMap { $0 }.joined(separator: " · ")).fontWeight(.semibold)
                        .foregroundStyle(state == .ended ? Design.Base.secondary.color : state.chipText.color)
                    Text(verbatim: [session.agent.title, session.worktreeName, computer].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(Design.Base.secondary.color)
                }
                .scaledFont(size: 11.5).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if files != nil {
                tool("folder", String(localized: "Файлы"), on: showsFiles) { showsFiles.toggle() }
            }
            tool("magnifyingglass", String(localized: "Найти в переписке (⌘F)"), on: finds) {
                finds.toggle()
                showsFiles = false
            }
            tool("sidebar.right", String(localized: "План, изменения и контекст"), on: showsDetails) {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showsDetails.toggle() }
            }
            if SessionManageItems.manageable(item, links: links) {
                Menu {
                    SessionManageItems(item: item, ask: manage)
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(Text("Действия с сессией"))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Переименовать, завершить, скрыть")
            }
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 52 * scale)
    }

    private func tool(_ symbol: String, _ title: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .scaledFont(size: 13)
                .foregroundStyle(on ? Design.Base.action.color : Design.Base.secondary.color)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Design.Base.text.color.opacity(on ? 0.06 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// What the agent asks, where the conversation ended for it: a permission, or a question with options.
struct RequestCard: View {
    let request: ApprovalRequest
    let now: Date
    /// ⌘↩ and ⌘⌫ answer it; not while a message is being written, where they belong to the text.
    var keys = true
    @Environment(SessionStore.self) private var sessions

    private var minutes: Int { max(0, Int((request.created + Double(ApprovalFiles.waitSeconds) - now.timeIntervalSince1970) / 60)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Design.State.waiting.tint.color.opacity(0.5)).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle().fill(Design.State.waiting.tint.color).frame(width: 7, height: 7).liveGlow(Design.State.waiting.tint.color)
                        Text(verbatim: request.isPlain ? "\(request.asksTitle): \(request.tool)" : request.asksQuestionTitle)
                            .fontWeight(.semibold).foregroundStyle(Design.State.waiting.chipText.color)
                        Spacer(minLength: 8)
                        Text("осталось \(minutes) мин").monospacedDigit().foregroundStyle(Design.Base.secondary.color)
                    }
                    .scaledFont(size: 12)
                    if !request.isPlain {
                        AskCard(request: request).id(request.id)
                    } else {
                        permission
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
            .background(Design.State.waiting.tint.color.opacity(0.05))
        }
    }

    @ViewBuilder private var permission: some View {
        if !request.summary.isEmpty {
            Text(verbatim: request.summary)
                .scaledFont(size: 12.5, design: .monospaced)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button { sessions.decide(requestID: request.id, allow: false) } label: { Text("Отклонить") + Text(verbatim: keys ? "  ⌘⌫" : "") }
                .keyboardShortcut(keys ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            Button { sessions.decide(requestID: request.id, allow: true) } label: { Text("Разрешить") + Text(verbatim: keys ? "  ⌘↩" : "") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
        }
    }
}
