import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон» stays in beta and says what it costs when a person switches it on (Oleh, 2026-12-24).
@MainActor
struct CompanionCostTests {
    private func settings(_ name: String) -> AppSettings {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return AppSettings(defaults: defaults)
    }

    private func store() throws -> (ProfileStore, AppSettings, URL) {
        let name = "aihubbar-companion-cost-\(UUID().uuidString)"
        let settings = settings(name)
        let dir = FileManager.default.temporaryDirectory.appending(path: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"id": "m1", "name": "Видео", "source": {"folders": {"_0": "~/Videos"}}}"#.utf8)
            .write(to: dir.appending(path: "m1.json"))
        try Data(#"{"order": ["m1"], "enabled": ["m1"], "current": "m1"}"#.utf8).write(to: dir.appending(path: "state.json"))
        return (ProfileStore(settings: settings, directory: dir), settings, dir)
    }

    @Test func switchingItOnAsksFirst() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!modes.asksCompanionCost, "nothing is asked at launch")

        modes.switchByHand(.companion, true)
        #expect(modes.asksCompanionCost)
        #expect(!modes.isOn(.companion))
        #expect(!modes.installedModules.contains(.companion), "not even installed before the yes")

        modes.answerCompanionCost(true)
        #expect(!modes.asksCompanionCost)
        #expect(modes.isOn(.companion))
    }

    @Test func cancelLeavesItOff() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }

        modes.switchByHand(.companion, true)
        modes.answerCompanionCost(false)
        #expect(!modes.asksCompanionCost)
        #expect(!modes.isOn(.companion))
        // The sheet closing after an answer says «no» once more; nothing changes.
        modes.answerCompanionCost(true)
        #expect(!modes.isOn(.companion))

        #expect(!ProfileStore(settings: settings, directory: dir).isOn(.companion))
    }

    @Test func whoHasItOnIsNotAsked() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Switched on by an earlier version: no question ever answered.
        modes.setOn(.companion, true)

        let relaunched = ProfileStore(settings: settings, directory: dir)
        #expect(relaunched.isOn(.companion))
        #expect(!relaunched.asksCompanionCost)
        relaunched.switchByHand(.companion, true)
        #expect(!relaunched.asksCompanionCost)
        #expect(relaunched.isOn(.companion))

        // Off and on again is a switching on: it asks.
        relaunched.switchByHand(.companion, false)
        #expect(!relaunched.isOn(.companion))
        relaunched.switchByHand(.companion, true)
        #expect(relaunched.asksCompanionCost)
        #expect(!relaunched.isOn(.companion))
    }

    @Test func otherModulesSwitchAtOnce() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.switchByHand(.versions, true)
        #expect(modes.isOn(.versions))
        #expect(!modes.asksCompanionCost)
    }

    @Test func aSettingsFileThatWouldSwitchItOnAsksToo() throws {
        let (source, _, sourceDir) = try store()
        let (target, _, targetDir) = try store()
        defer {
            try? FileManager.default.removeItem(at: sourceDir)
            try? FileManager.default.removeItem(at: targetDir)
        }
        source.setOn(.companion, true)
        let bundle = source.exportBundle()

        target.importBundle(bundle, style: .replace)
        #expect(target.asksCompanionCost)
        #expect(!target.isOn(.companion))
        target.answerCompanionCost(true)
        #expect(target.isOn(.companion))

        // The same file again: it is on already, so nothing is asked.
        target.importBundle(bundle, style: .replace)
        #expect(!target.asksCompanionCost)
        #expect(target.isOn(.companion))
    }

    @Test func theAssistantAsksBeforeItSwitchesItOn() throws {
        var draft = AssistantDraft(firstLaunch: true, menuBar: .make(.limits), reminderHours: [24])
        // A developer's Mac without a notch gets it ticked by the template: asked at «Готово».
        draft.choose(ProfileTemplate.loadAll().first { $0.id == "developer" }, hasNotch: false)
        #expect(draft.hasModule(.companion))
        #expect(draft.mustAskCompanionCost(installed: false))
        #expect(!draft.mustAskCompanionCost(installed: true), "who has it is left alone")

        var refused = draft
        refused.answerCompanionCost(false)
        #expect(!refused.hasModule(.companion))
        #expect(!refused.mustAskCompanionCost(installed: false))

        draft.answerCompanionCost(true)
        #expect(draft.hasModule(.companion))
        #expect(!draft.mustAskCompanionCost(installed: false))
    }
}
