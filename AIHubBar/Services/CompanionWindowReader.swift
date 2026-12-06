import AppKit

/// Reads the system's window list for Lumen (docs/specs/SPEC-companion-life.md §6): each window's frame, layer and
/// owner — no permission needed, no titles, no pictures. Read only before an action and while it stands on a window.
@MainActor
enum CompanionWindowReader {
    /// The windows that count as places, front first.
    static func read() -> [CompanionWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let screens = NSScreen.screens.map(\.frame)
        return CompanionWindows.counted(list.compactMap(listed), own: ProcessInfo.processInfo.processIdentifier, screens: screens,
                                        mainHeight: screens.first?.height ?? 0)
    }

    private static func listed(_ info: [String: Any]) -> CompanionWindows.Listed? {
        guard let id = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? Int,
              let layer = info[kCGWindowLayer as String] as? Int, let box = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: box) else { return nil }
        let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
        return CompanionWindows.Listed(id: UInt32(truncatingIfNeeded: id), pid: Int32(truncatingIfNeeded: pid), layer: layer, alpha: alpha, bounds: bounds)
    }

    /// The running app a session's terminal is, when it can be told (§5): the one app among those its `TERM_PROGRAM`
    /// may mean that is running. Nil when none or more than one is — Lumen never guesses.
    static func pid(termProgram: String?) -> Int32? {
        let running = CompanionWindows.bundleIDs(termProgram: termProgram).flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        }
        let pids = Set(running.map(\.processIdentifier))
        return pids.count == 1 ? pids.first : nil
    }
}
