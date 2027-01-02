import Foundation
import Testing
@testable import AIHubBar

@Suite struct SessionWorkTests {
    private func read(_ records: [[String: Any]]) -> (lines: [SessionTranscript.Line], work: SessionWork) {
        var lines: [SessionTranscript.Line] = [], work = SessionWork()
        for record in records {
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self)
            SessionTranscript.append(record: Substring(text), to: &lines, work: &work)
        }
        return (lines, work)
    }

    private func uses(_ id: String, _ tool: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "assistant", "timestamp": "2027-01-02T01:51:33.929Z", "message": ["content": [["type": "tool_use", "id": id, "name": tool, "input": input]]]]
    }

    private func gives(_ id: String, _ result: [String: Any]) -> [String: Any] {
        ["type": "user", "timestamp": "2027-01-02T01:51:33.989Z", "toolUseResult": result,
         "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]]]
    }

    // MARK: Diffs

    @Test func anEditsPatchStandsUnderItsStep() throws {
        let (lines, _) = read([
            uses("t1", "Edit", ["file_path": "/p/a.swift"]),
            gives("t1", ["filePath": "/p/a.swift", "structuredPatch": [["oldStart": 8, "oldLines": 2, "newStart": 8, "newLines": 3, "lines": [" let a = 1", "-let b = 2", "+let b = 3", "+let c = 4"]]]]),
        ])
        let blocks = ConversationBlock.blocks(SessionTranscript.entries(lines))
        guard case .steps(let steps) = try #require(blocks.first) else { return #expect(Bool(false)) }
        let diff = try #require(steps.steps.first?.diffs.first)
        #expect(diff == StepDiff(path: "/p/a.swift", added: 2, removed: 1, text: "@@ -8,2 +8,3 @@\n let a = 1\n-let b = 2\n+let b = 3\n+let c = 4"))
        #expect(steps.added == 2 && steps.removed == 1)
    }

    @Test func aNewFileAndACommandsChangesAreDiffsToo() {
        let made = StepDiff.of(claude: ["type": "create", "filePath": "/p/n.txt", "content": "one\ntwo\n", "structuredPatch": [Any]()])
        #expect(made == [StepDiff(path: "/p/n.txt", added: 2, removed: 0, text: "+one\n+two")])
        let shell = StepDiff.of(claude: ["stdout": "", "bashEditDiff": ["moreFiles": 1, "files": [
            ["filePath": "/p/x", "hunks": [["oldStart": 1, "oldLines": 1, "newStart": 1, "newLines": 0, "lines": ["-x"]]]]]]])
        #expect(shell == [StepDiff(path: "/p/x", added: 0, removed: 1, text: "@@ -1,1 +1,0 @@\n-x")])
        #expect(StepDiff.of(claude: ["stdout": "x"]).isEmpty && StepDiff.of(claude: nil).isEmpty)
    }

    @Test func codexPatchIsReadFileByFile() {
        let patch = "*** Begin Patch\n*** Update File: a.py\n@@ def f\n-x\n+y\n*** Add File: b.py\n+z\n*** End Patch"
        #expect(StepDiff.of(patch: patch) == [StepDiff(path: "a.py", added: 1, removed: 1, text: "@@ def f\n-x\n+y"),
                                              StepDiff(path: "b.py", added: 1, removed: 0, text: "+z")])
        #expect(StepDiff.of(patch: "ls").isEmpty)
    }

    @Test func aLongDiffKeepsItsCountAndItsBeginning() {
        let diff = StepDiff(path: "a", lines: Array(repeating: "+" + String(repeating: "x", count: 99), count: 1000))
        #expect(diff.added == 1000 && diff.cut && diff.text.count <= StepDiff.maxText)
    }

    // MARK: Agents and commands

    @Test func aBackgroundCommandRunsUntilItsEndIsTold() {
        let began = [uses("t1", "Bash", ["command": "sleep 240", "description": "Sleep for a while", "run_in_background": true]),
                     gives("t1", ["stdout": "", "backgroundTaskId": "b19"])]
        #expect(read(began).work.running(since: nil).map(\.title) == ["Sleep for a while"])
        // Watched, not over: no status.
        let watched: [String: Any] = ["type": "queue-operation", "operation": "enqueue", "content": "<task-notification>\n<task-id>b19</task-id>\n<summary>line</summary>"]
        #expect(read(began + [watched]).work.items.count == 1)
        let over: [String: Any] = ["type": "queue-operation", "operation": "enqueue", "content": "<task-notification>\n<task-id>b19</task-id>\n<status>killed</status>"]
        #expect(read(began + [over]).work.items.isEmpty)
        let stopped = [uses("t2", "TaskStop", ["task_id": "b19"]), gives("t2", ["message": "Successfully stopped task: b19 (sleep 240)", "task_id": "b19"])]
        #expect(read(began + stopped).work.items.isEmpty)
    }

    @Test func anAgentIsSeenWhileItsAnswerIsAwaitedAndInTheBackground() {
        let call = uses("t1", "Agent", ["description": "Read the docs", "prompt": "…"])
        let awaited = read([call]).work.items
        #expect(awaited.map(\.id) == ["t1"] && awaited.first?.stoppable == false)
        #expect(read([call, gives("t1", ["status": "completed", "agentId": "a1"])]).work.items.isEmpty)
        let apart = read([call, gives("t1", ["status": "async_launched", "agentId": "a1"])]).work.items
        #expect(apart.map(\.id) == ["a1"] && apart.first?.title == "Read the docs" && apart.first?.stoppable == true)
    }

    @Test func whatAnEarlierProcessRanIsGone() {
        let work = read([uses("t1", "Bash", ["command": "x"]), gives("t1", ["backgroundTaskId": "b1"])]).work
        #expect(work.running(since: Date(timeIntervalSince1970: 1_700_000_000)).count == 1)
        #expect(work.running(since: .distantFuture).isEmpty)
        #expect(SessionWork.started(getpid()).map { $0 < .now } == true && SessionWork.started(nil) == nil)
    }

    @MainActor @Test func theStripShowsTheStepUnderWay() {
        let todos = [SessionTodo(content: "a", status: .completed), SessionTodo(content: "b", status: .pending), SessionTodo(content: "c", status: .inProgress)]
        #expect(SessionStrip.current(todos)?.content == "c" && SessionStrip.shows(todos: todos, work: []))
        #expect(!SessionStrip.shows(todos: [todos[0]], work: []) && !SessionStrip.shows(todos: [], work: []))
    }

    // MARK: The wire

    @Test func anotherDeviceReadsTheSame() throws {
        let big = StepDiff(path: "/p/a", lines: (0..<500).map { "+line \($0) " + String(repeating: "y", count: 20) })
        let line = SessionTranscript.Line(n: 0, kind: .result, text: "ok", diffs: [big, StepDiff(path: "/p/b", added: 1, removed: 0, text: "+z")])
        let log = Mobile.message("session.log", body: Mobile.sessionLog(session: "s-1", lines: [line], rev: 1, before: nil, after: nil), id: String(repeating: "a", count: 32), at: 1)
        guard case .known(let message) = try Mobile.parseMessage(log), case .page(let page)? = Mobile.sessionLogAnswer(message) else { return #expect(Bool(false)) }
        let diffs = try #require(page.lines.first?.diffs)
        #expect(diffs.count == 2 && diffs[0].added == 500 && diffs[0].cut && diffs[0].text.unicodeScalars.count <= 4000 && diffs[1].text == "+z")

        let todos = [SessionTodo(content: "Write", status: .inProgress)]
        let work = [SessionWork.Item(id: "b1", kind: .command, title: "npm test", since: Date(timeIntervalSince1970: 5)),
                    SessionWork.Item(id: "t1", kind: .agent, title: "Read", stoppable: false)]
        for hosted in [true, false] {
            let bytes = Mobile.message("session.work", body: Mobile.sessionWork(session: "s-1", todos: todos, work: work, stoppable: hosted), id: String(repeating: "b", count: 32), at: 1)
            guard case .known(let message) = try Mobile.parseMessage(bytes) else { return #expect(Bool(false)) }
            let read = MobileLinks.work(message)
            #expect(read.todos == todos && read.work.map(\.id) == ["b1", "t1"] && read.work.map(\.stoppable) == [hosted, false])
        }
    }
}
