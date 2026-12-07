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

    /// The longest answer of a shortcut that is told, and its lines.
    static let longestAnswer = 400
    static let mostLines = 6

    /// How a run ended: whether it ran, and the text it gave back, if it gave one.
    struct Ended: Equatable, Sendable {
        var ok: Bool
        var answer: String?
    }

    /// Runs one by its exact name. A shortcut that ends with a text («Получить состояние дома» → the text) writes it
    /// to the tool's output: that is the home's state, read by the person's own shortcut.
    static func run(_ name: String) async -> Ended {
        guard FileManager.default.isExecutableFile(atPath: program),
              let result = try? await ProcessRunner.run(program, ["run", name], timeout: .seconds(120)) else { return Ended(ok: false) }
        return Ended(ok: result.exitCode == 0, answer: result.exitCode == 0 ? answer(result.stdout) : nil)
    }

    /// A shortcut's output as a few lines of text: nil when there is none or it is not a text (a picture, a file).
    /// Keys are taken out: it is shown, may be spoken and stays in the conversation as DATA.
    static func answer(_ output: Data) -> String? {
        guard !output.isEmpty, output.count <= 64_000, let text = String(data: output, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\r" && $0 != "\t" }) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        var told = CompanionTalk.scrubbed(lines.prefix(mostLines).joined(separator: "\n"))
        if told.count > longestAnswer { told = String(told.prefix(longestAnswer - 1)) + "…" } else if lines.count > mostLines { told += "\n…" }
        return told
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
