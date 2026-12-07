import Foundation
import Testing
@testable import AIHubBar

/// «Спокойно при фокусировании» (SPEC-companion-life §12, stage 11).
struct CompanionFocusTests {
    @Test func itIsCalmOnlyWithTheSettingThePermissionAndAFocusOn() {
        #expect(CompanionFocus.calms(setting: true, allowed: true, focused: true))
        #expect(!CompanionFocus.calms(setting: false, allowed: true, focused: true))
        #expect(!CompanionFocus.calms(setting: true, allowed: false, focused: true))
        #expect(!CompanionFocus.calms(setting: true, allowed: true, focused: false))
        #expect(!CompanionFocus.calms(setting: true, allowed: true, focused: nil))
    }

    @Test func theSettingIsOffUntilThePersonSwitchesItOn() throws {
        #expect(!CompanionSettings().calmInFocus)
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"wander":"lively"}"#.utf8))
        #expect(!old.calmInFocus)
        var settings = CompanionSettings()
        settings.calmInFocus = true
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.calmInFocus)
    }

    /// A build without the capability (every test and Debug build) never asks and reads nothing.
    @Test func withoutTheCapabilityNothingIsRead() {
        #expect(!CompanionFocusReader.isAvailable)
        #expect(!CompanionFocusReader.isAllowed)
        #expect(CompanionFocusReader.isFocused == nil)
    }
}
