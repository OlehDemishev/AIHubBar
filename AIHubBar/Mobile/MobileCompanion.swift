import Foundation

// Lumen on the phone (protocol README «The companion», AIHubBar-mobile docs/SPEC-companion-phone.md): the hub's
// companion in the `hub` row, a phone's question answered as the bubble's own are, its OpenAI voice for the phone.

extension Mobile {
    /// At most `most` in any hour for one key.
    struct HourlyLimit: Sendable {
        let most: Int
        private var taken: [String: [Date]] = [:]

        init(most: Int) { self.most = most }

        mutating func take(_ key: String, now: Date = .now) -> Bool {
            var recent = taken[key, default: []].filter { now.timeIntervalSince($0) < 3600 }
            guard recent.count < most else { return false }
            recent.append(now)
            taken[key] = recent
            return true
        }
    }

    /// `companion.ask`: a question with the phone's own conversation so far.
    struct CompanionAsk: Sendable, Equatable {
        struct Exchange: Sendable, Equatable {
            let q: String
            let a: String
        }

        let text: String
        let history: [Exchange]
        let detailed: Bool
        let voice: Bool

        static let longest = 2000
        static let historyLimit = 6
        static let historyQuestion = 1000
        static let historyAnswer = 3000
    }

    /// `companion` in the `hub` row.
    struct CompanionRow: Sendable, Equatable {
        var name: String
        var figure: String
        var answers: Bool
        var voice: String
    }

    /// How a question from away ended: the answer (its task apart), or the Mac's refusal code.
    enum CompanionOutcome: Sendable, Equatable {
        case answered(text: String, task: String?)
        case refused(code: String)
    }

    /// Lumen's side of the hub, given by the app (the tests give their own): the row, a question answered with the
    /// answer so far handed to `part`, and one piece of the answer in OpenAI's voice.
    struct CompanionSide: Sendable {
        var row: @MainActor @Sendable () -> CompanionRow?
        var ask: @MainActor @Sendable (CompanionAsk, _ part: @escaping @MainActor @Sendable (String) -> Void) async -> CompanionOutcome
        var speech: @Sendable (String) async -> Result<Data, CompanionTalk.Refusal>
    }

    /// Pieces of an answer go out at most this often (README: four a second).
    static let companionPartInterval: TimeInterval = 0.25
    /// Audio in one `companion.audio`: 44 KB, so its base64 and the envelope stay under 60 KB.
    static let companionAudioPart = 44_000
    /// An answer's text past this many UTF-8 bytes is cut at a sentence, so its frame stays under 60 KB.
    static let companionAnswerBytes = 40_000

    static func companionRow(_ row: CompanionRow) -> JSONOut {
        .object([
            ("name", .string(String(row.name.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(32)))), ("figure", .string(row.figure)), ("answers", .bool(row.answers)),
            ("voice", .string(row.voice)),
        ])
    }

    static func companionAnswer(_ text: String, done: Bool, task: String? = nil, error: String? = nil) -> JSONOut {
        var fields: [(String, JSONOut)] = [("text", .string(companionText(text))), ("done", .bool(done))]
        if let task, !task.isEmpty { fields.append(("task", .object([("text", .string(String(task.prefix(4000))))]))) }
        if let error { fields.append(("error", .object([("code", .string(companionCode(error)))]))) }
        return .object(fields)
    }

    static func companionAudio(_ data: String, n: Int, done: Bool, error: String? = nil) -> JSONOut {
        var fields: [(String, JSONOut)] = [
            ("data", .string(data)), ("format", .string("mp3")), ("n", .integer(Int64(n))), ("done", .bool(done)),
        ]
        if let error { fields.append(("error", .object([("code", .string(companionCode(error)))]))) }
        return .object(fields)
    }

    /// The audio in parts of base64 a frame can carry; one empty part for no audio.
    static func companionAudioParts(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [""] }
        return stride(from: 0, to: data.count, by: companionAudioPart).map {
            data[$0..<min($0 + companionAudioPart, data.count)].base64EncodedString()
        }
    }

    /// An answer that fits a frame: past the limit, cut after the last sentence that fits.
    static func companionText(_ text: String) -> String {
        guard text.utf8.count > companionAnswerBytes else { return text }
        var kept = ""
        for character in text {
            guard kept.utf8.count + String(character).utf8.count <= companionAnswerBytes else { break }
            kept.append(character)
        }
        if let end = kept.lastIndex(where: { ".!?…\n".contains($0) }) { kept = String(kept[...end]) }
        return kept
    }

    /// A refusal's code as the schema takes it (lower-case letters, digits, `_` and `-`, at most 40); a message in
    /// words (an error's description) is `failed`.
    static func companionCode(_ code: String) -> String {
        let scalars = Array(code.unicodeScalars)
        guard let first = scalars.first, ("a"..."z").contains(first), scalars.count <= 40,
              scalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }) else {
            return "failed"
        }
        return code
    }

    /// The phone's conversation as the prompt takes it: oldest first, at most what the Mac remembers.
    static func companionHistory(_ history: [CompanionAsk.Exchange], now: Date = .now) -> [CompanionExchange] {
        history.suffix(CompanionTalk.memory).map { CompanionExchange(question: $0.q, answer: $0.a, at: now) }
    }

    /// One piece of an answer said by OpenAI's voice with the Mac's OpenAI key (§5.2): `no_key` without one,
    /// `network` without an answer, `refused` when OpenAI says no.
    static func openAISpeech(_ text: String, voice: String, baseURL: String) async -> Result<Data, CompanionTalk.Refusal> {
        guard let key = await APIKeyStore.read(.openai), !key.isEmpty else { return .failure(.init(code: "no_key")) }
        guard let request = CompanionCloudSpeech.request(text: text, voice: voice, baseURL: baseURL, key: key) else {
            return .failure(.init(code: "refused"))
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                AppLog.error("Mobile: OpenAI's voice failed: \(CompanionCloudSpeech.failure(status: status, body: data))")
                return .failure(.init(code: "refused"))
            }
            return .success(data)
        } catch {
            return .failure(.init(code: "network"))
        }
    }
}

extension Mobile.Journal {
    /// A question to the companion from a phone or a linked computer (never the question itself).
    static func companionAsked(byVoice: Bool, detailed: Bool, from name: String) -> String {
        "Mobile: the companion asked \(byVoice ? "by voice" : "in text")\(detailed ? " for details" : "") from \(phone(name))"
    }
}

extension Mobile.HubHandler {
    /// A hub with no companion: `not_allowed` (README «The companion»).
    func stream(_ command: Mobile.HubCommand, from pairing: Mobile.PairingRecord,
                part: @escaping @Sendable (Mobile.MessageType, Mobile.JSONOut) async -> Void) async -> (Mobile.MessageType, Mobile.JSONOut) {
        (.reply, Mobile.reply(ok: false, error: "not_allowed"))
    }
}
