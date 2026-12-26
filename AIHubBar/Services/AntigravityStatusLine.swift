import Foundation

/// Antigravity's quota and plan without anyone's sign-in: `agy` passes them to a custom status line command
/// (`statusLine` in `~/.gemini/antigravity-cli/settings.json`, the same as its `/statusline <command>`), so AI Hub
/// Bar's command only keeps that JSON in a file and prints nothing; `stack_with_default` leaves Antigravity's own
/// line on screen. Checked live with agy 1.5.5 on the free plan, 2026-11-11. The other ways were ruled out the same
/// day: the Code Assist address answers only to a client that calls itself Antigravity, and print mode (`-p`) starts
/// no status line. A status line the person set up themselves is never replaced. Since agy 1.5.28 the quota itself is
/// asked with a command (`AntigravityUsage`); this is its fallback, and says when a conversation waits.
struct AntigravityStatusLine {
    var settingsURL: URL
    var scriptURL: URL

    static let script = """
    #!/bin/sh
    # AI Hub Bar: keeps what Antigravity passes to its status line (quota, plan). Prints nothing.
    umask 077
    out="$(dirname "$0")/antigravity-status.json"
    cat > "$out.$$" && mv -f "$out.$$" "$out"

    """

    static var live: AntigravityStatusLine {
        AntigravityStatusLine(
            settingsURL: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini/antigravity-cli/settings.json"),
            scriptURL: SessionFiles.supportDirectory.appending(path: "antigravity-statusline.sh")
        )
    }

    /// What the script keeps, next to it.
    var statusURL: URL { scriptURL.deletingLastPathComponent().appending(path: "antigravity-status.json") }

    var command: String { HookInstaller.singleQuote(scriptURL.path) }

    private var entry: [String: Any] { ["type": "command", "command": command, "stack_with_default": true] }

    private var file: HookJSONFile { HookJSONFile(url: settingsURL, shownAs: "~/.gemini/antigravity-cli/settings.json") }

    private var scriptIsCurrent: Bool { (try? String(contentsOf: scriptURL, encoding: .utf8)) == Self.script }

    private func isOurs(_ settings: [String: Any]) -> Bool {
        (settings["statusLine"] as? [String: Any])?["command"] as? String == command
    }

    func status() -> HookStatus {
        guard let settings = try? file.read(), isOurs(settings) else { return .notInstalled }
        let same = NSDictionary(dictionary: settings["statusLine"] as? [String: Any] ?? [:]).isEqual(to: entry)
        return same && scriptIsCurrent ? .installed : .outdated
    }

    /// Writes the script and adds `statusLine`; returns the backup of the settings (nil when there was no file).
    @discardableResult
    func install() throws -> URL? {
        var settings = try file.read() ?? [:]
        if settings["statusLine"] != nil, !isOurs(settings) { throw Failure.ownStatusLine }
        try writeScript()
        if NSDictionary(dictionary: settings["statusLine"] as? [String: Any] ?? [:]).isEqual(to: entry) { return nil }
        settings["statusLine"] = entry
        let backup = try file.backup()
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.write(settings)
        AppLog.action("Antigravity status line installed into \(settingsURL.path)" + (backup.map { ", backup \($0.lastPathComponent)" } ?? ""), says: String(localized: "Строка состояния Antigravity установлена"))
        return backup
    }

    /// Takes our `statusLine` out and removes what was kept; a settings file left empty is removed (AI Hub Bar made it).
    @discardableResult
    func uninstall() throws -> URL? {
        try? FileManager.default.removeItem(at: statusURL)
        try? FileManager.default.removeItem(at: AntigravityUsage.keptURL(self))
        guard var settings = try file.read(), isOurs(settings) else { return nil }
        settings["statusLine"] = nil
        let backup = try file.backup()
        if settings.isEmpty {
            try FileManager.default.removeItem(at: settingsURL)
        } else {
            try file.write(settings)
        }
        return backup
    }

    /// While our line is set, keeps the script this version ships.
    @discardableResult
    func updateScriptIfNeeded() throws -> Bool {
        guard status() == .outdated, let settings = try? file.read(), isOurs(settings),
              NSDictionary(dictionary: settings["statusLine"] as? [String: Any] ?? [:]).isEqual(to: entry) else { return false }
        try writeScript()
        return true
    }

    private func writeScript() throws {
        try FileManager.default.createDirectory(at: scriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    enum Failure: LocalizedError {
        case ownStatusLine

        var errorDescription: String? {
            String(localized: "В Antigravity уже настроена своя строка состояния — AI Hub Bar её не заменяет.")
        }
    }

    // MARK: Reading what was kept

    /// How long the kept status counts as current once Antigravity is closed. While it is open the file's age says
    /// nothing: the command runs when something changes, not on a timer.
    static let fresh: TimeInterval = 10 * 60

    /// The conversation waiting for an answer, as the kept status says. Antigravity runs the command when something
    /// changes, not on a timer, so the file's age says nothing; it counts while some `agy` is still open — closed in
    /// the middle of a question, it leaves «pending» behind.
    func waitingConversation(isOpen: () -> Bool = AntigravityStatusLine.isAgyOpen) -> String? {
        guard let data = try? Data(contentsOf: statusURL), let id = HubParse.antigravityWaiting(data), isOpen() else { return nil }
        return id
    }

    /// Whether an `agy` with the terminal UI is running: `pgrep -x agy`, then the arguments of what it found.
    static func isAgyOpen() -> Bool {
        let pids = output("/usr/bin/pgrep", ["-x", "agy"]).split(separator: "\n").joined(separator: ",")
        return !pids.isEmpty && hasTerminalUI(output("/bin/ps", ["-ww", "-o", "args=", "-p", pids]))
    }

    /// `ps -o args=` lines of `agy` processes, one each (ps writes a newline inside an argument as `\012`). Without the
    /// terminal UI and so without a status line: `agy --hub`, which serves a web page and which the Gemini app keeps
    /// running (agy 1.6.3, 2026-12-25); `agy acp`, AI Hub Bar's own sessions among them; a `-p` / `--print` run.
    static func hasTerminalUI(_ psOutput: String) -> Bool {
        psOutput.split(separator: "\n").contains { line in
            let words = line.split(separator: " ")
            return words.dropFirst().first != "acp" && !words.contains { ["--hub", "-p", "--print", "--prompt"].contains($0) }
        }
    }

    private static func output(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The limit for the panel: the windows whose reset is still ahead, the plan as a note, and the time of the data
    /// once Antigravity has been closed for a while.
    func limit(now: Date = .now, isOpen: () -> Bool = AntigravityStatusLine.isAgyOpen) -> HubLimit {
        guard let data = try? Data(contentsOf: statusURL), let at = HubFetch.modified(statusURL),
              let status = HubParse.antigravityStatus(data, now: now) else {
            return HubLimit(source: .antigravity, windows: [], error: String(localized: "откройте Antigravity (agy), чтобы увидеть квоту"))
        }
        var limit = HubLimit(source: .antigravity, windows: status.windows)
        limit.notes = planNotes()
        if now.timeIntervalSince(at) > Self.fresh, !isOpen() {
            let time = Self.shown(at, now: now)
            limit.error = String(localized: "данные на \(time) — обновятся, когда открыт Antigravity")
        }
        return limit
    }

    /// The plan is only in the status line; `agy usage` does not name it.
    func planNotes() -> [ServiceNote] {
        guard let data = try? Data(contentsOf: statusURL), let plan = HubParse.object(data)?["plan_tier"] as? String, !plan.isEmpty else { return [] }
        return [ServiceNote(text: String(localized: "План: \(plan)"), symbol: "person.crop.circle")]
    }

    static func shown(_ time: Date, now: Date) -> String {
        Calendar.current.isDate(time, inSameDayAs: now) ? time.formatted(date: .omitted, time: .shortened)
            : time.formatted(date: .abbreviated, time: .shortened)
    }
}

extension HubParse {
    /// The conversation that waits for the person's answer to «Run this command?»: the status line then carries
    /// `tool_confirmation_pending: true` (with `agent_state: "tool_use"`) and the `conversation_id`. Seen live on agy
    /// 1.5.13, 2026-11-20; the field is absent the rest of the time (`idle`, `working`).
    static func antigravityWaiting(_ data: Data) -> String? {
        guard let object = object(data), object["tool_confirmation_pending"] as? Bool == true,
              let id = (object["conversation_id"] ?? object["session_id"]) as? String, !id.isEmpty else { return nil }
        return id
    }

    // Antigravity's status line JSON: quota{} — a bucket per model family and period («gemini-weekly», «3p-weekly»)
    // with remaining_fraction (left out when nothing is left), reset_time; plan_tier.
    static func antigravityStatus(_ data: Data, now: Date = .now) -> (windows: [HubLimit.Window], plan: String?)? {
        guard let object = object(data), let quota = object["quota"] as? [String: Any] else { return nil }
        // Among equally full ones Gemini first, then by name.
        let names = quota.keys.sorted { ($0.hasPrefix("gemini") ? 0 : 1, $0) < ($1.hasPrefix("gemini") ? 0 : 1, $1) }
        let windows = names.compactMap { name -> HubLimit.Window? in
            guard let bucket = quota[name] as? [String: Any] else { return nil }
            var reset = date(bucket["reset_time"])
            if reset == nil, let seconds = number(bucket["reset_in_seconds"]) { reset = now.addingTimeInterval(seconds) }
            if let reset, reset <= now { return nil }
            let left = min(max(number(bucket["remaining_fraction"]) ?? 0, 0), 1)
            return HubLimit.Window(title: antigravityTitle(name), percent: (1 - left) * 100, resetsAt: reset)
        }
        guard !windows.isEmpty else { return nil }
        return (fullestFirst(windows), (object["plan_tier"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// «gemini-weekly» → «Gemini · неделя», «gemini-5h» → «Gemini · 5 ч», «3p-weekly» → «другие · неделя» (Claude and
    /// GPT there): the periods in the words of the other services, and short, since the column of names cuts a longer
    /// one. A period that isn't known is shown as it came.
    static func antigravityTitle(_ bucket: String) -> String {
        var parts = bucket.split(separator: "-").map(String.init)
        let period = parts.count > 1 ? parts.removeLast() : nil
        let family = parts.joined(separator: "-")
        let name = switch family {
        case "gemini": "Gemini"
        case "3p": String(localized: "другие")
        default: family
        }
        guard let period else { return name }
        let hours = period.last == "h" ? Double(period.dropLast()) : nil
        let minutes = period == "weekly" ? 7 * 24 * 60 : hours.map { $0 * 60 }
        return "\(name) · \(minutes.map { windowTitle(minutes: $0) } ?? period)"
    }
}
