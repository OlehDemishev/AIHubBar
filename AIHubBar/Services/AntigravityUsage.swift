import Foundation

/// Antigravity's quota from its own command, `agy usage --json` (in agy since 1.5.22): no window has to be open, no
/// request of the quota is spent, and `agy` uses its own sign-in, which AI Hub Bar does not read. Tried with agy 1.6.3
/// on 2026-12-25; an answer takes about 8 seconds. What the status line kept (`AntigravityStatusLine`) stays the
/// fallback — an older `agy`, no network — and the only source for a conversation that waits for an answer.
struct AntigravityUsage: Sendable {
    /// Before 1.5.28 a bucket the service said nothing about came as «0 left» (Antigravity's changelog).
    static let firstVersion = "1.5.28"

    var line: AntigravityStatusLine = .live
    /// The command's answer; nil — no `agy`, an older one, signed out, or no answer.
    var ask: @Sendable () async -> Data? = Self.askAgy

    /// The last answer, next to what the status line keeps; it goes with the switch (`AntigravityStatusLine.uninstall`).
    static func keptURL(_ line: AntigravityStatusLine) -> URL {
        line.scriptURL.deletingLastPathComponent().appending(path: "antigravity-usage.json")
    }

    func limit(now: Date = .now, isOpen: () -> Bool = AntigravityStatusLine.isAgyOpen) async -> HubLimit {
        let url = Self.keptURL(line)
        if let data = await ask(), let windows = HubParse.antigravityUsage(data, now: now) {
            // Switched off while the command ran: nothing is left behind.
            if line.status() != .notInstalled {
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            return HubLimit(source: .antigravity, windows: windows, notes: line.planNotes())
        }
        // The newer of the two kept answers; the status line may have been written since.
        guard let at = HubFetch.modified(url), at >= (HubFetch.modified(line.statusURL) ?? .distantPast),
              let data = try? Data(contentsOf: url), let windows = HubParse.antigravityUsage(data, now: now) else {
            return line.limit(now: now, isOpen: isOpen)
        }
        var limit = HubLimit(source: .antigravity, windows: windows, notes: line.planNotes())
        if now.timeIntervalSince(at) > AntigravityStatusLine.fresh {
            let time = AntigravityStatusLine.shown(at, now: now)
            limit.error = String(localized: "данные на \(time) — Antigravity сейчас не отвечает")
        }
        return limit
    }

    /// Runs only an `agy` known to have the command — an older one could take «usage» for something else — and only
    /// signed in, so that no sign-in page opens in the browser by itself.
    static func askAgy() async -> Data? {
        guard let agy = HubFetch.tool("agy") else { return nil }
        func run(_ arguments: [String], _ seconds: Int) async -> String? {
            guard let result = try? await ProcessRunner.run(agy, arguments, currentDirectory: SessionFiles.supportDirectory, timeout: .seconds(seconds)),
                  result.exitCode == 0 else { return nil }
            return result.stdoutText
        }
        guard let version = await run(["--version"], 15), isNewEnough(version), await run(["login", "--status"], 15) != nil else { return nil }
        return await run(["usage", "--json"], 40).map { Data($0.utf8) }
    }

    static func isNewEnough(_ version: String) -> Bool {
        guard let number = version.firstMatch(of: /\d+\.\d+\.\d+/)?.output else { return false }
        return String(number).compare(firstVersion, options: .numeric) != .orderedAscending
    }
}

extension HubParse {
    /// `agy usage --json`: `command.data.groups[].buckets[]` with the ids the status line uses («gemini-weekly», «3p-5h»),
    /// `remaining_fraction` and `reset_time` (none while nothing is used). A bucket without `remaining_fraction` is one
    /// the service said nothing about, not an empty one.
    static func antigravityUsage(_ data: Data, now: Date = .now) -> [HubLimit.Window]? {
        guard let command = object(data)?["command"] as? [String: Any], let answer = command["data"] as? [String: Any],
              let groups = answer["groups"] as? [[String: Any]] else { return nil }
        let windows = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }.compactMap { bucket -> HubLimit.Window? in
            guard let id = bucket["id"] as? String, let left = number(bucket["remaining_fraction"]) else { return nil }
            let reset = date(bucket["reset_time"])
            if let reset, reset <= now { return nil }
            return HubLimit.Window(title: antigravityTitle(id), percent: (1 - min(max(left, 0), 1)) * 100, resetsAt: reset)
        }
        return windows.isEmpty ? nil : fullestFirst(windows)
    }

    /// The first two are the rings, and what runs out soonest is what matters; equal ones keep their order.
    static func fullestFirst(_ windows: [HubLimit.Window]) -> [HubLimit.Window] {
        windows.enumerated().sorted {
            let (a, b) = ($0.element.percent ?? 0, $1.element.percent ?? 0)
            return a == b ? $0.offset < $1.offset : a > b
        }.map(\.element)
    }
}
