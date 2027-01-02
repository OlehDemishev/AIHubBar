import Foundation

/// A step of Codex in its «code mode» (seen with codex-cli 0.180.0): one tool, `exec`, whose input is a script that calls
/// the others — `const r = await tools.exec_command({cmd:"ls"})`. Read back as the command or the patch it is, so a step
/// of Codex looks like any other agent's.
enum CodexScript {
    struct Step: Equatable {
        /// `exec` for commands, `apply_patch` for a patch: the names Codex itself uses.
        let tool: String
        let text: String
        var diffs: [StepDiff] = []
    }

    /// Nil — a script of another kind: shown as it is.
    static func read(_ script: String) -> Step? {
        let patches = literals(after: /tools\.apply_patch\(\s*/, in: script).flatMap(StepDiff.of(patch:))
        if let first = patches.first {
            return Step(tool: "apply_patch", text: patches.count > 1 ? patches.map(\.path).joined(separator: ", ") : first.path, diffs: patches)
        }
        let commands = literals(after: /tools\.exec_command\(\s*\{(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[^{}"'`])*?["']?\bcmd["']?\s*:\s*/, in: script)
        return commands.isEmpty ? nil : Step(tool: "exec", text: commands.joined(separator: "\n"))
    }

    /// The string literals that stand right after each match.
    private static func literals(after start: some RegexComponent<Substring>, in script: String) -> [String] {
        script.matches(of: start).compactMap { literal(script[$0.range.upperBound...]) }
    }

    /// A JavaScript string literal at the beginning of the text; nil when there is none, or it is put together from parts.
    static func literal(_ text: Substring) -> String? {
        guard let quote = text.first, "\"'`".contains(quote) else { return nil }
        var out = "", rest = text.dropFirst()
        while let character = rest.popFirst() {
            switch character {
            case quote: return out
            case "$" where quote == "`" && rest.first == "{": return nil
            case "\\":
                guard let escaped = rest.popFirst() else { return nil }
                switch escaped {
                case "n": out += "\n"
                case "t": out += "\t"
                case "r": out += "\r"
                case "u":
                    guard let unit = code(&rest) else { return nil }
                    // A pair of halves is one character.
                    if (0xD800..<0xDC00).contains(unit), rest.hasPrefix("\\u") {
                        rest = rest.dropFirst(2)
                        guard let low = code(&rest) else { return nil }
                        out += String(decoding: [unit, low], as: UTF16.self)
                    } else {
                        out += String(decoding: [unit], as: UTF16.self)
                    }
                case "\n": break
                default: out.append(escaped)
                }
            default: out.append(character)
            }
        }
        return nil
    }

    private static func code(_ rest: inout Substring) -> UInt16? {
        let digits = rest.prefix(4)
        guard digits.count == 4, let unit = UInt16(digits, radix: 16) else { return nil }
        rest = rest.dropFirst(4)
        return unit
    }

    /// What came of it without the words around it («Script completed, wall time…»), unless there is nothing else.
    static func output(_ parts: [String]) -> [String] {
        guard parts.count > 1, parts[0].hasPrefix("Script completed\n") else { return parts }
        let rest = Array(parts.dropFirst())
        // An applied patch says an empty object.
        return rest == ["{}"] ? [] : rest
    }
}
