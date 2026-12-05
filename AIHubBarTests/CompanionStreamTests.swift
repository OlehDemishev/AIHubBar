import Foundation
import Testing
@testable import AIHubBar

struct CompanionStreamTests {
    @Test func theAnswerIsReadOutOfUnfinishedJSON() {
        #expect(CompanionStream.answer(soFar: "") == "")
        #expect(CompanionStream.answer(soFar: #"{"ans"#) == "", "JSON without the answer yet shows nothing")
        #expect(CompanionStream.answer(soFar: "```json\n") == "")
        #expect(CompanionStream.answer(soFar: #"{"answer": "Две сессии ж"#) == "Две сессии ж")
        #expect(CompanionStream.answer(soFar: #"{"answer":"Сказал \"да\"\nи всё","task":""}"#) == "Сказал \"да\"\nи всё")
        #expect(CompanionStream.answer(soFar: #"{"answer":"путь a\/b é"#) == "путь a/b é")
        #expect(CompanionStream.answer(soFar: #"{"answer":"смайл 😀!"#) == "смайл 😀!")
        #expect(CompanionStream.answer(soFar: #"{"answer":"обрыв \"#) == "обрыв ", "an escape cut short waits")
        #expect(CompanionStream.answer(soFar: #"{"answer":"обрыв \u00"#) == "обрыв ")
        #expect(CompanionStream.answer(soFar: "Просто текст без JSON") == "Просто текст без JSON")
    }

    @Test func onlyFinishedSentencesAreSaid() {
        #expect(CompanionStream.sentences(in: "Привет. Как де") == "Привет.")
        #expect(CompanionStream.sentences(in: "Версия 3.") == "", "a full stop with nothing after it may be a number")
        #expect(CompanionStream.sentences(in: "Он сказал «стоп!» и ушёл. Ещё") == "Он сказал «стоп!» и ушёл.")
        #expect(CompanionStream.sentences(in: "Правда? Да! Нет") == "Правда? Да!")

        #expect(CompanionStream.toSay("Привет.", after: "") == "Привет.")
        #expect(CompanionStream.toSay("Привет. Как дела?", after: "Привет.") == "Как дела?")
        #expect(CompanionStream.toSay("Привет.", after: "Привет.") == nil)
        #expect(CompanionStream.toSay("Пока.", after: "Привет.") == nil, "never says a changed part again")
    }

    @Test func theAPIsEventsAddUp() {
        var tally = CompanionStream.Tally(model: "claude-haiku-5-5")
        let lines = [
            "event: message_start",
            #"data: {"type":"message_start","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":5,"output_tokens":1}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"answer\":\"Да"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":".\"}"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}"#,
            #"data: {"type":"message_stop"}"#,
        ]
        let grew = lines.map { tally.read(event: $0) }
        #expect(grew == [false, false, false, true, true, false, false])
        #expect(tally.text == #"{"answer":"Да."}"#)
        #expect(tally.answer == .success(SkillReviewer.Answer(text: #"{"answer":"Да."}"#, model: "claude-haiku-5-5", inputTokens: 15, outputTokens: 7)))

        var refused = CompanionStream.Tally(model: "m")
        _ = refused.read(event: #"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#)
        #expect(refused.answer == .failure(.init(code: "refusal")))
        var failed = CompanionStream.Tally(model: "m")
        _ = failed.read(event: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        #expect(failed.answer == .failure(.init(code: "Overloaded")))
        #expect(CompanionStream.Tally(model: "m").answer == .failure(.init(code: "network")), "a stream that broke off is no answer")
    }

    @Test func claudeCodesLinesAddUp() {
        let box = CompanionStream.Box(model: "claude-haiku-5-5")
        #expect(box.read(claude: #"{"type":"system","subtype":"init"}"#) == nil)
        #expect(box.read(claude: #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}}"#) == "Hi")
        #expect(box.read(claude: #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" there"}}}"#) == "Hi there")
        #expect(box.read(claude: "not json") == nil)
        let result = #"{"type":"result","subtype":"success","is_error":false,"result":"Hi there","usage":{"input_tokens":3,"output_tokens":2}}"#
        #expect(box.read(claude: result) == nil)
        #expect(box.result == result)
        #expect(SkillReviewer.claudeAnswer(result, model: "claude-haiku-5-5").map(\.text) == .success("Hi there"))
    }

    @Test func claudeStreamsOnlyWhenAsked() {
        let plain = SkillReviewer.claudeArguments(systemFile: "/s", model: "m")
        #expect(plain.contains("json") && !plain.contains("--verbose"))
        let streaming = SkillReviewer.claudeArguments(systemFile: "/s", model: "m", streaming: true)
        #expect(streaming.contains("stream-json") && streaming.contains("--verbose") && streaming.contains("--include-partial-messages"))
        #expect(streaming.contains("--tools") && streaming.contains("--strict-mcp-config"), "still no tools, settings or MCP")
    }

    @Test func aProcessesLinesComeAsWritten() async throws {
        let lines = Lines()
        let result = try await ProcessRunner.run("/bin/sh", ["-c", "printf 'один\\nдва\\nтри'"], timeout: .seconds(10),
                                                 stdoutLines: { lines.append($0) })
        #expect(lines.all == ["один", "два", "три"], "the last line without its newline comes at the end")
        #expect(result.stdoutText == "один\nдва\nтри")
    }

    @MainActor @Test func theBubbleShowsTheAnswerAsItIsWritten() async {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-stream-\(UUID().uuidString)")!)
        let companion = CompanionController(settings: settings)
        let seen = Lines()
        companion.askModel = { _, partial in
            partial(#"{"answer":"Две сес"#)
            seen.append(companion.partial)
            partial(#"{"answer":"Две"#)
            seen.append(companion.partial)
            seen.append(companion.asking ?? "")
            return .success(CompanionTalk.Reply(text: #"{"answer":"Две сессии ждут.","task":""}"#))
        }
        companion.ask("что там?")
        while companion.thinking { await Task.yield() }
        #expect(seen.all == ["Две сес", "Две сес", "что там?"], "words are never taken back")
        #expect(companion.asking == nil && companion.partial.isEmpty)
        #expect(companion.remembered.last?.answer == "Две сессии ждут.")
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
