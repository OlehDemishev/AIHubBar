import Foundation
import Testing
@testable import AIHubBar

/// «Скиллы» in the main window: what each used skill's row says, and the context bar.
@MainActor
struct MainSkillsTests {
    private func copy(_ id: Int, scope: String) -> SkillCatalog.Copy {
        SkillCatalog.Copy(skillID: id, installPath: "/s/\(id)/\(scope)", agents: [.claude], scope: scope, project: nil, isEnabled: true,
                          contentHash: "h\(id)", verdict: .safe, folder: "/s/\(id)")
    }

    private func cost(_ id: Int, _ name: String, tokens: Int, scope: String = "user") -> SkillCatalog.ContextCost {
        SkillCatalog.ContextCost(skillID: id, name: name, description: "What \(name) does\nmore", tokens: tokens, lastUsed: nil, copies: [copy(id, scope: scope)])
    }

    @Test func rows() {
        let used = [
            SkillCatalog.Used(name: "write-swift", count: 14, agents: [.claude], skillID: 1, verdict: .safe),
            SkillCatalog.Used(name: "animate", count: 3, agents: [.claude], skillID: 2, verdict: .review),
            SkillCatalog.Used(name: "code-review", count: 2, agents: [.claude], isBuiltIn: true),
            SkillCatalog.Used(name: "bad", count: 1, agents: [.claude], skillID: 4, verdict: .dangerous),
            SkillCatalog.Used(name: "synced", count: 1, agents: [.claude], skillID: 5, verdict: .safe),
            SkillCatalog.Used(name: "local", count: 1, agents: [.claude], skillID: 6, verdict: .safe),
        ]
        let context = [cost(1, "write-swift", tokens: 120), cost(2, "animate", tokens: 80), cost(4, "bad", tokens: 10),
                       cost(5, "synced", tokens: 30, scope: "synced")]
        let conflicts = [SkillCatalog.Group(kind: "skill", name: "animate", copies: [])]
        let rows = MainSkills.rows(used: used, context: context, conflicts: conflicts, updates: [])
        #expect(rows.map(\.chip) == [.tokens(120), .conflict, .builtIn, .dangerous, .tokens(30), nil])
        #expect(rows.map(\.source) == [.own, .own, .builtIn, .own, .account, .project])
        #expect(rows[0].description == "What write-swift does\nmore")
        #expect(rows[0].uses == 14 && rows[2].skillID == nil)
    }

    @Test func shares() {
        let context = [cost(1, "a", tokens: 50), cost(2, "b", tokens: 30), cost(3, "c", tokens: 10), cost(4, "d", tokens: 6), cost(5, "e", tokens: 4)]
        let shares = MainSkills.shares(context)
        #expect(shares.map(\.name) == ["a", "b", "c", nil])
        #expect(shares.map(\.tokens) == [50, 30, 10, 10])
        #expect(MainSkills.shares(Array(context.prefix(2))).map(\.name) == ["a", "b"])
    }

    @Test func unusedTokensCountOnlyTheNeverCalled() {
        let context = [cost(1, "a", tokens: 50), cost(2, "b", tokens: 30), cost(3, "c", tokens: 20)]
        let unused = [SkillCatalog.Group(kind: "skill", name: "b", copies: [copy(2, scope: "user")]),
                      SkillCatalog.Group(kind: "skill", name: "c", copies: [copy(3, scope: "user")]),
                      SkillCatalog.Group(kind: "skill", name: "gone", copies: [])]
        #expect(MainSkills.unusedTokens(unused: unused, context: context) == 50)
        #expect(MainSkills.unusedTokens(unused: [], context: context) == 0)
    }

    @Test func dangerousRowGetsTheShield() {
        let row = MainSkillRow(name: "x", description: "", source: .own, uses: 1, skillID: 1, chip: .dangerous)
        #expect(MainSkills.tile(row).symbol == "exclamationmark.shield.fill")
        let own = MainSkillRow(name: "y", description: "", source: .own, uses: 1, skillID: 2, chip: nil)
        #expect(MainSkills.tile(own).symbol == "person.fill")
    }
}
