import Foundation

/// Lumen's web search through the other services' own server-side tools (SPEC-companion-acts §8, stage 2), as the
/// Anthropic API has it (`SkillReviewer.apiBody`): OpenAI's Responses API with its `web_search` tool, Gemini's
/// `generateContent` grounded with `google_search`. Checked against their docs on 2026-12-07.
///
/// The same rules as Anthropic's: only the search, no tool that fetches an address (it could carry the summary out);
/// the answer's shape asked for in the instructions only; what is written before a search dropped; the sites named
/// come from the service's own citations, never from the answer's words. The question goes whole, not streamed.
enum CompanionWebSearch {
    struct Answer: Equatable, Sendable {
        var text: String
        var inputTokens: Int
        var outputTokens: Int
        /// The service really searched (its own records say so, not the answer).
        var searched: Bool
        /// The sites the service cited, hosts only, three at most: empty when it did not search.
        var sources: [String]
    }

    static let openAIHost = "api.openai.com"
    static let gemini = "https://generativelanguage.googleapis.com/v1beta"

    /// The services that search, and only at their own address: a server put behind the same name in «Сервисы AI»
    /// (a proxy, a local one) gets the plain question. OpenRouter and the rest offer no search of their own.
    static func supports(_ provider: APIProvider, baseURL: String) -> Bool {
        let host = URL(string: baseURL.trimmingCharacters(in: .whitespaces))?.host()?.lowercased()
        return switch provider {
        case .openai: host == openAIHost
        case .google: host == "generativelanguage.googleapis.com"
        default: false
        }
    }

    // MARK: - The request

    /// OpenAI's Responses API: the search and nothing else, three calls at most, nothing kept on their side.
    static func openAIBody(system: String, user: String, model: String) -> [String: Any] {
        ["model": model, "instructions": system, "input": user, "store": false,
         "tools": [["type": "web_search"]], "max_tool_calls": SkillReviewer.searches]
    }

    /// Gemini's `generateContent` grounded with Google Search. It has no cap on searches: the model makes one or two.
    static func geminiBody(system: String, user: String) -> [String: Any] {
        ["systemInstruction": ["parts": [["text": system]]],
         "contents": [["role": "user", "parts": [["text": user]]]],
         "tools": [["google_search": [String: Any]()]]]
    }

    static func request(_ provider: APIProvider, key: String, model: String, system: String, user: String) -> URLRequest? {
        let url: URL?
        let body: [String: Any]
        switch provider {
        case .openai:
            url = URL(string: "https://\(openAIHost)/v1/responses")
            body = openAIBody(system: system, user: user, model: model)
        case .google:
            // The model's id as «Проверить» lists it; the native endpoint, not the OpenAI-style one, which has no search.
            let id = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
            guard let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !path.contains("/") else { return nil }
            url = URL(string: "\(gemini)/models/\(path):generateContent")
            body = geminiBody(system: system, user: user)
        default: return nil
        }
        guard let url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("AIHubBar", forHTTPHeaderField: "User-Agent")
        // The key in its header, never in the address.
        if provider == .google {
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: - The answer

    static func parse(_ data: Data, provider: APIProvider) -> Answer? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return switch provider {
        case .openai: openAIAnswer(root)
        case .google: geminiAnswer(root)
        default: nil
        }
    }

    /// `output`: `web_search_call` items and `message` items whose `output_text` carries `url_citation` annotations.
    /// The text is the messages' after the last search; the sites, their citations.
    static func openAIAnswer(_ root: [String: Any]) -> Answer? {
        let items = root["output"] as? [[String: Any]] ?? []
        let last = items.lastIndex { $0["type"] as? String == "web_search_call" }
        let parts = items.suffix(from: last.map { $0 + 1 } ?? 0)
            .filter { $0["type"] as? String == "message" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .filter { $0["type"] as? String == "output_text" }
        let text = parts.compactMap(uncited).joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let cited = parts.flatMap { $0["annotations"] as? [[String: Any]] ?? [] }
            .filter { $0["type"] as? String == "url_citation" }.compactMap { $0["url"] as? String }
        let usage = root["usage"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        return Answer(text: text, inputTokens: int("input_tokens"), outputTokens: int("output_tokens"),
                      searched: last != nil, sources: last == nil ? [] : CompanionFinds.hosts(cited))
    }

    /// An `output_text`'s text without the links its citations put in it («([site](https://…))»): the answer is plain
    /// text, the sites are named apart. A span is cut only when it holds an address; the indexes count characters.
    static func uncited(_ part: [String: Any]) -> String? {
        guard let text = part["text"] as? String else { return nil }
        var scalars = Array(text.unicodeScalars)
        let spans = (part["annotations"] as? [[String: Any]] ?? []).compactMap { note -> Range<Int>? in
            guard let start = (note["start_index"] as? NSNumber)?.intValue, let end = (note["end_index"] as? NSNumber)?.intValue,
                  0 <= start, start < end, end <= scalars.count else { return nil }
            return start..<end
        }
        var cut = scalars.count
        // From the end, so the indexes before stay right; one overlapping a span already cut is left.
        for span in spans.sorted(by: { $0.lowerBound > $1.lowerBound }) where span.upperBound <= cut {
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[span])
            guard String(piece).contains("http") else { continue }
            // A space left before the link goes with it.
            let from = span.lowerBound > 0 && scalars[span.lowerBound - 1] == " " ? span.lowerBound - 1 : span.lowerBound
            scalars.removeSubrange(from..<span.upperBound)
            cut = from
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// `candidates[0].content.parts[].text` (not the model's thoughts) and its `groundingMetadata`: searched when it
    /// names queries or sources. A source's `uri` is Google's redirect, so its site is the chunk's `title`, which
    /// carries the site's name; an address of the site itself is taken as it is.
    static func geminiAnswer(_ root: [String: Any]) -> Answer? {
        guard let candidate = (root["candidates"] as? [[String: Any]])?.first else { return nil }
        let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let grounding = candidate["groundingMetadata"] as? [String: Any] ?? [:]
        let queries = (grounding["webSearchQueries"] as? [String] ?? []).filter { !$0.isEmpty }
        let chunks = (grounding["groundingChunks"] as? [[String: Any]] ?? []).compactMap { $0["web"] as? [String: Any] }
        var sites: [String] = []
        for web in chunks {
            let uri = (web["uri"] as? String).flatMap(URL.init(string:))
            let direct = uri.flatMap { url in url.host()?.lowercased().hasSuffix("vertexaisearch.cloud.google.com") == false ? CompanionFinds.hosts([url.absoluteString]).first : nil }
            if let site = direct ?? (web["title"] as? String).flatMap(CompanionFinds.site), !sites.contains(site) { sites.append(site) }
        }
        let searched = !queries.isEmpty || !chunks.isEmpty
        let usage = root["usageMetadata"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        return Answer(text: text, inputTokens: int("promptTokenCount") + int("toolUsePromptTokenCount"),
                      outputTokens: int("candidatesTokenCount") + int("thoughtsTokenCount"),
                      searched: searched, sources: searched ? Array(sites.prefix(3)) : [])
    }

    // MARK: - Asking

    /// Asks with the search. A 400 or a 404 — the model or the account has no search (an older model, an organization
    /// that switched it off) — comes back as `refused`: the caller asks again the plain way, as the Anthropic path does.
    enum Outcome: Sendable {
        case answered(Answer)
        case refused
    }

    static func ask(_ provider: APIProvider, config: AIServicesConfig, system: String, user: String) async throws -> Outcome {
        guard let key = await APIKeyStore.read(provider), !key.isEmpty else { throw APIClient.APIError.noKey }
        guard let model = config.model(provider) else { throw APIClient.APIError.noModel }
        guard let request = request(provider, key: key, model: model, system: system, user: user) else { throw APIClient.APIError.badURL }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw APIClient.APIError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            // A refusal's words may name the key («key», «auth») without being about it: only 401 and 403 are.
            if status == 401 || status == 403, case .badKey = APICheck.from(status: status, body: data) { throw APIClient.APIError.badKey }
            if status == 400 || status == 404 {
                AppLog.info("Companion: \(provider.title) refused the web search (HTTP \(status): \(APIClient.errorMessage(data))), asked without it")
                return .refused
            }
            throw APIClient.APIError.http(status, APIClient.errorMessage(data))
        }
        guard let answer = parse(data, provider: provider) else { throw APIClient.APIError.emptyReply }
        return .answered(answer)
    }
}
