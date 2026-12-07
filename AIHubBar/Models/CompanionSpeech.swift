import Carbon.HIToolbox
import Foundation

// «Компаньон» (docs/specs/SPEC-companion.md §5): what Lumen says aloud and the key held to talk to it. The sound
// itself is `CompanionVoice`; this part is plain text and is tested.

/// The key held to talk to Lumen (SPEC-companion §5.1): default ⌃⌥Space, changeable.
enum CompanionTalkKey: String, Codable, CaseIterable, Sendable {
    case controlOptionSpace, controlOptionL, controlOptionM

    var title: String {
        switch self {
        case .controlOptionSpace: String(localized: "⌃⌥Пробел")
        case .controlOptionL: "⌃⌥L"
        case .controlOptionM: "⌃⌥M"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .controlOptionSpace: UInt32(kVK_Space)
        case .controlOptionL: UInt32(kVK_ANSI_L)
        case .controlOptionM: UInt32(kVK_ANSI_M)
        }
    }

    var modifiers: UInt32 { UInt32(controlKey | optionKey) }

    /// The panel's key is the same: one of the two will not register.
    func clashes(with panel: PanelHotKey) -> Bool {
        panel != .off && panel.keyCode == keyCode && panel.modifiers == modifiers
    }
}

enum CompanionSpeech {
    /// Up to this many sentences of an answer are spoken; the rest stays in the bubble (§5.2).
    static let sentences = 3
    /// And never longer than this.
    static let maxCharacters = 320

    /// The part of an answer read aloud: the first sentences, without code, commands, paths or links — they are not
    /// read character by character (§5.2).
    static func spoken(_ answer: String) -> String {
        var text = answer
        // Code blocks and inline code go whole.
        text = text.replacingOccurrences(of: "```[\\s\\S]*?(```|$)", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "`[^`]*`", with: " ", options: .regularExpression)
        // Links, paths and the markdown marks around words; the full stop after a link stays and ends its sentence.
        text = text.replacingOccurrences(of: "https?://\\S*[^\\s.,;:!?)]", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?<![\\p{L}\\p{N}])[~.]?/(\\S*[^\\s.,;:!?)])?", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "[*_#>]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " ([,.;:!?])", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty else { return }
            if !result.isEmpty, result.count + sentence.count + 1 > maxCharacters {
                stop = true
                return
            }
            result += result.isEmpty ? sentence : " " + sentence
            count += 1
            if count >= sentences { stop = true }
        }
        if result.count > maxCharacters {
            // One very long sentence: cut at a word.
            let cut = result.prefix(maxCharacters)
            result = (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? String(cut)) + "…"
        }
        return result
    }

    /// An event spoken on its own (§5.2): its title only — a request by the tool's name, never the command, which is in
    /// the body.
    static func event(_ event: NotchEvent) -> String {
        let parts = event.title.components(separatedBy: " · ")
        if event.kind == .request, parts.count >= 2 {
            return String(localized: "\(parts[0]) просит разрешение: \(parts.dropFirst().joined(separator: ", "))")
        }
        return parts.joined(separator: ", ")
    }

    /// An installed voice as the choice needs it.
    struct Voice: Equatable, Sendable {
        var id: String
        /// «ru-RU», «en-US».
        var language: String
        /// 1 default, 2 enhanced, 3 premium (`AVSpeechSynthesisVoiceQuality`).
        var quality: Int
        var isNovelty = false
        /// A Personal Voice the person recorded in System Settings.
        var isPersonal = false
    }

    /// How loud the microphone hears, 0…1, from a buffer's root mean square: −50 dB and quieter is nothing, −10 dB and
    /// louder is everything (speech at a desk sits between).
    static func level(rms: Float) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        let decibels = 20 * log10(Double(rms))
        return min(max((decibels + 50) / 40, 0), 1)
    }

    /// The best voice installed for the app's language (§5.2): premium, then enhanced, then the default one; the
    /// region of the person's locale wins a tie. Nil — none for this language (the system's default speaks then).
    /// `personal` — the person's own voice first, when there is one for this language (it speaks only the language it
    /// was recorded in); never otherwise, whatever its quality says.
    static func bestVoice(_ voices: [Voice], language: String, region: String?, personal: Bool = false) -> Voice? {
        let base = language.split(separator: "-").first.map(String.init)?.lowercased() ?? language
        let wanted = language.lowercased()
        let inLanguage = voices.filter { !$0.isNovelty && $0.language.lowercased().split(separator: "-").first.map(String.init) == base }
        let own = inLanguage.filter(\.isPersonal)
        let matching = personal && !own.isEmpty ? own : inLanguage.filter { !$0.isPersonal }
        func rank(_ voice: Voice) -> (Int, Int, Int) {
            let code = voice.language.lowercased()
            let exact = code == wanted || (region.map { code == "\(base)-\($0.lowercased())" } ?? false) ? 1 : 0
            return (voice.quality, exact, -voice.id.count)
        }
        return matching.max { rank($0) < rank($1) }
    }
}
