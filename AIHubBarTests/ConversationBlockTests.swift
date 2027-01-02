import Foundation
import Testing
@testable import AIHubBar

/// How a conversation is put together for the window (SPEC-session-window, stage 3).
struct ConversationBlockTests {
    private typealias Entry = SessionTranscript.Entry
    private static let start = Date(timeIntervalSince1970: 1_767_300_000)
    private func entry(_ id: Int, _ kind: SessionTranscript.Kind, _ text: String = "", tool: String? = nil, via: SessionTranscript.Via? = nil,
                       of: Int? = nil, at: TimeInterval = 0) -> Entry {
        Entry(id: id, kind: kind, at: Self.start.addingTimeInterval(at), text: text, tool: tool, via: via, of: of)
    }
    private func steps(_ block: ConversationBlock?) -> ConversationBlock.Steps? {
        if case .steps(let steps)? = block { steps } else { nil }
    }

    @Test func similarStepsFoldIntoOneAndKeepTheirOutputs() {
        let blocks = ConversationBlock.blocks([
            entry(0, .user, "fix it"), entry(1, .tool, "/a", tool: "Read"), entry(2, .tool, "/b", tool: "Read"),
            entry(3, .result, "B", of: 2), entry(4, .error, "A", of: 1), entry(5, .tool, "npm test", tool: "Bash"),
            entry(6, .result, "ok", of: 5), entry(7, .assistant, "done"),
        ])
        #expect(blocks.map(\.id) == [0, 1, 5, 7])
        let read = steps(blocks[1])
        #expect(read?.group == .read && read?.steps.map { $0.output?.text } == ["A", "B"] && read?.failures == 1)
        #expect(steps(blocks[2])?.steps.first?.output?.text == "ok")
    }

    /// A note or words between them: two groups. An agent that doesn't say whose an output is: in order.
    @Test func wordsPartTheGroupsAndOutputsWithoutACallGoInOrder() {
        let blocks = ConversationBlock.blocks([
            entry(0, .tool, "ls", tool: "shell"), entry(1, .result, "x"), entry(2, .assistant, "next"),
            entry(3, .tool, "pwd", tool: "shell"), entry(4, .tool, "id", tool: "shell"), entry(5, .result, "first"), entry(6, .result, "second"),
            entry(7, .result, "nobody's"),
        ])
        #expect(blocks.map(\.id) == [0, 2, 3, 7])
        #expect(steps(blocks[2])?.steps.map { $0.output?.text } == ["first", "second"])
        #expect(steps(blocks[3])?.steps.first?.call == nil)
    }

    @Test func theMarginSaysWhoOnceUntilAnotherSpeaks() {
        let blocks = ConversationBlock.blocks([
            entry(0, .assistant, "a"), entry(1, .assistant, "b", at: 60), entry(2, .assistant, "c", at: 3_600),
            entry(3, .user, "d", via: .hub, at: 3_601), entry(4, .user, "e", via: .hub, at: 3_602), entry(5, .note, "stopped", at: 3_603),
            entry(6, .note, "merge", via: .session, at: 3_604), entry(7, .assistant, "f", at: 3_605),
        ])
        let opens = blocks.map { block in if case .said(_, let opens) = block { opens } else { false } }
        #expect(opens == [true, false, true, true, true, false, true, true])
    }

    @Test func searchFindsFoldedOutputToo() {
        let blocks = ConversationBlock.blocks([
            entry(0, .user, "Почини вход"), entry(1, .tool, "/a", tool: "Read"), entry(2, .result, "nothing", of: 1),
            entry(3, .tool, "/b", tool: "Read"), entry(4, .result, "Токен истёк", of: 3), entry(5, .assistant, "токен"),
        ])
        #expect(ConversationBlock.matches(" ТОКЕН ", in: blocks) == [.init(block: 1, step: 3), .init(block: 5)])
        #expect(ConversationBlock.matches("  ", in: blocks).isEmpty)
    }
}
