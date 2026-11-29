import Foundation
import Observation

/// The price list of «Экономика AI»: downloaded from models.dev when the window asks for it, kept for a day in
/// `model-prices.json`. Nothing is asked while the window stays closed, and nothing of the person's goes with the
/// request — it is a plain download of a public file.
@MainActor
@Observable
final class ModelPriceStore {
    private(set) var list: ModelPriceList?
    private(set) var isLoading = false
    /// Why the last download failed, in the person's language; the old list stays on screen.
    private(set) var failure: String?
    /// How fast the models answer, from OpenRouter with the person's key; nil without a key or before the first look.
    private(set) var speeds: ModelSpeedList?
    /// The person has an OpenRouter key in Settings (`HubLimits`, «hub-openrouter»); nil until looked.
    private(set) var hasSpeedKey: Bool?
    private(set) var isLoadingSpeeds = false

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let fetch: @Sendable () async throws -> Data
    @ObservationIgnored private let speedFileURL: URL
    /// Reads the person's OpenRouter key; nil when there is none.
    @ObservationIgnored private let speedKey: @Sendable () async -> String?
    /// GET with an optional bearer key.
    @ObservationIgnored private let get: @Sendable (URL, String?) async throws -> Data
    /// The demo copy asks no one for anything: it shows the sample it was given.
    @ObservationIgnored private var isDemo = false

    init(
        fileURL: URL = SessionFiles.supportDirectory.appending(path: "model-prices.json"),
        fetch: @escaping @Sendable () async throws -> Data = ModelPriceStore.download,
        speedFileURL: URL = SessionFiles.supportDirectory.appending(path: "model-speeds.json"),
        speedKey: @escaping @Sendable () async -> String? = { await APIKeyStore.read(account: "hub-openrouter") },
        get: @escaping @Sendable (URL, String?) async throws -> Data = ModelPriceStore.get
    ) {
        self.fileURL = fileURL
        self.fetch = fetch
        self.speedFileURL = speedFileURL
        self.speedKey = speedKey
        self.get = get
        if let data = try? Data(contentsOf: fileURL) {
            list = try? Self.decoder.decode(ModelPriceList.self, from: data)
        }
        if let data = try? Data(contentsOf: speedFileURL) {
            speeds = try? Self.decoder.decode(ModelSpeedList.self, from: data)
        }
    }

    func showDemo(_ list: ModelPriceList) {
        isDemo = true
        self.list = list
    }

    /// The window appeared: download when there is no list yet or it is a day old.
    func refreshIfStale(now: Date = .now) async {
        if list?.isStale(now: now) ?? true { await refresh(now: now) }
        if speeds?.isStale(now: now) ?? true { await refreshSpeeds(now: now) }
    }

    /// Asks OpenRouter how fast each priced model answers: its public model list to find the models, then each
    /// model's endpoints with the person's key, a few at a time. Only model names go out; nothing of the person's.
    func refreshSpeeds(now: Date = .now) async {
        guard !isLoadingSpeeds, !isDemo, let models = list?.models, !models.isEmpty else { return }
        guard let key = await speedKey() else {
            hasSpeedKey = false
            return
        }
        hasSpeedKey = true
        isLoadingSpeeds = true
        defer { isLoadingSpeeds = false }
        let get = self.get
        do {
            let catalog = try await get(ModelSpeedParser.modelsURL, nil)
            let slugs = await Task.detached { ModelSpeedParser.slugs(for: models, openRouterModels: catalog) }.value
            let hosts = Dictionary(uniqueKeysWithValues: models.map { ($0.id, APIProvider(rawValue: $0.provider).flatMap(ModelSpeedParser.openRouter)?.host ?? "") })
            var found: [String: ModelSpeed] = [:]
            let pairs = Array(slugs)
            for start in stride(from: 0, to: pairs.count, by: 6) {
                let batch = pairs[start..<min(start + 6, pairs.count)]
                await withTaskGroup(of: (String, ModelSpeed?).self) { group in
                    for (id, slug) in batch {
                        let host = hosts[id] ?? ""
                        group.addTask {
                            guard let data = try? await get(ModelSpeedParser.endpointsURL(slug), key) else { return (id, nil) }
                            return (id, ModelSpeedParser.speed(endpoints: data, host: host))
                        }
                    }
                    for await (id, speed) in group { if let speed { found[id] = speed } }
                }
            }
            guard !found.isEmpty else {
                AppLog.error("Model speeds: no figures for \(slugs.count) models")
                return
            }
            let fresh = ModelSpeedList(fetchedAt: now, speeds: ModelSpeedParser.withAliases(found, models: models))
            speeds = fresh
            if let encoded = try? Self.encoder.encode(fresh) { try? encoded.write(to: speedFileURL, options: .atomic) }
            AppLog.info("Model speeds: \(found.count) of \(models.count) models")
        } catch {
            AppLog.error("Model speeds: \(error.localizedDescription)")
        }
    }

    func refresh(now: Date = .now) async {
        guard !isLoading, !isDemo else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let data = try await fetch()
            let models = await Task.detached { ModelPriceParser.parse(data) }.value
            guard !models.isEmpty else {
                failure = String(localized: "Список цен пришёл в незнакомом виде.")
                AppLog.error("Model prices: nothing recognised in \(data.count) bytes")
                return
            }
            let fresh = ModelPriceList(fetchedAt: now, models: models)
            list = fresh
            failure = nil
            if let encoded = try? Self.encoder.encode(fresh) {
                try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? encoded.write(to: fileURL, options: .atomic)
            }
            AppLog.info("Model prices: \(models.count) models")
        } catch {
            failure = error.localizedDescription
            AppLog.error("Model prices: \(error.localizedDescription)")
        }
    }

    /// A JSON GET; the key, when given, goes only to OpenRouter's API.
    nonisolated static func get(_ url: URL, key: String?) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key, url.host == "openrouter.ai" { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    nonisolated static func download() async throws -> Data {
        var request = URLRequest(url: ModelPriceParser.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
