import Testing
@testable import AIHubBar

struct SearchWordsTests {
    @Test func emptyQueryMatchesEverything() {
        #expect(SearchWords.matches("", in: []))
        #expect(SearchWords.matches("   ", in: ["anything"]))
    }

    @Test func everyWordMustBeSomewhere() {
        #expect(SearchWords.matches("air tests", in: ["MacBook Air", nil, "Run the TESTS"]))
        #expect(!SearchWords.matches("air deploy", in: ["MacBook Air", "Run the tests"]))
    }

    @Test func replyIsTheLastLineAsAnObject() {
        #expect(SSHCommand.reply("Welcome\n{\"ok\": true}\n")?["ok"] as? Bool == true)
        #expect(SSHCommand.reply("{\"ok\": true}\nnot json") == nil)
        #expect(SSHCommand.reply("") == nil)
    }

    @Test func modelAnswerRoot() {
        #expect(SkillReview.root(of: "```json\n{\"words\": []}\n```")?["words"] != nil)
        #expect(SkillReview.root(of: "Sure! {\"words\": []}") == nil)
    }
}
