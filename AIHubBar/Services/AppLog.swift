import Foundation
import OSLog

/// App log: unified logging plus a plain text file in ~/Library/Logs/AI Hub Bar/AIHubBar.log.
/// Never pass tokens or file contents here.
enum AppLog {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/AI Hub Bar", directoryHint: .isDirectory)
    static let fileURL = directory.appending(path: "AIHubBar.log")

    private static let maxFileSize = 1_000_000
    /// Unit tests run inside the app; keep their git sandboxes and launches out of the real log.
    private static let writesFile = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    private static let queue = DispatchQueue(label: "com.demishev.aihubbar.log")
    private static let logger = Logger(subsystem: "com.demishev.aihubbar", category: "app")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        write("INFO", message)
    }

    /// Something done through the app: a line of the log and, with no kind of its own in «Журнал» yet, a plain record
    /// there in the person's words (`says`; the log's own words when there are none).
    static func action(_ message: String, says words: String? = nil, by origin: JournalEvent.Origin? = nil) {
        info(message)
        ActionJournal.record(.other, detail: words ?? message, origin: origin ?? (message.hasPrefix("Telegram") ? .telegram : nil))
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        write("ERROR", message)
    }

    /// Runs a write whose failure used to be silent (`try?`) and logs that failure instead: «what» says what was lost.
    @discardableResult
    static func attempt(_ what: String, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            self.error("\(what): \(error.localizedDescription)")
            return false
        }
    }

    /// Waits for pending writes; call before `exit()` in command-line mode.
    static func flush() {
        queue.sync {}
    }

    private static func write(_ level: String, _ message: String) {
        guard writesFile else { return }
        let line = "\(Date.now.ISO8601Format(.iso8601(timeZone: .current))) \(level) \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if let size = try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int, size > maxFileSize {
                let old = directory.appending(path: "AIHubBar.1.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: fileURL)
            }
        }
    }
}
