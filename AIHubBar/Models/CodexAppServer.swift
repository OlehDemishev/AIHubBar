import Foundation

/// The wire of a Codex session AI Hub Bar runs itself (docs/specs/SPEC-remote-sessions.md stage 2): `codex app-server`,
/// JSON-RPC 2.0 as one JSON object per line over stdin / stdout. Checked live against Codex 0.173.0 on 2026-12-04
/// (its schema from `codex app-server generate-json-schema`):
/// - `initialize {clientInfo}` → the `initialized` notification → `thread/start {cwd}` or `thread/resume {threadId}`,
///   whose result's `thread` has `id` and `path` (the rollout file, written from the first message on);
/// - `turn/start {threadId, input: [{type: text, text}]}` sends a message; `turn/started` / `turn/completed` carry
///   `turn.id` and `turn.status`; `turn/interrupt {threadId, turnId}` stops the answer, the thread stays;
/// - Codex asks as requests of its own: `item/commandExecution/requestApproval` (`command`),
///   `item/fileChange/requestApproval` (the files are in the `fileChange` item started before it), answered
///   `{decision: accept | decline}`; `item/tool/requestUserInput` (`questions[]`: `id`, `header`, `question`,
///   `options[]` of `label` and `description`), answered `{answers: {id: {answers: [text]}}}`; any other request is
///   answered with an error, so Codex doesn't wait for good.
/// It runs with `--disable hooks`: AI Hub Bar writes the session's row itself (`HostedRow`), and the person's Codex
/// hooks — which would open a second approval card — stay out of it, trusted or not.
enum CodexAppServer {
    static let arguments = ["app-server", "--disable", "hooks"]

    /// The tool names the hooks and the cards use for Codex's actions (`Session.actionText`).
    static let commandTool = "Bash", patchTool = "apply_patch", questionTool = "request_user_input"

    /// A JSON-RPC id as the other side sent it: a number or a string, given back as it came.
    enum RequestID: Hashable, Sendable {
        case number(Int)
        case text(String)

        init?(_ value: Any?) {
            if let number = value as? Int { self = .number(number) } else if let text = value as? String { self = .text(text) } else { return nil }
        }

        var json: Any {
            switch self {
            case .number(let number): number
            case .text(let text): text
            }
        }
    }

    // MARK: Lines in

    static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> Data {
        line(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    static func notification(_ method: String) -> Data {
        line(["jsonrpc": "2.0", "method": method])
    }

    static func result(_ id: RequestID, _ result: [String: Any]) -> Data {
        line(["jsonrpc": "2.0", "id": id.json, "result": result])
    }

    static func error(_ id: RequestID, message: String) -> Data {
        line(["jsonrpc": "2.0", "id": id.json, "error": ["code": -32601, "message": message]])
    }

    /// `experimental`: the queue's methods answer only a client that asks for them.
    static func initialize(_ id: Int, version: String, experimental: Bool = false) -> Data {
        var params: [String: Any] = ["clientInfo": ["name": "aihubbar", "title": "AI Hub Bar", "version": version]]
        if experimental { params["capabilities"] = ["experimentalApi": true] }
        return request(id, "initialize", params)
    }

    /// Takes a message `codex queue` left out of the queue (`CodexQueue`): `{deleted: false}` when it is gone already.
    static func queueDelete(_ id: Int, thread: String, message: String) -> Data {
        request(id, "thread/queue/delete", ["threadId": thread, "queuedSubmissionId": message])
    }

    static func threadStart(_ id: Int, folder: String) -> Data {
        request(id, "thread/start", ["cwd": folder])
    }

    static func threadResume(_ id: Int, thread: String, folder: String) -> Data {
        request(id, "thread/resume", ["threadId": thread, "cwd": folder])
    }

    /// `settings` — the model, the effort and the mode chosen for the thread (`settings(model:…)`); they stay for later turns.
    static func turnStart(_ id: Int, thread: String, text: String, pictures: [URL] = [], settings: [String: Any] = [:]) -> Data {
        request(id, "turn/start", settings.merging(["threadId": thread, "input": input(text, pictures)]) { $1 })
    }

    /// A message into the answer in progress: read after the step Codex is on. Refused once that turn is over.
    static func turnSteer(_ id: Int, thread: String, turn: String, text: String, pictures: [URL] = []) -> Data {
        request(id, "turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input(text, pictures)])
    }

    private static func input(_ text: String, _ pictures: [URL]) -> [[String: Any]] {
        (text.isEmpty ? [] : [["type": "text", "text": text]]) + pictures.map { ["type": "localImage", "path": $0.path] }
    }

    static func turnInterrupt(_ id: Int, thread: String, turn: String) -> Data {
        request(id, "turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    // MARK: The field (HostedField), checked live against Codex 0.180.0 on 2027-01-02

    static func modelList(_ id: Int) -> Data { request(id, "model/list", [:]) }
    static func skillsList(_ id: Int, folder: String) -> Data { request(id, "skills/list", ["cwds": [folder]]) }

    /// What `turn/start` takes for a choice. A mode is Claude Code's name for it: «default» asks before a command and a
    /// file (read-only sandbox), «acceptEdits» writes in the folder without asking, «plan» only plans. `strict` — the
    /// person's own stricter policy, kept.
    static func settings(model: String?, effort: String?, mode: String?, strict: Bool = false) -> [String: Any] {
        var settings: [String: Any] = [:]
        if let model { settings["model"] = model }
        if let effort { settings["effort"] = effort }
        guard let mode, HostedField.modes.contains(mode) else { return settings }
        settings["approvalPolicy"] = strict && mode != "acceptEdits" ? "untrusted" : "on-request"
        settings["sandboxPolicy"] = ["type": mode == "acceptEdits" ? "workspaceWrite" : "readOnly"]
        // Its settings stand over the two above, so it goes only with a model named.
        if let model {
            settings["collaborationMode"] = ["mode": mode == "plan" ? "plan" : "default", "settings": [
                "model": model, "reasoning_effort": effort ?? NSNull(), "developer_instructions": NSNull(),
            ] as [String: Any]]
        }
        return settings
    }

    /// How a thread is set: the result of `thread/start` and `thread/resume`, or `thread/settings/updated`.
    struct Settings: Equatable, Sendable {
        var model: String?
        var effort: String?
        var mode: String?
        var strict = false
    }

    static func settings(_ result: Data?) -> Settings? {
        guard let result, let object = (try? JSONSerialization.jsonObject(with: result)) as? [String: Any] else { return nil }
        return settings(object, effort: "reasoningEffort", sandbox: "sandbox")
    }

    private static func settings(_ object: [String: Any], effort: String, sandbox: String) -> Settings {
        let policy = object["approvalPolicy"] as? String
        let mode: String? = switch (object[sandbox] as? [String: Any])?["type"] as? String {
        case _ where (object["collaborationMode"] as? [String: Any])?["mode"] as? String == "plan": "plan"
        case "dangerFullAccess": "bypassPermissions"
        case _ where policy == "never": "never"
        case "workspaceWrite" where policy != "untrusted": "acceptEdits"
        case "workspaceWrite", "readOnly": "default"
        default: nil
        }
        return Settings(model: object["model"] as? String, effort: object[effort] as? String, mode: mode, strict: policy == "untrusted")
    }

    /// The models of a `model/list` result; `defaults` — the effort each works with when none is chosen.
    static func models(_ result: Data) -> (models: [HostedField.Model], defaults: [String: String]) {
        let list = ((try? JSONSerialization.jsonObject(with: result)) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var defaults: [String: String] = [:]
        let models = list.filter { $0["hidden"] as? Bool != true }.compactMap { item -> HostedField.Model? in
            guard let id = item["model"] as? String ?? item["id"] as? String else { return nil }
            defaults[id] = item["defaultReasoningEffort"] as? String
            return HostedField.Model(id: id, resolved: nil, title: item["displayName"] as? String ?? id, about: item["description"] as? String ?? "",
                                     efforts: (item["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String })
        }
        return (models, defaults)
    }

    /// The skills of a `skills/list` result: Codex has no other commands here; each is called as `$name`.
    static func skills(_ result: Data) -> [HostedField.Command] {
        let folders = ((try? JSONSerialization.jsonObject(with: result)) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return folders.flatMap { $0["skills"] as? [[String: Any]] ?? [] }.filter { $0["enabled"] as? Bool != false }.compactMap { skill in
            (skill["name"] as? String).map { HostedField.Command(id: $0, about: skill["description"] as? String ?? "", hint: "") }
        }
    }

    /// The answer to an approval: allowed once, or declined (Codex goes on with the turn). A question's answers or no
    /// answer in time decline it too.
    static func decision(_ id: RequestID, _ decision: ApprovalDecision?) -> Data {
        let allow = if case .allow = decision { true } else { false }
        return result(id, ["decision": allow ? "accept" : "decline"])
    }

    /// The answer to `requestUserInput`: each question's id with its answer; an empty map when the person declined or
    /// the counts differ, and Codex goes on without them.
    static func answers(_ id: RequestID, ids: [String], _ decision: ApprovalDecision?) -> Data {
        var map: [String: Any] = [:]
        if case .answers(let answers) = decision, answers.count == ids.count {
            for (question, answer) in zip(ids, answers) { map[question] = ["answers": [answer]] }
        }
        return result(id, ["answers": map])
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }

    // MARK: Lines out

    /// The thread a `thread/start` or `thread/resume` result names.
    struct Thread: Equatable, Sendable {
        let id: String
        /// The rollout file (`~/.codex/sessions/…/rollout-….jsonl`); it appears after the first message.
        let path: String?
    }

    struct Approval: Equatable, Sendable {
        let id: RequestID
        let tool: String
        /// The command, or (for a file change) nothing: the files come from the item (`Event.files`).
        let summary: String
        let item: String
    }

    struct Questions: Equatable, Sendable {
        let id: RequestID
        /// Codex's ids of the questions, in order: the answers go back under them.
        let ids: [String]
        /// As they may be shown; nil when they don't fit a card (`ApprovalQuestion.fitted`).
        let shown: [ApprovalQuestion]?
    }

    enum Event: Equatable, Sendable {
        /// The answer to one of our requests: its result, or the error's message.
        case response(id: Int, result: Data?, error: String?)
        case approval(Approval)
        case questions(Questions)
        /// A request AI Hub Bar doesn't answer (MCP elicitation, a dynamic tool, sign-in): told so at once.
        case unsupported(id: RequestID, method: String)
        case turnStarted(turn: String)
        /// The answer ended: done, stopped or failed.
        case turnEnded(turn: String, failed: Bool)
        /// What Codex is doing now, for the session's row.
        case action(tool: String, target: String)
        /// A file change's item and its files, for the approval card that may follow.
        case files(item: String, paths: [String])
        /// The thread's model, effort or mode changed.
        case settings(Settings)
        /// A piece of what Codex is writing; `item` — the text it belongs to.
        case text(item: String, String)
        /// A plan is ready: the turn ends with it.
        case plan(String)
        case other
    }

    static func event(_ line: Substring) -> Event {
        guard let object = StreamJSON.object(line) else { return .other }
        let params = object["params"] as? [String: Any] ?? [:]
        if let method = object["method"] as? String {
            if let id = RequestID(object["id"]) { return request(id, method, params) }
            return notification(method, params)
        }
        guard let id = object["id"] as? Int else { return .other }
        if let error = object["error"] as? [String: Any] {
            return .response(id: id, result: nil, error: error["message"] as? String ?? "error")
        }
        let result = (object["result"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return .response(id: id, result: result ?? Data("{}".utf8), error: nil)
    }

    private static func request(_ id: RequestID, _ method: String, _ params: [String: Any]) -> Event {
        let item = params["itemId"] as? String ?? ""
        switch method {
        case "item/commandExecution/requestApproval":
            let command = params["command"] as? String ?? params["reason"] as? String ?? ""
            return .approval(Approval(id: id, tool: commandTool, summary: clip(command), item: item))
        case "item/fileChange/requestApproval":
            return .approval(Approval(id: id, tool: patchTool, summary: clip(params["reason"] as? String ?? ""), item: item))
        case "item/tool/requestUserInput":
            let list = params["questions"] as? [[String: Any]] ?? []
            let ids = list.map { $0["id"] as? String ?? "" }
            let questions = list.map { item in
                ApprovalQuestion(question: item["question"] as? String ?? "", header: item["header"] as? String, multi: false,
                                 options: (item["options"] as? [[String: Any]] ?? []).compactMap { option in
                                     (option["label"] as? String).map { ApprovalQuestion.Option(label: $0, description: option["description"] as? String) }
                                 })
            }
            return .questions(Questions(id: id, ids: ids, shown: ids.contains("") ? nil : ApprovalQuestion.fitted(questions)))
        default:
            return .unsupported(id: id, method: method)
        }
    }

    private static func notification(_ method: String, _ params: [String: Any]) -> Event {
        switch method {
        case "turn/started":
            return ((params["turn"] as? [String: Any])?["id"] as? String).map { .turnStarted(turn: $0) } ?? .other
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any], let id = turn["id"] as? String else { return .other }
            return .turnEnded(turn: id, failed: turn["status"] as? String == "failed")
        case "thread/settings/updated":
            guard let settings = params["threadSettings"] as? [String: Any] else { return .other }
            return .settings(self.settings(settings, effort: "effort", sandbox: "sandboxPolicy"))
        case "item/agentMessage/delta":
            guard let item = params["itemId"] as? String, let text = params["delta"] as? String else { return .other }
            return .text(item: item, text)
        case "item/completed":
            guard let item = params["item"] as? [String: Any], item["type"] as? String == "plan", let text = item["text"] as? String else { return .other }
            return .plan(text)
        case "item/started":
            guard let item = params["item"] as? [String: Any] else { return .other }
            switch item["type"] as? String {
            case "commandExecution":
                return .action(tool: commandTool, target: clip(item["command"] as? String ?? ""))
            case "fileChange":
                let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                return .files(item: item["id"] as? String ?? "", paths: paths)
            case "mcpToolCall":
                return .action(tool: item["tool"] as? String ?? "mcp", target: item["server"] as? String ?? "")
            case "webSearch":
                return .action(tool: "WebSearch", target: clip(item["query"] as? String ?? ""))
            default:
                return .other
            }
        default:
            return .other
        }
    }

    /// The thread of a `thread/start` / `thread/resume` result.
    static func thread(_ result: Data?) -> Thread? {
        guard let result, let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
              let thread = object["thread"] as? [String: Any], let id = thread["id"] as? String, !id.isEmpty else { return nil }
        return Thread(id: id, path: thread["path"] as? String)
    }

    /// The turn a `turn/start` result names.
    static func turn(_ result: Data?) -> String? {
        guard let result, let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any] else { return nil }
        return (object["turn"] as? [String: Any])?["id"] as? String
    }

    /// The files of a change, as the card shows them: the names, the first few.
    static func filesSummary(_ paths: [String]) -> String {
        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        let shown = names.prefix(3).joined(separator: ", ")
        return clip(names.count > 3 ? shown + " +\(names.count - 3)" : shown)
    }

    private static func clip(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(ApprovalRequest.summaryLimit))
    }
}
