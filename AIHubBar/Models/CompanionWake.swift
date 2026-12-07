import Foundation

// «Компаньон» (docs/specs/SPEC-companion.md §5.1): calling Lumen by its name. What was heard is plain text here and
// tested; the microphone is `CompanionWakeListener`.
enum CompanionWake {
    /// The phrase after the name ends at a pause this long.
    static let pause: TimeInterval = 1.2
    /// Nothing after the name for this long: a wrong wake-up, back to its mood.
    static let giveUpAfter: TimeInterval = 4
    /// The recognizer is started afresh this often, so its text stays short and nothing heard is kept.
    static let restartEvery: TimeInterval = 50
    /// A round that ends sooner than this failed to start: the next one waits this long.
    static let quickFailure: TimeInterval = 2
    /// While listening, whether another app took the microphone (a call) is checked this often.
    static let callCheckEvery: TimeInterval = 10

    /// The text of one round as `SpeechAnalyzer` reports it: each result is either final (kept) or a guess at what follows
    /// (replaced by the next one); the text so far is the kept parts and the latest guess.
    struct Transcript {
        private var kept = ""

        mutating func take(_ text: String, final: Bool) -> String {
            let joined = [kept, text].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            if final { kept = joined }
            return joined
        }
    }

    /// The name as the person set it, or the default.
    static func name(_ custom: String?) -> String {
        let name = custom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Люмен") : name
    }

    /// «Спрятать Люмена» / «Показать Люмена»; a name of the person's own can't be put in the right case, so it goes in
    /// quotes after «компаньона».
    static func hideTitle(_ custom: String?, hidden: Bool) -> String {
        let name = custom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { return hidden ? String(localized: "Показать Люмена") : String(localized: "Спрятать Люмена") }
        return hidden ? String(localized: "Показать компаньона «\(name)»") : String(localized: "Спрятать компаньона «\(name)»")
    }

    /// Lower case, no accents, «ё» as «е»: how a recognizer may spell the name.
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ё", with: "е")
    }

    /// What follows the name in the recognized text; nil when the name is not there. The name's words may be off by a
    /// letter each when they are long enough (5+), as recognizers spell an unusual name a little differently.
    static func phrase(after name: String, in text: String) -> String? {
        let nameWords = words(of: name).map { normalize(String(name[$0])) }
        guard !nameWords.isEmpty else { return nil }
        let textRanges = words(of: text)
        let textWords = textRanges.map { normalize(String(text[$0])) }
        if textWords.count >= nameWords.count {
            for start in 0...(textWords.count - nameWords.count) {
                let matches = zip(nameWords, textWords[start..<start + nameWords.count]).allSatisfy { close($0, $1) }
                if matches {
                    return rest(of: text, from: textRanges[start + nameWords.count - 1].upperBound)
                }
            }
        }
        // Scripts without spaces (ルーメン): the name inside a longer word.
        let folded = normalize(text)
        let wanted = nameWords.joined()
        if wanted.count >= 2, let range = folded.range(of: wanted), folded.count == text.count {
            let end = text.index(text.startIndex, offsetBy: folded.distance(from: folded.startIndex, to: range.upperBound))
            return rest(of: text, from: end)
        }
        return nil
    }

    /// The conversation is over (SPEC-companion-life §8): the phrase is only «стоп», «спасибо», «хватит» or «всё», in the
    /// app's language or in English — after the name or as a follow-up.
    static func isStop(_ phrase: String) -> Bool {
        let said = words(of: phrase).map { normalize(String(phrase[$0])) }.joined(separator: " ")
        let ends = [String(localized: "стоп"), String(localized: "спасибо"), String(localized: "хватит"), String(localized: "всё"),
                    "stop", "thanks", "thank you", "enough", "that's all"]
        return !said.isEmpty && Set(ends.map { phrase in words(of: phrase).map { normalize(String(phrase[$0])) }.joined(separator: " ") }).contains(said)
    }

    /// Why a name may not work well (§5.1: two or three syllables, so it does not wake up from conversation); nil — fine.
    static func warning(for name: String) -> String? {
        guard let count = syllables(name) else { return nil }
        if count < 2 { return String(localized: "Короткое имя: \(name) может откликаться на обычный разговор. Лучше два-три слога.") }
        if count > 4 { return String(localized: "Длинное имя распознаётся хуже. Лучше два-три слога.") }
        return nil
    }

    /// Syllables as vowel groups in Latin and Cyrillic, one per kana or Hangul block; nil for other scripts.
    static func syllables(_ name: String) -> Int? {
        let letters = normalize(name).filter(\.isLetter)
        guard !letters.isEmpty else { return 0 }
        let vowels = Set("aeiouyаеиоуыэюяіїєaеё")
        if letters.allSatisfy({ $0.isASCII || ("а"..."я").contains($0) || "іїєґ".contains($0) }) {
            var count = 0
            var previous = false
            for letter in letters {
                let vowel = vowels.contains(letter)
                if vowel, !previous { count += 1 }
                previous = vowel
            }
            return count
        }
        let syllabic = letters.unicodeScalars.filter {
            (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7A3).contains($0.value)
        }
        // A long-vowel mark (ー) or a small kana belongs to the syllable before it.
        let marks = letters.unicodeScalars.filter { [0x30FC, 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x30E3, 0x30E5, 0x30E7, 0x3083, 0x3085, 0x3087].contains($0.value) }
        return syllabic.isEmpty ? nil : syllabic.count - marks.count
    }

    private static func words(of text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            ranges.append(range)
        }
        return ranges
    }

    /// A follow-up as it was heard, without the spaces and punctuation around it.
    static func trimmed(_ text: String) -> String {
        rest(of: text, from: text.startIndex)
    }

    private static func rest(of text: String, from index: String.Index) -> String {
        String(text[index...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// The same word, or one letter off for a word of five letters or more.
    private static func close(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 5, abs(a.count - b.count) <= 1 else { return false }
        return distance(Array(a), Array(b)) <= 1
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[b.count]
    }
}
