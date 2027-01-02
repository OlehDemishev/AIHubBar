import Foundation

/// The wire of an Antigravity session AI Hub Bar runs itself (docs/specs/SPEC-session-window.md, «Antigravity»):
/// `agy acp`, the Agent Client Protocol — JSON-RPC 2.0 as one JSON object per line over stdin / stdout. Checked live
/// against agy 1.6.4 on 2026-12-26:
/// - `initialize` → `session/new {cwd, mcpServers}` or `session/load {sessionId, …}` (which replays the history as
///   updates); signed out, the answer is error -32000 «Authentication required»;
/// - `session/set_mode {modeId: default}`: asks before a command and before a file is written, `session/set_model`;
/// - `session/prompt` sends a message and is answered when the turn ends. One sent during a turn is taken too: the
///   earlier request is answered `end_turn` at once and the work goes on, so a turn is over when no request is left
///   unanswered. While a permission or a question waits, a new one is refused (-32603);
/// - `session/cancel` (a notification) stops the turn and the command it runs;
/// - agy asks as requests of its own: `session/request_permission` (`toolCall`, `options` of `allow_once` and
///   `reject_once`) and, when the client said it can show forms, `elicitation/create` for its questions.
/// The person's `settings.json` is never written, and no flag that skips permissions is ever given.
enum AntigravityACP {
    static let arguments = ["acp"]

    /// Variables that would let agy act without asking, never passed on.
    static let removedEnvironment = ["ANTIGRAVITY_PERM_GRANTS", "AGY_CLI_ALLOW_AUTO_AGENT_MODE_WITHOUT_SANDBOX"]

    /// The mode every session is run in, whatever it had or the settings say.
    static let mode = "default"

    typealias RequestID = CodexAppServer.RequestID

    /// JSON-RPC's codes agy answers with.
    static let authRequired = -32000, notTaken = -32603

    // MARK: Lines in

    static func initialize(_ id: Int, version: String) -> Data {
        CodexAppServer.request(id, "initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                                   "elicitation": ["form": [String: Any]()]],
            "clientInfo": ["name": "aihubbar", "title": "AI Hub Bar", "version": version],
        ])
    }

    static func newSession(_ id: Int, folder: String) -> Data {
        CodexAppServer.request(id, "session/new", ["cwd": folder, "mcpServers": [Any]()])
    }

    static func loadSession(_ id: Int, session: String, folder: String) -> Data {
        CodexAppServer.request(id, "session/load", ["sessionId": session, "cwd": folder, "mcpServers": [Any]()])
    }

    static func setMode(_ id: Int, session: String) -> Data {
        CodexAppServer.request(id, "session/set_mode", ["sessionId": session, "modeId": mode])
    }

    static func setModel(_ id: Int, session: String, model: String) -> Data {
        CodexAppServer.request(id, "session/set_model", ["sessionId": session, "modelId": model])
    }

    /// The model, the thinking or the mode (`config` — agy's name of the option); answered with every option as it is now.
    static func setOption(_ id: Int, session: String, config: String, value: String) -> Data {
        CodexAppServer.request(id, "session/set_config_option", ["sessionId": session, "configId": config, "value": value])
    }

    static func prompt(_ id: Int, session: String, text: String, pictures: [(type: String, data: Data)] = []) -> Data {
        let input: [[String: Any]] = (text.isEmpty ? [] : [["type": "text", "text": text]])
            + pictures.map { ["type": "image", "mimeType": $0.type, "data": $0.data.base64EncodedString()] }
        return CodexAppServer.request(id, "session/prompt", ["sessionId": session, "prompt": input])
    }

    // MARK: The field (HostedField), checked live against agy 1.6.7 on 2027-01-02

    /// Claude Code's name of a mode, as the field has it; agy's own «auto» stays as it is.
    static func mode(_ id: String) -> String { id == "accept-edits" ? "acceptEdits" : id }
    static func modeValue(_ mode: String) -> String { mode == "acceptEdits" ? "accept-edits" : mode }

    /// The options of `session/new`, `session/load` or `session/set_config_option`: the models, and the thinking levels of
    /// the chosen one.
    static func options(_ result: Data?) -> Options? {
        guard let result, let object = (try? JSONSerialization.jsonObject(with: result)) as? [String: Any] else { return nil }
        return options(object)
    }

    struct Options: Equatable, Sendable {
        var models: [HostedField.Model]
        var model: String?
        var effort: String?
        var mode: String?
    }

    private static func options(_ object: [String: Any]) -> Options? {
        guard let list = object["configOptions"] as? [[String: Any]] else { return nil }
        func option(_ id: String) -> [String: Any]? { list.first { $0["id"] as? String == id } }
        func values(_ option: [String: Any]?) -> [[String: Any]] { option?["options"] as? [[String: Any]] ?? [] }
        let model = option("model")?["currentValue"] as? String
        let efforts = values(option("thought_level")).compactMap { $0["value"] as? String }
        let models = values(option("model")).compactMap { item -> HostedField.Model? in
            guard let id = item["value"] as? String else { return nil }
            return HostedField.Model(id: id, resolved: nil, title: item["name"] as? String ?? id, about: item["description"] as? String ?? "",
                                     efforts: id == model ? efforts : [])
        }
        return Options(models: models, model: model, effort: option("thought_level")?["currentValue"] as? String,
                       mode: (option("mode")?["currentValue"] as? String).map(mode))
    }

    static func cancel(session: String) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "session/cancel",
                                                                 "params": ["sessionId": session]] as [String: Any])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// The answer to a permission request: allowed once, or refused once. Nothing that lasts is ever picked, and with no
    /// fitting option — or a stopped turn — the request is cancelled, which allows nothing.
    static func decision(_ permission: Permission, _ decision: ApprovalDecision?) -> Data {
        let option: String? = if case .allow = decision { permission.allowOnce } else { permission.rejectOnce }
        guard let option else { return cancelled(permission.id) }
        return CodexAppServer.result(permission.id, ["outcome": ["outcome": "selected", "optionId": option]])
    }

    static func cancelled(_ id: RequestID) -> Data {
        CodexAppServer.result(id, ["outcome": ["outcome": "cancelled"]])
    }

    /// The answer to a form: each question's choice (the option's value, or the person's own words in `…_other`);
    /// declined when there is none or the counts differ.
    static func answers(_ form: Form, _ decision: ApprovalDecision?) -> Data {
        guard case .answers(let answers) = decision, answers.count == form.fields.count else {
            return CodexAppServer.result(form.id, ["action": "decline"])
        }
        var content: [String: Any] = [:]
        for (field, answer) in zip(form.fields, answers) {
            if field.multi {
                let parts = answer.components(separatedBy: ", ")
                let values = parts.compactMap { field.values[$0] }
                if values.count == parts.count { content[field.key] = values } else { content[field.key + "_other"] = answer }
            } else if let value = field.values[answer] {
                content[field.key] = value
            } else {
                content[field.key + "_other"] = answer
            }
        }
        return CodexAppServer.result(form.id, ["action": "accept", "content": content])
    }

    // MARK: Lines out

    struct Permission: Equatable, Sendable {
        let id: RequestID
        /// The name the card and the row use: Claude's for a command, a new file and an edit; else agy's own.
        let tool: String
        /// The command, or the file as it is (a path outside the folder is seen whole).
        let summary: String
        let allowOnce: String?
        let rejectOnce: String?
    }

    struct Form: Equatable, Sendable {
        struct Field: Equatable, Sendable {
            let key: String
            let multi: Bool
            /// A shown label → the value agy takes for it.
            let values: [String: String]
        }

        let id: RequestID
        let fields: [Field]
        /// As the questions may be shown; nil when they don't fit a card.
        let shown: [ApprovalQuestion]?
    }

    enum Event: Equatable, Sendable {
        case response(id: Int, result: Data?, error: String?, code: Int?)
        case permission(Permission)
        case form(Form)
        /// A request AI Hub Bar doesn't answer: told so at once.
        case unsupported(id: RequestID, method: String)
        /// What agy does now, for the session's row.
        case action(tool: String, target: String)
        case options(Options)
        case mode(String)
        case commands([HostedField.Command])
        /// A piece of what agy is writing; `item` — the text it belongs to.
        case text(item: String, String)
        /// A plan it wrote and asks to approve: the turn ends after it.
        case plan(String)
        case other
    }

    static func event(_ line: Substring) -> Event {
        guard let object = StreamJSON.object(line) else { return .other }
        let params = object["params"] as? [String: Any] ?? [:]
        if let method = object["method"] as? String {
            if let id = RequestID(object["id"]) { return request(id, method, params) }
            return method == "session/update" ? update(params["update"] as? [String: Any] ?? [:]) : .other
        }
        guard let id = object["id"] as? Int else { return .other }
        if let error = object["error"] as? [String: Any] {
            return .response(id: id, result: nil, error: error["message"] as? String ?? "error", code: error["code"] as? Int)
        }
        let result = (object["result"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return .response(id: id, result: result ?? Data("{}".utf8), error: nil, code: nil)
    }

    private static func request(_ id: RequestID, _ method: String, _ params: [String: Any]) -> Event {
        switch method {
        case "session/request_permission":
            guard let call = params["toolCall"] as? [String: Any] else { return .unsupported(id: id, method: method) }
            let options = params["options"] as? [[String: Any]] ?? []
            func option(_ kind: String) -> String? { options.first { $0["kind"] as? String == kind }?["optionId"] as? String }
            let (tool, summary) = shown(call)
            return .permission(Permission(id: id, tool: tool, summary: summary, allowOnce: option("allow_once"),
                                          rejectOnce: option("reject_once")))
        case "elicitation/create":
            guard let schema = (params["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any] else {
                return .unsupported(id: id, method: method)
            }
            return .form(form(id, schema))
        default:
            return .unsupported(id: id, method: method)
        }
    }

    /// The questions of a form, `q1`, `q2`…, each with its `q1_other` for the person's own words.
    private static func form(_ id: RequestID, _ properties: [String: Any]) -> Form {
        let keys = properties.keys.filter { !$0.hasSuffix("_other") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var fields: [Form.Field] = [], questions: [ApprovalQuestion] = []
        for key in keys {
            let property = properties[key] as? [String: Any] ?? [:]
            let multi = property["type"] as? String == "array"
            let items = property["items"] as? [String: Any]
            let choices = (multi ? (items?["anyOf"] ?? items?["oneOf"]) : (property["oneOf"] ?? property["anyOf"])) as? [[String: Any]] ?? []
            var values: [String: String] = [:], options: [ApprovalQuestion.Option] = []
            for choice in choices {
                guard let value = choice["const"] as? String else { continue }
                // As the card shows it (`ApprovalQuestion.fitted`): the label is what comes back.
                let label = String((choice["title"] as? String ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(ApprovalQuestion.labelLimit))
                values[label] = value
                options.append(ApprovalQuestion.Option(label: label, description: choice["description"] as? String))
            }
            fields.append(Form.Field(key: key, multi: multi, values: values))
            questions.append(ApprovalQuestion(question: property["title"] as? String ?? "", header: nil, multi: multi, options: options))
        }
        return Form(id: id, fields: fields, shown: ApprovalQuestion.fitted(questions))
    }

    /// A tool call as the card and the row name it: the command, the file, else the tool's name with its inputs. Never
    /// agy's `title` or the model's summary of the call in their place: those may say something else than what runs.
    static func shown(_ call: [String: Any]) -> (tool: String, summary: String) {
        let name = call["name"] as? String ?? call["kind"] as? String ?? "tool"
        let input = call["rawInput"] as? [String: Any] ?? call["args"] as? [String: Any] ?? [:]
        switch name {
        case "run_command":
            if let command = input["CommandLine"] as? String, !command.isEmpty { return ("Bash", clip(command)) }
        case "write_file", "edit_file":
            if let path = input["Path"] as? String ?? input["TargetFile"] as? String, !path.isEmpty {
                return (name == "write_file" ? "Write" : "Edit", clip((path as NSString).abbreviatingWithTildeInPath))
            }
        default:
            break
        }
        let inputs = described(input)
        return (String(name.prefix(64)), clip(inputs.isEmpty ? name : inputs))
    }

    /// `key: value` of each input, the shortest first, so that a long text doesn't push a name or a path off the card.
    private static func described(_ input: [String: Any]) -> String {
        input.filter { !["toolSummary", "toolAction"].contains($0.key) }.map { key, value in
            let text = value as? String
                ?? (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? ""
            return (key: key, value: text)
        }
        .sorted { ($0.value.count, $0.key) < ($1.value.count, $1.key) }
        .map { "\($0.key): \($0.value)" }
        .joined(separator: " · ")
    }

    private static func update(_ update: [String: Any]) -> Event {
        switch update["sessionUpdate"] as? String {
        case "tool_call":
            let args = update["args"] as? [String: Any] ?? update["rawInput"] as? [String: Any]
            if (args?["ArtifactMetadata"] as? [String: Any])?["RequestFeedback"] as? Bool == true, let text = args?["Content"] as? String {
                return .plan(text)
            }
            let (tool, summary) = shown(update)
            return .action(tool: tool, target: summary)
        case "agent_message_chunk":
            guard let text = (update["content"] as? [String: Any])?["text"] as? String else { return .other }
            return .text(item: update["messageId"] as? String ?? "", text)
        case "config_option_update": return options(update).map { .options($0) } ?? .other
        case "current_mode_update": return (update["currentModeId"] as? String).map { .mode(mode($0)) } ?? .other
        case "available_commands_update":
            return .commands((update["availableCommands"] as? [[String: Any]] ?? []).compactMap { command in
                (command["name"] as? String).map {
                    HostedField.Command(id: $0, about: command["description"] as? String ?? "",
                                        hint: (command["input"] as? [String: Any])?["hint"] as? String ?? "")
                }
            })
        default: return .other
        }
    }

    /// The session a `session/new` result names.
    static func session(_ result: Data?) -> String? {
        guard let result, let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
              let id = object["sessionId"] as? String, AntigravityHome.isConversationID(id) else { return nil }
        return id
    }

    private static func clip(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(ApprovalRequest.summaryLimit))
    }
}
