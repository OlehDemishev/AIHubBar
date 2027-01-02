import Darwin
import Foundation

/// A permission Claude Code asked for, waiting for «Разрешить» / «Отклонить» from a notification or the panel.
/// The hook writes `approvals/<id>.request.json` and waits a few minutes for `<id>.decision`; Claude's own dialog is
/// on screen at the same time (checked live, 2026-10-30), so whichever answer comes first applies.
struct ApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var sessionID: String
    var project: String?
    var tool: String
    /// The command, file or URL the tool wants, cut to 200 characters.
    var summary: String
    /// Seconds since 1970, as the hook writes them.
    var created: Double
    /// The waiting hook: once it is gone (Claude cancelled it), nobody would read an answer.
    var pid: Int32?
    /// The hook's `--agent`: `claude` (also when missing, from an older hook) or `codex`.
    var agent: String?
    /// The other computer that asks (`RemoteMachine`); nil on this Mac. Not in the hook's file.
    var machineID: String?
    /// A question with options the agent asks (`AskUserQuestion`), in a session AI Hub Bar runs or, through the hook, in
    /// one open elsewhere: answered by choosing, not by «Разрешить».
    var questions: [ApprovalQuestion]?
    /// The plan the agent asks to approve (`ExitPlanMode`), whole.
    var plan: String?
    /// A question or a plan a card here can't show whole: it is answered where the session is open.
    var thereOnly = false
    /// The session acts without asking (or its mode isn't known): no other device answers it, as none writes into it.
    var thisMac = false

    enum CodingKeys: String, CodingKey {
        case id, sessionID = "session_id", project, tool, summary, created, pid, agent, questions, plan
        case thereOnly = "there_only", thisMac = "this_mac"
    }

    /// The request as another device gets it (a phone, a linked computer, Telegram): one only this Mac may answer, or a
    /// plan longer than `plan` allows, says what is asked and that it is answered at the computer.
    func elsewhere(plan limit: Int = ApprovalRequest.wirePlanLimit) -> ApprovalRequest {
        guard !isPlain, thisMac || thereOnly || (plan?.utf8.count ?? 0) > limit else { return self }
        var request = self
        (request.questions, request.plan, request.thereOnly) = (nil, nil, true)
        return request
    }

    /// A question as something to answer where it is asked.
    var withoutQuestions: ApprovalRequest {
        guard questions != nil else { return self }
        var request = self
        (request.questions, request.thereOnly) = (nil, true)
        return request
    }

    /// A plan on the wire, in UTF-8 bytes (AIHubBar-mobile protocol); Telegram never gets one to approve.
    static let wirePlanLimit = 8000

    /// «Разрешить / Отклонить» is the whole answer: not a question, not a plan. Everything else needs its card.
    var isPlain: Bool { questions == nil && plan == nil && !thereOnly }

    /// The other agent's name in a card's title; nil — Claude, which keeps its own, older wording.
    var otherAgent: String? {
        switch agent {
        case "codex": HubLimit.Source.codex.shortTitle
        case "antigravity": HubLimit.Source.antigravity.shortTitle
        default: nil
        }
    }

    /// «Codex просит разрешение»; Claude keeps its own, older wording.
    var asksTitle: String {
        otherAgent.map { String(localized: "\($0) просит разрешение") } ?? String(localized: "Claude просит разрешение")
    }

    var text: String { summary.isEmpty ? tool : "\(tool): \(summary)" }

    /// «Claude спрашивает»: a question with options, answered by choosing; or a plan to approve.
    var asksQuestionTitle: String {
        if plan != nil || tool == Self.planTool {
            return otherAgent.map { String(localized: "\($0) предлагает план") } ?? String(localized: "Claude предлагает план")
        }
        return otherAgent.map { String(localized: "\($0) спрашивает") } ?? String(localized: "Claude спрашивает")
    }

    static let planTool = "ExitPlanMode"

    /// The hook's limit for `summary` (`PROMPT_LIMIT`).
    static let summaryLimit = 200
    /// Stands at the end of a summary the hook cut: «Разрешить» answers the whole command, so the person must see that
    /// there is more of it than shown (the agent's own dialog has all of it).
    static let cutMark = " […]"

    /// A summary as it may be shown: no invisible or direction-changing characters (they could make a command read
    /// as another one), and the cut marked.
    static func shown(_ summary: String) -> String {
        let visible = String(String.UnicodeScalarView(summary.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        }))
        guard summary.unicodeScalars.count >= summaryLimit, !visible.hasSuffix(cutMark) else { return visible }
        return visible + cutMark
    }
}

extension ApprovalRequest {
    /// Read from the hook's file: the summary comes from the agent.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), sessionID: try c.decode(String.self, forKey: .sessionID),
                  project: try c.decodeIfPresent(String.self, forKey: .project), tool: try c.decode(String.self, forKey: .tool),
                  summary: Self.shown(try c.decode(String.self, forKey: .summary)), created: try c.decode(Double.self, forKey: .created),
                  pid: try c.decodeIfPresent(Int32.self, forKey: .pid), agent: try c.decodeIfPresent(String.self, forKey: .agent))
        thereOnly = (try? c.decodeIfPresent(Bool.self, forKey: .thereOnly)) ?? false
        thisMac = (try? c.decodeIfPresent(Bool.self, forKey: .thisMac)) ?? false
        plan = (try? c.decodeIfPresent(String.self, forKey: .plan)).flatMap { $0 }.map(ApprovalQuestion.readable)
        if c.contains(.questions), let asked = try? c.decodeIfPresent([ApprovalQuestion].self, forKey: .questions) {
            questions = ApprovalQuestion.whole(asked)
            // «A request the card can't show whole is not answered from here» (SPEC-session-window, «Security»).
            if questions == nil { thereOnly = true }
        }
    }
}

/// One question of `AskUserQuestion`, cut to the wire's limits (AIHubBar-mobile protocol, «A question with options»).
struct ApprovalQuestion: Codable, Equatable, Sendable {
    struct Option: Codable, Equatable, Sendable {
        var label: String
        var description: String?
    }

    var question: String
    var header: String?
    var multi: Bool
    var options: [Option]

    static let questionLimit = 500, headerLimit = 32, labelLimit = 80, descriptionLimit = 200, answerLimit = 1000
    static let questionsRange = 1...4, optionsRange = 2...4

    /// The questions as they may be shown and sent: texts cut, options past the fourth dropped; nil when they don't
    /// make a question (none, more than four, or one with fewer than two options), so the agent is told to ask in text.
    static func fitted(_ questions: [ApprovalQuestion]) -> [ApprovalQuestion]? {
        guard questionsRange.contains(questions.count) else { return nil }
        let cut = questions.map { q in
            ApprovalQuestion(
                question: String(visible(q.question).prefix(questionLimit)),
                header: q.header.map { String(visible($0).prefix(headerLimit)) }.flatMap { $0.isEmpty ? nil : $0 },
                multi: q.multi,
                options: q.options.prefix(optionsRange.upperBound).map {
                    Option(label: String(visible($0.label).prefix(labelLimit)),
                           description: $0.description.map { String(visible($0).prefix(descriptionLimit)) }.flatMap { $0.isEmpty ? nil : $0 })
                })
        }
        guard cut.allSatisfy({ !$0.question.isEmpty && $0.options.count >= optionsRange.lowerBound && $0.options.allSatisfy { !$0.label.isEmpty } })
        else { return nil }
        return cut
    }

    /// The questions when nothing of them is cut; nil when a card would not show all there is.
    static func whole(_ questions: [ApprovalQuestion]) -> [ApprovalQuestion]? {
        guard let shown = fitted(questions), zip(shown, questions).allSatisfy({ shown, asked in
            shown.question == visible(asked.question) && (shown.header ?? "") == visible(asked.header ?? "")
                && shown.options.count == asked.options.count && zip(shown.options, asked.options).allSatisfy {
                    $0.label == visible($1.label) && ($0.description ?? "") == visible($1.description ?? "")
                }
        }) else { return nil }
        return shown
    }

    /// A long text with its lines, without invisible or direction-changing characters.
    static func readable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ($0.properties.generalCategory != .format && $0.properties.generalCategory != .control)
        }))
    }

    /// Without invisible or direction-changing characters, as a request's summary (`ApprovalRequest.shown`), not marked as cut.
    private static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.replacingOccurrences(of: "\n", with: " ").unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The answer to one question as Claude takes it: the chosen labels joined with ", ", or the person's own words.
    static func answer(choices: [String], own: String) -> String? {
        let text = own.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = text.isEmpty ? choices.joined(separator: ", ") : text
        return answer.isEmpty ? nil : String(answer.prefix(answerLimit))
    }
}

/// The answer to a request: «Разрешить», «Отклонить», the choices for its questions, one text per question, or what to
/// do with its plan.
enum ApprovalDecision: Equatable, Sendable {
    case allow, deny
    case answers([String])
    /// The plan as shown; given back with what to change.
    case approvePlan
    case returnPlan(String)

    static let returnLimit = 2000

    /// «Журнал» says what was done, never the words.
    var journal: JournalEvent.Result {
        switch self {
        case .deny, .returnPlan: .denied
        case .allow, .approvePlan: .allowed
        case .answers: .answered
        }
    }

    /// For the log: never the answers themselves.
    var logWord: String {
        switch self {
        case .allow: "allowed"
        case .deny: "denied"
        case .answers: "answered"
        case .approvePlan: "approved the plan"
        case .returnPlan: "returned the plan"
        }
    }
}

/// The files shared with the hook. The hook only waits while AI Hub Bar keeps `alive` fresh (it is touched on every
/// session tick), so with AI Hub Bar closed or the option off Claude asks as usual.
enum ApprovalFiles {
    static let directory = SessionFiles.supportDirectory.appending(path: "approvals", directoryHint: .isDirectory)
    /// How long the hook waits for an answer; its settings.json timeout is a little longer.
    static let waitSeconds = 290

    nonisolated static func requests(in directory: URL = directory, now: Date = .now) -> [ApprovalRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { try? JSONDecoder().decode(ApprovalRequest.self, from: Data(contentsOf: $0)) }
            .filter { now.timeIntervalSince1970 - $0.created < Double(waitSeconds) && $0.pid.map(isRunning) != false }
            .sorted { $0.created < $1.created }
    }

    /// The newest open request of each session.
    nonisolated static func bySession(_ requests: [ApprovalRequest]) -> [String: ApprovalRequest] {
        Dictionary(requests.map { ($0.sessionID, $0) }) { older, newer in newer.created >= older.created ? newer : older }
    }

    nonisolated static func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    nonisolated static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Writes the answer the hook waits for; false when it could not be written — then the request stays open, so
    /// the person can answer again or in Claude itself (SPEC-refactor §2.5).
    @discardableResult
    nonisolated static func decide(_ id: String, allow: Bool, in directory: URL = directory) -> Bool {
        guard isValidID(id) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data((allow ? "allow" : "deny").utf8).write(to: directory.appending(path: "\(id).decision"), options: .atomic)
            return true
        } catch {
            AppLog.error("Permission answer not written: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Requests a hosted session asks (`HostedSessions`): written as the hook writes its own

    nonisolated static func open(_ request: ApprovalRequest, in directory: URL = directory) throws {
        guard isValidID(request.id) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(request).write(to: directory.appending(path: "\(request.id).request.json"), options: .atomic)
    }

    /// The answer given to a request: true allow, false deny, nil none yet (or answers to its questions).
    nonisolated static func decision(_ id: String, in directory: URL = directory) -> Bool? {
        switch answer(id, in: directory) {
        case .allow?: true
        case .deny?: false
        default: nil
        }
    }

    /// The answer given to a request, its questions' answers included; nil none yet.
    nonisolated static func answer(_ id: String, in directory: URL = directory) -> ApprovalDecision? {
        guard isValidID(id), let data = try? Data(contentsOf: directory.appending(path: "\(id).decision")) else { return nil }
        if let answers = try? JSONDecoder().decode(Answers.self, from: data) { return .answers(answers.answers) }
        if let plan = try? JSONDecoder().decode(PlanAnswer.self, from: data) {
            return plan.plan == "approve" ? .approvePlan : plan.return.map { .returnPlan($0) }
        }
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "allow": return .allow
        case "deny": return .deny
        default: return nil
        }
    }

    private struct Answers: Codable { var answers: [String] }
    private struct PlanAnswer: Codable {
        var plan: String?
        var `return`: String?
    }

    /// Writes the choices for a request's questions; false when it could not be written.
    @discardableResult
    nonisolated static func answer(_ id: String, answers: [String], in directory: URL = directory) -> Bool {
        guard !answers.isEmpty, let data = try? JSONEncoder().encode(Answers(answers: answers)) else { return false }
        return write(data, for: id, in: directory)
    }

    /// Writes what to do with a plan: `change` nil — it is approved as it is.
    @discardableResult
    nonisolated static func answerPlan(_ id: String, change: String?, in directory: URL = directory) -> Bool {
        let answer = change.map { PlanAnswer(return: String($0.prefix(ApprovalDecision.returnLimit))) } ?? PlanAnswer(plan: "approve")
        return (try? JSONEncoder().encode(answer)).map { write($0, for: id, in: directory) } ?? false
    }

    nonisolated private static func write(_ data: Data, for id: String, in directory: URL) -> Bool {
        guard isValidID(id) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "\(id).decision"), options: .atomic)
            return true
        } catch {
            AppLog.error("Answer to a question not written: \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static func close(_ id: String, in directory: URL = directory) {
        guard isValidID(id) else { return }
        for suffix in [".request.json", ".decision"] {
            try? FileManager.default.removeItem(at: directory.appending(path: id + suffix))
        }
    }

    nonisolated static func touchAlive(in directory: URL = directory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("\(Date.now.timeIntervalSince1970)".utf8).write(to: directory.appending(path: "alive"), options: .atomic)
    }

    nonisolated static func stopAlive(in directory: URL = directory) {
        try? FileManager.default.removeItem(at: directory.appending(path: "alive"))
    }
}
