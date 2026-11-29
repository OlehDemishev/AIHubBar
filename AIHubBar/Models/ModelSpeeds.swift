import Foundation

/// «Время задачи» in «Экономика AI»: how fast each model answers, from OpenRouter's statistics of the last 30 minutes —
/// the median tokens per second and the median wait for the first token at the model's own provider.
///
/// OpenRouter gives these figures only with a key; the person's own key (Settings → «Сервисы AI» → «Другие») is used,
/// reading statistics costs no credits. Kept in `model-speeds.json` for a day, like the prices.
struct ModelSpeed: Codable, Equatable, Sendable {
    var tokensPerSecond: Double
    /// Seconds to the first token.
    var latency: Double
    /// False when the model's own provider isn't on OpenRouter and the figures are the median of other hosts.
    var ownProvider: Bool

    /// Seconds the model spends answering `tokens` over `steps` requests: a wait for each request and the output at
    /// the model's speed. The agent's tools and the person's pauses are not in it.
    func seconds(output tokens: Int, steps: Int) -> Double {
        Double(steps) * latency + Double(tokens) / max(tokensPerSecond, 0.1)
    }
}

struct ModelSpeedList: Codable, Equatable, Sendable {
    var fetchedAt: Date
    /// By `ModelPrice.id`.
    var speeds: [String: ModelSpeed]

    func isStale(now: Date) -> Bool { now.timeIntervalSince(fetchedAt) > ModelPriceList.lifetime }
}

enum ModelSpeedParser {
    static let modelsURL = URL(string: "https://openrouter.ai/api/v1/models")!
    static func endpointsURL(_ slug: String) -> URL { URL(string: "https://openrouter.ai/api/v1/models/\(slug)/endpoints")! }

    /// The app's providers: their author on OpenRouter and the name their own API has among a model's endpoints.
    static func openRouter(_ provider: APIProvider) -> (author: String, host: String)? {
        switch provider {
        case .anthropic: ("anthropic", "Anthropic")
        case .openai: ("openai", "OpenAI")
        case .google: ("google", "Google AI Studio")
        case .xai: ("x-ai", "xAI")
        case .deepseek: ("deepseek", "DeepSeek")
        case .mistral: ("mistralai", "Mistral")
        case .qwen: ("qwen", "Alibaba")
        case .kimi: ("moonshotai", "Moonshot AI")
        case .glm: ("z-ai", "Z.AI")
        case .minimax: ("minimax", "MiniMax")
        case .compatible: nil
        }
    }

    /// One way to write a model's name for both lists: lowercase, dots as hyphens, no `:variant`, no date at the end
    /// («claude-fable-5.2:batch» and «claude-fable-5-2-20261109» are one model).
    static func normalized(_ name: String) -> String {
        var text = name.lowercased()
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        text = text.replacingOccurrences(of: ".", with: "-")
        text = text.replacing(/-\d{4}-\d{2}-\d{2}$/, with: "").replacing(/-\d{8}$/, with: "")
        return text
    }

    /// OpenRouter's slug for each priced model it also lists, by `ModelPrice.id`.
    static func slugs(for models: [ModelPrice], openRouterModels data: Data) -> [String: String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let list = root["data"] as? [[String: Any]] else { return [:] }
        var byName: [String: String] = [:]
        // A provider also sells others' models (Kimi and GLM at Alibaba, DeepSeek at Mistral): such a model is found
        // under its own author when the name is one author's only; its speed is still read at the provider's host.
        var anyAuthor: [String: Set<String>] = [:]
        for entry in list {
            guard let id = entry["id"] as? String, !id.contains(":") else { continue }
            let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let name = normalized(parts[1])
            byName["\(parts[0])/\(name)"] = id
            anyAuthor[name, default: []].insert(id)
        }
        var found: [String: String] = [:]
        for model in models {
            guard let provider = APIProvider(rawValue: model.provider), let author = openRouter(provider)?.author else { continue }
            var name = normalized(model.model)
            if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
            if let slug = byName["\(author)/\(name)"] {
                found[model.id] = slug
            } else if let others = anyAuthor[name], others.count == 1, let slug = others.first {
                found[model.id] = slug
            }
        }
        return found
    }

    /// The speed of one model from its endpoints: the own provider's medians when it is there, else the median over
    /// the hosts that have figures. nil when none has.
    static func speed(endpoints data: Data, host: String) -> ModelSpeed? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let endpoints = (root["data"] as? [String: Any])?["endpoints"] as? [[String: Any]] else { return nil }
        func p50(_ value: Any?) -> Double? { ((value as? [String: Any])?["p50"] as? NSNumber)?.doubleValue }
        let measured: [(host: String, tps: Double, latency: Double)] = endpoints.compactMap { endpoint in
            guard let tps = p50(endpoint["throughput_last_30m"]), tps > 0, let latency = p50(endpoint["latency_last_30m"]), latency >= 0 else { return nil }
            return ((endpoint["provider_name"] as? String) ?? "", tps, latency / 1000)
        }
        let own = measured.filter { $0.host.caseInsensitiveCompare(host) == .orderedSame }
        let chosen = own.isEmpty ? measured : own
        guard !chosen.isEmpty else { return nil }
        return ModelSpeed(tokensPerSecond: median(chosen.map(\.tps)), latency: median(chosen.map(\.latency)), ownProvider: !own.isEmpty)
    }

    /// An alias such as «Ministral 3 3B (latest)» answers as fast as the model of the same name without the mark.
    static func withAliases(_ speeds: [String: ModelSpeed], models: [ModelPrice]) -> [String: ModelSpeed] {
        var result = speeds
        let byName = Dictionary(models.compactMap { model in speeds[model.id].map { ("\(model.provider)\n\(model.name)", $0) } }, uniquingKeysWith: { first, _ in first })
        for model in models where result[model.id] == nil && model.name.hasSuffix("(latest)") {
            let base = model.name.dropLast("(latest)".count).trimmingCharacters(in: .whitespaces)
            if let speed = byName["\(model.provider)\n\(base)"] { result[model.id] = speed }
        }
        return result
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
