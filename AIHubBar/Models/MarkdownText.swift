import Foundation

/// A Markdown result file for reading in a window: `**bold**`, `*italic*`, `` `code` `` and links are drawn, a
/// heading is bold without its `#`. Lists, quotes and tables stay as written, and so does everything between code
/// fences — the text keeps its lines, so it reads the same as the file.
enum MarkdownText {
    static func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }

    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString()
        var fenced = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            var piece: AttributedString
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fenced.toggle()
                piece = AttributedString(String(line))
            } else if fenced {
                piece = AttributedString(String(line))
                piece.inlinePresentationIntent = .code
            } else {
                let hashes = line.prefix { $0 == "#" }.count
                let isHeading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " "
                piece = inline(String(isHeading ? line.dropFirst(hashes + 1) : line))
                if isHeading { piece.inlinePresentationIntent = .stronglyEmphasized }
            }
            result += piece
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
