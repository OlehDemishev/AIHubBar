import AppKit
import SwiftUI

/// Where a session's conversation is read: this Mac's transcript file, or the linked computer it runs on.
enum ConversationSource: Equatable, Sendable {
    case file(URL)
    case link(pairing: String)
}

/// What the conversation sheet shows: a session and where its conversation comes from.
struct ConversationTarget: Identifiable {
    let session: Session
    let source: ConversationSource
    var id: String { session.id }

    /// A local session with its transcript, or a linked computer's Claude Code or Codex session; nil for the rest.
    @MainActor static func of(_ session: Session, links: MobileLinks) -> ConversationTarget? {
        if let url = SessionTranscript.file(of: session) { return ConversationTarget(session: session, source: .file(url)) }
        guard let machine = session.machine, [.claudeCode, .codex].contains(session.agent),
              let pairing = links.pairing(forMachine: machine.id) else { return nil }
        return ConversationTarget(session: session, source: .link(pairing: pairing))
    }
}

/// A conversation kept up to date: a local file through `SessionTranscriptCache`; a linked computer's session through
/// `session.log` — the whole of it at once, newest page first (decision 2 of SPEC-remote-sessions), then what it adds
/// whenever its `log_rev` moves.
@MainActor
@Observable
final class ConversationFeed {
    private(set) var entries: [SessionTranscript.Entry] = []
    private(set) var loaded = false
    /// Why a linked computer's conversation isn't shown.
    private(set) var problem: String?
    @ObservationIgnored private var lines: [SessionTranscript.Line] = []
    @ObservationIgnored private var count = 0

    /// Runs until cancelled. `whole` false reads only the newest page of a linked session (the inspector's preview).
    func follow(_ target: ConversationTarget, links: MobileLinks, whole: Bool = true, every: Duration = .seconds(1.5)) async {
        switch target.source {
        case .file(let url):
            while !Task.isCancelled {
                if let read = await SessionTranscriptCache.shared.entries(of: url, known: count) {
                    count = read.count
                    entries = read.entries
                }
                loaded = true
                try? await Task.sleep(for: every)
            }
        case .link(let pairing):
            var rev: Int64?
            while !Task.isCancelled {
                let known = links.logRev(session: target.session.id, on: pairing)
                // Rewritten there (its file got shorter): read again from the start.
                if let known, let rev, known < rev { lines = [] }
                if lines.isEmpty {
                    if case .page(let page)? = await ask(target, pairing, links) {
                        lines = page.lines
                        rev = page.rev
                        show()
                        var more = page.more
                        while whole, more, let first = lines.first, !Task.isCancelled {
                            guard case .page(let older)? = await ask(target, pairing, links, before: first.n), !older.lines.isEmpty else { break }
                            lines = older.lines + lines
                            more = older.more
                            show()
                        }
                    }
                } else if known == nil || known != rev {
                    var more = true
                    while more, let last = lines.last, !Task.isCancelled {
                        guard case .page(let newer)? = await ask(target, pairing, links, after: last.n) else { break }
                        lines += newer.lines
                        rev = newer.rev ?? rev
                        more = newer.more && !newer.lines.isEmpty
                        show()
                    }
                }
                loaded = true
                try? await Task.sleep(for: every)
            }
        }
    }

    private func ask(_ target: ConversationTarget, _ pairing: String, _ links: MobileLinks, before: Int? = nil, after: Int? = nil) async
        -> Mobile.SessionLogAnswer? {
        let answer = await links.sessionLog(target.session.id, on: pairing, before: before, after: after)
        switch answer {
        case .page?: problem = nil
        case .refused(let code)?:
            problem = switch code {
            case "unknown": String(localized: "На том компьютере AI Hub Bar старше: обновите его, чтобы читать переписку.")
            case "not_found": String(localized: "Этой сессии там уже нет.")
            default: String(localized: "Переписку этой сессии тот компьютер не отдаёт.")
            }
        case nil: problem = String(localized: "Тот компьютер не на связи.")
        }
        return answer
    }

    private func show() {
        let next = SessionTranscript.entries(lines)
        if next != entries { entries = next }
    }
}

/// A session's whole conversation, read from the agent's own file and followed live (docs/specs/SPEC-remote-sessions.md,
/// stage 1). Under it the field to write into it: a session AI Hub Bar runs itself (stage 2), or a Claude Code or Codex
/// session open elsewhere (SPEC-session-window stage 1 and «Codex»).
struct SessionConversationView: View {
    let target: ConversationTarget
    @Environment(\.dismiss) private var dismiss
    @Environment(MobileLinks.self) private var links
    @Environment(SessionStore.self) private var sessions
    @Environment(HostedSessions.self) private var hosted
    @State private var feed = ConversationFeed()
    /// The conversation, or the session's files beside it (stage 4).
    @State private var showsFiles = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            if showsFiles, let source = FilesSource.of(target.session, links: links) {
                SessionFilesPane(session: target.session, source: source)
            } else {
                conversation
            }
        }
        .frame(minWidth: 620, idealWidth: 760, minHeight: 460, idealHeight: 700)
        .sectionBackground()
        .task(id: target.id) { await feed.follow(target, links: links) }
    }

    @ViewBuilder private var conversation: some View {
            if feed.entries.isEmpty, let problem = feed.problem {
                ContentUnavailableView(problem, systemImage: "exclamationmark.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if feed.loaded, feed.entries.isEmpty {
                ContentUnavailableView(String(localized: "В переписке пока ничего нет"), systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !feed.loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ConversationList(entries: feed.entries)
            }
            if let request = sessions.approvals[target.session.id], request.questions != nil {
                // Where the agent asked it, above the field (SPEC-remote-sessions stage 2).
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                    ScrollView {
                        QuestionCard(request: request,
                                     onAnswer: { sessions.answer(requestID: request.id, answers: $0) },
                                     onDecline: { sessions.decide(requestID: request.id, allow: false) })
                            .padding(.horizontal, 20).padding(.vertical, 14)
                    }
                    .frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .id(request.id)
            }
            ConversationComposer(target: target, feed: feed)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(showsFiles ? "Файлы" : "Переписка").sectionCaption()
                Text(verbatim: target.session.displayProject)
                    .scaledFont(size: 17, weight: .semibold).tracking(-0.2).lineLimit(1)
                Text(verbatim: [target.session.machine?.name, target.session.worktreeName, target.session.agent.title].compactMap { $0 }
                    .joined(separator: " · "))
                    .scaledFont(size: 12, design: .monospaced)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            Spacer()
            if FilesSource.of(target.session, links: links) != nil {
                Picker("Показать", selection: $showsFiles) {
                    Text("Переписка").tag(false)
                    Text("Файлы").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            // A session AI Hub Bar runs has no terminal: it is written to here.
            if target.session.machine == nil, !hosted.isHosted(target.session.id) {
                Button("Открыть в Терминале") { SessionActions.show(target.session) }
                    .help("Продолжить эту сессию там, где она идёт")
            }
            Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

/// The conversation as a column of texts; it follows the end while it is scrolled there.
struct ConversationList: View {
    let entries: [SessionTranscript.Entry]
    @State private var followsEnd = true
    @State private var placed = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(entries) { entry in
                        ConversationRow(entry: entry).id(entry.id)
                    }
                    // On screen only while the conversation is scrolled to its end.
                    Color.clear.frame(height: 1)
                        .onAppear { followsEnd = true }
                        .onDisappear { followsEnd = false }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
            .onAppear {
                // Opened at its end: the latest is what one comes for.
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                placed = true
            }
            .onChange(of: entries.count) {
                if followsEnd || !placed, let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                placed = true
            }
        }
    }
}

/// One text of the conversation, drawn by who wrote it.
struct ConversationRow: View {
    let entry: SessionTranscript.Entry
    @State private var open = false

    var body: some View {
        switch entry.kind {
        case .user:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Вы").sectionCaption()
                    if entry.via == .hub { Text(verbatim: "· AI Hub Bar").sectionCaption() }
                    if let at = entry.at { Text(verbatim: at.formatted(date: .omitted, time: .shortened)).sectionCaption() }
                }
                Text(verbatim: entry.text).scaledFont(size: 13.5).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Design.Base.action.color.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Design.Base.action.color.opacity(0.14)))
            .padding(.top, 6)
        case .assistant:
            Text(MarkdownText.attributed(entry.text))
                .scaledFont(size: 13.5)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case .tool:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.right.2").imageScale(.small)
                Text(verbatim: entry.tool ?? "").fontWeight(.semibold)
                Text(verbatim: entry.text).lineLimit(3).truncationMode(.middle)
            }
            .scaledFont(size: 12, design: .monospaced)
            .foregroundStyle(Design.Base.secondary.color)
        case .result, .error:
            output
        case .note:
            HStack(spacing: 10) {
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                Text(verbatim: entry.text).scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color).lineLimit(1).fixedSize()
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            }
        }
    }

    /// A tool's output: folded to its first line, an error in red; open shows all of it.
    private var output: some View {
        let failed = entry.kind == .error
        let tint = failed ? Color.failure : Design.Base.secondary.color
        let first = entry.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let more = entry.text.contains("\n") || first.count > 140
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: more ? (open ? "chevron.down" : "chevron.right") : (failed ? "xmark" : "checkmark"))
                        .imageScale(.small).frame(width: 12)
                    Text(verbatim: first.isEmpty ? String(localized: "пусто") : first).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!more)
            if open {
                Text(verbatim: entry.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .scaledFont(size: 12, design: .monospaced)
        .foregroundStyle(tint)
        .padding(.leading, 20)
    }
}

/// Messages sent into a session open elsewhere that its conversation doesn't show yet: the socket answers nothing, so
/// the transcript is the only sign the agent has read one.
struct PendingMessages: Equatable {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let text: String
        /// The conversation's last entry when it was sent: only a later one can be this message.
        let after: Int
        let sentAt: Date
    }

    /// How long a session that isn't answering may take to show one before that is said.
    static let patience: TimeInterval = 30

    private(set) var messages: [Message] = []
    /// Entries already taken as one of them: the same text sent twice waits for two.
    private var seen: Set<Int> = []

    mutating func sent(_ text: String, after: Int, at: Date = .now) {
        messages.append(Message(text: SessionInbox.cleaned(text), after: after, sentAt: at))
    }

    mutating func update(_ entries: [SessionTranscript.Entry]) {
        messages.removeAll { message in
            guard let entry = entries.first(where: {
                $0.id > message.after && $0.via == .hub && !seen.contains($0.id) && SessionInbox.cleaned($0.text) == message.text
            }) else { return false }
            seen.insert(entry.id)
            return true
        }
    }

    /// Takes back the last one with this text: it didn't go after all.
    mutating func drop(_ text: String) {
        if let index = messages.lastIndex(where: { $0.text == SessionInbox.cleaned(text) }) { messages.remove(at: index) }
    }

    static func unseen(_ message: Message, running: Bool, now: Date) -> Bool {
        !running && now.timeIntervalSince(message.sentAt) >= patience
    }

}

/// The bottom of a conversation: a session AI Hub Bar runs — here or on a linked computer (`writable` there) — gets a
/// field and «Стоп»; a Claude Code or Codex session open elsewhere (`inbox`) gets the field, and what is sent waits until the
/// conversation shows it; a closed Claude Code or Codex session of this Mac or of a linked one goes on with what is
/// written here («Продолжить здесь»); any other one open in a terminal goes on there.
struct ConversationComposer: View {
    let target: ConversationTarget
    let feed: ConversationFeed
    @Environment(HostedSessions.self) private var hosted
    @Environment(SessionStore.self) private var sessions
    @Environment(MobileLinks.self) private var links
    @State private var text = ""
    @State private var problem: String?
    @State private var sending = false
    @State private var pending = PendingMessages()
    /// Held for Codex and handed to it since (`heldChanged`), and those cancelled here.
    @State private var handedOver: Set<UUID> = []
    @State private var cancelled: Set<UUID> = []
    /// A closed session is being gone on with: until it takes messages (or 20 s).
    @State private var goingOn = false
    /// What a linked computer asked before going on (its limit).
    @State private var limitQuestion: String?
    /// This Mac's Antigravity may run commands here without asking (`AntigravityAccess`).
    @State private var actsUnasked = false
    /// A phone and other computers may write here: into an Antigravity session only once it is known to ask.
    @State private var takesDevices = false

    private var session: Session { target.session }

    /// How the session is written into from here.
    private enum Writing: Equatable {
        case none
        /// AI Hub Bar runs it; `answering` — «Стоп» shows.
        case hosted(answering: Bool)
        /// Open elsewhere (`SessionInbox`, `CodexQueue`).
        case inbox
    }

    private var writing: Writing {
        switch target.source {
        case .file:
            if let info = hosted.sessions[session.id] { return .hosted(answering: info.answering) }
            guard let item = sessions.items.first(where: { $0.id == session.id }),
                  hosted.takesMessage(item, among: sessions.items + sessions.hiddenItems) else { return .none }
            return .inbox
        case .link(let pairing):
            guard let row = links.sessionRow(session.id, on: pairing) else { return .none }
            if row.writable { return .hosted(answering: row.running) }
            return row.inbox ? .inbox : .none
        }
    }

    /// Whether the session open elsewhere is in the middle of an answer; one waiting for a permission is too, and reads
    /// the message after it.
    private var running: Bool {
        guard let state = sessions.items.first(where: { $0.id == session.id })?.state else { return false }
        return state == .running || state == .waiting
    }

    /// Where the session is open, and what the agent does with a message from here.
    private var inboxNote: String {
        // Codex takes messages in Terminal only.
        if session.agent == .codex {
            let now = sessions.items.first { $0.id == session.id }?.session ?? session
            if case .file = target.source, hosted.codexAccess(of: now) == .free {
                return String(localized: "Эта сессия выполняет почти всё без вопросов: песочницы у Codex нет. Текст придёт с пометкой «From AI Hub Bar», и Codex прочтёт его, когда закончит ответ. С телефона и других Mac писать в неё нельзя.")
            }
            return String(localized: "Сессия открыта в Терминале. Codex получит текст с пометкой «From AI Hub Bar» и прочтёт, когда закончит ответ. Разрешение текстом не дать, и команды со «/» не сработают.")
        }
        let current = sessions.items.first { $0.id == session.id }?.session ?? session
        // The terminal first: one started from the Claude app's own shell inherits its entrypoint.
        if current.tty != nil {
            return String(localized: "Сессия открыта в Терминале. Агент получит текст как сообщение от AI Hub Bar: выполнит просьбу, но разрешением оно не считается, и команды со «/» не сработают.")
        }
        if current.entrypoint == "claude-desktop" {
            return String(localized: "Сессия открыта в приложении Claude. Агент получит текст как сообщение от AI Hub Bar: выполнит просьбу, но разрешением оно не считается, и команды со «/» не сработают.")
        }
        return String(localized: "Сессия открыта в другом месте. Агент получит текст как сообщение от AI Hub Bar: выполнит просьбу, но разрешением оно не считается, и команды со «/» не сработают.")
    }

    /// Closed, and it can go on: this Mac's by `HostedSessions.resume`, which checks again; a linked computer's when its
    /// row says so.
    private var resumable: Bool {
        guard [.claudeCode, .codex, .antigravity].contains(session.agent) else { return false }
        switch target.source {
        case .file:
            guard session.machine == nil, !hosted.holds(session.id) else { return false }
            if let item = sessions.items.first(where: { $0.id == session.id }) { return item.state == .ended }
            return sessions.closedItems.contains { $0.id == session.id }
        case .link(let pairing):
            return links.sessionRow(session.id, on: pairing)?.resumable == true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Outside the field's own block: a session that closed before reading still says so.
            if !pending.messages.isEmpty { waiting }
            // Not while the message just written is being tried.
            if !held.isEmpty, !sending { heldLines }
            if !returned.isEmpty { returnedLines }
            if writing == .none, hosted.stuck[session.id]?.isEmpty == false { leftInQueue }
            bottom
        }
        .onChange(of: feed.entries) { pending.update(feed.entries) }
        .onChange(of: held) { old, new in heldChanged(from: old, to: new) }
        .task(id: session.id) { await watchCodex() }
        .task(id: session.id) { await readAntigravityAccess() }
    }

    private var held: [CodexHeld] {
        guard case .file = target.source else { return [] }
        return hosted.held[session.id] ?? []
    }

    private var returned: [CodexHeld] {
        guard case .file = target.source else { return [] }
        return hosted.returned[session.id] ?? []
    }

    /// Read while its conversation is on screen: the settings can change under it.
    private func readAntigravityAccess() async {
        guard session.agent == .antigravity, session.machine == nil, case .file = target.source else { return }
        while !Task.isCancelled {
            let access = hosted.antigravityAccess(session.id, folder: session.cwd)
            actsUnasked = access == .free
            takesDevices = access == .limited
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Which window shows a Codex thread is asked while its conversation is on screen.
    private func watchCodex() async {
        guard session.agent == .codex, session.machine == nil, case .file = target.source else { return }
        while !Task.isCancelled {
            await hosted.codexWindows.refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// One that left the line went to Codex, unless it was cancelled or given back: from then it waits to be read like any
    /// other. One that Codex's queue gave back waits in the line again.
    private func heldChanged(from old: [CodexHeld], to new: [CodexHeld]) {
        // Antigravity's goes to agy the moment it leaves the line, and «Стоп» takes it away.
        guard session.agent != .antigravity else { return }
        for entry in new where handedOver.remove(entry.id) != nil { pending.drop(entry.text) }
        // The message just written is `send`'s to follow.
        guard !sending else { return }
        for entry in old where !new.contains(where: { $0.id == entry.id }) && !cancelled.contains(entry.id)
            && !returned.contains(where: { $0.id == entry.id }) {
            handedOver.insert(entry.id)
            pending.sent(entry.text, after: feed.entries.last?.id ?? -1)
        }
    }

    private var heldLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            ForEach(held) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.text).scaledFont(size: 12).lineLimit(2)
                        Text(session.agent == .antigravity ? "Ждёт: уйдёт, когда вы ответите на запрос Antigravity."
                            : "Ждёт: AI Hub Bar отправит, когда Codex освободится.")
                            .scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color)
                    }
                    Spacer(minLength: 0)
                    Button("Отменить") { cancel(entry) }.controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }
        }
    }

    private var returnedLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            ForEach(returned) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: entry.text).scaledFont(size: 12).lineLimit(4).textSelection(.enabled)
                    Text(verbatim: entry.words).scaledFont(size: 12).foregroundStyle(Color.failure)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Скопировать") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(entry.text, forType: .string)
                        }
                        Button("Убрать") { hosted.dismissReturned(entry.id, in: session.id) }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }
        }
        .onAppear { for entry in returned { pending.drop(entry.text) } }
        .onChange(of: returned) { _, entries in for entry in entries { pending.drop(entry.text) } }
    }

    private func cancel(_ entry: CodexHeld) {
        cancelled.insert(entry.id)
        // Back into the field, unless something else is being written there.
        if let back = hosted.cancelHeld(entry.id, in: session.id), text.isEmpty { text = back }
    }

    private var waiting: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 4) {
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                ForEach(pending.messages) { message in
                    let unseen = PendingMessages.unseen(message, running: running, now: context.date)
                    let taken = hosted.withdrawn[session.id]?.contains(message.text) == true
                    Text(verbatim: taken ? String(localized: "Codex закрыли раньше, чем он это прочёл: сообщение убрано из очереди.")
                        : unseen ? String(localized: "Не видно, что агент это прочёл. Проверьте там, где сессия открыта.")
                        : !running ? String(localized: "Отправлено")
                        : session.agent == .codex ? String(localized: "Отправлено: Codex прочтёт, когда закончит ответ")
                        : String(localized: "Отправлено: агент прочтёт после текущего шага"))
                        .scaledFont(size: 12)
                        .foregroundStyle(unseen || taken ? Color.failure : Design.Base.secondary.color)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var leftInQueue: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            Text(verbatim: String(localized: "Codex закрыли, а убрать сообщение из очереди не удалось: оно выполнится, когда сессию откроют снова."))
                .scaledFont(size: 12).foregroundStyle(Color.failure)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20).padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var bottom: some View {
        let state = writing
        if state != .none {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                if let problem {
                    Text(verbatim: problem).scaledFont(size: 12).foregroundStyle(Color.failure)
                        .padding(.horizontal, 20).padding(.top, 8)
                }
                if state == .inbox {
                    Text(verbatim: inboxNote).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20).padding(.top, 8)
                } else if actsUnasked {
                    Text(verbatim: String(localized: "Antigravity может действовать здесь без вопросов: так он настроен на этом Mac. С телефона и других Mac писать в эту сессию нельзя."))
                        .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20).padding(.top, 8)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Написать в сессию", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .scaledFont(size: 13.5)
                        .lineLimit(1...8)
                        .onSubmit(send)
                    if state == .hosted(answering: true) {
                        Button("Стоп", action: stop)
                            .help("Остановить ответ; сессия останется")
                    }
                    Button("Отправить", action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        // Into an open session only once the conversation is read: what was there before is not this message.
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending
                                  || (state == .inbox && !feed.loaded))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        } else if goingOn || resumable {
            closed
        }
    }

    /// The field of a closed session: what is written goes in as it starts again.
    private var closed: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            if let problem {
                Text(verbatim: problem).scaledFont(size: 12).foregroundStyle(Color.failure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            closedNote
                .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20).padding(.top, 8)
            if let limitQuestion {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: limitQuestion).scaledFont(size: 12, weight: .semibold)
                        .foregroundStyle(Design.State.waiting.chipText.color)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Продолжить сейчас") { goOn(whenLimit: "force") }
                        Button("Отмена") { self.limitQuestion = nil }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Написать в сессию", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .scaledFont(size: 13.5)
                    .lineLimit(1...8)
                    .onSubmit { goOn() }
                    .disabled(goingOn || limitQuestion != nil)
                if goingOn {
                    ProgressView().controlSize(.small).accessibilityLabel(Text("Сессия запускается"))
                }
                Button("Продолжить здесь") { goOn() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(goingOn || limitQuestion != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var closedNote: Text {
        let computer = session.machine?.name ?? ThisMac.name
        return session.agent == .antigravity && !takesDevices
            ? Text("Сессия закрыта. Напишите, что дальше, и она продолжится на «\(computer)».")
            : Text("Сессия закрыта. Напишите, что дальше, и она продолжится на «\(computer)»; писать в неё можно будет с любого устройства.")
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = writing
        guard !message.isEmpty, !sending, state != .none, state != .inbox || feed.loaded else { return }
        // Read before sending: the agent may have written it down by the time the send returns.
        let last = feed.entries.last?.id ?? -1
        switch target.source {
        case .file where state != .inbox:
            guard hosted.send(session.id, message) else {
                // agy lets two processes write one conversation, so it is looked at before each message.
                if session.agent == .antigravity { problem = HostedSessions.Refusal.open.localizedDescription }
                return
            }
            problem = nil
            text = ""
        case .file:
            sending = true
            Task {
                problem = await hosted.write(message, into: session.id, in: sessions)
                if problem == nil {
                    // Held for Codex, it has its own line until it goes.
                    if held.contains(where: { $0.text == SessionInbox.cleaned(message) }) {
                        if text.trimmingCharacters(in: .whitespacesAndNewlines) == message { text = "" }
                    } else {
                        waitFor(message, after: last)
                    }
                }
                sending = false
            }
        case .link(let pairing):
            sending = true
            Task {
                problem = await links.intoSession(session.id, text: message, on: pairing)
                if problem == nil {
                    if state == .inbox { waitFor(message, after: last) } else { text = "" }
                }
                sending = false
            }
        }
    }

    private func waitFor(_ message: String, after: Int) {
        // What was typed while it went stays.
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == message { text = "" }
        pending.sent(message, after: after)
        pending.update(feed.entries)
    }

    private func stop() {
        switch target.source {
        case .file:
            hosted.interrupt(session.id)
        case .link(let pairing):
            Task { problem = await links.intoSession(session.id, text: nil, on: pairing) }
        }
    }

    private func goOn(whenLimit: String? = nil) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !goingOn else { return }
        goingOn = true
        problem = nil
        limitQuestion = nil
        let session = session
        Task {
            defer { goingOn = false }
            switch target.source {
            case .file:
                do {
                    try await hosted.resume(session, text: message)
                    text = ""
                    // What waited for the session as it was is over with it.
                    pending = PendingMessages()
                } catch {
                    problem = error.localizedDescription
                }
            case .link(let pairing):
                switch await links.resumeSession(on: pairing, session: session, text: message, whenLimit: whenLimit) {
                case .started:
                    text = ""
                    // Its next state says the session takes messages.
                    for _ in 0..<200 where writing == .none {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                case let .question(_, question):
                    limitQuestion = question
                case let .failed(why):
                    problem = why
                }
            }
        }
    }
}
