import Foundation

/// One thing that was done through AI Hub Bar, as «Журнал» in the main window shows it (Oleh, 2026-12-02: «вести логи
/// всего в программе, чтобы человек мог проследить что и когда было», with links between the records «как Mind Map»).
/// The text log (`AppLog`) stays what it was — English lines for looking for a fault; this is the person's own record.
nonisolated struct JournalEvent: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case taskStarted, taskFinished, taskStopAsked, taskQueued, batchStarted
        case sessionStarted, sessionEnded
        case agentAsked, agentDecided
        case permissionAsked, permissionAnswered
        case phonePaired, phoneUnpaired
        case computerLinked, computerUnlinked, hostKeyTrusted
        case hooksChanged, settingsImported, keyChanged
        /// One question to the companion and its answer, with «Хранить разговоры» on (SPEC-companion §5.2): the
        /// question in `title`, the answer in `detail`, keys taken out; one conversation shares a `talk:` key.
        case companionTalk
        /// Anything else done through the app that has no kind of its own yet: its line of the text log, in English
        /// (Oleh, 2026-12-02: the journal writes in any case, a plain entry where there are no words for it yet).
        case other
    }

    /// Who did it.
    struct Origin: Codable, Equatable, Sendable {
        enum Place: String, Codable, Sendable {
            /// The person at this Mac: the panel, a window, a notification, a hot key.
            case mac
            /// An agent through MCP.
            case agent
            case phone, telegram
            /// AI Hub Bar by itself: a queue, a time limit, the limit guard.
            case app
        }

        var place: Place
        /// The phone's name.
        var name: String?

        static let mac = Origin(place: .mac)
        static let agent = Origin(place: .agent)
        static let telegram = Origin(place: .telegram)
        static let app = Origin(place: .app)
        static func phone(_ name: String) -> Origin { Origin(place: .phone, name: ActionJournal.line(name, limit: 64)) }
    }

    /// How it ended, for the kinds that end one way or another.
    enum Result: String, Codable, Sendable {
        case allowed, denied
        /// A question with options answered by choosing.
        case answered
        case succeeded, failed, stopped, timedOut
        /// The cancel window passed with nobody pressing «Отменить».
        case notCancelled
        case on, off
    }

    var id: String
    var at: Date
    var kind: Kind
    var origin: Origin
    /// What ties records into one story: `s:<session or run id>`, `agent:<id>`, `ask:<request id>`, `queue:<id>`,
    /// `batch:<id>`. Records that share a
    /// key, directly or through others, are one thread.
    var keys: [String]
    var project: String?
    /// Another computer's name; nil on this Mac.
    var computer: String?
    /// The task's title, the tool asked for, the phone's or the file's name.
    var title: String?
    /// One more line: the command a permission was for, a pull request, why it failed.
    var detail: String?
    var result: Result?

    /// A decision about the record before it rather than a step of its own: the thread draws it beside that step.
    var isDecision: Bool { kind == .agentDecided || kind == .permissionAnswered }
}

/// The journal's file: one JSON line per record, appended by the app and by its MCP server (another process).
nonisolated enum ActionJournal {
    static let directory = SessionFiles.supportDirectory.appending(path: "journal", directoryHint: .isDirectory)
    static let fileName = "journal.jsonl"
    static let olderName = "journal.1.jsonl"
    /// Past this the file becomes the older one, and the older one before it is gone: about 20 000 records in all.
    static let maxFileSize = 2_000_000

    /// Who the work under way is done for; the place that takes a phone's or Telegram's command sets it.
    @TaskLocal static var origin: JournalEvent.Origin = .mac
    /// Keys of the story the work under way belongs to, added to every record made inside.
    @TaskLocal static var thread: [String] = []

    /// The unit tests and the demo copy write nothing to the person's journal.
    static var isOff: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || DemoMode.isActive }

    static func sessionKey(_ id: String) -> String { "s:\(id)" }
    static func agentKey(_ id: String) -> String { "agent:\(id)" }
    static func askKey(_ id: String) -> String { "ask:\(id)" }
    static func queueKey(_ id: String) -> String { "queue:\(id)" }
    static func batchKey(_ id: String) -> String { "batch:\(id)" }
    static func talkKey(_ id: String) -> String { "talk:\(id)" }

    /// The session an MCP server was started by: the agent is its parent process; else the one working in its folder.
    static func agentSession(parent: Int32 = getppid(), folder: String = FileManager.default.currentDirectoryPath,
                             among sessions: [Session]) -> Session? {
        let open = sessions.filter { $0.state != .ended }
        return open.first { $0.claudePID == parent && parent > 1 }
            ?? open.filter { $0.cwd == folder || $0.projectPath == folder }.max { $0.updatedAt < $1.updatedAt }
    }

    /// One line, no invisible or direction-changing characters, cut with a mark.
    static func line(_ text: String, limit: Int = 160) -> String {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control || $0 == "\n"
        }))
        let line = visible.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? String(line.prefix(limit)) + " […]" : line
    }

    @discardableResult
    static func record(_ kind: JournalEvent.Kind, keys: [String] = [], project: String? = nil, computer: String? = nil,
                       title: String? = nil, detail: String? = nil, result: JournalEvent.Result? = nil,
                       origin: JournalEvent.Origin? = nil, titleLimit: Int = 120, detailLimit: Int = 160,
                       in directory: URL? = nil, now: Date = .now) -> JournalEvent {
        func short(_ text: String?, _ limit: Int) -> String? {
            text.map { line($0, limit: limit) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        var all: [String] = []
        for key in keys + thread where !all.contains(key) { all.append(key) }
        let event = JournalEvent(id: UUID().uuidString.lowercased(), at: now, kind: kind, origin: origin ?? self.origin, keys: all,
                                 project: short(project, 80), computer: short(computer, 80), title: short(title, titleLimit),
                                 detail: short(detail, detailLimit), result: result)
        if directory == nil, isOff { return event }
        append(event, in: directory ?? self.directory)
        return event
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func append(_ event: JournalEvent, in directory: URL) {
        guard var data = try? encoder().encode(event) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appending(path: fileName)
        if let size = try? fm.attributesOfItem(atPath: file.path)[.size] as? Int, size > maxFileSize {
            let older = directory.appending(path: olderName)
            try? fm.removeItem(at: older)
            try? fm.moveItem(at: file, to: older)
        }
        // One `write` on a descriptor opened for appending: two processes never tear each other's lines.
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else {
            AppLog.error("Journal: \(String(cString: strerror(errno)))")
            return
        }
        defer { close(descriptor) }
        data.withUnsafeBytes { _ = write(descriptor, $0.baseAddress, $0.count) }
    }

    /// When the journal last changed, to read it again only then.
    static func stamp(in directory: URL = directory) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: directory.appending(path: fileName).path)[.modificationDate]) as? Date
    }

    /// Every record kept, oldest first. A line this version can't read (a newer version's kind, a torn line) is skipped;
    /// a request seen again after a restart counts once.
    static func load(in directory: URL = directory) -> [JournalEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var events: [JournalEvent] = []
        var once: Set<String> = []
        var tasks: Set<String> = []
        for name in [olderName, fileName] {
            guard let data = try? Data(contentsOf: directory.appending(path: name)) else { continue }
            for line in data.split(separator: 0x0A) {
                guard let event = try? decoder.decode(JournalEvent.self, from: line) else { continue }
                let prefix: String? = switch event.kind {
                case .permissionAsked: "ask:"
                case .sessionStarted, .sessionEnded: "s:"
                default: nil
                }
                if let prefix, let key = event.keys.first(where: { $0.hasPrefix(prefix) }),
                   !once.insert(event.kind.rawValue + key).inserted { continue }
                if event.kind == .taskStarted || event.kind == .taskFinished { tasks.formUnion(event.keys.filter { $0.hasPrefix("s:") }) }
                events.append(event)
            }
        }
        // A background task's session is the task itself: its start and end are told once, as the task's.
        return events.filter { !(($0.kind == .sessionStarted || $0.kind == .sessionEnded) && !tasks.isDisjoint(with: $0.keys)) }
            .sorted { $0.at < $1.at }
    }

    static func result(_ state: BackgroundRun.State) -> JournalEvent.Result? {
        switch state {
        case .running: nil
        case .succeeded: .succeeded
        case .failed: .failed
        case .stopped: .stopped
        case .timedOut: .timedOut
        }
    }

    static func result(_ state: RemoteSnapshot.Run.State) -> JournalEvent.Result? {
        switch state {
        case .running: nil
        case .succeeded: .succeeded
        case .failed: .failed
        case .stopped: .stopped
        }
    }

    static func clear(in directory: URL = directory) {
        for name in [fileName, olderName] { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
    }

    /// The story a record is part of: every record tied to it by a shared key, directly or through others, oldest
    /// first. A record with no keys is its own story.
    static func thread(of event: JournalEvent, in events: [JournalEvent]) -> [JournalEvent] {
        var keys = Set(event.keys)
        guard !keys.isEmpty else { return [event] }
        var taken: Set<String> = [event.id]
        var grew = true
        while grew {
            grew = false
            for other in events where !taken.contains(other.id) && !keys.isDisjoint(with: other.keys) {
                taken.insert(other.id)
                keys.formUnion(other.keys)
                grew = true
            }
        }
        return events.filter { taken.contains($0.id) }
    }

    /// A thread as it is drawn: each step with the decisions made about it.
    struct Step: Equatable, Identifiable, Sendable {
        var event: JournalEvent
        var decisions: [JournalEvent]
        var id: String { event.id }
    }

    /// A decision goes beside the step it is about — the nearest earlier step that shares a key with it — or, with no
    /// such step kept (the file was cut there), stands as a step itself.
    static func steps(_ thread: [JournalEvent]) -> [Step] {
        var steps: [Step] = []
        for event in thread {
            if event.isDecision, let index = steps.lastIndex(where: { !Set($0.event.keys).isDisjoint(with: event.keys) }) {
                steps[index].decisions.append(event)
            } else {
                steps.append(Step(event: event, decisions: []))
            }
        }
        return steps
    }
}
