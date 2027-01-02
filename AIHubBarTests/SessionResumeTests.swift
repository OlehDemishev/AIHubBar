import Foundation
import Testing
@testable import AIHubBar

/// A temporary folder with a hook's records, Claude Code's registry and a stand-in `claude` (SPEC-session-window
/// stage 2). Nothing of this Mac's own `~/.claude` or app folder is read.
private struct Bench {
    let folder: URL
    var records: URL { folder.appending(path: "sessions") }
    var registry: URL { folder.appending(path: "registry") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "resume-\(UUID().uuidString)")
        for url in [records, registry] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    func record(_ id: String, state: String = "ended", pid: Int32? = nil, cwd: String? = nil, updated: Date = .now,
                agent: String = "claude", prompt: String? = nil, transcript: String? = nil) throws -> Session {
        var file: [String: Any] = ["session_id": id, "cwd": cwd ?? folder.path, "state": state, "agent": agent,
                                   "updated_at": updated.ISO8601Format()]
        if let pid { file["claude_pid"] = pid }
        if let prompt { file["first_prompt"] = prompt }
        if let transcript { file["transcript_path"] = transcript }
        let data = try JSONSerialization.data(withJSONObject: file)
        try data.write(to: records.appending(path: "\(id).json"))
        return try JSONDecoder().decode(Session.self, from: data)
    }

    func register(_ pid: Int32, session: String) throws {
        try JSONSerialization.data(withJSONObject: ["pid": pid, "sessionId": session, "cwd": "/x"])
            .write(to: registry.appending(path: "\(pid).json"))
    }

    /// Stays until its input closes; writes down what it was started with. With `child` it registers itself and a
    /// process it started, as Claude Code registers its own.
    func claude(register: Bool = false) throws -> URL {
        let script = folder.appending(path: "claude")
        try """
        #!/usr/bin/python3 -I
        import json, os, subprocess, sys
        here = os.path.dirname(sys.argv[0])
        session = sys.argv[-1]
        open(os.path.join(here, "argv.jsonl"), "a").write(json.dumps(sys.argv[1:]) + "\\n")
        open(os.path.join(here, "config"), "w").write(os.environ.get("CLAUDE_CONFIG_DIR", "none"))
        if \(register ? "True" : "False"):
            child = subprocess.Popen(["/bin/sleep", "30"])
            for pid in (os.getpid(), child.pid):
                with open(os.path.join(here, "registry", "%d.json" % pid), "w") as out:
                    json.dump({"pid": pid, "sessionId": session}, out)
        for line in sys.stdin:
            open(os.path.join(here, "got.jsonl"), "a").write(line)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    @MainActor func configure(_ hosted: HostedSessions, claude: URL) {
        hosted.claudePath = { claude.path }
        hosted.directory = folder.appending(path: "hosted")
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.sessionsDirectory = records
        hosted.registryDirectories = [registry]
        hosted.isProcessAlive = { kill($0, 0) == 0 }
        hosted.letGoInterval = .seconds(600)
    }

    func text(_ name: String) -> String {
        (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? ""
    }

    var starts: [Substring] { text("argv.jsonl").split(separator: "\n") }
}

@MainActor
private func wait(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
}

struct OpenSessionsTests {
    @Test func holdersAreTheLiveProcessesNamingTheSession() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let alive: (Int32) -> Bool = { $0 != 12 }
        #expect(OpenSessions.holders(of: "s1", in: [bench.registry], isAlive: alive).isEmpty)
        #expect(OpenSessions.holders(of: "s1", in: [bench.folder.appending(path: "nowhere")], isAlive: alive).isEmpty)
        try bench.register(11, session: "s1")
        try bench.register(12, session: "s1")
        try bench.register(13, session: "other")
        try Data("not json".utf8).write(to: bench.registry.appending(path: "14.json"))
        try Data(#"{"pid": 15, "sessionId": "s1"}"#.utf8).write(to: bench.registry.appending(path: "15.key"))
        #expect(OpenSessions.holders(of: "s1", in: [bench.registry, bench.registry], isAlive: alive) == [11])
    }

    @Test func theRegistryOfTheTranscriptsConfigFolderIsReadToo() throws {
        let home = URL(fileURLWithPath: "/Users/x")
        func session(_ path: String) throws -> Session {
            try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: [
                "session_id": "s", "cwd": "/x", "state": "ended", "updated_at": Date.now.ISO8601Format(), "transcript_path": path,
            ]))
        }
        func paths(_ path: String) throws -> [String] { OpenSessions.registries(for: try session(path), home: home).map(\.path) }
        #expect(try paths("/Users/x/.claude/projects/-x/s.jsonl") == ["/Users/x/.claude/sessions"])
        #expect(try paths("/Users/x/.claude-work/projects/-x/s.jsonl") == ["/Users/x/.claude/sessions", "/Users/x/.claude-work/sessions"])
        #expect(try paths("/Users/x/.codex/sessions/2026/s.jsonl") == ["/Users/x/.claude/sessions"])
    }

    @Test func aRecordIsOpenWhileEitherSaysSo() throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        func open(_ id: String, alive: @escaping (Int32) -> Bool = { $0 == 7 }) -> Bool? {
            OpenSessions.isOpen(id, records: bench.records, registries: [bench.registry], isAlive: alive)
        }
        #expect(open("none") == nil)
        try bench.record("ended")
        #expect(open("ended") == false)
        // One of two processes ended and wrote `ended` over a session still open in the other.
        try bench.register(7, session: "ended")
        #expect(open("ended") == true)
        try bench.record("dead", state: "done", pid: 8)
        #expect(open("dead") == false)
        try bench.record("live", state: "done", pid: 7)
        #expect(open("live") == true)
        try bench.record("recent", state: "done")
        #expect(open("recent") == true)
        try bench.record("stale", state: "done", updated: .now.addingTimeInterval(-SessionRules.staleAfter - 60))
        #expect(open("stale") == false)
    }

    @Test func aChildIsADescendantAndTheParentIsNot() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        #expect(OpenSessions.isDescendant(child.processIdentifier, of: getpid()))
        #expect(OpenSessions.isDescendant(getpid(), of: getpid()))
        #expect(!OpenSessions.isDescendant(getpid(), of: child.processIdentifier))
    }
}

@MainActor
struct HostedResumeTests {
    @Test func aClosedSessionGoesOnWithTheSameID() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude())
        let session = try bench.record("s1")
        defer { hosted.end("s1") }
        #expect(try await hosted.resume(session, text: "дальше") == "s1")
        #expect(hosted.isHosted("s1") && hosted.holds("s1"))
        await wait { bench.text("got.jsonl").contains("дальше") }
        #expect(bench.starts.count == 1 && bench.starts.first?.contains(#""--resume", "s1""#) == true)
        // Running here already: the text goes in, nothing starts.
        #expect(try await hosted.resume(session, text: "ещё") == "s1")
        await wait { bench.text("got.jsonl").contains("ещё") }
        #expect(bench.starts.count == 1)
    }

    @Test func nothingStartsUnlessTheSessionIsKnownToBeClosed() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude())
        func refused(_ session: Session) async -> HostedSessions.Refusal? {
            do { _ = try await hosted.resume(session, text: "x"); return nil } catch { return error as? HostedSessions.Refusal }
        }
        let open = try bench.record("open")
        try bench.register(getpid(), session: "open")
        #expect(await refused(open) == .open)
        #expect(await refused(try bench.record("gone", cwd: bench.folder.appending(path: "removed").path)) == .gone)
        var unknown = try bench.record("unknown")
        try FileManager.default.removeItem(at: bench.records.appending(path: "unknown.json"))
        #expect(await refused(unknown) == .gone)
        unknown = try bench.record("run")
        hosted.isRunElsewhere = { $0 == "run" }
        #expect(await refused(unknown) == .open)
        var far = try bench.record("far")
        far.machine = SessionMachine(id: "m", name: "Air", host: "air.local")
        #expect(await refused(far) == .open)
        #expect(hosted.sessions.isEmpty && hosted.resuming.isEmpty && bench.starts.isEmpty)
    }

    @Test func twoRequestsAtOnceStartOneProcess() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude())
        let session = try bench.record("s1")
        defer { hosted.end("s1") }
        let first = Task { try await hosted.resume(session, text: "one") }
        let second = Task { try await hosted.resume(session, text: "two") }
        var done = 0, refused = 0
        for task in [first, second] {
            do { _ = try await task.value; done += 1 } catch { refused += 1 }
        }
        #expect(done == 1 && refused == 1)
        await wait { !bench.starts.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        #expect(bench.starts.count == 1)
    }

    @Test func restoreLeavesASessionOpenElsewhere() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude())
        try bench.record("taken")
        try bench.register(getpid(), session: "taken")
        try FileManager.default.createDirectory(at: hosted.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([HostedSessions.Kept(id: "taken", folder: bench.folder.path, project: "Ambo")])
            .write(to: hosted.directory.appending(path: "sessions.json"))
        hosted.restoreRetry = .milliseconds(50)
        hosted.restore()
        #expect(hosted.sessions.isEmpty)
        try await Task.sleep(for: .milliseconds(150))
        #expect(hosted.sessions.isEmpty && bench.starts.isEmpty)
        // It was its own old process, still ending: gone on with once it is over.
        try FileManager.default.removeItem(at: bench.registry.appending(path: "\(getpid()).json"))
        defer { hosted.end("taken") }
        await wait { hosted.isHosted("taken") }
        #expect(hosted.isHosted("taken"))
    }

    @Test func aSessionOfAnotherAccountGoesOnUnderIt() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude())
        let session = try bench.record("s1", transcript: "/Users/x/.claude-work/projects/-x/s1.jsonl")
        defer { hosted.end("s1") }
        _ = try await hosted.resume(session, text: nil)
        await wait { !bench.text("config").isEmpty }
        #expect(bench.text("config") == "/Users/x/.claude-work")
    }

    @Test func aSessionOpenedElsewhereIsLetGo() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        let hosted = HostedSessions()
        bench.configure(hosted, claude: try bench.claude(register: true))
        let session = try bench.record("s1")
        defer { hosted.end("s1") }
        _ = try await hosted.resume(session, text: nil)
        await wait { (try? FileManager.default.contentsOfDirectory(atPath: bench.registry.path).count) == 2 }
        // Its own process and one that process started.
        await hosted.letGoOfOpened()
        try await Task.sleep(for: .milliseconds(200))
        #expect(hosted.isHosted("s1"))
        // Another one: the tests' own, which is neither.
        try bench.register(getpid(), session: "s1")
        await hosted.letGoOfOpened()
        await wait { !hosted.isHosted("s1") }
        #expect(!hosted.isHosted("s1"))
        // Ended on purpose: not resumed.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!hosted.isHosted("s1") && bench.starts.count == 1)
    }
}

@MainActor
struct SessionResumeHubTests {
    private func reply(_ mac: MobileJournalTests.Mac, _ command: Mobile.HubCommand) async throws -> [String: Mobile.JSON] {
        let message = Mobile.Message(t: .sessionResume, id: "m1", re: nil, at: 0, b: [:])
        let answer = try #require(await mac.state.answer(command, to: message, from: MobileJournalTests.Mac.phone))
        return try #require(try Mobile.parseJSON(answer.1.bytes).object)
    }

    private func resume(_ id: String, limit: String? = nil) -> Mobile.HubCommand {
        .sessionResume(Mobile.SessionResume(session: id, text: "секретный текст", whenLimit: limit))
    }

    private func code(_ body: [String: Mobile.JSON]) -> String? { body["error"]?.object?["code"]?.string }

    /// Records that left the list (ended an hour ago), read by the store.
    private func closed(_ mac: MobileJournalTests.Mac, _ bench: Bench, _ ids: [String]) async throws {
        for id in ids {
            try bench.record(id, updated: .now.addingTimeInterval(-3600))
            try FileManager.default.createDirectory(at: mac.folder.appending(path: "sessions"), withIntermediateDirectories: true)
            try Data(contentsOf: bench.records.appending(path: "\(id).json"))
                .write(to: mac.folder.appending(path: "sessions/\(id).json"))
        }
        mac.sessions.reload()
        await wait { mac.sessions.closedItems.count == ids.count }
    }

    private func setUp(_ mac: MobileJournalTests.Mac, _ bench: Bench) throws {
        let claude = try bench.claude()
        bench.configure(mac.hosted, claude: claude)
        mac.hosted.sessionsDirectory = mac.folder.appending(path: "sessions")
        // Not the usage of the Mac the tests run on.
        mac.usage.showDemo(snapshot: UsageSnapshot(fetchedAt: .now, windows: [], extra: nil), history: [], week: nil, days: [], breakdowns: [:])
    }

    @Test func aClosedSessionGoesOnFromADevice() async throws {
        let mac = MobileJournalTests.Mac(), bench = try Bench()
        defer { mac.cleanUp(); bench.cleanUp() }
        try setUp(mac, bench)
        try await closed(mac, bench, ["s1", "s2"])
        #expect(code(try await reply(mac, resume("nope"))) == "not_found")

        func row(_ id: String) throws -> [String: Mobile.JSON]? {
            try mac.state.collections()["sessions"]?.first { $0.id == id }.map { try Mobile.parseJSON($0.value.bytes) }?.object
        }
        #expect(try row("s1")?["resumable"] == .bool(true))

        // Open elsewhere: nothing starts.
        try bench.register(getpid(), session: "s2")
        let refused = try await reply(mac, resume("s2"))
        #expect(code(refused) == "busy" && refused["error"]?.object?["text"]?.string?.isEmpty == false)

        let body = try await reply(mac, resume("s1"))
        defer { mac.hosted.end("s1") }
        #expect(body["ok"]?.bool == true && body["id"]?.string == "s1")
        #expect(mac.lines.last?.contains("session s1 resumed") == true)
        #expect(!mac.lines.joined().contains("секретный"))
        let hosted = try row("s1")
        #expect(hosted?["resumable"] == nil)
    }

    @Test func theLimitIsAskedAboutAndForceGoesOn() async throws {
        let mac = MobileJournalTests.Mac(), bench = try Bench()
        defer { mac.cleanUp(); bench.cleanUp() }
        try setUp(mac, bench)
        try await closed(mac, bench, ["s1"])
        mac.usage.showDemo(snapshot: UsageSnapshot(fetchedAt: .now, windows: [
            UsageWindow(key: "five_hour", title: "Сессия", utilization: 99, resetsAt: nil),
        ], extra: nil), history: [], week: nil, days: [], breakdowns: [:])
        let asked = try await reply(mac, resume("s1"))
        #expect(asked["question"]?.object?["kind"]?.string == "limit" && !mac.hosted.holds("s1"))
        #expect(try await reply(mac, resume("s1", limit: "force"))["ok"]?.bool == true)
        mac.hosted.end("s1")
    }

    @Test func otherComputersAndTheHomeFolderAreRefused() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        var worker = try JSONDecoder().decode(Session.self, from: Data(
            #"{"session_id": "worker", "cwd": "/srv/w", "state": "done", "updated_at": "\#(Date.now.ISO8601Format())"}"#.utf8))
        worker.machine = SessionMachine(id: "m", name: "Air", host: "air.local")
        let home = try JSONDecoder().decode(Session.self, from: Data(
            #"{"session_id": "home", "cwd": "\#(NSHomeDirectory())", "state": "ended", "updated_at": "\#(Date.now.ISO8601Format())"}"#.utf8))
        mac.sessions.setLinked(entries: [RemoteSnapshot.Entry(session: worker, alive: true),
                                         RemoteSnapshot.Entry(session: home, alive: nil)], requests: [])
        await wait { mac.sessions.items.count == 2 }
        #expect(code(try await reply(mac, resume("worker"))) == "not_allowed")
        // As a linked row is read as this Mac's only through its record, the home folder is checked by the folder.
        #expect(code(try await reply(mac, resume("home"))) == "not_allowed")
    }

    @Test func aDoneSessionStillOpenIsNotContinuedInPlace() async throws {
        let mac = MobileJournalTests.Mac(), bench = try Bench()
        defer { mac.cleanUp(); bench.cleanUp() }
        try setUp(mac, bench)
        try FileManager.default.createDirectory(at: mac.folder.appending(path: "sessions"), withIntermediateDirectories: true)
        let done = try bench.record("s1", state: "done", pid: 999_999)
        try Data(contentsOf: bench.records.appending(path: "s1.json")).write(to: mac.folder.appending(path: "sessions/s1.json"))
        try bench.register(getpid(), session: "s1")
        mac.sessions.setLinked(entries: [RemoteSnapshot.Entry(session: done, alive: false)], requests: [])
        await wait { !mac.sessions.items.isEmpty }
        let body = try await reply(mac, .sessionContinue(Mobile.SessionContinue(session: "s1", text: "x", whenLimit: "ask", ifOpen: "ask")))
        #expect(body["question"]?.object?["kind"]?.string == "session_open")
        #expect(mac.runs.runs.isEmpty)
    }

    @Test func theCommandIsReadAndAnswersBecomeWords() throws {
        func message(_ t: String, _ body: Mobile.JSONOut) throws -> Mobile.Message {
            let bytes = Mobile.message(t, body: body, re: String(repeating: "c", count: 32), at: 1_764_420_000)
            guard case .known(let message) = try Mobile.parseMessage(bytes) else { throw CancellationError() }
            return message
        }
        let asked = try message("session.resume", .object([("session", .string("s1")), ("text", .string("go")), ("when_limit", .string("force"))]))
        #expect(asked.t.isCommand)
        #expect(try Mobile.hubCommand(asked) == .sessionResume(Mobile.SessionResume(session: "s1", text: "go", whenLimit: "force")))
        for body: Mobile.JSONOut in [.object([("session", .string("s1")), ("text", .string(""))]),
                                     .object([("session", .string("s1")), ("text", .string("x")), ("when_limit", .string("after_reset"))])] {
            #expect(throws: (any Error).self) { try Mobile.hubCommand(try message("session.resume", body)) }
        }
        #expect(MobileLinks.resumeAnswer(try message("reply", Mobile.reply(ok: true, id: "s1"))) == .started(run: "s1"))
        #expect(MobileLinks.resumeAnswer(try message("reply", Mobile.reply(ok: false, error: "busy", text: "t")))
            != MobileLinks.resumeAnswer(try message("reply", Mobile.reply(ok: false, error: "unknown"))))
        let row = try Mobile.parseJSON(Mobile.JSONOut.object([("id", .string("s")), ("state", .string("ended")), ("resumable", .bool(true))]).bytes)
        #expect(MobileLinks.sessionRow(row) == MobileLinks.SessionRow(resumable: true))
    }
}

@MainActor
struct ClosedSessionsTests {
    @Test func theNewestTenAreListedWithTitlesAndWithoutHiddenOnes() async throws {
        let bench = try Bench()
        defer { bench.cleanUp() }
        for n in 0..<12 { try bench.record("s\(n)", updated: .now.addingTimeInterval(-3600 - Double(n))) }
        let store = SessionStore(directory: bench.records, approvalsDirectory: bench.folder.appending(path: "approvals"))
        store.reload()
        await wait { !store.closedItems.isEmpty }
        #expect(store.closedItems.map(\.id) == (0..<10).map { "s\($0)" })
        #expect(store.closedItems.allSatisfy { $0.state == .ended })
        #expect(store.resumable.map(\.id) == (0..<SessionRules.resumableCount).map { "s\($0)" })
        #expect(store.isLocal("s0") && store.rename("s0", to: "Своё") && store.hide("s1"))
        await wait { store.closedItems.first?.session.title == "Своё" && store.closedItems.last?.id == "s10" }
        #expect(store.closedItems.first?.session.title == "Своё")
        #expect(!store.closedItems.contains { $0.id == "s1" } && store.closedItems.count == 10)
        #expect(store.hiddenItems.map(\.id) == ["s1"])
    }

    @Test func theMainListLeavesOutWhatItHasAlready() throws {
        func item(_ id: String, _ age: Double) throws -> SessionStore.Item {
            let session = try JSONDecoder().decode(Session.self, from: Data(
                #"{"session_id": "\#(id)", "cwd": "/x", "state": "ended", "updated_at": "\#(Date.now.addingTimeInterval(-age).ISO8601Format())"}"#.utf8))
            return SessionStore.Item(session: session, state: .ended)
        }
        let linked = [RemoteSnapshot.Entry(session: try item("b", 10).session, alive: nil),
                      RemoteSnapshot.Entry(session: try item("a", 100).session, alive: nil)]
        let shown = MainSessionsView.closed(local: [try item("a", 100), try item("c", 50)], linked: linked, listed: ["c"])
        #expect(shown.map(\.id) == ["b", "a"])
    }
}
