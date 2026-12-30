import Foundation

extension Mobile {
    /// `session.continue` with `when_limit` `after_reset`, kept on disk until its time: the same request is sent again
    /// then with `force`, after a quit or a restart too.
    struct LaterContinue: Codable, Equatable, Sendable {
        var id: String
        /// When it goes: the limit's reset + 2 min.
        var at: Date
        var session: String
        var text: String
        var ifOpen: String?
        /// The paired device that asked (its name, for «Журнал»).
        var from: String

        var request: SessionContinue {
            SessionContinue(session: session, text: text, whenLimit: "force", ifOpen: ifOpen)
        }
    }

    /// The file of the waiting continuations. A broken or missing file is an empty list.
    struct LaterContinues {
        let file: URL

        func load() -> [LaterContinue] {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: file) else { return [] }
            return (try? decoder.decode([LaterContinue].self, from: data)) ?? []
        }

        func save(_ items: [LaterContinue]) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            AppLog.attempt("Later continuations not saved") {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoder.encode(items).write(to: file, options: .atomic)
            }
        }

        /// The most that may wait for one device.
        static let perDevice = 20

        /// False when the device already has `perDevice` waiting.
        @discardableResult
        func add(_ item: LaterContinue) -> Bool {
            let others = load().filter { $0.id != item.id }
            guard others.filter({ $0.from == item.from }).count < Self.perDevice else { return false }
            save(others + [item])
            return true
        }

        /// Takes the item out; false when it was already gone (sent, or taken by another copy of the scheduler).
        @discardableResult
        func take(_ id: String) -> Bool {
            let items = load()
            guard items.contains(where: { $0.id == id }) else { return false }
            save(items.filter { $0.id != id })
            return true
        }

        /// How long to wait before sending: never less than `settle`, so that after a launch the sessions are read first.
        static func delay(until at: Date, now: Date = .now, settle: TimeInterval = 0) -> TimeInterval {
            max(settle, at.timeIntervalSince(now))
        }
    }
}
