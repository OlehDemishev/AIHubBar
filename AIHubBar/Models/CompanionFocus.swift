import Foundation

/// macOS's Focus for Lumen (SPEC-companion-life §12, stage 11): while a Focus is on — «Не беспокоить», «Работа», any of
/// them — it starts no walk of its own, as with «Спокойно». What happens (a request, a wait) still calls it.
enum CompanionFocus {
    /// - Parameters:
    ///   - setting: «Спокойно при фокусировании» in its settings.
    ///   - allowed: the person let AI Hub Bar see whether a Focus is on.
    ///   - focused: what macOS says; nil when it says nothing.
    static func calms(setting: Bool, allowed: Bool, focused: Bool?) -> Bool {
        setting && allowed && focused == true
    }
}
