import Foundation

/// «Остановить после шага» in a Claude Code session open elsewhere (docs/specs/SPEC-session-window.md, stage 7): a note
/// by the session's name, which AI Hub Bar's hook finds when the step under way ends and answers with
/// `{"continue": false}`. It can only end an answer: nothing in the note is read but that it is there and how old it is.
enum SessionStops {
    static let directory = SessionFiles.supportDirectory.appending(path: "stops", directoryHint: .isDirectory)
    /// An older one counts for nothing: the hook has the same number.
    static let keeps: TimeInterval = 3600

    private static func file(_ session: String, in directory: URL) -> URL? {
        // The hook's own rule for a session's id, so the name can't lead out of the folder.
        guard session.wholeMatch(of: /[A-Za-z0-9_.\-]{1,128}/) != nil, session != ".", session != ".." else { return nil }
        return directory.appending(path: session)
    }

    @discardableResult static func ask(_ session: String, in directory: URL = directory) -> Bool {
        guard let file = file(session, in: directory) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data().write(to: file, options: .atomic)
            return true
        } catch {
            AppLog.error("Stop after a step not asked: \(error.localizedDescription)")
            return false
        }
    }

    static func withdraw(_ session: String, in directory: URL = directory) {
        if let file = file(session, in: directory) { try? FileManager.default.removeItem(at: file) }
    }

    static func isAsked(_ session: String, in directory: URL = directory, now: Date = .now) -> Bool {
        guard let file = file(session, in: directory),
              let at = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return false }
        return now.timeIntervalSince(at) < keeps
    }
}
