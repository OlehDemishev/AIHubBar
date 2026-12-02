import Foundation

enum ThisMac {
    /// This Mac's name as Sharing shows it: «Mac mini — Олег».
    static var name: String { Host.current().localizedName ?? "Mac" }
}

enum SearchWords {
    /// Whether every word of `query` is somewhere in `texts`, in any case; an empty query matches everything.
    static func matches(_ query: String, in texts: [String?]) -> Bool {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let text = texts.compactMap { $0 }.joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }
}
