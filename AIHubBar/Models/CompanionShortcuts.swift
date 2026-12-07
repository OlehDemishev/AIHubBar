import Foundation

// The home through the person's own Shortcuts (docs/specs/SPEC-companion-acts.md §7, stage 7): Lumen runs a shortcut
// by its name — which is how the Home app's scenes and accessories are reached without a permission of the app's own.
enum CompanionShortcuts {
    static let program = "/usr/bin/shortcuts"
    /// How many names go with a question, and how long one may be.
    static let most = 150
    static let longestName = 80
    /// How long the list read last is good for.
    static let fresh: TimeInterval = 5 * 60

    /// The names out of `shortcuts list`: a name a line, without empty and overlong ones, each once, in the list's order.
    static func names(_ output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= longestName && seen.insert($0).inserted }
            .prefix(most).map { $0 }
    }

    /// The person's shortcuts, read from the system; empty when there are none or the tool is not there.
    static func read() async -> [String] {
        guard FileManager.default.isExecutableFile(atPath: program),
              let result = try? await ProcessRunner.run(program, ["list"], timeout: .seconds(10)), result.exitCode == 0 else { return [] }
        return names(result.stdoutText)
    }

    /// Runs one by its exact name; false — it did not run or ended with an error.
    static func run(_ name: String) async -> Bool {
        guard FileManager.default.isExecutableFile(atPath: program),
              let result = try? await ProcessRunner.run(program, ["run", name], timeout: .seconds(120)) else { return false }
        return result.exitCode == 0
    }

    /// The list kept between questions: a question never waits for the system's answer.
    @MainActor final class Shelf {
        private(set) var names: [String] = []
        private var read: Date?
        private var reading = false
        var load: () async -> [String] = { await CompanionShortcuts.read() }

        /// What is known now; a list older than `fresh` is read again for the next question.
        func current(now: Date = .now) -> [String] {
            if !reading, read.map({ now.timeIntervalSince($0) > CompanionShortcuts.fresh }) ?? true {
                reading = true
                Task { @MainActor in
                    names = await load()
                    read = .now
                    reading = false
                }
            }
            return names
        }
    }
}
