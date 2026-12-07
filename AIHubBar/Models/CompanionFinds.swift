import Foundation

// «Компаньон» finds out (docs/specs/SPEC-companion-acts.md §3): what goes with a question besides today's summary —
// the app's own help pages that match its words, and what was done through the app in the last days («Журнал»).
// The web is the third source: the service's own search, asked for in `CompanionTalk.prompt`.
enum CompanionFinds {
    // MARK: - The app's help

    /// How many pages go with one question, and how long one may be.
    static let pages = 2
    static let longestPage = 2500

    /// The words of a question worth looking for: four letters and more, without their endings («остров» finds
    /// «острова», «limits» finds «limit»).
    static func stems(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var stems: Set<String> = []
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count >= 4 {
            stems.insert(String(word.prefix(max(4, word.count - 2))))
        }
        return stems
    }

    /// The help's pages a question is about, the best first: a word of the page's title counts for three, a word of
    /// its text for one, and a page needs three. None for a question that is not about the app.
    static func help(for question: String, topics: [HelpTopic] = HelpTopic.allCases) -> [HelpTopic] {
        let wanted = stems(question)
        guard !wanted.isEmpty else { return [] }
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        var scored: [(topic: HelpTopic, score: Int)] = []
        for topic in topics {
            let title = fold(topic.title)
            let body = fold(([topic.summary] + topic.steps + topic.sections.flatMap { $0.facts.flatMap { [$0.name, $0.detail] } }).joined(separator: " "))
            var score = 0
            for stem in wanted {
                if title.contains(stem) { score += 3 } else if body.contains(stem) { score += 1 }
            }
            if score >= 3 { scored.append((topic, score)) }
        }
        guard let best = scored.map(\.score).max() else { return [] }
        return scored.filter { $0.score * 2 >= best }.sorted { $0.score > $1.score }.prefix(pages).map(\.topic)
    }

    /// The pages as plain text; each starts with its id, which the actions `open_settings` and `open_help` take.
    static func helpText(_ topics: [HelpTopic]) -> String {
        topics.map { topic in
            var lines = ["Page id: \(topic.rawValue). \(topic.title)", topic.summary]
            lines += topic.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
            for section in topic.sections {
                if let title = section.title { lines.append(title + ":") }
                lines += section.facts.map { "- \($0.name): \($0.detail)" }
            }
            let text = lines.joined(separator: "\n")
            return text.count > longestPage ? String(text.prefix(longestPage - 1)) + "…" : text
        }.joined(separator: "\n\n")
    }

    // MARK: - The past

    /// How far back «Журнал» is read for a question, and how many records go: the newest ones.
    static let days = 7
    static let records = 40
    static let moreRecords = 120
    /// How much of a kept talk «Журнал» holds and a question takes along.
    static let talkQuestion = 300
    static let talkAnswer = 1000

    /// What was done through the app in the last `days`, oldest first, a line a record: when, what, where, how it
    /// ended. Titles come from prompts and commands: cut, with keys taken out — data, like the summary. Nil — nothing.
    /// `work` — what was done (under «Рассказывать AI о сессиях»); `talks` — the conversations kept with «Хранить
    /// разговоры», but not the one under way (`except`, its key), which goes as the conversation itself.
    static func past(_ events: [JournalEvent], now: Date, detailed: Bool = false, work: Bool = true, talks: Bool = false,
                     except thread: String? = nil) -> String? {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        // A line of the text log kept as a plain record says nothing a question is about (the companion's own answers too).
        let recent = events.filter { event in
            guard event.at >= since, event.at <= now, event.kind != .other else { return false }
            if event.kind == .companionTalk { return talks && !(thread.map(event.keys.contains) ?? false) }
            return work
        }.suffix(detailed ? moreRecords : records)
        guard !recent.isEmpty else { return nil }
        return recent.map { event in
            var parts = [event.at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()), words(event.kind)]
            if let project = event.project, !project.isEmpty {
                parts.append(CompanionTalk.scrubbed(project) + (event.computer.map { " (\(CompanionTalk.scrubbed($0)))" } ?? ""))
            } else if let computer = event.computer, !computer.isEmpty {
                parts.append(CompanionTalk.scrubbed(computer))
            }
            if event.origin.place != .mac { parts.append("by \(event.origin.name.map { CompanionTalk.scrubbed($0) } ?? event.origin.place.rawValue)") }
            // A kept talk: the question and the answer, longer than a task's title and detail.
            let talk = event.kind == .companionTalk
            if let title = cut(event.title, talk ? talkQuestion : 100) { parts.append(talk ? "asked: \(title)" : title) }
            if let detail = cut(event.detail, talk ? talkAnswer : 80) { parts.append(talk ? "answered: \(detail)" : detail) }
            if let result = event.result { parts.append(words(result.rawValue)) }
            return parts.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    /// «taskStarted» as «task started».
    static func words(_ kind: JournalEvent.Kind) -> String { words(kind.rawValue) }

    private static func words(_ camel: String) -> String {
        camel.reduce(into: "") { text, letter in
            if letter.isUppercase { text += " " }
            text += letter.lowercased()
        }
    }

    private static func cut(_ text: String?, _ limit: Int) -> String? {
        guard let first = text?.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces),
              !first.isEmpty else { return nil }
        return CompanionTalk.scrubbed(first.count > limit ? String(first.prefix(limit - 1)) + "…" : first)
    }

    // MARK: - The web

    /// The sites an answer rests on, as the model named them: only web addresses, each site once, three at most.
    static func sources(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end,
              let root = (try? JSONSerialization.jsonObject(with: Data(trimmed[start...end].utf8))) as? [String: Any],
              let list = root["sources"] as? [Any] else { return [] }
        return hosts(list.compactMap { $0 as? String })
    }

    /// Each address's site once, three at most: what «Источники: …» shows.
    static func hosts(_ addresses: [String]) -> [String] {
        var hosts: [String] = []
        for address in addresses {
            guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", let found = url.host(), let host = site(found), !hosts.contains(host) else { continue }
            hosts.append(host)
        }
        return Array(hosts.prefix(3))
    }

    /// A site's name as shown, or nil: a name with anything but letters, digits, dots and hyphens is the page's text, not a site.
    static func site(_ name: String) -> String? {
        var host = name.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."), host.count <= 60,
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return host
    }
}
