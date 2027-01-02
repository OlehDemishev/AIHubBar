import Foundation
import Observation

/// API keys in the login Keychain, service «AI Hub Bar API key», account = provider. Written and read with Apple's
/// `security` tool, like the Claude Code token: its Keychain permission survives AI Hub Bar rebuilds. The key goes
/// to `security` on stdin, never as an argument (arguments are visible to other processes), and is never logged.
enum APIKeyStore {
    static let service = "AI Hub Bar API key"

    enum KeyError: LocalizedError, Equatable {
        case invalid
        case failed(Int32)

        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Ключ выглядит неправильно: только латиница, цифры и . _ - ~ + / = :, от 8 символов")
            case let .failed(code): String(localized: "Связка ключей не сохранила ключ (код \(code))")
            }
        }
    }

    /// Keys are plain tokens; anything else (spaces, quotes) is a copy-paste accident and would also break
    /// `security -i` parsing.
    static func isValid(_ key: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-~+/=:")
        return (8...512).contains(key.count) && key.unicodeScalars.allSatisfy(allowed.contains)
    }

    static func save(_ key: String, for provider: APIProvider) async throws {
        try await save(key, account: provider.rawValue, label: provider.title)
    }

    static func read(_ provider: APIProvider) async -> String? { await read(account: provider.rawValue) }

    /// Whether a key is stored, without reading it (no Keychain prompt).
    static func exists(_ provider: APIProvider) async -> Bool { await exists(account: provider.rawValue) }

    static func delete(_ provider: APIProvider) async { await delete(account: provider.rawValue) }

    // Any secret of AI Hub Bar's: the account names it (a provider, `telegram-approvals`).

    /// `journal: false` — the app's own copy of a key it already had, nothing the person did.
    static func save(_ key: String, account: String, label: String, journal: Bool = true) async throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid(key) else { throw KeyError.invalid }
        let command = "add-generic-password -U -s \"\(service)\" -a \(account) -l \"AI Hub Bar: \(label)\" -w \(key)\n"
        let result = try await ProcessRunner.run("/usr/bin/security", ["-i"], input: Data(command.utf8), timeout: .seconds(60))
        guard result.exitCode == 0, !result.stderrText.contains("error") else { throw KeyError.failed(result.exitCode) }
        AppLog.info("Key saved for \(account)")
        if journal { ActionJournal.record(.keyChanged, title: account, result: .on) }
    }

    /// A key stored before 1.0 under «ClaudePult API key» is copied to the new service the first time it is read. The
    /// old item stays: an older AI Hub Bar on this Mac still reads it (on 2026-12-02 a build of this version beside
    /// the installed 0.16 took its Telegram keys away). Deleting a key removes both.
    static func read(account: String) async -> String? {
        if case let .found(key) = await look(account: account) { key } else { nil }
    }

    /// What the Keychain says about a key. «Not there» and «couldn't be read» (locked, refused, no answer in time) are
    /// different things for a key that would otherwise be made anew: a new one breaks what hangs on the old.
    enum Lookup: Equatable, Sendable {
        case found(String)
        case missing
        case unreadable
    }

    static func look(account: String) async -> Lookup {
        let current = await find(service: service, account: account)
        guard current == .missing else { return current }
        let old = await find(service: LegacyNames.keychainService, account: account)
        if case let .found(key) = old, (try? await save(key, account: account, label: account, journal: false)) != nil {
            AppLog.info("Key for \(account) copied from the ClaudePult Keychain item")
        }
        return old
    }

    /// `security`'s answer: 44 (errSecItemNotFound) is the only «no such key»; an empty one is as good as none.
    static func lookup(exitCode: Int32, output: String) -> Lookup {
        guard exitCode == 0 else { return exitCode == 44 ? .missing : .unreadable }
        let key = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? .missing : .found(key)
    }

    static func exists(account: String) async -> Bool {
        for name in [service, LegacyNames.keychainService] {
            guard let result = try? await ProcessRunner.run(
                "/usr/bin/security", ["find-generic-password", "-s", name, "-a", account], timeout: .seconds(20)
            ) else { continue }
            if result.exitCode == 0 { return true }
        }
        return false
    }

    static func delete(account: String) async {
        await remove(service: service, account: account)
        await remove(service: LegacyNames.keychainService, account: account)
        AppLog.info("Key deleted for \(account)")
        ActionJournal.record(.keyChanged, title: account, result: .off)
    }

    private static func find(service: String, account: String) async -> Lookup {
        guard let result = try? await ProcessRunner.run(
            "/usr/bin/security", ["find-generic-password", "-s", service, "-a", account, "-w"], timeout: .seconds(120)
        ) else { return .unreadable }
        return lookup(exitCode: result.exitCode, output: result.stdoutText)
    }

    private static func remove(service: String, account: String) async {
        _ = try? await ProcessRunner.run(
            "/usr/bin/security", ["delete-generic-password", "-s", service, "-a", account], timeout: .seconds(20)
        )
    }
}

/// Which services are usable on this Mac: installed agents with versions, stored API keys, check results.
@MainActor
@Observable
final class AIServiceStore {
    struct AgentInfo: Equatable, Sendable {
        var path: String
        var version: String?
    }

    private(set) var agents: [AgentKind: AgentInfo] = [:]
    private(set) var hasKey: Set<APIProvider> = []
    private(set) var checks: [APIProvider: APICheck] = [:]
    private(set) var checking: Set<APIProvider> = []
    private(set) var isScanning = false
    /// At least one scan finished — until then «nothing found» would be premature.
    private(set) var hasScanned = false

    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Services a mode can pick: installed agents, APIs with a key (or the local server). Claude Code also while nothing is
    /// known yet, or there is nothing else.
    var available: [AIService] {
        let others = othersAvailable
        return (agents[.claudeCode] != nil || !hasScanned || others.isEmpty ? [.claudeCode] : []) + others
    }

    private var othersAvailable: [AIService] {
        var services: [AIService] = []
        services += AgentKind.allCases.filter { $0 != .claudeCode && agents[$0] != nil }.map(AIService.agent)
        services += APIProvider.allCases.filter { hasKey.contains($0) || ($0 == .compatible && checks[$0] != nil) }.map(AIService.api)
        return services
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        agents = await Self.findAgents()
        hasKey = await Self.storedKeys()
        hasScanned = true
    }

    nonisolated static func findAgents() async -> [AgentKind: AgentInfo] {
        var found: [AgentKind: AgentInfo] = [:]
        for kind in AgentKind.allCases {
            let path = kind.detect()
            guard let path else { continue }
            let result = try? await ProcessRunner.run(path, kind.versionArguments, timeout: .seconds(10))
            let version = result.flatMap { $0.exitCode == 0 ? $0.stdoutText : nil }.flatMap(kind.version(fromOutput:))
            found[kind] = AgentInfo(path: path, version: version)
        }
        return found
    }

    nonisolated static func storedKeys() async -> Set<APIProvider> {
        var keys: Set<APIProvider> = []
        for provider in APIProvider.allCases where await APIKeyStore.exists(provider) { keys.insert(provider) }
        return keys
    }

    func saveKey(_ key: String, for provider: APIProvider) async throws {
        try await APIKeyStore.save(key, for: provider)
        hasKey.insert(provider)
        checks[provider] = nil
        await check(provider)
    }

    func deleteKey(_ provider: APIProvider) async {
        await APIKeyStore.delete(provider)
        hasKey.remove(provider)
        checks[provider] = nil
    }

    /// Lists the provider's models — a request that costs no tokens.
    func check(_ provider: APIProvider) async {
        checking.insert(provider)
        defer { checking.remove(provider) }
        let result = await Self.check(provider, baseURL: settings.aiServices.baseURL(provider))
        checks[provider] = result
        if case let .ok(models) = result, let first = models.first,
           settings.aiServices.model(provider).map({ !models.contains($0) }) ?? true {
            settings.aiServices.models[provider.rawValue] = Self.preferredModel(models, provider: provider) ?? first
        }
    }

    nonisolated static func check(_ provider: APIProvider, baseURL: String) async -> APICheck {
        let key = await APIKeyStore.read(provider)
        if provider.keyRequired, key == nil { return .noKey }
        guard let request = provider.modelsRequest(baseURL: baseURL, key: key) else { return .failed(String(localized: "Неверный адрес сервера")) }
        let result: APICheck
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            result = provider.check(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            result = .failed(provider == .compatible ? String(localized: "Сервер не отвечает — запущен ли он?") : String(localized: "Нет связи"))
        }
        AppLog.info("API check \(provider.rawValue): \(result.text)")
        return result
    }

    /// A sensible default from a list: not an embedding / audio / image model.
    nonisolated static func preferredModel(_ models: [String], provider: APIProvider? = nil) -> String? {
        if let known = provider?.knownModels.first(where: models.contains) { return known }
        let skip = ["embed", "tts", "whisper", "audio", "image", "dall-e", "moderation", "transcribe", "realtime", "search"]
        return models.first { model in !skip.contains { model.lowercased().contains($0) } }
    }
}
