import Foundation

/// Sending a review request (`SkillReview.request`) to a model and getting the text back. Port of
/// `desktop/skill-catalog/src/reviewer.rs`. Two ways, both with no tools:
///
/// - Claude Code, `claude -p`: the person's own subscription. `--tools ""` gives the model nothing to act with,
///   `--setting-sources ""` and `--strict-mcp-config` keep the person's hooks, settings and MCP servers out,
///   `--no-session-persistence` keeps no transcript, and it runs in an empty folder so no CLAUDE.md is read. The
///   instructions go in a file and the skill on stdin: nothing of the skill is on a command line.
/// - The Anthropic API with the person's key (Settings → «Сервисы AI»), structured output fixing the answer's shape.
///
/// Either answer is then read strictly by `SkillReview.parse`.
enum SkillReviewer {
    /// The model asked unless the person chose another.
    static let defaultModel = "claude-opus-5-5"
    static let timeout: Duration = .seconds(600)
    static let api = URL(string: "https://api.anthropic.com/v1/messages")!

    struct Answer: Equatable, Sendable {
        var text: String
        var model: String
        var inputTokens: Int
        var outputTokens: Int
        /// The model looked on the web for it (`Prompt.web`).
        var searched = false
    }

    /// The answer's shape for the API's structured output. The strict reading afterwards stays: the answer is untrusted.
    static var schema: [String: Any] {
        let severity: [String: Any] = ["type": "string", "enum": ["low", "medium", "high", "critical"]]
        let finding: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["file", "line", "severity", "title", "explanation"],
            "properties": ["file": ["type": "string"], "line": ["type": "integer"], "severity": severity, "title": ["type": "string"], "explanation": ["type": "string"]],
        ]
        return [
            "type": "object", "additionalProperties": false, "required": ["verdict", "summary", "findings"],
            "properties": ["verdict": ["type": "string", "enum": ["safe", "review", "dangerous"]], "summary": ["type": "string"], "findings": ["type": "array", "items": finding]],
        ]
    }

    /// One request to a model: standing instructions, the data, and the answer's shape. A review is one; the plain-words
    /// search and the translations (`SkillAsk`) are others.
    struct Prompt: Equatable, Sendable {
        var system: String
        var user: String
        /// The answer's JSON schema, serialized (a dictionary is not `Sendable`).
        var schema: Data
        var effort = "high"
        var maxTokens = 16000
        /// The API tries its fallback model on a refusal. Not for Haiku, which has none.
        var fallbacks = true
        /// The model may search the web: Claude Code's web search tool and nothing else, the API's server-side search.
        /// Only Lumen's conversation asks for it (SPEC-companion-acts §3); a review never does.
        var web = false
        /// A JPEG that goes with the question: Lumen's one picture of the screen (SPEC-companion-acts §7). Never written to disk.
        var picture: Data?
    }

    /// How many searches one answer may make.
    static let searches = 3

    static func prompt(_ request: SkillReview.Request) -> Prompt {
        Prompt(system: request.system, user: request.user, schema: (try? JSONSerialization.data(withJSONObject: schema)) ?? Data())
    }

    /// The Messages API request body. Thinking stays as the model has it (adaptive); a review's effort is high, since a
    /// missed attack costs more than the tokens. On a refusal the API tries the fallback model in the same call.
    static func apiBody(_ prompt: Prompt, model: String) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": prompt.maxTokens,
            "system": prompt.system,
            "messages": [["role": "user", "content": content(prompt)]],
            "output_config": ["effort": prompt.effort, "format": ["type": "json_schema", "schema": (try? JSONSerialization.jsonObject(with: prompt.schema)) ?? [:]]],
        ]
        if prompt.web {
            // The basic search every model has, called directly. Its answers always carry citations, which the fixed
            // answer shape does not go with: the shape is then only asked for in the instructions, as with Claude Code.
            body["tools"] = [["type": "web_search_20250305", "name": "web_search", "max_uses": searches]]
            body["output_config"] = ["effort": prompt.effort]
        }
        if prompt.fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The question as the Messages API takes it: plain text, or the picture and the text after it.
    static func content(_ prompt: Prompt) -> Any {
        guard let picture = prompt.picture else { return prompt.user }
        return [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": picture.base64EncodedString()]],
                ["type": "text", "text": prompt.user]] as [[String: Any]]
    }

    /// What Claude Code reads on its input: the text, or — with a picture — one user message as a line of JSON
    /// (`--input-format stream-json`). The picture goes in the message itself: Claude Code gets no tool to read files.
    static func claudeInput(_ prompt: Prompt) -> Data {
        guard prompt.picture != nil else { return Data(prompt.user.utf8) }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": content(prompt)]]
        return ((try? JSONSerialization.data(withJSONObject: line)) ?? Data()) + Data("\n".utf8)
    }

    static func apiBody(_ request: SkillReview.Request, model: String) -> [String: Any] { apiBody(prompt(request), model: model) }

    /// The text of an API answer, or a short reason. A refusal or an answer cut at the token limit is no answer.
    static func apiAnswer(_ body: Data, model: String) -> Swift.Result<Answer, SkillCatalog.Refusal> {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return .failure(.init(code: "unreadable")) }
        switch root["stop_reason"] as? String {
        case "refusal": return .failure(.init(code: "refusal"))
        case "max_tokens": return .failure(.init(code: "too-long"))
        default: break
        }
        let blocks = (root["content"] as? [[String: Any]]) ?? []
        // What is written before a search («I'll look») is not the answer: the text after the last one is.
        let last = blocks.lastIndex { $0["type"] as? String == "server_tool_use" }
        let text = blocks.suffix(from: last.map { $0 + 1 } ?? 0).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        let usage = root["usage"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        return .success(Answer(text: text, model: root["model"] as? String ?? model,
                               inputTokens: int("input_tokens") + int("cache_creation_input_tokens") + int("cache_read_input_tokens"), outputTokens: int("output_tokens"),
                               searched: last != nil))
    }

    /// Asks the Anthropic API. The key is sent in its header and nowhere else, never logged.
    static func viaAPI(_ request: SkillReview.Request, key: String, model: String) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        await viaAPI(prompt(request), key: key, model: model)
    }

    /// `onText`: the text so far, each time it grows — the answer is streamed (Lumen's bubble, SPEC-companion §5.2).
    static func viaAPI(_ prompt: Prompt, key: String, model: String,
                       onText: (@Sendable (String) -> Void)? = nil) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        let result = await send(prompt, key: key, model: model, onText: onText)
        // An organization may have web search switched off in the Console (a 400): the question is asked again without it.
        if prompt.web, case .failure(let refusal) = result, refusal.code.hasPrefix("HTTP 400") {
            var plain = prompt
            plain.web = false
            return await send(plain, key: key, model: model, onText: onText)
        }
        return result
    }

    private static func send(_ prompt: Prompt, key: String, model: String,
                             onText: (@Sendable (String) -> Void)?) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        var http = URLRequest(url: api, timeoutInterval: 600)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue("AIHubBar", forHTTPHeaderField: "User-Agent")
        http.setValue(key, forHTTPHeaderField: "x-api-key")
        http.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if prompt.fallbacks { http.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        var body = apiBody(prompt, model: model)
        if let onText {
            body["stream"] = true
            http.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return await streamAPI(http, model: model, onText: onText)
        }
        http.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: http), let status = (response as? HTTPURLResponse)?.statusCode else {
            return .failure(.init(code: "network"))
        }
        switch status {
        case 200..<300: return apiAnswer(data, model: model)
        case 401, 403: return .failure(.init(code: "bad-key"))
        default:
            let message = APIClient.errorMessage(data)
            return .failure(.init(code: "HTTP \(status)" + (message.isEmpty ? "" : ": \(message)")))
        }
    }

    /// The API's answer as server-sent events; the text so far goes to `onText` as it grows.
    private static func streamAPI(_ http: URLRequest, model: String,
                                  onText: @Sendable (String) -> Void) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: http), let status = (response as? HTTPURLResponse)?.statusCode else {
            return .failure(.init(code: "network"))
        }
        guard (200..<300).contains(status) else {
            if status == 401 || status == 403 { return .failure(.init(code: "bad-key")) }
            var data = Data()
            do { for try await byte in bytes { data.append(byte) } } catch {}
            let message = APIClient.errorMessage(data)
            return .failure(.init(code: "HTTP \(status)" + (message.isEmpty ? "" : ": \(message)")))
        }
        var tally = CompanionStream.Tally(model: model)
        do {
            for try await line in bytes.lines where tally.read(event: line) { onText(tally.text) }
        } catch {
            return .failure(.init(code: "network"))
        }
        return tally.answer
    }

    /// `claude`'s arguments. The skill itself is not among them: it goes on stdin. `streaming`: the answer as it is
    /// written, line by line (`stream-json` needs `--verbose` with `-p`).
    /// `web`: the one tool it gets is the web search — not the fetch, whose address could carry the question's data out.
    static func claudeArguments(systemFile: String, model: String, streaming: Bool = false, web: Bool = false, picture: Bool = false) -> [String] {
        ["-p", "--tools", web ? "WebSearch" : ""] + (web ? ["--allowedTools", "WebSearch"] : [])
            + (picture ? ["--input-format", "stream-json"] : [])
            + ["--output-format", streaming ? "stream-json" : "json"] + (streaming ? ["--verbose", "--include-partial-messages"] : [])
            + ["--no-session-persistence", "--setting-sources", "", "--strict-mcp-config",
               "--disable-slash-commands", "--model", model, "--system-prompt-file", systemFile]
    }

    /// The text of `claude -p --output-format json`'s one result object.
    static func claudeAnswer(_ stdout: String, model: String) -> Swift.Result<Answer, SkillCatalog.Refusal> {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(stdout.trimmingCharacters(in: .whitespacesAndNewlines).utf8))) as? [String: Any] else {
            return .failure(.init(code: "unreadable"))
        }
        if root["is_error"] as? Bool == true || (root["subtype"] as? String).map({ $0 != "success" }) == true {
            return .failure(.init(code: String(((root["result"] as? String) ?? "error").prefix(200))))
        }
        let usage = root["usage"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        // When a model declined and Claude Code fell back to another, both are listed: the one that wrote the answer is
        // the one that wrote the most.
        let used = (root["modelUsage"] as? [String: [String: Any]])?.max { a, b in
            ((a.value["outputTokens"] as? NSNumber)?.intValue ?? 0) < ((b.value["outputTokens"] as? NSNumber)?.intValue ?? 0)
        }?.key ?? model
        return .success(Answer(text: root["result"] as? String ?? "", model: used,
                               inputTokens: int("input_tokens") + int("cache_creation_input_tokens") + int("cache_read_input_tokens"), outputTokens: int("output_tokens")))
    }

    /// Asks Claude Code. `scratch` is a folder of the app's own, emptied for each review.
    static func viaClaude(_ request: SkillReview.Request, program: String, scratch: URL, model: String) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        await viaClaude(prompt(request), program: program, scratch: scratch, model: model)
    }

    static func viaClaude(_ prompt: Prompt, program: String, scratch: URL, model: String,
                          onText: (@Sendable (String) -> Void)? = nil) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        let manager = FileManager.default
        try? manager.removeItem(at: scratch)
        defer { try? manager.removeItem(at: scratch) }
        let folder = scratch.appending(path: "work")
        let systemFile = scratch.appending(path: "instructions.txt")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try prompt.system.write(to: systemFile, atomically: true, encoding: .utf8)
        } catch {
            return .failure(.init(code: error.localizedDescription))
        }
        do {
            var box: CompanionStream.Box?
            var lines: (@Sendable (String) -> Void)?
            // A picture is sent as a stream of messages, and Claude Code then answers as a stream too.
            let silent: @Sendable (String) -> Void = { _ in }
            let onText: (@Sendable (String) -> Void)? = onText ?? (prompt.picture == nil ? nil : silent)
            if let onText {
                let tally = CompanionStream.Box(model: model)
                box = tally
                lines = { line in
                    if let text = tally.read(claude: line) { onText(text) }
                }
            }
            let result = try await ProcessRunner.run(program, claudeArguments(systemFile: systemFile.path, model: model, streaming: onText != nil, web: prompt.web, picture: prompt.picture != nil),
                                                     currentDirectory: folder, input: claudeInput(prompt), timeout: timeout, stdoutLines: lines)
            if let box {
                guard let line = box.result else { return .failure(.init(code: "unreadable")) }
                return claudeAnswer(line, model: model).map { answer in
                    var answer = answer
                    answer.searched = box.searched
                    return answer
                }
            }
            return claudeAnswer(result.stdoutText, model: model)
        } catch ProcessError.timedOut {
            return .failure(.init(code: "timeout"))
        } catch {
            return .failure(.init(code: "no-claude"))
        }
    }

    /// Who reviews: Claude Code when it is installed (the person's subscription, no key), else the Anthropic API with
    /// the key kept in Settings → «Сервисы AI».
    enum Who: Equatable, Sendable {
        case claudeCode(String)
        case api(String)

        var via: String {
            switch self {
            case .claudeCode: "claude-code"
            case .api: "api"
            }
        }
    }

    /// Sends a prompt the way `who` can: Claude Code in an empty folder of its own, or the API.
    static func ask(_ prompt: Prompt, who: Who, model: String, scratch: URL,
                    onText: (@Sendable (String) -> Void)? = nil) async -> Swift.Result<Answer, SkillCatalog.Refusal> {
        switch who {
        case .claudeCode(let program): await viaClaude(prompt, program: program, scratch: scratch, model: model, onText: onText)
        case .api(let key): await viaAPI(prompt, key: key, model: model, onText: onText)
        }
    }

    static func who() async -> Who? {
        if let claude = AgentLocator.detect("claude") { return .claudeCode(claude) }
        if let key = await APIKeyStore.read(.anthropic), !key.trimmingCharacters(in: .whitespaces).isEmpty { return .api(key) }
        return nil
    }

    /// Whether anything can review, without reading the key (no Keychain prompt): `claude-code`, `api` or nil.
    static func available() async -> String? {
        if AgentLocator.detect("claude") != nil { return "claude-code" }
        return await APIKeyStore.exists(.anthropic) ? "api" : nil
    }

    /// The interface language's English name, for the reviewer's explanations: «Russian», «German».
    static var languageName: String {
        Locale(identifier: "en").localizedString(forIdentifier: languageCode) ?? "English"
    }

    /// The interface language's code: «ru», «pt-BR».
    static var languageCode: String { Bundle.main.preferredLocalizations.first ?? "en" }
}
