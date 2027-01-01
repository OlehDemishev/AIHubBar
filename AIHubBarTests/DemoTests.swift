import XCTest
@testable import AIHubBar

/// The demo copy's sample data (`DemoData`): it must stay whole as the app's types change, and up to date with the
/// release it is recorded for.
@MainActor
final class DemoTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_794_000_000)

    /// A release with news raises `WhatsNew.version`. This fails until the demo shows that release's news too
    /// (docs/RELEASE.md → «Demo»).
    func testTheDemoIsUpToDateWithTheRelease() {
        XCTAssertEqual(DemoData.version, WhatsNew.version,
                       "Add what the new version shows to DemoData (docs/RELEASE.md → Demo), then raise DemoData.version")
    }

    func testTheHostAppIsNotADemo() {
        XCTAssertFalse(DemoMode.isActive)
        XCTAssertFalse(DemoMode.isMisconfigured)
    }

    func testTheStandardSceneFillsEveryBlock() throws {
        let data = DemoData.make(scene: .standard, now: now)
        XCTAssertEqual(data.snapshot?.session?.utilization, 62)
        XCTAssertEqual(data.snapshot?.week?.utilization, 48)
        XCTAssertEqual(UsageForecast.make(history: data.history, current: data.snapshot?.session, now: now), .lastsUntilReset)
        XCTAssertEqual(try XCTUnwrap(UsageForecast.pace(history: data.history, current: data.snapshot?.session, now: now)), 12, accuracy: 0.01)
        let week = try XCTUnwrap(data.week)
        XCTAssertEqual(week.days.reduce(0) { $0 + $1.percent }, 48, accuracy: 0.01)
        XCTAssertFalse(try XCTUnwrap(data.breakdowns[.week]).projects.isEmpty)
        XCTAssertGreaterThan(data.days.count, 20)
        XCTAssertEqual(data.hubLimits.map(\.source), [.codex, .copilot, .antigravity])
        XCTAssertEqual(data.sessions.map(\.state), [.waiting, .running, .running, .done, .running])
        XCTAssertEqual(data.sessions.map(\.session.agent), [.claudeCode, .claudeCode, .codex, .claudeCode, .claudeCode])
        XCTAssertEqual(data.approvals.keys.sorted(), ["demo-session-1"])
        XCTAssertEqual(data.runs.map(\.state), [.running, .succeeded, .succeeded, .succeeded])
        XCTAssertEqual(PairCompare.sides("demo-pair-1", runs: data.runs)?.map(\.agentTitle), [AgentKind.claudeCode.title, AgentKind.codex.title])
        XCTAssertEqual(data.report?.projects.map(\.name), DemoData.projects)
        XCTAssertEqual(DemoData.servers(in: DemoData.projectsDirectory + "/atlas-web").map(\.port), [5173])
        XCTAssertEqual(DemoData.servers(in: DemoData.projectsDirectory + "/atlas-api").map(\.command), ["python3", "postgres"])
        XCTAssertTrue(DemoData.servers(in: DemoData.projectsDirectory + "/landing").isEmpty)
        XCTAssertEqual(data.report?.projects.map(\.health), [.yellow, .green, .red, .green])
        XCTAssertEqual(ClaudeIdentity.parse(try XCTUnwrap(data.claudeIdentity)), ClaudeIdentity(name: "Alex", plan: "Max 5x"))
    }

    /// 0.11: without Claude the first other service with limits leads.
    func testWithoutClaudeCodexIsTheMainService() {
        let data = DemoData.make(scene: .codexMain, now: now)
        XCTAssertNil(data.snapshot)
        XCTAssertNil(data.claudeIdentity)
        let others = data.hubLimits.map { ServiceUsage.hub($0, history: LimitHistory(), now: now) }
        let main = MainService.pick(choice: MainService.auto, claude: nil, others: others)
        XCTAssertEqual(main?.hubSource, .codex)
        XCTAssertEqual(main?.firstLimit?.percent, 57)
        XCTAssertEqual(data.sessions.first?.session.agent, .codex)
    }

    /// 0.18: every session of this Mac has a conversation, read by the same code as a real file, and it ends where the
    /// session's row says it is.
    func testEverySessionHasItsConversation() throws {
        for scene in [DemoMode.Scene.standard, .codexMain] {
            for session in DemoData.make(scene: scene, now: now).sessions.map(\.session) where session.machine == nil {
                XCTAssertEqual(session.transcriptPath, DemoConversation.path(session.id))
                let start = try XCTUnwrap(session.startedAt)
                let lines = SessionTranscript.lines(fromJSONL: DemoConversation.jsonl(session.id, agent: session.agent, from: start, to: session.updatedAt))
                XCTAssertEqual(lines.first?.text, session.firstPrompt, session.id)
                XCTAssertEqual(lines.last { $0.kind == .user }?.text, session.lastPrompt, session.id)
                XCTAssertEqual(lines.last?.kind, session.state == .done ? .assistant : .tool, session.id)
                XCTAssertFalse(lines.contains { $0.kind == .error || $0.text.isEmpty })
                XCTAssertEqual(try XCTUnwrap(lines.last?.at).timeIntervalSince(session.updatedAt), 0, accuracy: 0.01)
            }
        }
    }

    /// 0.16: another computer — a session there and two background tasks, one with its branch waiting to be fetched.
    func testAnotherComputerHasASessionAndTasks() throws {
        let data = DemoData.make(scene: .standard, now: now)
        let remote = data.sessions.filter { $0.session.machine != nil }
        XCTAssertEqual(remote.map(\.session.machine?.id), [DemoData.remoteMachine.id])
        XCTAssertEqual(remote.first?.session.machine?.name, "Mac Studio")
        XCTAssertEqual(data.remoteRuns.map(\.state), [.running, .succeeded])
        XCTAssertEqual(data.remoteRuns.map(\.pending), [false, true])
        XCTAssertEqual(data.remoteRuns.map(\.project), ["atlas-api", "atlas-api"])
        XCTAssertTrue(RemoteMachine.isValidHost(DemoData.remoteMachine.host))
        // Outside the demo copy ssh stays ssh.
        XCTAssertEqual(SSHCommand.executable, "/usr/bin/ssh")
    }

    func testTheDataIsTheSameOnEveryStart() {
        XCTAssertEqual(DemoData.records(now: now, calendar: .current), DemoData.records(now: now, calendar: .current))
    }

    func testAnAnswerInTheDemoLetsTheSessionGoOn() {
        let data = DemoData.make(scene: .standard, now: now)
        let directory = FileManager.default.temporaryDirectory.appending(path: "demo-tests-\(UUID().uuidString)")
        let store = SessionStore(directory: directory, approvalsDirectory: directory)
        store.showDemo(items: data.sessions, approvals: data.approvals)
        store.decide(requestID: "demo-approval-1", allow: true)
        XCTAssertTrue(store.approvals.isEmpty)
        XCTAssertEqual(store.items.first?.state, .running)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    /// The log window reads stream events: a plain-text sample showed an empty window.
    func testTheDemoRunsHaveLogsTheLogWindowReads() {
        let data = DemoData.make(scene: .standard, now: now)
        XCTAssertFalse(data.runs.isEmpty)
        for run in data.runs {
            let entries = StreamJSON.entries(fromLog: DemoData.log(of: run))
            XCTAssertFalse(entries.isEmpty, run.id)
            if run.state != .running { XCTAssertEqual(entries.last?.kind, .result, run.id) }
        }
    }
}
