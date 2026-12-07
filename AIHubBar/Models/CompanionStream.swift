import Foundation

// Lumen's answer read while the model writes it (SPEC-companion §5.2): the bubble shows the words as they come and the
// voice starts at the first finished sentence. The model writes JSON ({"answer": …, "task": …}); the answer's words are
// taken out of it before it is complete. Claude Code and the Anthropic API stream; other services answer whole.
enum CompanionStream {
    /// The "answer" of the model's JSON as far as it is written. Text that is not JSON is shown as it is; text that
    /// starts JSON without the answer yet shows nothing.
    static func answer(soFar text: String) -> String {
        guard let key = text.range(of: #""answer"\s*:\s*""#, options: .regularExpression) else {
            return text.contains("{") || text.contains("`") ? "" : text
        }
        let scalars = Array(text[key.upperBound...].unicodeScalars)
        var out = String.UnicodeScalarView()
        var high: UInt32?
        var i = 0
        loop: while i < scalars.count {
            let scalar = scalars[i]
            switch scalar {
            case "\"":
                break loop
            case "\\":
                // An escape cut by the end of what has come so far waits for the rest.
                guard i + 1 < scalars.count else { break loop }
                let escaped = scalars[i + 1]
                i += 2
                switch escaped {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r", "b", "f": break
                case "u":
                    guard i + 4 <= scalars.count,
                          let value = UInt32(String(String.UnicodeScalarView(scalars[i..<(i + 4)])), radix: 16) else { break loop }
                    i += 4
                    if (0xD800...0xDBFF).contains(value) {
                        high = value
                        continue loop
                    }
                    if (0xDC00...0xDFFF).contains(value), let first = high {
                        if let joined = Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (value - 0xDC00)) { out.append(joined) }
                    } else if let single = Unicode.Scalar(value) {
                        out.append(single)
                    }
                default: out.append(escaped)
                }
                high = nil
            default:
                out.append(scalar)
                i += 1
            }
        }
        return String(out)
    }

    /// The finished sentences of a text still being written: up to the last «.», «!», «?» or «…» (and the quote or
    /// bracket closing it) that has a space after it.
    static func sentences(in text: String) -> String {
        let ends = text.ranges(of: #/[.!?…]+["»”')\]]*\s/#)
        guard let last = ends.last else { return "" }
        return String(text[..<last.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What is left to say when `ready` is what should be said by now and `said` has been said; nil when nothing new
    /// or when `ready` no longer starts with it (the cleaning changed an earlier part).
    static func toSay(_ ready: String, after said: String) -> String? {
        guard ready.count > said.count, ready.hasPrefix(said) else { return nil }
        let rest = ready.dropFirst(said.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    /// The answer as the stream has brought it: the text, the model, the tokens, why it stopped.
    struct Tally: Equatable, Sendable {
        var text = ""
        var model: String
        var inputTokens = 0
        var outputTokens = 0
        var stopReason: String?
        var error: String?
        /// The model used a tool: the web search, the only one a question may have.
        var searched = false
        /// Claude Code's closing `result` line, read like `--output-format json`'s one object.
        var result: String?

        init(model: String) { self.model = model }

        /// One line of the API's server-sent events (`data: {…}`); true when the text grew.
        mutating func read(event line: String) -> Bool {
            guard line.hasPrefix("data:"),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { return false }
            return read(object)
        }

        /// One line of `claude -p --output-format stream-json --include-partial-messages`; true when the text grew.
        mutating func read(claude line: String) -> Bool {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return false }
            switch object["type"] as? String {
            case "stream_event":
                return (object["event"] as? [String: Any]).map { read($0) } ?? false
            case "result":
                result = line
                return false
            default:
                return false
            }
        }

        private mutating func read(_ event: [String: Any]) -> Bool {
            func int(_ usage: [String: Any]?, _ key: String) -> Int { (usage?[key] as? NSNumber)?.intValue ?? 0 }
            switch event["type"] as? String {
            case "message_start":
                let message = event["message"] as? [String: Any]
                if let name = message?["model"] as? String, !name.isEmpty { model = name }
                let usage = message?["usage"] as? [String: Any]
                inputTokens = int(usage, "input_tokens") + int(usage, "cache_creation_input_tokens") + int(usage, "cache_read_input_tokens")
                outputTokens = int(usage, "output_tokens")
            case "content_block_start":
                // A search begins: what was written before it («I'll look») is not the answer.
                let kind = (event["content_block"] as? [String: Any])?["type"] as? String
                if kind == "server_tool_use" || kind == "tool_use" {
                    searched = true
                    text = ""
                }
            case "content_block_delta":
                let delta = event["delta"] as? [String: Any]
                guard delta?["type"] as? String == "text_delta", let piece = delta?["text"] as? String, !piece.isEmpty else { return false }
                text += piece
                return true
            case "message_delta":
                if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
                if let usage = event["usage"] as? [String: Any], usage["output_tokens"] != nil { outputTokens = int(usage, "output_tokens") }
            case "error":
                error = String((((event["error"] as? [String: Any])?["message"] as? String) ?? "error").prefix(200))
            default:
                break
            }
            return false
        }

        /// The API's answer at the end of the stream; a refusal, an answer cut at the token limit or an error is none.
        var answer: Swift.Result<SkillReviewer.Answer, SkillCatalog.Refusal> {
            if let error { return .failure(.init(code: error)) }
            switch stopReason {
            case "refusal": return .failure(.init(code: "refusal"))
            case "max_tokens": return .failure(.init(code: "too-long"))
            case nil: return .failure(.init(code: "network"))
            default: return .success(SkillReviewer.Answer(text: text, model: model, inputTokens: inputTokens, outputTokens: outputTokens, searched: searched))
            }
        }
    }

    /// A tally filled from a reader thread.
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var tally: Tally

        init(model: String) { tally = Tally(model: model) }

        /// The text so far when the line made it grow.
        func read(claude line: String) -> String? {
            lock.withLock { tally.read(claude: line) ? tally.text : nil }
        }

        var result: String? { lock.withLock { tally.result } }
        var searched: Bool { lock.withLock { tally.searched } }
    }
}
