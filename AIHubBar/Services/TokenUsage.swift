import Foundation

/// Token use per project and session from Claude Code's local transcripts (`~/.claude/projects/**/*.jsonl`,
/// `usage` of assistant messages). The format is undocumented: lines are parsed tolerantly and anything unknown
/// is skipped. This is an estimate of how usage is distributed, not the plan's own accounting (spec §2.8).
struct TokenRecord: Equatable, Sendable {
    var date: Date
    var sessionID: String
    var cwd: String
    var model: String?
    var input: Int
    var output: Int
    var cacheCreation: Int
    var cacheRead: Int

    /// Tokens shown to the user: input, output and cache writes. Cache reads are left out — they dwarf
    /// everything else (hundreds of millions per day) while costing a tenth; they still count in `weight`.
    var total: Int { input + output + cacheCreation }

    /// Rough weight of a message against the limits, in "input-token equivalents" — output and cache writes
    /// cost more than input, cache reads much less (relative API prices). Used only to rank and share.
    var weight: Double { Double(input) + Double(output) * 5 + Double(cacheCreation) * 1.25 + Double(cacheRead) * 0.1 }
}

enum TokenLog {
    static var directory: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects") }

    /// One assistant message with usage, or nil. Streaming writes the same message (same `message.id`) on several
    /// lines with the same usage, so the id is returned for de-duplication.
    static func parse(line: Substring) -> (id: String, record: TokenRecord)? {
        parse(data: Data(line.utf8))
    }

    private static let usageNeedle = Data("\"usage\"".utf8)
    private static let assistantNeedle = Data("\"assistant\"".utf8)

    static func parse(data line: Data) -> (id: String, record: TokenRecord)? {
        // Cheap byte filter before JSON: most lines are tool output or user messages.
        guard line.range(of: usageNeedle) != nil, line.range(of: assistantNeedle) != nil else { return nil }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let timestamp = (object["timestamp"] as? String).flatMap(ISODate.parse)
        else { return nil }
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let record = TokenRecord(
            date: timestamp,
            sessionID: object["sessionId"] as? String ?? "",
            cwd: object["cwd"] as? String ?? "",
            model: message["model"] as? String,
            input: int("input_tokens"), output: int("output_tokens"),
            cacheCreation: int("cache_creation_input_tokens"), cacheRead: int("cache_read_input_tokens")
        )
        guard record.total + record.cacheRead > 0 else { return nil }
        let id = (message["id"] as? String) ?? (object["requestId"] as? String) ?? (object["uuid"] as? String) ?? UUID().uuidString
        return (id, record)
    }

    /// Project name for a working directory: the first folder under the projects folder (worktrees included).
    static func project(of cwd: String, projectsDirectory: String) -> String {
        let root = (projectsDirectory as NSString).standardizingPath
        let path = (cwd as NSString).standardizingPath
        guard path.hasPrefix(root + "/") else { return String(localized: "Другое") }
        return path.dropFirst(root.count + 1).split(separator: "/").first.map(String.init) ?? String(localized: "Другое")
    }
}

/// Reads the transcripts incrementally: each file is read from where the previous scan stopped.
actor TokenScanner {
    private var offsets: [String: UInt64] = [:]
    private var records: [String: TokenRecord] = [:]

    /// Scans files changed within `days` and returns all known records since `since`.
    func scan(directory: URL = TokenLog.directory, days: Double = 8, since: Date) -> [TokenRecord] {
        let cutoff = Date.now.addingTimeInterval(-days * 86_400)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return [] }
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified > cutoff else { continue }
            readNewLines(url, size: UInt64(values.fileSize ?? 0))
        }
        records = records.filter { $0.value.date > cutoff }
        return records.values.filter { $0.date >= since }
    }

    private func readNewLines(_ url: URL, size: UInt64) {
        var offset = offsets[url.path] ?? 0
        if size < offset { offset = 0 } // rewritten file
        guard size > offset else { return }
        let end = WholeLines.read(url, from: offset) { lines in
            var start = lines.startIndex
            while let end = lines[start...].firstIndex(of: 0x0A) {
                if end > start, let (id, record) = TokenLog.parse(data: lines[start..<end]) { records[id] = record }
                start = end + 1
            }
        }
        if let end { offsets[url.path] = end }
    }
}

/// Reads the agents' logs a piece at a time: they reach hundreds of megabytes each, gigabytes together.
enum WholeLines {
    /// Hands over the whole lines after a byte offset, about `chunk` bytes at a time, and returns the offset after the
    /// last of them; nil when the file can't be opened. A half-written last line is left for the next time.
    /// `FileHandle` and `JSONSerialization` return autoreleased objects, and nothing drains them during a long scan on
    /// a Swift concurrency thread: without a pool for each piece every byte read stays in memory until the scan ends.
    static func read(_ url: URL, from start: UInt64, chunk: Int = 1 << 20, body: (Data) -> Void) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: start)) != nil else { return start }
        var offset = start
        var pending = Data()
        var more = true
        while more {
            autoreleasepool {
                guard let added = try? handle.read(upToCount: chunk), !added.isEmpty else {
                    more = false
                    return
                }
                guard let newline = added.lastIndex(of: 0x0A) else {
                    pending.append(added)
                    return
                }
                pending.append(added[...newline])
                body(pending)
                offset += UInt64(pending.count)
                pending = Data(added[(newline + 1)...])
            }
        }
        return offset
    }
}

/// Totals for one period: per project and the heaviest session.
struct TokenBreakdown: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var name: String
        var tokens: Int
        var share: Double
        var id: String { name }
    }

    struct TopSession: Equatable, Sendable {
        var sessionID: String
        var project: String
        var tokens: Int
        var share: Double
    }

    var projects: [Row]
    var topSession: TopSession?
    var totalTokens: Int
    /// The three heaviest sessions, for the weekly summary.
    var topSessions: [TopSession] = []

    static func make(_ records: [TokenRecord], since: Date, projectsDirectory: String) -> TokenBreakdown {
        let period = records.filter { $0.date >= since }
        let totalWeight = period.reduce(0) { $0 + $1.weight }
        guard totalWeight > 0 else { return TokenBreakdown(projects: [], topSession: nil, totalTokens: 0) }

        var byProject: [String: (tokens: Int, weight: Double)] = [:]
        var bySession: [String: (project: String, tokens: Int, weight: Double)] = [:]
        for record in period {
            let project = TokenLog.project(of: record.cwd, projectsDirectory: projectsDirectory)
            byProject[project, default: (0, 0)].tokens += record.total
            byProject[project, default: (0, 0)].weight += record.weight
            bySession[record.sessionID, default: (project, 0, 0)].tokens += record.total
            bySession[record.sessionID, default: (project, 0, 0)].weight += record.weight
        }
        let rows = byProject
            .map { Row(name: $0.key, tokens: $0.value.tokens, share: $0.value.weight / totalWeight) }
            .sorted { $0.share > $1.share }
        let sessions = bySession.sorted { $0.value.weight > $1.value.weight }.prefix(3).map {
            TopSession(sessionID: $0.key, project: $0.value.project, tokens: $0.value.tokens, share: $0.value.weight / totalWeight)
        }
        return TokenBreakdown(projects: rows, topSession: sessions.first, totalTokens: period.reduce(0) { $0 + $1.total }, topSessions: Array(sessions))
    }

    /// «12,3 млн», «850 тыс.».
    static func tokensText(_ tokens: Int) -> String {
        switch tokens {
        case 1_000_000...: (Double(tokens) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + String(localized: " млн")
        case 1_000...: String(localized: "\(tokens / 1_000) тыс.")
        default: "\(tokens)"
        }
    }
}

/// The week by day and its forecast. The plan only says the week's total percentage; the journals say how the
/// week's use spread over the days (by `weight`), so the total is split in the same proportions. The pace is the
/// last 24 hours' share, so a quiet morning after a busy night still counts the night.
struct WeekUsage: Equatable, Sendable {
    struct Day: Equatable, Sendable, Identifiable {
        var date: Date
        var percent: Double
        var isToday: Bool
        var id: Date { date }
    }

    enum Forecast: Equatable, Sendable {
        case runsOutAt(Date)
        case lastsUntilReset
        case unknown
    }

    var days: [Day]
    var forecast: Forecast

    static func make(_ records: [TokenRecord], utilization: Double, resetsAt: Date, now: Date = .now,
                     calendar: Calendar = .current) -> WeekUsage {
        let start = resetsAt.addingTimeInterval(-7 * 86_400)
        let week = records.filter { $0.date >= start && $0.date <= now }
        let total = week.reduce(0) { $0 + $1.weight }

        var days: [Day] = []
        var day = calendar.startOfDay(for: start)
        while day < resetsAt {
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? resetsAt
            let weight = week.filter { $0.date >= day && $0.date < next }.reduce(0) { $0 + $1.weight }
            days.append(Day(date: day, percent: total > 0 ? utilization * weight / total : 0,
                            isToday: calendar.isDate(day, inSameDayAs: now)))
            day = next
        }

        let window = min(24 * 3600, now.timeIntervalSince(start))
        guard total > 0, window >= 3600, utilization < 100 else { return WeekUsage(days: days, forecast: .unknown) }
        let recent = week.filter { now.timeIntervalSince($0.date) <= window }.reduce(0) { $0 + $1.weight }
        let perSecond = utilization * recent / total / window
        guard perSecond > 0 else { return WeekUsage(days: days, forecast: .lastsUntilReset) }
        let runsOut = now.addingTimeInterval(max(0, 100 - utilization) / perSecond)
        return WeekUsage(days: days, forecast: runsOut < resetsAt ? .runsOutAt(runsOut) : .lastsUntilReset)
    }
}

/// How full a session's context is: the last request's input (fresh + cache writes + cache reads) from its
/// journal. Hooks don't say it. The window is 200 000 tokens, or 1 000 000 for 1M models — recognised by «[1m]»
/// in the model or by a context already past 200 000.
enum ContextUsage {
    static let warnAt = 0.7
    static let notifyAt = 0.9

    static func tokens(_ record: TokenRecord) -> Int { record.input + record.cacheCreation + record.cacheRead }

    static func window(tokens: Int, model: String?) -> Int {
        (model?.contains("[1m]") == true || tokens > 200_000) ? 1_000_000 : 200_000
    }

    static func fraction(_ record: TokenRecord) -> Double {
        let used = tokens(record)
        return Double(used) / Double(window(tokens: used, model: record.model))
    }

    /// The last main-thread assistant message with usage, from the end of the journal (subagents are skipped).
    static func lastRecord(transcript: URL, tail: Int = 512 * 1024) -> TokenRecord? {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(tail) ? size - UInt64(tail) : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let sidechain = Data("\"isSidechain\":true".utf8)
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            let line = Data(line)
            if line.range(of: sidechain) != nil { continue }
            if let (_, record) = TokenLog.parse(data: line) { return record }
        }
        return nil
    }
}
