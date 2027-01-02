import AppKit
import SwiftUI

/// Where a session's conversation is read: this Mac's transcript file, or the linked computer it runs on.
enum ConversationSource: Equatable, Sendable {
    case file(URL)
    case link(pairing: String)
}

/// A session and where its conversation comes from.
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

extension ConversationTarget {
    /// How the session is written into from here.
    enum Writing: Equatable {
        case none
        /// AI Hub Bar runs it; `answering` — «Стоп» shows.
        case hosted(answering: Bool)
        /// Open elsewhere (`SessionInbox`, `CodexQueue`).
        case inbox
    }

    @MainActor func writing(hosted: HostedSessions, sessions: SessionStore, links: MobileLinks) -> Writing {
        switch source {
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
}

/// A conversation kept up to date: a local file through `SessionTranscriptCache`; a linked computer's session through
/// `session.log` — the whole of it at once, newest page first (decision 2 of SPEC-remote-sessions), then what it adds
/// whenever its `log_rev` moves.
@MainActor
@Observable
final class ConversationFeed {
    private(set) var entries: [SessionTranscript.Entry] = [] {
        didSet { blocks = ConversationBlock.blocks(entries) }
    }
    /// The same as it is drawn.
    private(set) var blocks: [ConversationBlock] = []
    private(set) var loaded = false
    /// Why a linked computer's conversation isn't shown.
    private(set) var problem: String?
    /// What runs beside the conversation: subagents and background commands.
    private(set) var work: [SessionWork.Item] = []
    /// A linked computer's task list; nil for this Mac's sessions, whose rows have it.
    private(set) var todos: [SessionTodo]?
    /// The task list of a session whose row has none: Codex's and Antigravity's, from the transcript.
    private(set) var listed: [SessionTodo] = []
    @ObservationIgnored private var lines: [SessionTranscript.Line] = []
    @ObservationIgnored private var count = 0

    /// Runs until cancelled. `whole` false reads only the newest page of a linked session (the inspector's preview).
    func follow(_ target: ConversationTarget, links: MobileLinks, sent: SentMessages, whole: Bool = true, every: Duration = .seconds(1.5)) async {
        switch target.source {
        case .file(let url):
            while !Task.isCancelled {
                if let read = await SessionTranscriptCache.shared.entries(of: url, known: count, session: target.session.id,
                                                                            sent: sent.known) {
                    count = read.count
                    entries = read.entries
                }
                let beside = await SessionTranscriptCache.shared.work(of: url)
                let running = beside.running(since: SessionWork.started(target.session.claudePID))
                if beside.todos != listed { listed = beside.todos }
                if running != work { work = running }
                loaded = true
                try? await Task.sleep(for: every)
            }
        case .link(let pairing):
            var rev: Int64?
            var worked: Int64?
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
                if whole, rev != nil, worked != rev, let seen = await links.work(target.session.id, on: pairing) {
                    (todos, work, worked) = (seen.todos, seen.work, rev)
                }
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

extension SessionTranscript.Entry {
    /// Who wrote it and from where, for the margin: «Вы» over «Терминал», another session's name.
    func authorLines(agent: String) -> (who: String, place: String?) {
        switch kind {
        case .user:
            let place: String? = switch via {
            case .hub: name ?? "AI Hub Bar"
            case .app: String(localized: "приложение Claude")
            case .terminal: String(localized: "Терминал")
            case .session, nil: nil
            }
            return (String(localized: "Вы"), place)
        case .note: return (name ?? String(localized: "другая сессия"), name == nil ? nil : String(localized: "другая сессия"))
        default: return (agent, nil)
        }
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
    /// Kept by session: going through the list loses nothing (`ConversationDrafts`).
    private var text: String {
        get { drafts.texts[session.id] ?? "" }
        nonmutating set { drafts.texts[session.id] = newValue.isEmpty ? nil : newValue }
    }
    private var pending: PendingMessages {
        get { drafts.pending[session.id] ?? PendingMessages() }
        nonmutating set { drafts.pending[session.id] = newValue }
    }
    private var drafts: ConversationDrafts { .shared }
    private var pictures: [HostedPicture] {
        get { drafts.pictures[session.id] ?? [] }
        nonmutating set { drafts.pictures[session.id] = newValue.isEmpty ? nil : newValue }
    }
    /// The field of a linked computer's session, asked while its conversation is on screen.
    @State private var linked: (field: HostedField, modes: [String])?
    /// The project's files for «@», read when the first one is asked for.
    @State private var files: [String]?
    @State private var menuIndex = 0
    /// What was typed when the menu was put away with Esc.
    @State private var menuClosed: String?
    private var typed: Binding<String> { Binding { text } set: { text = $0 } }
    @FocusState private var focused: Bool
    @State private var problem: String?
    @State private var sending = false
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

    /// A session this Mac runs has the full field, whichever agent it is: pictures, «@», «/», the line, the model and the mode.
    private var full: Bool {
        guard case .file = target.source else { return false }
        return hosted.isHosted(session.id)
    }

    /// Its model, effort, mode and commands: this Mac's own session or a linked computer's.
    private var field: (field: HostedField, modes: [String])? {
        full ? (hosted.fields[session.id] ?? HostedField(), HostedField.modes) : linked
    }

    private var writing: ConversationTarget.Writing { target.writing(hosted: hosted, sessions: sessions, links: links) }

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

    /// Why there is no field: agy lets nobody write into a conversation open elsewhere.
    private var elsewhereNote: String? {
        guard session.agent == .antigravity, case .file = target.source, !hosted.holds(session.id) else { return nil }
        return session.isInAntigravityApp
            ? String(localized: "Беседа открыта в приложении Gemini или Antigravity. Отсюда её можно читать, а писать — только там.")
            : String(localized: "Сессия открыта в Терминале. Писать в неё отсюда Antigravity не даёт: закройте её там, и она продолжится здесь.")
    }

    /// Closed, and it can go on: this Mac's by `HostedSessions.resume`, which checks again; a linked computer's when its
    /// row says so.
    private var resumable: Bool {
        guard [.claudeCode, .codex, .antigravity].contains(session.agent), !session.isInAntigravityApp else { return false }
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
            if let line = hosted.queued[session.id] {
                ComposerQueue(messages: line, answering: hosted.sessions[session.id]?.answering == true, agent: session.agent.assistant,
                              send: { hosted.sendNow($0.id, in: session.id) }, edit: takeBack,
                              remove: { hosted.unqueue($0.id, in: session.id) })
            }
            if writing == .none, hosted.stuck[session.id]?.isEmpty == false { leftInQueue }
            bottom
        }
        .onChange(of: feed.entries) { if !pending.messages.isEmpty { pending.update(feed.entries) } }
        .onChange(of: drafts.focus, initial: true) {
            guard drafts.focus == session.id else { return }
            drafts.focus = nil
            focused = true
        }
        .onChange(of: held) { old, new in heldChanged(from: old, to: new) }
        .task(id: session.id) { await watchCodex() }
        .task(id: session.id) { await readAntigravityAccess() }
        .task(id: linkedField) { await readLinked() }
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
                if full, let why = hosted.fieldProblems[session.id] {
                    Text(verbatim: why).scaledFont(size: 12).foregroundStyle(Color.failure)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20).padding(.top, 8)
                }
                if !menuRows.isEmpty { ComposerMenu(rows: menuRows, chosen: menuIndex, pick: pick) }
                if !pictures.isEmpty { ComposerPictures(pictures: Binding { pictures } set: { pictures = $0 }) }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Написать в сессию", text: typed, axis: .vertical)
                        .focused($focused)
                        .textFieldStyle(.plain)
                        .scaledFont(size: 13.5)
                        .lineLimit(1...8)
                        .onSubmit(send)
                        .onKeyPress(phases: .down, action: key)
                    if state == .hosted(answering: true) {
                        Button("Стоп", action: stop)
                            .help("Остановить ответ; сессия останется")
                    } else if let asked = stopsAfterStep {
                        Button(asked ? "Остановится после шага" : "Остановить после шага", action: stopAfterStep)
                            .disabled(asked && isLinked)
                            .help(asked && !isLinked ? "Не останавливать" : "Ответ закончится, когда агент завершит текущий шаг")
                    }
                    Button("Отправить", action: send)
                        // While a request waits and nothing is written, ⌘↩ allows it (`RequestCard`).
                        .keyboardShortcut(text.isEmpty ? nil : KeyboardShortcut(.return, modifiers: .command))
                        // Into an open session only once the conversation is read: what was there before is not this message.
                        .disabled((text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty) || sending
                                  || (state == .inbox && !feed.loaded))
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, field == nil ? 12 : 6)
                if let field {
                    HStack(spacing: 14) {
                        if full {
                            Button(action: attach) { Image(systemName: "paperclip").accessibilityLabel(Text("Добавить картинку или файл")) }
                                .buttonStyle(.borderless)
                                .help("Добавить картинку или файл")
                        }
                        ComposerChoices(field: field.field, modes: field.modes, agent: session.agent.assistant, choose: choose)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                }
            }
            .modifier(PictureDrop(active: focused && (full || state == .inbox), take: take))
            .task(id: wantsFiles) {
                guard wantsFiles else { return }
                files = await HostedField.files(in: session.cwd)
            }
            .onChange(of: text) { menuIndex = 0 }
        } else if goingOn || resumable {
            closed
        } else if let elsewhereNote {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                Text(verbatim: elsewhereNote).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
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
                TextField("Написать в сессию", text: typed, axis: .vertical)
                        .focused($focused)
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
        if menuRows.indices.contains(menuIndex) { return pick(menuRows[menuIndex]) }
        guard !message.isEmpty || !pictures.isEmpty, !sending, state != .none, state != .inbox || feed.loaded else { return }
        if full { return say(message) }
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

    // MARK: The full field

    /// The pictures are read and made to fit away from the window.
    private func say(_ message: String) {
        let chosen = pictures
        sending = true
        Task {
            defer { sending = false }
            let ready = await Task.detached(priority: .userInitiated) { chosen.compactMap { $0.ready() } }.value
            guard ready.count == chosen.count else {
                problem = String(localized: "Одну из картинок не прочитать: уберите её или добавьте другую.")
                return
            }
            guard hosted.say(session.id, HostedQueued(text: message, pictures: ready)) else {
                problem = String(localized: "Не отправлено: сессия закрылась раньше.")
                return
            }
            problem = nil
            if text.trimmingCharacters(in: .whitespacesAndNewlines) == message { text = "" }
            pictures.removeAll { picture in chosen.contains { $0.id == picture.id } }
        }
    }

    private func takeBack(_ message: HostedQueued) {
        guard let back = hosted.unqueue(message.id, in: session.id) else { return }
        // What is being written stays, after it.
        text = [back.text, text].filter { !$0.isEmpty }.joined(separator: "\n")
        pictures = back.pictures + pictures
        focused = true
    }

    private func choose(_ choice: HostedSessions.FieldChoice) {
        guard case .link(let pairing) = target.source else {
            hosted.choose(choice, in: session.id)
            return
        }
        Task {
            problem = await links.choose(choice, session: session.id, on: pairing)
            // The agent there says what came of it a moment later.
            try? await Task.sleep(for: .milliseconds(600))
            linked = await links.field(session.id, on: pairing) ?? linked
        }
    }

    /// The linked session whose field is asked for: nil when it has none.
    private var linkedField: String? {
        guard case .link(let pairing) = target.source, links.sessionRow(session.id, on: pairing)?.field == true else { return nil }
        return "\(pairing)|\(session.id)"
    }

    private func readLinked() async {
        linked = nil
        guard case .link(let pairing) = target.source, linkedField != nil else { return }
        while !Task.isCancelled {
            if let read = await links.field(session.id, on: pairing), !Task.isCancelled { linked = read }
            try? await Task.sleep(for: .seconds(linked == nil ? 3 : 20))
        }
    }

    private var wantsFiles: Bool {
        guard full, files == nil, case .file? = HostedField.typing(text) else { return false }
        return true
    }

    private var menuRows: [ComposerMenu.Row] {
        guard let field, focused, menuClosed != text, let typing = HostedField.typing(text, sign: field.field.sign) else { return [] }
        switch typing {
        case .command(let query):
            return HostedField.commands(field.field.commands, for: query).map {
                ComposerMenu.Row(id: $0.id, title: field.field.sign + $0.id, about: [$0.hint, $0.about].filter { !$0.isEmpty }.joined(separator: " · "))
            }
        case .file(let query):
            return HostedField.files(files ?? [], for: query).map { ComposerMenu.Row(id: $0, title: $0, about: "") }
        }
    }

    private func pick(_ row: ComposerMenu.Row) {
        if case .command? = HostedField.typing(text, sign: field?.field.sign ?? "/") { text = row.title + " " } else { text = HostedField.finished(text, file: row.id) }
        focused = true
    }

    /// ↑ ↓ ⇥ Esc are the menu's while it shows; ⇧↩ is a new line.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .return, press.modifiers.contains(.shift) {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
            return .handled
        }
        let rows = menuRows
        guard !rows.isEmpty else { return .ignored }
        switch press.key {
        case .downArrow: menuIndex = (menuIndex + 1) % rows.count
        case .upArrow: menuIndex = (menuIndex + rows.count - 1) % rows.count
        case .tab: pick(rows[min(menuIndex, rows.count - 1)])
        case .escape: menuClosed = text
        default: return .ignored
        }
        return .handled
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: session.cwd, isDirectory: true)
        guard panel.runModal() == .OK else { return }
        take(panel.urls, nil)
    }

    /// Dropped, pasted or chosen: a picture goes with the message, any other file by its path in the text.
    private func take(_ urls: [URL], _ data: Data?) {
        guard full else {
            problem = String(localized: "Картинку или файл можно добавить там, где сессия открыта.")
            return
        }
        var new = urls.filter(HostedPicture.isPicture).map { HostedPicture(source: .file($0), name: $0.lastPathComponent) }
        if let data { new.append(HostedPicture(source: .data(data), name: String(localized: "Из буфера"))) }
        problem = pictures.count + new.count > HostedPicture.limit
            ? String(localized: "С одним сообщением уходит не больше \(HostedPicture.limit) картинок.") : nil
        pictures = Array((pictures + new).prefix(HostedPicture.limit))
        let mentions = urls.filter { !HostedPicture.isPicture($0) }.map { HostedField.mention($0, folder: session.cwd) }
        guard !mentions.isEmpty else { return }
        text = ([text.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty } + mentions).joined(separator: " ") + " "
    }

    private func waitFor(_ message: String, after: Int) {
        // What was typed while it went stays.
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == message { text = "" }
        pending.sent(message, after: after)
        pending.update(feed.entries)
    }

    private var isLinked: Bool { if case .link = target.source { true } else { false } }

    /// An answer given elsewhere can be ended after its step: whether that is asked already; nil — it can't be.
    private var stopsAfterStep: Bool? {
        switch target.source {
        case .file:
            guard !hosted.isHosted(session.id), let item = sessions.items.first(where: { $0.id == session.id }),
                  SessionStore.stopsAfterStep(item) else { return nil }
            return sessions.stopping.contains(session.id)
        case .link(let pairing):
            guard let row = links.sessionRow(session.id, on: pairing), row.stopsAfterStep || row.stopping else { return nil }
            return row.stopping
        }
    }

    private func stopAfterStep() {
        guard case .file = target.source else { return stop() }
        if sessions.stopping.contains(session.id) { sessions.goOnAfterStep(session.id) } else { sessions.stopAfterStep(session.id) }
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
