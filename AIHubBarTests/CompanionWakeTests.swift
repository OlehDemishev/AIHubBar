import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон», stage 4 (SPEC-companion §5.1): calling Lumen by its name — the phrase after it, «стоп», the name's checks.
struct CompanionWakeTests {
    @Test func thePhraseAfterTheName() {
        #expect(CompanionWake.phrase(after: "Люмен", in: "Люмен, сколько осталось лимита?") == "сколько осталось лимита")
        #expect(CompanionWake.phrase(after: "Люмен", in: "ну вот люмен что нового на Air") == "что нового на Air")
        #expect(CompanionWake.phrase(after: "Lumen", in: "Hey Lumen, what's the limit?") == "what's the limit")
        #expect(CompanionWake.phrase(after: "Люмен", in: "Привет, Люмен") == "", "the name alone: awake, nothing yet")
        #expect(CompanionWake.phrase(after: "Люмен", in: "сколько осталось лимита") == nil)
    }

    @Test func aRecognizerMaySpellTheNameALittleDifferently() {
        #expect(CompanionWake.phrase(after: "Люмен", in: "Лумен, который час") == "который час")
        #expect(CompanionWake.phrase(after: "Люмен", in: "Люмин который час") == "который час")
        #expect(CompanionWake.phrase(after: "Люмён", in: "люмен стоп") == "стоп", "ё and case do not matter")
        #expect(CompanionWake.phrase(after: "Люмен", in: "люди который час") == nil, "two letters off is another word")
        #expect(CompanionWake.phrase(after: "Бо", in: "бы ты знал") == nil, "a short name must match exactly")
    }

    @Test func namesOfTwoWordsAndWithoutSpaces() {
        #expect(CompanionWake.phrase(after: "Мистер Икс", in: "мистер икс, привет") == "привет")
        #expect(CompanionWake.phrase(after: "Мистер Икс", in: "мистер, привет") == nil)
        #expect(CompanionWake.phrase(after: "ルーメン", in: "ルーメン、今何時") == "今何時")
    }

    @Test func stopIsTheStopWordAlone() {
        #expect(CompanionWake.isStop("стоп"))
        #expect(CompanionWake.isStop("Stop."))
        #expect(!CompanionWake.isStop("стоп машина"))
        #expect(!CompanionWake.isStop(""))
    }

    /// A name of the person's own shows where it calls itself: the tile, «Спрятать…», the hint; «Люмен» keeps its case.
    @Test func theOwnNameWhereItCallsItself() {
        #expect(CompanionWake.hideTitle(nil, hidden: false) == "Спрятать Люмена")
        #expect(CompanionWake.hideTitle("  ", hidden: true) == "Показать Люмена")
        #expect(CompanionWake.hideTitle("Джарвис", hidden: false) == "Спрятать компаньона «Джарвис»")
        #expect(CompanionWake.hideTitle("Джарвис", hidden: true) == "Показать компаньона «Джарвис»")
        #expect(QuickToggle.companion.shortTitle(companion: "Джарвис") == "Джарвис")
        #expect(QuickToggle.companion.title(companion: "Джарвис") == "Джарвис на рабочем столе")
        #expect(QuickToggle.companion.hint(isOn: nil) == "Люмен на рабочем столе")
        #expect(QuickToggle.darkMode.shortTitle(companion: "Джарвис") == QuickToggle.darkMode.shortTitle)
    }

    @Test func aNameOfTwoOrThreeSyllables() {
        #expect(CompanionWake.warning(for: "Люмен") == nil)
        #expect(CompanionWake.warning(for: "Lumen") == nil)
        #expect(CompanionWake.warning(for: "ルーメン") == nil)
        #expect(CompanionWake.warning(for: "루멘") == nil)
        #expect(CompanionWake.warning(for: "Бо") != nil, "one syllable wakes up from conversation")
        #expect(CompanionWake.warning(for: "Аристотелиан") != nil)
        #expect(CompanionWake.warning(for: "لومن") == nil, "a script it cannot count: no warning")
        #expect(CompanionWake.syllables("Люмен") == 2)
    }

    @Test func theNameAndItsSwitchDefaults() throws {
        #expect(CompanionWake.name(nil) == CompanionWake.name("   "))
        #expect(CompanionWake.name(" Джарвис ") == "Джарвис")
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.name == nil && !old.answersToName)
        var settings = CompanionSettings()
        settings.name = "Джарвис"
        settings.answersToName = true
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back == settings && back.displayName == "Джарвис")
    }
}
