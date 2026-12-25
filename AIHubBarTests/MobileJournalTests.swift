import Foundation
import Testing
@testable import AIHubBar

/// What a paired phone's actions leave in «Журнал» (`AppLog`): the commands carried out by `MobileAppState.answer`,
/// read from its journal sink, and the lines for what can't be carried out in a test (a task, a fetched branch).
@MainActor
struct MobileJournalTests {
    /// This Mac's stores in a temporary folder and the phone's commands answered by `MobileAppState`.
    @MainActor
    final class Mac {
        let settings: AppSettings
        let sessions: SessionStore
        let runs: RunStore
        let hosted: HostedSessions
        let usage: UsageStore
        let state: MobileAppState
        let folder: URL
        var lines: [String] = []
        /// What went into the person's own «Журнал» (`MobileAppState.noted`).
        var noted: [(words: String, session: String, project: String, from: String)] = []

        init() {
            let name = "mobile-journal-\(UUID().uuidString)"
            settings = AppSettings(defaults: UserDefaults(suiteName: name)!)
            folder = FileManager.default.temporaryDirectory.appending(path: name)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            sessions = SessionStore(directory: folder.appending(path: "sessions"), approvalsDirectory: folder.appending(path: "approvals"))
            runs = RunStore(settings: settings)
            hosted = HostedSessions()
            hosted.approvalsDirectory = folder.appending(path: "approvals")
            hosted.sessionsDirectory = folder.appending(path: "sessions")
            hosted.directory = folder.appending(path: "hosted")
            usage = UsageStore(settings: settings, sessions: sessions)
            let projects = ProjectStore(settings: settings)
            state = MobileAppState(
                settings: settings, sessions: sessions, runs: runs, usage: usage, limits: HubLimitsStore(settings: settings),
                projects: projects, launcher: LaunchController(settings: settings, store: projects, runs: runs, usage: usage),
                services: AIServiceStore(settings: settings), remote: RemoteMachines(settings: settings, sessions: sessions),
                prices: ModelPriceStore(
                    fileURL: folder.appending(path: "prices.json"), fetch: { Data() },
                    speedFileURL: folder.appending(path: "speeds.json"), speedKey: { nil }, get: { _, _ in Data() }),
                hosted: hosted)
            state.journal = { [unowned self] in lines.append($0) }
            state.noted = { [unowned self] in noted.append(($0, $1, $2, $3)) }
        }

        static let phone = Mobile.PairingRecord(
            pairing: "p1", phone: .init(device: "fedcba9876543210", name: "iPhone Олега", platform: "ios", model: "iPhone18,2", app: "1.0.0"),
            phoneKey: "", tx: "", rx: "", paired: 0, next: 0, window: Mobile.ReplayWindow())

        /// Another computer that sees this one through the relay (a controller).
        static let computer = Mobile.PairingRecord(
            pairing: "p2", phone: .init(device: "0123456789abcdef", name: "MacBook Air", platform: "macos", model: "Mac", app: "0.17.0",
                                        computer: "B0BA0000-0000-4000-8000-000000000002"),
            phoneKey: "", tx: "", rx: "", paired: 0, next: 0, window: Mobile.ReplayWindow())

        @discardableResult
        func send(_ command: Mobile.HubCommand, from record: Mobile.PairingRecord = phone) async -> Bool? {
            let message = Mobile.Message(t: .reply, id: "m1", re: nil, at: 0, b: [:])
            guard let answer = await state.answer(command, to: message, from: record) else { return nil }
            guard case .object(let fields) = answer.1, case .bool(let ok)? = fields.first(where: { $0.0 == "ok" })?.1 else {
                return nil
            }
            return ok
        }

        func addRequest(_ id: String, session: String) {
            sessions.approvals[session] = ApprovalRequest(
                id: id, sessionID: session, project: "Ambo", tool: "Bash", summary: "rm -rf build",
                created: Date.now.timeIntervalSince1970, pid: nil)
        }

        /// A running run with no process: `stop` finds nothing to signal.
        func addRun(_ id: String) {
            runs.runs.append(BackgroundRun(
                id: id, project: "Ambo", projectPath: "/p/Ambo", folder: "/p/Ambo", worktreeBranch: nil, commandTitle: "Задача",
                task: "секретный текст задачи", startedAt: .now, timeLimitMinutes: 60, pid: nil, state: .running,
                finishedAt: nil, summary: nil, pullRequestURL: nil, notified: false))
        }

        func decision(_ id: String) -> String? {
            try? String(contentsOf: folder.appending(path: "approvals/\(id).decision"), encoding: .utf8)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test func permissionAnswersNameThePhoneTheToolAndTheProject() async {
        let mac = Mac()
        defer { mac.cleanUp() }
        try? FileManager.default.createDirectory(at: mac.folder.appending(path: "approvals"), withIntermediateDirectories: true)
        mac.addRequest("req1", session: "s1")
        mac.addRequest("req2", session: "s2")
        #expect(await mac.send(.approvalAnswer(id: "req1", allow: true)) == true)
        #expect(await mac.send(.approvalAnswer(id: "req2", allow: false)) == true)
        #expect(mac.lines == [
            "Mobile: permission allowed from «iPhone Олега»: Bash in Ambo",
            "Mobile: permission denied from «iPhone Олега»: Bash in Ambo",
        ])
        #expect(mac.decision("req1") != nil && mac.decision("req2") != nil)
        // The command's text stays out of the log.
        #expect(!mac.lines.joined().contains("rm -rf"))
    }

    /// The phone and the other computer see whether «Не спать» holds this Mac (`hub.keep_awake`); not known is null.
    @Test func theHubSaysWhetherItIsKeptAwake() throws {
        let mac = Mac()
        func keepAwake() throws -> Mobile.JSON? {
            let hub = try #require(mac.state.collections()["hub"]?.first)
            return try Mobile.parseJSON(hub.value.bytes).object?["keep_awake"]
        }
        #expect(try keepAwake() == .null)
        mac.state.keepsAwake = { true }
        #expect(try keepAwake() == .bool(true))
        mac.state.keepsAwake = { false }
        #expect(try keepAwake() == .bool(false))
    }

    @Test func stoppedRunsAreWritten() async {
        let mac = Mac()
        defer { mac.cleanUp() }
        mac.addRun("run-1")
        mac.addRun("run-2")
        #expect(await mac.send(.runStop(id: "run-1")) == true)
        #expect(await mac.send(.runStopAll) == true)
        #expect(mac.lines == [
            "Mobile: background run run-1 (Ambo) stopped from «iPhone Олега»",
            "Mobile: 2 background runs stopped from «iPhone Олега»",
        ])
        #expect(!mac.lines.joined().contains("секретный"))
    }

    @Test func refusedCommandsWriteNothing() async {
        let mac = Mac()
        defer { mac.cleanUp() }
        #expect(await mac.send(.approvalAnswer(id: "nope", allow: true)) == false)
        #expect(await mac.send(.runStop(id: "nope")) == false)
        #expect(await mac.send(.runFetchBranch(id: "nope")) == false)
        #expect(await mac.send(.taskStart(.init(
            computer: "", project: "nope", agent: .claude, text: "x", whenLimit: nil, worktree: nil))) == false)
        #expect(mac.lines.isEmpty)
    }

    /// «Забрать ветку» from a computer that sees this Mac: a run of this Mac's own goes to the project's remote, with
    /// what it left uncommitted; a phone gets no such push, and a project without a remote is refused.
    @Test func aComputerTakesThisMacsBranchThroughTheRemote() async throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        let origin = mac.folder.appending(path: "origin.git").path
        let work = mac.folder.appending(path: "Ambo").path
        let tree = mac.folder.appending(path: "Ambo-run").path
        try git(["init", "-q", "--bare", origin])
        try git(["clone", "-q", origin, work])
        try git(["-C", work, "-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "start"])
        try git(["-C", work, "worktree", "add", "-q", "-b", "aihubbar/run-1", tree])
        try Data("made by the task".utf8).write(to: URL(fileURLWithPath: tree).appending(path: "new.txt"))
        mac.runs.runs.append(BackgroundRun(
            id: "run-1", project: "Ambo", projectPath: work, folder: tree, worktreeBranch: "aihubbar/run-1", commandTitle: "Задача",
            task: "Добавить файл", startedAt: .now, timeLimitMinutes: 60, pid: nil, state: .succeeded,
            finishedAt: .now, summary: nil, pullRequestURL: nil, notified: false))

        #expect(await mac.send(.runFetchBranch(id: "run-1")) == false)
        #expect(await mac.send(.runFetchBranch(id: "run-1"), from: Mac.computer) == true)
        #expect(try git(["--git-dir", origin, "show", "aihubbar/run-1:new.txt"]) == "made by the task")
        #expect(mac.lines == ["Mobile: branch of run run-1 in Ambo pushed for «MacBook Air»"])

        try git(["-C", work, "remote", "remove", "origin"])
        #expect(await Mobile.pushRunBranch(folder: tree, branch: "aihubbar/run-1", task: "x") == .noRemote)
        #expect(await mac.send(.runFetchBranch(id: "run-1"), from: Mac.computer) == false)
    }

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return String(decoding: data, as: UTF8.self)
    }

    @Test func taskLines() {
        typealias J = Mobile.Journal
        #expect(J.task(.started(run: "r1"), project: "Ambo", from: "iPhone Олега")
            == "Mobile: task started in Ambo from «iPhone Олега», run r1")
        #expect(J.task(.started(run: nil), project: "Ambo", from: "iPhone Олега")
            == "Mobile: task sent to Ambo from «iPhone Олега»")
        #expect(J.task(.asked("limit"), project: "Ambo", from: "iPhone Олега")
            == "Mobile: task for Ambo from «iPhone Олега» waits for an answer (limit)")
        #expect(J.task(.failed, project: "Ambo", computer: "Air", from: "iPhone Олега")
            == "Mobile: task for Ambo on Air from «iPhone Олега» did not start")
        #expect(J.task(.started(run: "r2"), project: "Ambo", computer: "Air", from: "iPhone Олега")
            == "Mobile: task started in Ambo on Air from «iPhone Олега», run r2")
    }

    @Test func branchAndRemoteRunLines() {
        typealias J = Mobile.Journal
        #expect(J.branch("r1", project: "Ambo", computer: "Air", fetched: true, from: "iPhone")
            == "Mobile: branch of run r1 from Air into Ambo fetched from «iPhone»")
        #expect(J.branch("r1", project: "Ambo", computer: "Air", fetched: false, from: "iPhone")
            == "Mobile: branch of run r1 from Air into Ambo not fetched (asked from «iPhone»)")
        #expect(J.branch("r1", project: "Ambo", computer: "Air", fetched: nil, from: "iPhone")
            == "Mobile: branch of run r1 from Air into Ambo asked from «iPhone», still fetching")
        #expect(J.runStopped("r1", project: "Ambo", computer: "Air", from: "iPhone")
            == "Mobile: background run r1 (Ambo, Air) stopped from «iPhone»")
        #expect(J.runsStopped(1, from: "iPhone") == "Mobile: 1 background run stopped from «iPhone»")
    }

    @Test func phoneNameIsOneShortLine() {
        // The name is the phone's own text: it can't start a line of its own in the log.
        #expect(Mobile.Journal.phone("iPhone\n2026-12-01 INFO forged") == "«iPhone 2026-12-01 INFO forged»")
        #expect(Mobile.Journal.phone("  ") == "«?»")
        #expect(Mobile.Journal.phone(String(repeating: "a", count: 100)) == "«\(String(repeating: "a", count: 64))…»")
    }
}
