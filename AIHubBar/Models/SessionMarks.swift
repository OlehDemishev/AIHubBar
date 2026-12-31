import Foundation

/// The person's own marks on this Mac's sessions (docs/specs/SPEC-remote-sessions.md stage 3, «managing»): a title of
/// AI Hub Bar's (the agent's own name for the session is not touched) and sessions hidden from the lists. Kept in
/// `session-marks.json` next to the sessions folder (the hook reads a title there, `HookScript`); the hub sends a title in a session's row (`title`) and leaves a
/// hidden session out of `sessions`.
struct SessionMarks: Codable, Equatable, Sendable {
    var titles: [String: String] = [:]
    /// When each was hidden: it comes back by itself once it works again (`staysHidden`).
    var hidden: [String: Date] = [:]
    /// Pinned ones: above the others in the lists, under what waits for an answer.
    var pinned: Set<String> = []

    init() {}

    /// A file from before pinning has no `pinned`: without this its titles would be lost.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        titles = try c.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        hidden = try c.decodeIfPresent([String: Date].self, forKey: .hidden) ?? [:]
        pinned = try c.decodeIfPresent(Set<String>.self, forKey: .pinned) ?? []
    }

    /// The wire's limit for `title`.
    static let titleLimit = 120
    /// Marks of sessions whose files are gone are dropped past this many.
    static let keep = 500

    static let defaultURL = SessionFiles.supportDirectory.appending(path: "session-marks.json")

    static func load(from url: URL) -> SessionMarks {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SessionMarks.self, from: $0) } ?? SessionMarks()
    }

    func save(to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        } catch {
            AppLog.error("Session marks not written: \(error.localizedDescription)")
        }
    }

    /// A title as kept: one line, trimmed, at most `titleLimit` characters; nil when nothing is left (the title goes).
    static func title(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(titleLimit))
    }

    /// A session hidden at `hiddenAt` stays out of the lists until it works again: a new message, or it waits for the
    /// person (a permission, a question) — a hidden session never hides what it asks.
    static func staysHidden(_ session: Session, state: Session.State, hiddenAt: Date, asks: Bool) -> Bool {
        if asks { return false }
        if let prompt = session.promptAt, prompt > hiddenAt { return false }
        if state == .waiting, session.updatedAt > hiddenAt { return false }
        return true
    }

    /// Only the marks of sessions still known, so the file doesn't grow for good.
    mutating func keepOnly(_ known: Set<String>) {
        guard titles.count + hidden.count + pinned.count > Self.keep else { return }
        titles = titles.filter { known.contains($0.key) }
        hidden = hidden.filter { known.contains($0.key) }
        pinned = pinned.intersection(known)
    }
}
