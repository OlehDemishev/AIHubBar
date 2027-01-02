import CryptoKit
import Foundation

/// What AI Hub Bar sent into which session and for whom (docs/specs/SPEC-session-window.md, «Who and from where»): only
/// then does a conversation say «Вы · AI Hub Bar» or «Вы · iPhone». The mark «From AI Hub Bar» in a text proves
/// nothing: any program of this Mac can write it. Kept are a text's SHA-256, the time and the device, never the text.
@MainActor
final class SentMessages {
    struct Sent: Codable, Equatable, Sendable {
        let hash: String
        let at: Date
        /// The paired device that sent it; nil — this Mac.
        var device: String?
    }

    /// The record as it is now, for reading a conversation away from the main actor.
    struct Known: Codable, Equatable, Sendable {
        /// Messages from before the record was kept are taken by their mark alone.
        var since: Date
        var sessions: [String: [Sent]] = [:]

        /// How much earlier than its record a message may be dated: the two clocks are one, but the file rounds.
        static let slack: TimeInterval = 5

        /// The lines with who sent what: a marked message with no record is another program's, and becomes a note.
        func marked(_ lines: [SessionTranscript.Line], session: String) -> [SessionTranscript.Line] {
            var left = sessions[session] ?? []
            guard !left.isEmpty || lines.contains(where: { $0.via == .hub }) else { return lines }
            var lines = lines
            var index = 0
            while index < lines.count {
                let start = index
                index += 1
                guard lines[start].kind == .user, !lines[start].cont else { continue }
                while index < lines.count, lines[index].cont { index += 1 }
                let text = index - start == 1 ? lines[start].text : lines[start..<index].map(\.text).joined()
                let at = lines[start].at
                // Typed there, as its record says: not ours, whatever the words.
                if lines[start].via == .app || lines[start].via == .terminal { continue }
                if !left.isEmpty, let match = match(text, at: at, in: left) {
                    for line in start..<index { (lines[line].via, lines[line].name) = (.hub, left[match].device) }
                    left.remove(at: match)
                } else if lines[start].via == .hub, at.map({ $0 >= since }) ?? false {
                    for line in start..<index { (lines[line].kind, lines[line].via) = (.note, .session) }
                }
            }
            return lines
        }

        private func match(_ text: String, at: Date?, in sent: [Sent]) -> Int? {
            let hash = SentMessages.hash(text)
            return sent.firstIndex { $0.hash == hash && (at ?? .distantFuture) >= $0.at.addingTimeInterval(-Self.slack) }
        }
    }

    private(set) var known: Known
    private let url: URL
    /// The newest of a session that are kept, and how long a session's are after its last one.
    static let perSession = 500
    static let lasts: TimeInterval = 90 * 24 * 3600

    init(url: URL) {
        self.url = url
        known = (try? JSONDecoder().decode(Known.self, from: Data(contentsOf: url))) ?? Known(since: .now)
    }

    /// At the app's launch: the day the record began is kept from then on.
    func begin() {
        if !FileManager.default.fileExists(atPath: url.path) { save() }
    }

    /// Written before the text goes, so the conversation never shows it unnamed; a message that then didn't go leaves a
    /// record nothing matches.
    func record(_ text: String, into session: String, device: String?, at: Date = .now) {
        guard !SessionInbox.cleaned(text).isEmpty else { return }
        known.sessions[session, default: []].append(Sent(hash: Self.hash(text), at: at, device: device))
        known.sessions[session] = known.sessions[session]?.suffix(Self.perSession)
        known.sessions = known.sessions.filter { at.timeIntervalSince($0.value.last?.at ?? at) < Self.lasts }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(known).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            AppLog.error("Sent messages not recorded: \(error.localizedDescription)")
        }
    }

    nonisolated static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(SessionInbox.cleaned(text).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
