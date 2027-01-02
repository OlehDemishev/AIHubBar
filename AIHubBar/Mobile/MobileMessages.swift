import Foundation

// Messages (protocol README «Messages»): the envelope, the bodies the hub receives, the freshness of commands, and the
// few messages the hub writes at pairing.

extension Mobile {
    enum MessageType: String, Sendable, CaseIterable {
        case pairAccept = "pair.accept"
        case pairReject = "pair.reject"
        case hello, sync, state, patch, reply
        case approvalAnswer = "approval.answer"
        case taskStart = "task.start"
        case sessionContinue = "session.continue"
        case runStop = "run.stop"
        case runStopAll = "run.stop_all"
        case runFetchBranch = "run.fetch_branch"
        case runLog = "run.log"
        /// A session's conversation, a page at a time (README «Reading and working in a session»).
        case sessionLog = "session.log"
        case sessionSend = "session.send"
        case sessionInterrupt = "session.interrupt"
        /// What the full field of a session the hub runs offers, and a change of it (SPEC-session-window stage 5).
        case sessionField = "session.field"
        case sessionSet = "session.set"
        /// Its task list, its subagents and background commands, and stopping one (stage 6).
        case sessionWork = "session.work"
        case sessionStopWork = "session.stop_work"
        case sessionStart = "session.start"
        /// A closed session goes on, live, with a message (SPEC-session-window stage 2).
        case sessionResume = "session.resume"
        /// Managing a session (README «Managing a session»).
        case sessionRename = "session.rename"
        case sessionEnd = "session.end"
        case sessionHide = "session.hide"
        case sessionPin = "session.pin"
        case sessionRestore = "session.restore"
        case sessionDelete = "session.delete"
        case sessionsArchived = "sessions.archived"
        /// The files of a session (README «Files of a session»).
        case sessionDiff = "session.diff"
        case filesList = "files.list"
        case filesRead = "files.read"
        case filesWrite = "files.write"
        case economicsGet = "economics.get"
        case economics
        /// What this Mac keeps about one AI service: its limits' readings, its notes, tokens per project (README «A service's
        /// history»).
        case limitsHistory = "limits.history"
        /// «Журнал»: a page of the computer's journal, newest first (README «Журнал»).
        case journalGet = "journal.get"
        case journal
        /// Lumen on the phone (README «The companion»): a question answered in pieces, and its OpenAI voice.
        case companionAsk = "companion.ask"
        case companionAnswer = "companion.answer"
        case companionSpeech = "companion.speech"
        case companionAudio = "companion.audio"
        case pushPrefs = "push.prefs"
        case unpair
        /// Hub → phone, only sealed inside a push (README «Push»), never on a socket.
        case push
        /// A computer's own code, offered right after a pairing that asked for the reverse one («Both ways in one step»).
        case linkOffer = "link.offer"

        /// What changes something on a computer: refused when its `at` is far from now (README «Commands»).
        var isCommand: Bool {
            switch self {
            case .approvalAnswer, .taskStart, .sessionContinue, .runStop, .runStopAll, .runFetchBranch, .pushPrefs, .unpair, .linkOffer,
                 .sessionSend, .sessionInterrupt, .sessionSet, .sessionStopWork, .sessionStart, .sessionResume, .sessionRename, .sessionEnd, .sessionHide,
                 .sessionPin, .sessionRestore, .sessionDelete, .filesWrite: true
            default: false
            }
        }
    }

    static let commandMaxAge: Int64 = 300
    static let commandMaxAhead: Int64 = 60

    struct Message: Sendable, Equatable {
        let t: MessageType
        let id: String
        let re: String?
        let at: Int64
        let b: [String: JSON]
    }

    enum Envelope: Sendable, Equatable {
        case known(Message)
        /// A `t` this side does not know: answered `reply {ok: false, error: {code: "unknown"}}` (`unknownReply`).
        case unknown(t: String, id: String)
    }

    /// The envelope of an opened frame (`shape`, `version`); the body is `hubCommand`'s.
    static func parseMessage(_ bytes: [UInt8]) throws(Refusal) -> Envelope {
        guard let value = try parseJSON(bytes).object, Set(value.keys) == ["v", "t", "id", "re", "at", "b"] else {
            throw .shape
        }
        guard case .number(1) = value["v"] else { throw .version }
        guard let id = value["id"]?.string, isLowerHex(id, count: 32) else { throw .shape }
        let re: String?
        switch value["re"] {
        case .null?: re = nil
        case .string(let text)? where isLowerHex(text, count: 32): re = text
        default: throw .shape
        }
        guard let at = value["at"]?.safeInteger, at >= 0, let b = value["b"]?.object,
              let t = value["t"]?.string, isMessageType(t) else { throw .shape }
        guard let type = MessageType(rawValue: t) else { return .unknown(t: t, id: id) }
        return .known(Message(t: type, id: id, re: re, at: at, b: b))
    }

    /// `[a-z][a-z._]{0,31}`
    private static func isMessageType(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        func letter(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
        return (1...32).contains(bytes.count) && letter(bytes[0])
            && bytes.allSatisfy { letter($0) || $0 == 0x2E || $0 == 0x5F }
    }

    /// Refuses (`expired`) a command older than 5 minutes or more than a minute ahead of `now` (seconds).
    static func checkCommandTime(_ message: Message, now: Int64) throws(Refusal) {
        guard message.t.isCommand else { return }
        if now - message.at > commandMaxAge || message.at - now > commandMaxAhead { throw .expired }
    }

    // MARK: What the hub receives

    enum Agent: String, Sendable {
        case claude, codex, copilot, gemini, cursor, other
    }

    struct Hello: Sendable, Equatable {
        let device: String
        let name: String
        let role: String
        let platform: String
        let app: String
        let protocols: [Int64]
        let computer: String?
        let locale: String?
    }

    struct TaskStart: Sendable, Equatable {
        let computer: String
        let project: String
        let agent: Agent
        let text: String
        let whenLimit: String?
        let worktree: String?
    }

    /// `session.continue`: one of the hub's sessions goes on with a new instruction, in the background.
    struct SessionContinue: Sendable, Equatable {
        let session: String
        let text: String
        let whenLimit: String?
        /// `ask` (the default) or `fork`: an open session is never typed into, a copy of it goes on.
        let ifOpen: String?
    }

    /// `session.start`: a session the hub runs itself, with its first message.
    struct SessionStart: Sendable, Equatable {
        let computer: String
        let project: String
        /// Claude Code, Codex or (only here) `antigravity`.
        let agent: AgentKind
        let text: String
        let whenLimit: String?
        let worktree: String?
    }

    /// `session.resume`: one of the hub's closed sessions goes on as a session it runs, with a message.
    struct SessionResume: Sendable, Equatable {
        let session: String
        let text: String
        let whenLimit: String?
    }

    struct Quiet: Codable, Sendable, Equatable {
        let from: Int64
        let to: Int64
    }

    /// A message from the phone, its body checked against `schema/messages.schema.json` (unknown body fields are
    /// ignored).
    enum HubCommand: Sendable, Equatable {
        case hello(Hello)
        case sync(rev: Int64?)
        /// `answers`: one text per question of a request with `questions` (README «A question with options»).
        /// `plan`: the client showed the plan it approves; `message`: what to change in a plan it returns.
        case approvalAnswer(id: String, allow: Bool, answers: [String]? = nil, plan: Bool = false, message: String? = nil)
        case taskStart(TaskStart)
        case sessionContinue(SessionContinue)
        case runStop(id: String)
        case runStopAll
        case runFetchBranch(id: String)
        case runLog(id: String, after: Int64?)
        /// The page older than line `before`, newer than line `after`, or with neither the newest.
        case sessionLog(session: String, before: Int64?, after: Int64?)
        case sessionSend(session: String, text: String)
        case sessionInterrupt(session: String)
        case sessionField(session: String)
        case sessionSet(session: String, HostedSessions.FieldChoice)
        case sessionWork(session: String)
        case sessionStopWork(session: String, id: String)
        case sessionStart(SessionStart)
        case sessionResume(SessionResume)
        /// An empty title takes the person's title away.
        case sessionRename(session: String, title: String)
        case sessionEnd(session: String)
        case sessionHide(session: String)
        case sessionPin(session: String, pinned: Bool)
        case sessionRestore(session: String)
        /// The conversation to this Mac's Trash; an ended session only.
        case sessionDelete(session: String)
        case sessionsArchived
        /// The changed files (no path) or one file's diff.
        case sessionDiff(session: String, path: String?)
        /// A folder of the session's (`""` its own) from the entry after `after`.
        case filesList(session: String, path: String, after: String?)
        case filesRead(session: String, path: String, offset: Int64)
        case filesWrite(FilesWrite)
        case economicsGet(size: String)
        case limitsHistory(service: String)
        /// Records older than `before` (the newest when nil), of one of «Всё», «Задачи», «Доступ», «Прочее».
        case journalGet(before: String?, filter: String)
        /// A question for the companion, answered by several `companion.answer`.
        case companionAsk(CompanionAsk)
        /// One piece of an answer to be said by the Mac's OpenAI voice, answered by several `companion.audio`.
        case companionSpeech(text: String)
        case pushPrefs(events: [String: Bool], quiet: Quiet?)
        case unpair
        case linkOffer(code: String)
        /// Only the hub sends these; a phone that sends one is ignored.
        case notForHub(MessageType)
    }

    /// The body of a message the hub received: `shape` when it does not match its type's schema.
    static func hubCommand(_ message: Message) throws(Refusal) -> HubCommand {
        let b = Body(message.b)
        switch message.t {
        case .hello:
            guard let role = b.string("role"), ["hub", "phone"].contains(role),
                  let platform = b.string("platform"), ["macos", "ios", "android", "windows", "linux"].contains(platform),
                  let protocols = b.value("protocols")?.array, (1...8).contains(protocols.count) else { throw .shape }
            var versions = [Int64]()
            for item in protocols {
                guard let version = item.safeInteger, version >= 1 else { throw .shape }
                versions.append(version)
            }
            _ = try b.optionalBool("pro")
            _ = try b.optionalBool("main_capable")
            return .hello(Hello(
                device: try b.required("device") { isLowerHex($0, count: 16) },
                name: try b.required("name", textFits),
                role: role, platform: platform,
                app: try b.required("app") { (1...32).contains($0.unicodeScalars.count) },
                protocols: versions,
                computer: try b.optional("computer", isID),
                locale: try b.optional("locale") { $0.unicodeScalars.count <= 35 }))
        case .sync:
            switch b.value("rev") {
            case .null?: return .sync(rev: nil)
            case let rev? where (rev.safeInteger ?? -1) >= 0: return .sync(rev: rev.safeInteger)
            default: throw .shape
            }
        case .approvalAnswer:
            let id = try b.required("id") { ascii($0, 1...64) { isAlphanumeric($0) || $0 == 0x2D } }
            guard let allow = b.value("allow")?.bool else { throw .shape }
            var answers: [String]?
            if let value = b.value("answers") {
                guard let list = value.array, ApprovalQuestion.questionsRange.contains(list.count) else { throw .shape }
                answers = try list.map { item throws(Refusal) -> String in
                    guard let text = item.string, (1...ApprovalQuestion.answerLimit).contains(text.unicodeScalars.count) else { throw .shape }
                    return text
                }
            }
            let plan: Bool
            switch b.value("plan") {
            case nil: plan = false
            case let value?:
                guard let said = value.bool else { throw .shape }
                plan = said
            }
            return .approvalAnswer(id: id, allow: allow, answers: answers, plan: plan,
                                   message: try b.optional("message") { (1...ApprovalDecision.returnLimit).contains($0.unicodeScalars.count) })
        case .taskStart:
            guard let agent = b.string("agent").flatMap(Agent.init(rawValue:)) else { throw .shape }
            return .taskStart(TaskStart(
                computer: try b.required("computer", isID),
                project: try b.required("project", isID),
                agent: agent,
                text: try b.required("text") { (1...4000).contains($0.unicodeScalars.count) },
                whenLimit: try b.optional("when_limit") { ["ask", "force", "after_reset"].contains($0) },
                worktree: try b.optional("worktree") { ["auto", "yes"].contains($0) }))
        case .sessionContinue:
            return .sessionContinue(SessionContinue(
                session: try b.required("session", isID),
                text: try b.required("text") { (1...4000).contains($0.unicodeScalars.count) },
                whenLimit: try b.optional("when_limit") { ["ask", "force", "after_reset"].contains($0) },
                ifOpen: try b.optional("if_open") { ["ask", "fork"].contains($0) }))
        case .linkOffer:
            return .linkOffer(code: try b.required("code") { $0.unicodeScalars.count <= 2048 && $0.hasPrefix("aihubbar://pair?") })
        case .runStop:
            return .runStop(id: try b.required("id", isID))
        case .runStopAll:
            return .runStopAll
        case .runFetchBranch:
            return .runFetchBranch(id: try b.required("id", isID))
        case .runLog:
            let id = try b.required("id", isID)
            var after: Int64?
            if let value = b.value("after") {
                guard let number = value.safeInteger, number >= 0 else { throw .shape }
                after = number
            }
            if let lines = b.value("lines") {
                guard let items = lines.array, items.count <= 200 else { throw .shape }
                for item in items {
                    let line = Body(item.object ?? [:])
                    guard item.object != nil, let kind = line.string("kind"),
                          ["text", "tool", "result", "error"].contains(kind),
                          let text = line.string("text"), text.unicodeScalars.count <= 400 else { throw .shape }
                }
            }
            _ = try b.optionalBool("more")
            return .runLog(id: id, after: after)
        case .sessionLog:
            let session = try b.required("session", isID)
            let before = try b.optionalCount("before")
            let after = try b.optionalCount("after")
            // The hub's answer carries the page: read here only to refuse a malformed one.
            if let lines = b.value("lines") {
                guard let items = lines.array, items.count <= 500 else { throw .shape }
                for item in items {
                    guard let fields = item.object else { throw .shape }
                    let line = Body(fields)
                    guard (line.value("n")?.safeInteger ?? -1) >= 0,
                          let kind = line.string("kind"), ["user", "assistant", "tool", "result", "error", "note"].contains(kind),
                          let text = line.string("text"), text.unicodeScalars.count <= 8000 else { throw .shape }
                    switch line.value("at") {
                    case nil, .null?: break
                    case let at? where (at.safeInteger ?? -1) >= 0: break
                    default: throw .shape
                    }
                    switch line.value("tool") {
                    case nil, .null?: break
                    case .string(let tool)? where tool.unicodeScalars.count <= 64: break
                    default: throw .shape
                    }
                    _ = try line.optionalBool("cont")
                    _ = try line.optional("name") { (1...64).contains($0.unicodeScalars.count) }
                    _ = try line.optionalCount("of")
                    if let diffs = line.value("diff") {
                        guard let diffs = diffs.array, diffs.count <= 5 else { throw .shape }
                        for item in diffs {
                            guard let fields = item.object else { throw .shape }
                            let diff = Body(fields)
                            _ = try diff.required("path") { (1...1024).contains($0.unicodeScalars.count) }
                            guard try diff.optionalCount("added") != nil, try diff.optionalCount("removed") != nil else { throw .shape }
                            _ = try diff.optional("text") { $0.unicodeScalars.count <= 4000 }
                            _ = try diff.optionalBool("cut")
                        }
                    }
                }
            }
            _ = try b.optionalBool("more")
            _ = try b.optionalCount("rev")
            return .sessionLog(session: session, before: before, after: after)
        case .sessionSend:
            return .sessionSend(session: try b.required("session", isID),
                                text: try b.required("text") { (1...16000).contains($0.unicodeScalars.count) })
        case .sessionInterrupt:
            return .sessionInterrupt(session: try b.required("session", isID))
        case .sessionField:
            // The hub's answer comes under the same name: read here only to refuse a malformed one.
            for (key, name) in [("models", "id"), ("commands", "name"), ("mode_names", "id")] {
                guard let value = b.value(key) else { continue }
                guard let items = value.array, items.allSatisfy({ item in
                    !(item.object?[name]?.string ?? "").isEmpty && (key != "models" || item.object?["efforts"]?.array != nil)
                        && (item.object?["sign"].map { ["/", "$"].contains($0.string) } ?? true)
                }) else { throw .shape }
            }
            return .sessionField(session: try b.required("session", isID))
        case .sessionWork:
            // The answer comes under the same name here too.
            for (key, limit) in [("todos", 50), ("work", 20)] {
                guard let value = b.value(key) else { continue }
                guard let items = value.array, items.count <= limit else { throw .shape }
                for item in items {
                    guard let fields = item.object else { throw .shape }
                    let item = Body(fields)
                    if key == "todos" {
                        _ = try item.required("text") { (1...200).contains($0.unicodeScalars.count) }
                        _ = try item.required("state") { SessionTodo.Status(rawValue: $0) != nil }
                    } else {
                        _ = try item.required("id") { (1...64).contains($0.unicodeScalars.count) }
                        _ = try item.required("kind") { SessionWork.Item.Kind(rawValue: $0) != nil }
                        _ = try item.required("title") { $0.unicodeScalars.count <= 200 }
                        _ = try item.optionalCount("since")
                        _ = try item.optionalBool("stoppable")
                    }
                }
            }
            return .sessionWork(session: try b.required("session", isID))
        case .sessionStopWork:
            return .sessionStopWork(session: try b.required("session", isID), id: try b.required("id") { (1...64).contains($0.unicodeScalars.count) })
        case .sessionSet:
            let word = { (text: String) in (1...64).contains(text.unicodeScalars.count) }
            let choices: [HostedSessions.FieldChoice] = [
                try b.optional("model", word).map { .model($0) }, try b.optional("effort", word).map { .effort($0) },
                try b.optional("mode", word).map { .mode($0) },
            ].compactMap { $0 }
            guard choices.count == 1 else { throw .shape }
            return .sessionSet(session: try b.required("session", isID), choices[0])
        case .sessionStart:
            guard let agent = b.string("agent").flatMap(AgentKind.init(rawValue:)) else { throw .shape }
            return .sessionStart(SessionStart(
                computer: try b.required("computer", isID),
                project: try b.required("project", isID),
                agent: agent,
                text: try b.required("text") { (1...16000).contains($0.unicodeScalars.count) },
                whenLimit: try b.optional("when_limit") { ["ask", "force", "after_reset"].contains($0) },
                worktree: try b.optional("worktree") { ["auto", "yes"].contains($0) }))
        case .sessionResume:
            return .sessionResume(SessionResume(
                session: try b.required("session", isID),
                text: try b.required("text") { (1...16000).contains($0.unicodeScalars.count) },
                whenLimit: try b.optional("when_limit") { ["ask", "force"].contains($0) }))
        case .sessionRename:
            return .sessionRename(session: try b.required("session", isID),
                                  title: try b.required("title") { $0.unicodeScalars.count <= SessionMarks.titleLimit })
        case .sessionEnd:
            return .sessionEnd(session: try b.required("session", isID))
        case .sessionHide:
            return .sessionHide(session: try b.required("session", isID))
        case .sessionPin:
            guard let pinned = b.value("pinned")?.bool else { throw .shape }
            return .sessionPin(session: try b.required("session", isID), pinned: pinned)
        case .sessionRestore:
            return .sessionRestore(session: try b.required("session", isID))
        case .sessionDelete:
            return .sessionDelete(session: try b.required("session", isID))
        case .sessionsArchived:
            return .sessionsArchived
        case .sessionDiff:
            let session = try b.required("session", isID)
            let path = try b.optional("path", isPath)
            // The hub's answer: read here only to refuse a malformed one.
            if let files = b.value("files") {
                guard let items = files.array, items.count <= 500 else { throw .shape }
                for item in items {
                    let file = Body(item.object ?? [:])
                    guard item.object != nil, let filePath = file.string("path"), isPath(filePath),
                          let status = file.string("status"), ["added", "modified", "deleted", "renamed"].contains(status) else { throw .shape }
                    _ = try file.optionalCount("added")
                    _ = try file.optionalCount("removed")
                    _ = try file.optionalBool("binary")
                }
            }
            _ = try b.optional("diff") { $0.unicodeScalars.count <= Mobile.filePageText }
            _ = try b.optionalBool("cut")
            _ = try b.optionalBool("more")
            return .sessionDiff(session: session, path: path)
        case .filesList:
            let session = try b.required("session", isID)
            let path = try b.required("path", isPath)
            let after = try b.optional("after") { (1...255).contains($0.unicodeScalars.count) }
            if let entries = b.value("entries") {
                guard let items = entries.array, items.count <= 1000 else { throw .shape }
                for item in items {
                    let entry = Body(item.object ?? [:])
                    guard item.object != nil, let name = entry.string("name"), (1...255).contains(name.unicodeScalars.count),
                          let kind = entry.string("kind"), ["file", "dir", "link"].contains(kind) else { throw .shape }
                    _ = try entry.optionalCount("size")
                    _ = try entry.optionalCount("modified")
                }
            }
            _ = try b.optionalBool("more")
            return .filesList(session: session, path: path, after: after)
        case .filesRead:
            let session = try b.required("session", isID)
            let path = try b.required("path") { !$0.isEmpty && isPath($0) }
            let offset = try b.optionalCount("offset") ?? 0
            _ = try b.optionalCount("size")
            _ = try b.optional("version") { isLowerHex($0, count: 64) }
            _ = try b.optional("text") { $0.unicodeScalars.count <= Mobile.filePageText }
            _ = try b.optionalBool("binary")
            _ = try b.optionalBool("more")
            _ = try b.optionalBool("editable")
            return .filesRead(session: session, path: path, offset: offset)
        case .filesWrite:
            let session = try b.required("session", isID)
            let path = try b.required("path") { !$0.isEmpty && isPath($0) }
            let version: String?
            switch b.value("version") {
            case .null?: version = nil
            case .string(let text)? where isLowerHex(text, count: 64): version = text
            default: throw .shape
            }
            var edits: [FilesWrite.Edit] = []
            // The answer (the new version) carries no edits.
            if let list = b.value("edits") {
                guard let items = list.array, (1...100).contains(items.count) else { throw .shape }
                for item in items {
                    let edit = Body(item.object ?? [:])
                    guard item.object != nil, let from = edit.value("from")?.safeInteger, from >= 0,
                          let to = edit.value("to")?.safeInteger, to >= 0,
                          let text = edit.string("text"), text.unicodeScalars.count <= Mobile.filePageText else { throw .shape }
                    edits.append(FilesWrite.Edit(from: Int(from), to: Int(to), text: text))
                }
            }
            return .filesWrite(FilesWrite(session: session, path: path, version: version, edits: edits))
        case .economicsGet:
            return .economicsGet(size: try b.required("size") { ["question", "task", "feature"].contains($0) })
        case .limitsHistory:
            return .limitsHistory(service: try b.required("service") { (1...64).contains($0.unicodeScalars.count) })
        case .journalGet:
            return .journalGet(before: try b.optional("before", isID),
                               filter: try b.optional("filter") { ["all", "tasks", "access", "other"].contains($0) } ?? "all")
        case .companionAsk:
            let text = try b.required("text") { (1...CompanionAsk.longest).contains($0.unicodeScalars.count) }
            var history: [CompanionAsk.Exchange] = []
            if let value = b.value("history") {
                guard let list = value.array, list.count <= CompanionAsk.historyLimit else { throw .shape }
                history = try list.map { item throws(Refusal) -> CompanionAsk.Exchange in
                    let exchange = Body(item.object ?? [:])
                    guard item.object != nil,
                          let q = exchange.string("q"), q.unicodeScalars.count <= CompanionAsk.historyQuestion,
                          let a = exchange.string("a"), a.unicodeScalars.count <= CompanionAsk.historyAnswer else { throw .shape }
                    return CompanionAsk.Exchange(q: q, a: a)
                }
            }
            return .companionAsk(CompanionAsk(text: text, history: history, detailed: try b.optionalBool("detailed") ?? false,
                                              voice: try b.optionalBool("voice") ?? false))
        case .companionSpeech:
            return .companionSpeech(text: try b.required("text") { (1...600).contains($0.unicodeScalars.count) })
        case .pushPrefs:
            guard let events = b.value("events")?.object else { throw .shape }
            var prefs = [String: Bool]()
            for (key, value) in events {
                guard ["approval", "waiting", "run", "limit", "stuck"].contains(key), let on = value.bool else {
                    throw .shape
                }
                prefs[key] = on
            }
            var quiet: Quiet?
            switch b.value("quiet") {
            case nil, .null?: quiet = nil
            case .object(let fields)?:
                guard let from = fields["from"]?.safeInteger, (0...23).contains(from),
                      let to = fields["to"]?.safeInteger, (0...23).contains(to) else { throw .shape }
                quiet = Quiet(from: from, to: to)
            default: throw .shape
            }
            return .pushPrefs(events: prefs, quiet: quiet)
        case .unpair:
            return .unpair
        case .pairAccept, .pairReject, .state, .patch, .reply, .economics, .journal, .companionAnswer, .companionAudio, .push:
            return .notForHub(message.t)
        }
    }

    /// A path inside a session's folder (README «Files of a session»): relative, `/`-separated, no empty, `.` or `..`
    /// segment, no backslash or NUL, at most 1024 code points; `""` is the folder itself.
    static func isPath(_ text: String) -> Bool {
        guard text.unicodeScalars.count <= 1024 else { return false }
        if text.isEmpty { return true }
        guard !text.unicodeScalars.contains(where: { $0 == "\\" || $0 == "\u{0}" }) else { return false }
        return text.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// The most text in one page of a file or a diff (README «Files of a session»).
    static let filePageText = 48000

    /// `files.write`: byte-range edits against the version they were made from (`nil`: a new file).
    struct FilesWrite: Sendable, Equatable {
        struct Edit: Sendable, Equatable {
            let from: Int
            let to: Int
            let text: String
        }

        let session: String
        let path: String
        let version: String?
        let edits: [Edit]
    }

    /// `^[A-Za-z0-9._:|-]{1,128}$`
    static func isID(_ text: String) -> Bool {
        ascii(text, 1...128) { isAlphanumeric($0) || [0x2E, 0x5F, 0x3A, 0x7C, 0x2D].contains($0) }
    }

    private struct Body {
        let fields: [String: JSON]

        init(_ fields: [String: JSON]) {
            self.fields = fields
        }

        func value(_ key: String) -> JSON? {
            fields[key]
        }

        func string(_ key: String) -> String? {
            fields[key]?.string
        }

        func required(_ key: String, _ valid: (String) -> Bool) throws(Refusal) -> String {
            guard let text = fields[key]?.string, valid(text) else { throw .shape }
            return text
        }

        /// Absent is fine; present must be a string that is valid (null is not).
        func optional(_ key: String, _ valid: (String) -> Bool) throws(Refusal) -> String? {
            guard let value = fields[key] else { return nil }
            guard let text = value.string, valid(text) else { throw .shape }
            return text
        }

        /// Absent is fine; present must be a whole number of at least 0.
        func optionalCount(_ key: String) throws(Refusal) -> Int64? {
            guard let value = fields[key] else { return nil }
            guard let number = value.safeInteger, number >= 0 else { throw .shape }
            return number
        }

        func optionalBool(_ key: String) throws(Refusal) -> Bool? {
            guard let value = fields[key] else { return nil }
            guard let flag = value.bool else { throw .shape }
            return flag
        }
    }

    // MARK: What the hub writes at pairing

    static func newMessageID() -> String {
        hex(Libsodium.random(16))
    }

    /// One message's bytes: the envelope in the protocol's order around `body`.
    static func message(_ t: String, body: JSONOut, id: String = newMessageID(), re: String? = nil, at: Int64)
        -> [UInt8] {
        JSONOut.object([
            ("v", .integer(1)), ("t", .string(t)), ("id", .string(id)), ("re", re.map(JSONOut.string) ?? .null),
            ("at", .integer(at)), ("b", body),
        ]).bytes
    }

    /// The hub's first frame after the press (direction 0, `q` 0), naming the request it answers.
    /// `reverse`: only in answer to a computer's `reverse` (README «Both ways in one step»); nil leaves it out.
    static func pairAccept(
        hub: String, hubName: String, computer: String, relay: String, request: String, reverse: Bool? = nil,
        id: String = newMessageID(), at: Int64
    ) -> [UInt8] {
        var fields: [(String, JSONOut)] = [
            ("hub", .string(hub)), ("hub_name", .string(hubName)), ("computer", .string(computer)),
            ("protocols", .array([.integer(1)])), ("relay", .string(relay)), ("request", .string(request)),
        ]
        if let reverse { fields.append(("reverse", .bool(reverse))) }
        return message(MessageType.pairAccept.rawValue, body: .object(fields), id: id, at: at)
    }

    enum RejectReason: String, Sendable {
        case declined, expired, used, busy, conflict
    }

    static func pairReject(_ reason: RejectReason, id: String = newMessageID(), at: Int64) -> [UInt8] {
        message(MessageType.pairReject.rawValue, body: .object([("reason", .string(reason.rawValue))]), id: id, at: at)
    }

    /// The answer to a message whose `t` this side does not know.
    static func unknownReply(to messageID: String, id: String = newMessageID(), at: Int64) -> [UInt8] {
        message(MessageType.reply.rawValue, body: .object([
            ("ok", .bool(false)), ("error", .object([("code", .string("unknown"))])),
        ]), id: id, re: messageID, at: at)
    }

    /// `reply {ok: false, error: {code: "expired"}}` for a command refused by `checkCommandTime`.
    static func expiredReply(to messageID: String, id: String = newMessageID(), at: Int64) -> [UInt8] {
        message(MessageType.reply.rawValue, body: .object([
            ("ok", .bool(false)), ("error", .object([("code", .string("expired"))])),
        ]), id: id, re: messageID, at: at)
    }
}
