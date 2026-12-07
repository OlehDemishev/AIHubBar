import Foundation

// «Компаньон» remembers (docs/specs/SPEC-companion-acts.md §4): short facts the person asked it to keep, one a file,
// with an index — plain text they can read and edit. Each answer of Lumen's is a fresh call; what it «knows» is what
// the app puts in front of it, so the memory is the app's to keep. Nothing gets here silently.
nonisolated enum CompanionMemory {
    /// One thing remembered.
    struct Fact: Equatable, Identifiable, Sendable {
        /// The file's name: «2026-12-06-153000-relizy-po-vtornikam.md».
        var id: String
        var text: String
        var at: Date
    }

    static let directory = SessionFiles.supportDirectory.appending(path: "Companion/Memory", directoryHint: .isDirectory)
    static let indexName = "MEMORY.md"
    static let longestFact = 300
    /// How many facts are kept, and how many go with one question.
    static let most = 200
    static let withQuestion = 40

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    /// A fact as it is kept: one line, keys taken out, cut. Nil — nothing left to keep.
    static func clean(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return CompanionTalk.scrubbed(line.count > longestFact ? String(line.prefix(longestFact - 1)) + "…" : line)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// The facts, oldest first. A file whose name has no date, or an empty one, is not a fact.
    static func load(in directory: URL = directory) -> [Fact] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".md") && $0 != indexName }.compactMap { name -> Fact? in
            guard name.count > 18, let at = stamp.date(from: String(name.prefix(17))),
                  let raw = try? String(contentsOf: directory.appending(path: name), encoding: .utf8), let text = clean(raw) else { return nil }
            return Fact(id: name, text: text, at: at)
        }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    /// Keeps a fact. One already kept in the same words is not kept twice; past `most` the oldest goes.
    @discardableResult static func add(_ text: String, in directory: URL = directory, now: Date = .now) -> Fact? {
        guard let text = clean(text) else { return nil }
        var facts = load(in: directory)
        if let same = facts.first(where: { fold($0.text) == fold(text) }) { return same }
        let slug = String(text.lowercased().applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?
            .split(whereSeparator: { !$0.isASCII || !($0.isLetter || $0.isNumber) }).joined(separator: "-").prefix(40) ?? "")
        var name = "\(stamp.string(from: now))-\(slug.isEmpty ? "fact" : slug).md"
        if facts.contains(where: { $0.id == name }) { name = "\(stamp.string(from: now))-\(UUID().uuidString.prefix(8).lowercased()).md" }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try (text + "\n").write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        let fact = Fact(id: name, text: text, at: now)
        facts.append(fact)
        for old in facts.dropLast(most) { try? FileManager.default.removeItem(at: directory.appending(path: old.id)) }
        index(in: directory)
        return fact
    }

    /// Only a file of the folder's own: a name is never a path.
    private static func file(_ id: String, in directory: URL) -> URL? {
        guard id.hasSuffix(".md"), id != indexName, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return directory.appending(path: id)
    }

    @discardableResult static func remove(_ id: String, in directory: URL = directory) -> Bool {
        guard let url = file(id, in: directory), (try? FileManager.default.removeItem(at: url)) != nil else { return false }
        index(in: directory)
        return true
    }

    /// The person's own edit in Settings; an empty text removes the fact.
    static func update(_ id: String, text: String, in directory: URL = directory) {
        guard let url = file(id, in: directory), FileManager.default.fileExists(atPath: url.path) else { return }
        guard let text = clean(text) else {
            remove(id, in: directory)
            return
        }
        try? (text + "\n").write(to: url, atomically: true, encoding: .utf8)
        index(in: directory)
    }

    /// «Забыть всё».
    static func clear(in directory: URL = directory) {
        for fact in load(in: directory) { try? FileManager.default.removeItem(at: directory.appending(path: fact.id)) }
        index(in: directory)
    }

    /// The index: a line a fact, as Claude Code keeps its own.
    private static func index(in directory: URL) {
        let lines = load(in: directory).map { "- [\($0.text.prefix(80))](\($0.id))" }
        try? (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: directory.appending(path: indexName), atomically: true, encoding: .utf8)
    }

    /// The facts that go with a question: all of them while they are few; past that the ones its words match, then the
    /// newest. In the order kept.
    static func chosen(_ facts: [Fact], for question: String) -> [Fact] {
        guard facts.count > withQuestion else { return facts }
        let wanted = CompanionFinds.stems(question)
        let matching = facts.filter { fact in
            let text = fact.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return wanted.contains { text.contains($0) }
        }.suffix(withQuestion)
        var ids = Set(matching.map(\.id))
        for fact in facts.reversed() where ids.count < withQuestion { ids.insert(fact.id) }
        return facts.filter { ids.contains($0.id) }
    }

    /// The facts as the prompt lists them, numbered: «forget» names a number.
    static func text(_ facts: [Fact]) -> String {
        facts.enumerated().map { "\($0.offset + 1). \($0.element.text) (\($0.element.at.formatted(.dateTime.day().month(.abbreviated).year())))" }
            .joined(separator: "\n")
    }

    /// The person's own phrase asks to remember («запомни, что …»): then it is kept at once; anything else the model
    /// proposes to keep is asked about first (§9.3).
    static func asksToRemember(_ phrase: String) -> Bool {
        let said = " " + phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " "
        // One text a language: the words a person starts such a request with, separated by commas.
        let words = String(localized: "запомни, запомните, запиши себе, помни что, имей в виду").lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } + ["remember", "keep in mind", "note that", "make a note"]
        // Japanese and Chinese write no spaces between words: there the word anywhere in the phrase counts.
        return words.contains { word in
            guard let first = word.unicodeScalars.first else { return false }
            return (0x3000...0x9FFF).contains(first.value) ? said.contains(word) : said.contains(" \(word) ")
        }
    }

    // MARK: - What Claude Code remembers

    /// Claude Code's own notes about the person's projects: `~/.claude/projects/*/memory/MEMORY.md`.
    static let claudeProjects = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects", directoryHint: .isDirectory)
    static let noteProjects = 8
    static let noteLines = 30
    static let longestNotes = 6000

    /// The indexes of those notes, the projects touched last first — read, never written (§4). A line an entry, its
    /// link taken out, keys too. Nil — none.
    static func claudeNotes(in root: URL = claudeProjects) -> String? { claudeNotes(in: [root]) }

    /// The `projects` folder of a Claude account kept in its own config folder (`CLAUDE_CONFIG_DIR`).
    static func claudeProjects(configDir: String) -> URL {
        URL(fileURLWithPath: configDir, isDirectory: true).appending(path: "projects", directoryHint: .isDirectory)
    }

    /// The same over several accounts' folders: the main one and those with a config folder of their own. A project
    /// that two accounts have notes about is taken from the one touched last.
    static func claudeNotes(in roots: [URL], for question: String? = nil) -> String? {
        let manager = FileManager.default
        let wanted = question.map { CompanionFinds.stems($0) } ?? []
        // The notes a question's words name twice or more, to go in full: the project, the title, the file, the score.
        var matching: [(project: String, title: String, file: URL, at: Date, score: Int)] = []
        var found: [(name: String, at: Date, lines: [String])] = []
        var seen = Set<String>()
        let all = roots.filter { seen.insert($0.standardizedFileURL.path).inserted }.flatMap { root in
            ((try? manager.contentsOfDirectory(atPath: root.path)) ?? []).map { (root, $0) }
        }
        for (root, folder) in all {
            let url = root.appending(path: folder).appending(path: "memory/MEMORY.md")
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let lines = raw.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                // «- [Title](file.md) — hook» as «Title — hook».
                let plain = String(line).replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-*# \t"))
                guard !plain.isEmpty else { return nil }
                return "- " + CompanionTalk.scrubbed(plain.count > 200 ? String(plain.prefix(199)) + "…" : plain)
            }
            guard !lines.isEmpty else { continue }
            let at = ((try? manager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date) ?? .distantPast
            // «-Users-me-Projects-ClaudePult» is the folder's path with dashes: its last part names the project.
            let name = folder.split(separator: "-").last.map(String.init) ?? folder
            found.append((name, at, Array(lines.prefix(noteLines))))
            guard !wanted.isEmpty else { continue }
            for match in raw.matches(of: /\[([^\]]*)\]\(([^)\/]+\.md)\)([^\n]*)/) {
                // Only a file of this very folder, by its plain name.
                let file = String(match.output.2)
                guard !file.hasPrefix("."), file != indexName else { continue }
                let line = (String(match.output.1) + " " + String(match.output.3)).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                let score = wanted.filter { line.contains($0) }.count
                if score >= 2 {
                    matching.append((name, String(match.output.1), url.deletingLastPathComponent().appending(path: file), at, score))
                }
            }
        }
        guard !found.isEmpty else { return nil }
        var text = ""
        var named = Set<String>()
        for project in found.sorted(by: { $0.at > $1.at }).filter({ named.insert($0.name).inserted }).prefix(noteProjects) {
            let block = "\(CompanionTalk.scrubbed(project.name)):\n" + project.lines.joined(separator: "\n") + "\n"
            guard text.count + block.count <= longestNotes else { break }
            text += block
        }
        // The notes the question is about, in full: the best two, each cut, after the indexes.
        for note in matching.sorted(by: { ($0.score, $0.at) > ($1.score, $1.at) }).prefix(fullNotes) {
            guard let body = noteBody(note.file) else { continue }
            text += "\(CompanionTalk.scrubbed(note.project)) — \(CompanionTalk.scrubbed(note.title)), the note in full:\n\(body)\n"
        }
        return text.isEmpty ? nil : text.trimmingCharacters(in: .newlines)
    }

    /// How many notes go in full with a question, and how much of each.
    static let fullNotes = 2
    static let longestNote = 1500

    /// A note's own text without its front matter, links' addresses and keys taken out, cut. Nil — not a plain file
    /// of its folder (a link out of it is not followed), too big, empty.
    static func noteBody(_ file: URL) -> String? {
        let folder = file.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard file.resolvingSymlinksInPath().deletingLastPathComponent().path == folder,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= 200_000, var raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        if raw.hasPrefix("---"), let end = raw.range(of: "\n---", range: raw.index(raw.startIndex, offsetBy: 3)..<raw.endIndex) {
            raw = String(raw[end.upperBound...])
        }
        let plain = raw.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        return CompanionTalk.scrubbed(plain.count > longestNote ? String(plain.prefix(longestNote - 1)) + "…" : plain)
    }
}
