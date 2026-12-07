import Foundation

/// «It remembers a no» (docs/specs/SPEC-companion-acts.md §6): what the person keeps waving away. Three bubbles of one
/// kind closed right after they appear, in a day — it asks once whether to stop showing them; cut off while speaking
/// three times in a day — it offers to answer in the bubble only. The same thing is never asked twice in a week.
/// Pure, for the tests; kept in the app's preferences.
nonisolated struct CompanionHabits: Codable, Equatable, Sendable {
    enum Offer: Equatable, Sendable {
        /// «… больше не показывать?»
        case hide(NotchEventKind)
        /// «Отвечать только в пузыре?»
        case bubbleOnly

        var key: String {
            switch self {
            case .hide(let kind): "hide:\(kind.rawValue)"
            case .bubbleOnly: "bubbleOnly"
            }
        }

        var question: String {
            switch self {
            case .hide(let kind): String(localized: "«\(kind.title)» — больше не показывать?")
            case .bubbleOnly: String(localized: "Отвечать только в пузыре, без голоса?")
            }
        }
    }

    /// A bubble closed this soon after it appeared was not wanted. (The spec says a second; a click takes longer.)
    static let quick: TimeInterval = 3
    static let times = 3
    static let day: TimeInterval = 24 * 3600
    static let week: TimeInterval = 7 * day

    private(set) var closes: [String: [Date]] = [:]
    private(set) var interruptions: [Date] = []
    private(set) var asked: [String: Date] = [:]

    /// A bubble of `kind` was closed by hand after `shownFor` seconds.
    mutating func closed(_ kind: NotchEventKind, shownFor: TimeInterval, now: Date) -> Offer? {
        guard shownFor <= Self.quick else { return nil }
        let recent = (closes[kind.rawValue] ?? []).filter { now.timeIntervalSince($0) < Self.day } + [now]
        closes[kind.rawValue] = recent
        guard recent.count >= Self.times else { return nil }
        closes[kind.rawValue] = []
        return ask(.hide(kind), now: now)
    }

    /// Its voice was cut off: by its name, by «стоп», by Esc.
    mutating func interrupted(now: Date) -> Offer? {
        interruptions = interruptions.filter { now.timeIntervalSince($0) < Self.day } + [now]
        guard interruptions.count >= Self.times else { return nil }
        interruptions = []
        return ask(.bubbleOnly, now: now)
    }

    private mutating func ask(_ offer: Offer, now: Date) -> Offer? {
        asked = asked.filter { now.timeIntervalSince($0.value) < Self.week }
        guard asked[offer.key] == nil else { return nil }
        asked[offer.key] = now
        return offer
    }

    static func load(from defaults: UserDefaults = .standard) -> CompanionHabits {
        defaults.data(forKey: StorageKey.companionHabits).flatMap { try? JSONDecoder().decode(CompanionHabits.self, from: $0) } ?? CompanionHabits()
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: StorageKey.companionHabits) }
    }
}

/// «Звуки» (§6): a short sound instead of words for the three events a person waits for.
nonisolated enum CompanionSound {
    /// A macOS system sound's name; nil — this kind makes none.
    static func name(for kind: NotchEventKind) -> String? {
        switch kind {
        case .request: "Ping"
        case .waiting: "Pop"
        case .done, .background: "Glass"
        default: nil
        }
    }
}

/// «Прочитай» (§6): a whole text read with its voice — a selection through the macOS Service, the clipboard, a dropped
/// text or text file. The text goes to the voice only, never to the model.
nonisolated enum CompanionReading {
    /// The most it reads at once, and a piece handed to the voice: a cloud voice takes a short text at a time.
    static let longest = 20_000
    static let piece = 600
    /// A file bigger than this is not a text to read aloud.
    static let largestFile = 1_000_000

    /// The text in pieces of whole sentences, in order; nothing for an empty text.
    static func pieces(_ text: String, longest: Int = longest, piece: Int = piece) -> [String] {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format && ($0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t")
        }))
        let whole = String(visible.prefix(longest)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !whole.isEmpty else { return [] }
        var pieces: [String] = []
        var current = ""
        func flush() {
            let line = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { pieces.append(line) }
            current = ""
        }
        whole.enumerateSubstrings(in: whole.startIndex..., options: [.bySentences, .substringNotRequired]) { _, _, enclosing, _ in
            var sentence = Substring(whole[enclosing])
            if current.count + sentence.count > piece { flush() }
            // A sentence longer than a piece is cut at spaces.
            while sentence.count > piece {
                let head = sentence.prefix(piece)
                let cut = head.lastIndex(of: " ") ?? head.endIndex
                current = String(sentence[..<cut])
                flush()
                sentence = sentence[cut...]
            }
            current += sentence
        }
        flush()
        return pieces
    }

    /// A text this long read by a paid voice is worth a word about its price.
    static let pricey = 1000

    /// The bubble's line while it reads: that it reads, that it is only the beginning, and — for a long text with a
    /// service's voice — that the service bills it.
    static func note(characters: Int, paidBy service: String?) -> String {
        let read = min(characters, longest)
        if let service, read >= pricey {
            return characters > longest
                ? String(localized: "Читаю вслух начало голосом \(service) (знаков: \(String(read))) — сервис берёт за них плату. Esc — остановить.")
                : String(localized: "Читаю вслух голосом \(service) (знаков: \(String(read))) — сервис берёт за них плату. Esc — остановить.")
        }
        return characters > longest ? String(localized: "Читаю вслух начало: текст длинный. Esc — остановить.")
            : String(localized: "Читаю вслух. Esc — остановить.")
    }

    /// Asked before a service's voice reads a long text: its count and that the service bills it.
    static func question(characters: Int, paidBy service: String) -> String {
        let read = min(characters, longest)
        return characters > longest
            ? String(localized: "Прочитать вслух начало голосом \(service) (знаков: \(String(read)))? Сервис берёт за них плату.")
            : String(localized: "Прочитать вслух голосом \(service) (знаков: \(String(read)))? Сервис берёт за них плату.")
    }

    /// Whether a text is asked about before it is read: a long one, with a voice that is paid for.
    static func asksFirst(characters: Int, paid: Bool) -> Bool { paid && min(characters, longest) >= pricey }

    /// A text file's words; nil for anything else (a folder, a picture, a file too big or not in UTF-8 or UTF-16).
    static func text(of url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= largestFile, let data = try? Data(contentsOf: url) else { return nil }
        guard !data.prefix(4096).contains(0) || data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}
