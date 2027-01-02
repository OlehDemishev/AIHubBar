import Foundation

/// The stream-json side of a Claude Code session AI Hub Bar runs itself (docs/specs/SPEC-remote-sessions.md, «Two kinds
/// of session»), the mode the Agent SDK uses. Checked live against Claude Code 2.1.330 on 2026-12-04:
/// - a message goes in as one line `{"type":"user","message":{"role":"user","content":…}}`; messages sent while it
///   answers wait in Claude's own queue; the turn ends with a `result` line;
/// - with `--permission-prompt-tool stdio` a permission is asked as `control_request` `can_use_tool` (with its
///   `request_id`, `tool_name`, `input`) and answered by `control_response` `{behavior: allow, updatedInput}` or
///   `{behavior: deny, message}`; `AskUserQuestion` is asked the same way, its choice going back in `updatedInput.answers`
///   (question text → answer, several options joined with ", "; Claude reads them back as the tool's result);
/// - the PermissionRequest hook runs at the same time: when it answers first, Claude withdraws the request with
///   `control_cancel_request` — so the hook leaves a hosted session's permissions to the host (`environmentKey`);
/// - `control_request` `interrupt` stops the answer in progress; the process stays and takes the next message.
enum HostedStream {
    /// Set in a hosted session's environment: the hook opens no permission request of its own there.
    static let environmentKey = "AIHUBBAR_HOSTED"

    /// The command line: a new session gets its id from us, an existing one is resumed in place under its own.
    static func arguments(session: String, resume: Bool, model: String? = nil, effort: String? = nil, mode: String? = nil) -> [String] {
        ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
         "--replay-user-messages", "--include-partial-messages", "--permission-prompt-tool", "stdio"]
            + (model.map { ["--model", $0] } ?? []) + (effort.map { ["--effort", $0] } ?? [])
            + (mode.map { ["--permission-mode", $0] } ?? [])
            + (resume ? ["--resume", session] : ["--session-id", session])
    }

    // MARK: Lines in

    static func userMessage(_ text: String) -> Data {
        line(["type": "user", "message": ["role": "user", "content": text]])
    }

    /// A message with its pictures first, as Claude reads them best.
    static func userMessage(_ text: String, pictures: [(type: String, data: Data)]) -> Data {
        guard !pictures.isEmpty else { return userMessage(text) }
        var content: [[String: Any]] = pictures.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.type, "data": $0.data.base64EncodedString()]]
        }
        if !text.isEmpty { content.append(["type": "text", "text": text]) }
        return line(["type": "user", "message": ["role": "user", "content": content] as [String: Any]])
    }

    /// A request about the field (`HostedField`).
    static func control(_ requestID: String, _ subtype: String, _ fields: [String: Any] = [:]) -> Data {
        line(["type": "control_request", "request_id": requestID, "request": fields.merging(["subtype": subtype]) { $1 }])
    }

    static func interrupt(requestID: String) -> Data {
        line(["type": "control_request", "request_id": requestID, "request": ["subtype": "interrupt"]])
    }

    /// The answer to `can_use_tool`. Allowing gives the tool its input back (with a question's answers added).
    static func permission(_ requestID: String, allow: Bool, input: Data, message: String? = nil) -> Data {
        let response: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": (try? JSONSerialization.jsonObject(with: input)) ?? [String: Any]()]
            : ["behavior": "deny", "message": message ?? "Denied in AI Hub Bar"]
        return line(["type": "control_response",
                     "response": ["subtype": "success", "request_id": requestID, "response": response]])
    }

    /// Why a question with options is turned down: AI Hub Bar couldn't show it as one, or the answer came as a plain
    /// «Разрешить» (an older app, a notification's button). The agent asks in its text, the person answers by typing.
    static let questionRefusal = "AI Hub Bar couldn't show this question with options. Ask it in plain text and wait for the person's reply."
    /// The person turned the question down.
    static let questionDeclined = "The person chose not to answer these questions. Go on without the answers, or ask in plain text."

    // MARK: AskUserQuestion (checked live against Claude Code 2.1.330 on 2026-12-04)

    static let questionTool = "AskUserQuestion"

    /// As the hook says it in a session open elsewhere (`HookScript`, `decision_of`).
    static let planReturned = "The person returned the plan with this to change:\n"

    /// The plan of `ExitPlanMode`'s input, whole.
    static func plan(_ input: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: input)) as? [String: Any])?["plan"].flatMap { $0 as? String }
            .flatMap(readable(plan:))
    }

    /// A plan as it may be shown; nil — nothing in it.
    static func readable(plan: String) -> String? {
        let text = ApprovalQuestion.readable(plan)
        return text.contains { !$0.isWhitespace } ? text : nil
    }

    /// A plan's first line without its heading marks, as a request's summary.
    static func planTitle(_ plan: String) -> String {
        let line = plan.split(whereSeparator: \.isNewline).first { $0.contains { !$0.isWhitespace } } ?? ""
        return String(line.drop { $0 == "#" || $0 == " " }.prefix(ApprovalRequest.summaryLimit - 1))
    }

    /// The questions of `AskUserQuestion`'s input (`questions[]`: `question`, `header`, `multiSelect`, `options[]`:
    /// `label`, `description`) as they may be shown; nil when they don't fit (`ApprovalQuestion.fitted`).
    static func questions(_ input: Data) -> [ApprovalQuestion]? {
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let list = object["questions"] as? [[String: Any]] else { return nil }
        var questions: [ApprovalQuestion] = []
        for item in list {
            guard let question = item["question"] as? String, let options = item["options"] as? [[String: Any]] else { return nil }
            let shown = options.compactMap { option in
                (option["label"] as? String).map { ApprovalQuestion.Option(label: $0, description: option["description"] as? String) }
            }
            questions.append(ApprovalQuestion(question: question, header: item["header"] as? String,
                                              multi: item["multiSelect"] as? Bool ?? false, options: shown))
        }
        return ApprovalQuestion.fitted(questions)
    }

    /// The tool's input with the person's answers added: `answers` maps each question's own text (as Claude sent it,
    /// not as cut for the card) to its answer; nil when the counts differ.
    static func answered(_ input: Data, answers: [String]) -> Data? {
        guard var object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let list = object["questions"] as? [[String: Any]], list.count == answers.count else { return nil }
        var map: [String: String] = [:]
        for (item, answer) in zip(list, answers) {
            guard let question = item["question"] as? String else { return nil }
            map[question] = answer
        }
        object["answers"] = map
        return try? JSONSerialization.data(withJSONObject: object)
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }

    // MARK: Lines out

    struct Permission: Equatable, Sendable {
        let requestID: String
        let tool: String
        /// What the approval card shows: the command, file or address, as the hook writes it.
        let summary: String
        /// The tool's input as Claude sent it, given back when allowed.
        let input: Data
    }

    enum Event: Equatable, Sendable {
        case permission(Permission)
        /// Answered elsewhere (the hook) or no longer needed.
        case cancelled(requestID: String)
        /// An answer ended (or was stopped): the session waits for the next message.
        case turnEnded
        case field(HostedField.Change)
        /// The text Claude is writing: a new piece of it began, or more of it came.
        case textBegan
        case text(String)
        case other
    }

    static func event(_ line: Substring) -> Event {
        guard let object = StreamJSON.object(line) else { return .other }
        switch object["type"] as? String {
        case "control_request":
            guard let id = object["request_id"] as? String, let request = object["request"] as? [String: Any],
                  request["subtype"] as? String == "can_use_tool", let tool = request["tool_name"] as? String else { return .other }
            let input = request["input"] as? [String: Any] ?? [:]
            let data = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
            return .permission(Permission(requestID: id, tool: tool, summary: summary(input), input: data))
        case "control_cancel_request":
            return (object["request_id"] as? String).map { .cancelled(requestID: $0) } ?? .other
        case "result":
            return .turnEnded
        case "control_response":
            return (object["response"] as? [String: Any]).flatMap(HostedField.change).map { .field($0) } ?? .other
        case "system" where object["subtype"] as? String == "status":
            return (object["permissionMode"] as? String).map { .field(.mode($0)) } ?? .other
        case "system" where object["subtype"] as? String == "init":
            return (object["model"] as? String).map { .field(.model($0)) } ?? .other
        case "stream_event":
            // A subagent's own text is not the session's.
            guard object["parent_tool_use_id"] as? String == nil, let event = object["event"] as? [String: Any] else { return .other }
            if event["type"] as? String == "content_block_start" {
                return (event["content_block"] as? [String: Any])?["type"] as? String == "text" ? .textBegan : .other
            }
            guard event["type"] as? String == "content_block_delta", let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta", let text = delta["text"] as? String else { return .other }
            return .text(text)
        default:
            return .other
        }
    }

    /// The hook's summary of a request (`open_request`): the first of these keys that is set, cut to the card's limit.
    static func summary(_ input: [String: Any]) -> String {
        for key in ["command", "file_path", "url", "pattern", "description", "prompt"] {
            if let text = input[key] as? String, !text.isEmpty { return String(text.prefix(ApprovalRequest.summaryLimit)) }
        }
        return ""
    }
}
