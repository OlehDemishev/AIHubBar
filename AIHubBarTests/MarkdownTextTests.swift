import Foundation
import Testing
@testable import AIHubBar

struct MarkdownTextTests {
    @Test func drawsBoldAndHeadingsAndKeepsLines() {
        let text = "# Posts\n\n**Instagram.** Spring is *here*.\n- one\n- two"
        let result = MarkdownText.attributed(text)
        #expect(String(result.characters) == "Posts\n\nInstagram. Spring is here.\n- one\n- two")
        let bold = result.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.map { String(result[$0.range].characters) } == ["Posts", "Instagram."])
    }

    @Test func leavesCodeFencesAsWritten() {
        let text = "```\nlet a = **b**\n# not a heading\n```\n#hashtag stays"
        #expect(String(MarkdownText.attributed(text).characters) == text)
    }

    @Test func onlyMarkdownFilesAreRead() {
        #expect(MarkdownText.isMarkdown("/tmp/posts-claude.MD"))
        #expect(!MarkdownText.isMarkdown("/tmp/result.txt"))
    }
}
