import CryptoKit
import Foundation
import Network
import Testing
@testable import AIHubBar

/// This computer as a controller of another computer's hub (SPEC-computers-relay stage 1): the request it sends, what
/// the hub accepts from a computer, the answer it checks, and the other computer's sessions in the panel.
struct MobileLinkTests {
    /// Security pass 2026-12-09: a branch name from a linked computer is checked before `git fetch`.
    @Test func fetchedBranchNamesAreChecked() {
        for good in ["claude/fix-login-3f2a", "feat/x.y", "run-12", "a"] { #expect(Mobile.isFetchableBranch(good), "\(good)") }
        for bad in ["", "-upload-pack=x", "/abs", "a..b", "a//b", "a/.hidden", "x.lock", "x/", "HEAD", "a b", "a:b",
                    "a~1", "a^", "a@{1}", "*", "ветка", String(repeating: "a", count: 201)] {
            #expect(!Mobile.isFetchableBranch(bad), "\(bad)")
        }
    }

    typealias JSON = Mobile.JSON
    typealias JSONOut = Mobile.JSONOut

    private let hub = Mobile.KeyPair.generate()
    private let now: Int64 = 1_764_420_000
    private let hubComputer = "C0FFEE00-0000-4000-8000-000000000001"
    private let myComputer = "B0BA0000-0000-4000-8000-000000000002"

    private var me: Mobile.ControllerInfo {
        Mobile.ControllerInfo(device: "1111222233334444", name: "MacBook Air", app: "0.17", computer: myComputer)
    }

    private func code() throws -> (open: Mobile.OpenCode, code: Mobile.PairingCode) {
        let made = try Mobile.OpenCode.make(
            hubID: "fedcba9876543210", hub: hub, name: "Mac mini", relay: "https://relay.example",
            lan: ["192.168.1.20:47321"], now: now)
        return (made.code, try Mobile.parsePairingURL(made.url))
    }

    /// A request sealed by hand, to send what the controller itself never would.
    private func sealed(platform: String, computer: String?, reverse: JSONOut?, secret: [UInt8]) throws -> String {
        let phone = Mobile.KeyPair.generate()
        var fields: [(String, JSONOut)] = [
            ("v", .integer(1)), ("t", .string("pair.request")), ("phone_key", .string(Libsodium.base64URL(phone.publicKey))),
            ("device", .string("0123456789abcdef")), ("name", .string("x")), ("platform", .string(platform)),
            ("model", .string("x")), ("app", .string("1")),
            ("proof", .string(Libsodium.base64URL(Mobile.proof(secret: secret, phoneKey: phone.publicKey)))),
            ("at", .integer(now)),
        ]
        if let computer { fields.append(("computer", .string(computer))) }
        if let reverse { fields.append(("reverse", reverse)) }
        let bytes = try #require(Libsodium.seal(JSONOut.object(fields).bytes, publicKey: hub.publicKey))
        return Libsodium.base64URL(bytes)
    }

    // MARK: The request

    @Test func hubOpensTheControllersRequest() throws {
        let (open, code) = try code()
        let out = try Mobile.controllerRequest(code: code, me: me, reverse: true, at: now)
        let request = try Mobile.openPairRequest(
            sealed: out.sealed, hub: hub, secret: open.secret, expires: open.expires, now: now + 10)
        #expect(request.platform == .macos && request.platform.isComputer)
        #expect(request.computer == myComputer)
        #expect(request.reverse == true)
        #expect(request.name == "MacBook Air" && request.device == "1111222233334444")
        #expect(request.hash == out.hash)
        // Both sides see the same six digits, the same relay address and keys that talk to each other.
        #expect(out.digits == Mobile.sas(hubKey: hub.publicKey, phoneKey: request.phoneKey, secret: open.secret))
        #expect(out.relayID == Mobile.relayID(hubKey: hub.publicKey, phoneKey: request.phoneKey, secret: open.secret))
        let hubKeys = try Mobile.hubSessionKeys(hub: hub, phoneKey: request.phoneKey, secret: open.secret)
        #expect(hubKeys.tx == out.keys.rx && hubKeys.rx == out.keys.tx && hubKeys.pairing == out.keys.pairing)
        // The LAN text carries the same sealed request under the code's rendezvous.
        let text = try #require(Mobile.parseJSON(Array(out.text.utf8)).object)
        #expect(text["rv"]?.string == Mobile.rendezvous(secret: open.secret) && text["sealed"]?.string == out.sealed)
    }

    @Test func noReverseUnlessAsked() throws {
        let (open, code) = try code()
        let out = try Mobile.controllerRequest(code: code, me: me, reverse: nil, at: now)
        let request = try Mobile.openPairRequest(
            sealed: out.sealed, hub: hub, secret: open.secret, expires: open.expires, now: now)
        #expect(request.reverse == nil && request.computer == myComputer)
    }

    @Test func hubRefusesRequestsOfTheWrongShape() throws {
        let (open, _) = try code()
        let cases: [(String, String?, JSONOut?, String)] = [
            ("macos", nil, nil, "a computer without its id"),
            ("windows", "not-a-uuid", nil, "a computer id that is not a UUID"),
            ("ios", myComputer, nil, "a phone naming a computer"),
            ("android", nil, .bool(true), "a phone asking for the reverse pairing"),
            ("linux", myComputer, .string("yes"), "reverse that is not a bool"),
        ]
        for (platform, computer, reverse, why) in cases {
            let request = try sealed(platform: platform, computer: computer, reverse: reverse, secret: open.secret)
            #expect(throws: Mobile.Refusal.shape, "\(why)") {
                try Mobile.openPairRequest(sealed: request, hub: hub, secret: open.secret, expires: open.expires, now: now)
            }
        }
        let fine = try sealed(platform: "linux", computer: myComputer.lowercased(), reverse: .bool(false), secret: open.secret)
        let request = try Mobile.openPairRequest(sealed: fine, hub: hub, secret: open.secret, expires: open.expires, now: now)
        #expect(request.platform == .linux && request.reverse == false)
    }

    @Test func sameComputerIgnoresCase() {
        #expect(Mobile.sameComputer(myComputer, myComputer.lowercased()))
        #expect(!Mobile.sameComputer(myComputer, hubComputer))
        #expect(!Mobile.sameComputer(nil, hubComputer))
    }

    @Test func namesAreCutToWholeCharacters() {
        #expect(Mobile.cutToBytes(String(repeating: "я", count: 100)).utf8.count == 128)
        #expect(Mobile.cutToBytes("  Mac\u{7}mini ") == "Macmini")
        #expect(Mobile.cutToBytes("\u{1}") == "?")
    }

    // MARK: The answer

    private func answer(_ bytes: [UInt8]) throws -> Mobile.Message {
        guard case .known(let message) = try Mobile.parseMessage(bytes) else { throw Mobile.Refusal.shape }
        return message
    }

    @Test func pairAcceptForThisRequest() throws {
        let accept = try answer(Mobile.pairAccept(
            hub: "fedcba9876543210", hubName: "Mac mini", computer: hubComputer, relay: "https://relay.example",
            request: "abc", reverse: false, at: now))
        #expect(try Mobile.pairAnswer(accept, requestHash: "abc") == .accepted(Mobile.PairAccept(
            hub: "fedcba9876543210", hubName: "Mac mini", computer: hubComputer, relay: "https://relay.example",
            reverse: false)))
        #expect(throws: Mobile.Refusal.proof) { try Mobile.pairAnswer(accept, requestHash: "other") }
        let reject = try answer(Mobile.pairReject(.declined, at: now))
        #expect(try Mobile.pairAnswer(reject, requestHash: "abc") == .rejected("declined"))
        let hello = try answer(Mobile.message("hello", body: .object([]), at: now))
        #expect(try Mobile.pairAnswer(hello, requestHash: "abc") == nil)
    }

    // MARK: Sessions in the panel

    @Test func onlyTheHubsOwnSessionsAndRequests() throws {
        let hubInfo = Mobile.LinkRecord.Hub(device: "fedcba9876543210", name: "Mac mini", computer: hubComputer)
        func item(_ fields: [String: JSON]) -> JSON { .object(fields) }
        var state = MobileLinkClient.HubState(rev: 3)
        state.collections["sessions"] = [
            "s1": item(["id": .string("s1"), "computer": .string(hubComputer.lowercased()), "state": .string("stuck"),
                        "updated_at": .number(Double(now)), "project": .string("ClaudePult"),
                        "task": .string("Fix the bar"), "context_percent": .number(42)]),
            "s2": item(["id": .string("s2"), "computer": .string(myComputer), "state": .string("running"),
                        "updated_at": .number(Double(now))]),
            "s3": item(["id": .string("s3"), "computer": .string(hubComputer), "state": .string("ended"),
                        "updated_at": .number(Double(now))]),
        ]
        state.collections["requests"] = [
            "r1": item(["id": .string("r1"), "session": .string("s1"), "computer": .string(hubComputer),
                        "tool": .string("Bash"), "summary": .string("ls"), "created_at": .number(Double(now))]),
            "r2": item(["id": .string("r2"), "session": .string("s2"), "computer": .string(myComputer),
                        "tool": .string("Bash"), "created_at": .number(Double(now))]),
        ]
        let items = Mobile.linkedItems(state, hub: hubInfo)
        #expect(items.entries.map(\.session.id) == ["s1", "s3"])
        let first = try #require(items.entries.first)
        #expect(first.session.state == .running && first.alive == true)
        #expect(first.session.project == "ClaudePult" && first.session.firstPrompt == "Fix the bar")
        #expect(first.context == 0.42)
        #expect(first.session.machine == SessionMachine(id: "link:" + hubComputer.lowercased(), name: "Mac mini", host: ""))
        #expect(items.entries.last?.alive == nil)
        #expect(items.requests.map(\.id) == ["r1"])
        #expect(items.requests.first?.machineID == Mobile.linkMachineID(hubComputer))
    }

    /// «Сессии 0» on the Air (2026-12-03): a session as the hub writes it reaches the link's card as one open session,
    /// and so does the same computer's row while it answers over SSH instead.
    @Test func hubSessionCountsOnTheLinksCard() throws {
        let file: [String: Any] = ["session_id": "s1", "cwd": "/Users/me/Projects/Papiro", "state": "waiting",
                                   "updated_at": Date(timeIntervalSince1970: TimeInterval(now)).formatted(.iso8601),
                                   "agent": "claude"]
        let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        let hubItem = SessionStore.Item(session: session, state: .waiting, context: 0.3)
        let wire = try Mobile.parseJSON(Mobile.session(hubItem, computer: hubComputer).bytes)
        var state = MobileLinkClient.HubState(rev: 1)
        state.collections["sessions"] = ["s1": wire]
        let hubInfo = Mobile.LinkRecord.Hub(device: "fedcba9876543210", name: "Mac mini", computer: hubComputer.lowercased())
        let entries = Mobile.linkedItems(state, hub: hubInfo).entries
        let items = SessionStore.merged(local: [], remote: entries, now: Date(timeIntervalSince1970: TimeInterval(now + 60)))
        let link = MobileLinks.Link(id: "p", name: "Mac mini", computer: hubComputer, paired: .now, online: true,
                                    route: .relay, lastSeen: .now, viaSSH: false, known: true)
        #expect(link.openSessions(in: items, sshMachine: nil).map(\.id) == ["s1"])

        var overSSH = session
        overSSH.machine = SessionMachine(id: "ssh-mini", name: "Mac mini", host: "mini.local")
        let sshItems = [SessionStore.Item(session: overSSH, state: .running)]
        #expect(link.openSessions(in: sshItems, sshMachine: "ssh-mini").isEmpty)
        var both = link
        both.viaSSH = true
        #expect(both.openSessions(in: sshItems, sshMachine: "ssh-mini").map(\.id) == ["s1"])
    }

    /// The linked computer's screen: its projects, the one waiting for you first, then by their last move, empty ones
    /// last; another computer's task (the hub passes its workers' on) is not this one's.
    @Test func linkedComputerPutsWaitingProjectsFirst() throws {
        let file: [String: Any] = ["session_id": "s1", "cwd": "/Users/me/Projects/Papiro", "state": "waiting",
                                   "updated_at": Date(timeIntervalSince1970: TimeInterval(now - 600)).formatted(.iso8601),
                                   "agent": "claude"]
        let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
        let wire = try Mobile.parseJSON(Mobile.session(SessionStore.Item(session: session, state: .waiting), computer: hubComputer).bytes)
        func json(_ value: Any) throws -> JSON { try Mobile.parseJSON(Array(JSONSerialization.data(withJSONObject: value))) }
        var state = MobileLinkClient.HubState(rev: 3)
        state.collections["sessions"] = ["s1": wire]
        state.collections["computers"] = ["c": try json([
            "id": hubComputer, "name": "Mac mini",
            "projects": [["key": "a", "name": "Quiet"], ["key": "b", "name": "Papiro"], ["key": "c", "name": "Busy"]],
        ])]
        state.collections["runs"] = [
            "r1": try json(["id": "r1", "computer": hubComputer.lowercased(), "project": "Busy", "task": "Fix it", "state": "running",
                            "paused_by_limit": false, "started_at": now - 60, "branch": "aihubbar/fix", "cost_usd": 0.42]),
            "r2": try json(["id": "r2", "computer": "someone-else", "project": "Busy", "task": "Theirs", "state": "succeeded",
                            "started_at": now - 30, "finished_at": now - 10]),
        ]
        let hubInfo = Mobile.LinkRecord.Hub(device: "fedcba9876543210", name: "Mac mini", computer: hubComputer.lowercased())
        let computer = Mobile.LinkedComputer(state, hub: hubInfo)
        #expect(computer.projects.map(\.name) == ["Papiro", "Busy", "Quiet"])
        #expect(computer.projects[0].waits)
        let busy = computer.projects[1]
        #expect(busy.runs.map(\.id) == ["r1"])
        #expect(busy.runningRuns == 1)
        #expect(busy.runs[0].cost == 0.42)
        #expect(busy.runs[0].branch == "aihubbar/fix")
        #expect(computer.projects[2].sessions.isEmpty && computer.projects[2].runs.isEmpty)
    }

    /// The last state is kept on disk, readable only by this user, so the screen shows it with its time after a restart.
    @Test func linkStateCacheKeepsTheLastState() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LinkStates-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = Mobile.LinkStateCache(folder: folder)
        let pairing = "0123456789abcdef0123456789abcdef"
        var state = MobileLinkClient.HubState(rev: 7)
        state.collections["runs"] = ["r1": .object(["id": .string("r1"), "state": .string("running"), "started_at": .number(1000)])]
        state.lastSeen = Date(timeIntervalSince1970: TimeInterval(now))
        state.online = true
        cache.save(state, pairing: pairing)

        let loaded = try #require(cache.load(pairing))
        #expect(loaded.rev == 7)
        #expect(loaded.collections == state.collections)
        #expect(loaded.lastSeen == state.lastSeen)
        #expect(!loaded.online)
        let file = folder.appending(path: pairing + ".json").path
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        cache.save(state, pairing: "../elsewhere")
        #expect(cache.load("../elsewhere") == nil)
        cache.remove(pairing)
        #expect(cache.load(pairing) == nil)
    }

    /// What the hub answers `task.start`: the run, its question (asked the person here, then sent again), or why not.
    @Test func taskStartAnswers() {
        func reply(_ body: [String: JSON]) -> Mobile.Message { Mobile.Message(t: .reply, id: "a", re: "b", at: now, b: body) }
        #expect(Mobile.TaskAnswer(reply(["ok": .bool(true), "id": .string("run-1")])) == .started(run: "run-1"))
        #expect(Mobile.TaskAnswer(reply(["ok": .bool(false), "question": .object(["kind": .string("limit"), "text": .string("Almost out")])]))
                == .question(kind: "limit", text: "Almost out"))
        guard case .failed = Mobile.TaskAnswer(reply(["ok": .bool(false), "error": .object(["code": .string("not_found")])])) else {
            Issue.record("not_found is a failure")
            return
        }
        guard case .failed(let text) = Mobile.TaskAnswer(reply(["ok": .bool(false), "error": .object(["code": .string("failed"), "text": .string("no claude")])])) else {
            Issue.record("failed is a failure")
            return
        }
        #expect(text.contains("no claude"))
        guard case .failed = Mobile.TaskAnswer(nil) else {
            Issue.record("no answer is a failure")
            return
        }
    }

    /// What the hub answers `session.continue`: its question about an open session, its own words for a refusal, and
    /// the task under its session.
    @Test func sessionContinueAnswers() throws {
        func reply(_ body: [String: JSON]) -> Mobile.Message { Mobile.Message(t: .reply, id: "a", re: "b", at: now, b: body) }
        #expect(Mobile.TaskAnswer(reply(["ok": .bool(false), "question": .object(["kind": .string("session_open"), "text": .string("Open")])]),
                                  session: true) == .question(kind: "session_open", text: "Open"))
        #expect(Mobile.TaskAnswer(reply(["ok": .bool(false), "error": .object(["code": .string("not_allowed"), "text": .string("Go on there")])]),
                                  session: true) == .failed("Go on there"))
        let project = Mobile.TaskAnswer(reply(["ok": .bool(false), "error": .object(["code": .string("not_found")])]))
        let session = Mobile.TaskAnswer(reply(["ok": .bool(false), "error": .object(["code": .string("not_found")])]), session: true)
        #expect(project != session)
        let run = try #require(Mobile.LinkedRun([
            "id": .string("r1"), "project": .string("Ambo"), "state": .string("running"), "started_at": .number(1), "session": .string("s1"),
        ]))
        #expect(run.session == "s1")
    }

    /// A task there that ended, or stopped for the limit, is told here once: only one seen running before, only the
    /// hub's own.
    @Test func runChangesBetweenTwoStates() throws {
        let hubInfo = Mobile.LinkRecord.Hub(device: "fedcba9876543210", name: "Mac mini", computer: hubComputer.lowercased())
        func state(_ runs: [String: (String, Bool)], computer: String? = nil) throws -> MobileLinkClient.HubState {
            var state = MobileLinkClient.HubState(rev: 1)
            state.collections["runs"] = try runs.mapValues { value in
                try Mobile.parseJSON(Array(JSONSerialization.data(withJSONObject: [
                    "id": "", "computer": computer ?? hubComputer, "project": "Papiro", "task": "t", "state": value.0,
                    "paused_by_limit": value.1, "started_at": now,
                ])))
            }
            for key in state.collections["runs"]!.keys {
                if case .object(var fields)? = state.collections["runs"]?[key] {
                    fields["id"] = .string(key)
                    state.collections["runs"]?[key] = .object(fields)
                }
            }
            return state
        }
        let before = try state(["a": ("running", false), "b": ("running", false), "c": ("succeeded", false)])
        let after = try state(["a": ("succeeded", false), "b": ("running", true), "c": ("succeeded", false), "d": ("failed", false)])
        let changes = Mobile.runChanges(before: before, after: after, hub: hubInfo)
        #expect(changes.finished.map(\.id) == ["a"])
        #expect(changes.paused.map(\.id) == ["b"])
        #expect(Mobile.runChanges(before: nil, after: after, hub: hubInfo) == Mobile.RunChanges(), "nothing for a first state")
        let theirs = Mobile.runChanges(before: try state(["a": ("running", false)], computer: "other"),
                                       after: try state(["a": ("succeeded", false)], computer: "other"), hub: hubInfo)
        #expect(theirs.finished.isEmpty)
        let notice = Mobile.RunNotice(finished: changes.finished[0], computer: "Mac mini")
        #expect(notice.title.contains("Mac mini") && notice.title.contains("Papiro"))
        let html = notice.telegramHTML(changes.finished[0])
        #expect(html.hasPrefix("<b>") && html.contains(RunMessage.escape(notice.title)), "Telegram gets the same title, in bold")
        #expect(!html.contains("<i></i>"))
    }

    /// MCP's way to a linked computer: a request beside the app, its answer back; only the MCP server's own request
    /// while it runs.
    @Test func linkTaskFilesCarryARequestAndItsAnswer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "link-tasks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = LinkTaskFiles.Request(id: "req-1", pairing: "p", project: "Papiro", task: "Run", created: Date.now.timeIntervalSince1970,
                                            pid: ProcessInfo.processInfo.processIdentifier, thread: nil)
        let app = Task { () -> LinkTaskFiles.Request? in
            for _ in 0..<100 {
                if let found = LinkTaskFiles.requests(in: folder).first {
                    LinkTaskFiles.answer(found.id, .init(run: "run-9"), in: folder)
                    return found
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return nil
        }
        let answer = await LinkTaskFiles.ask(request, in: folder, wait: 5, poll: .milliseconds(20))
        #expect(answer == LinkTaskFiles.Answer(run: "run-9"))
        #expect(await app.value == request)
        #expect(LinkTaskFiles.requests(in: folder).isEmpty, "nothing is left behind")

        var dead = request
        dead.id = "req-2"
        dead.pid = 999_999
        LinkTaskFiles.answer("x", .init(), in: folder) // makes the folder
        try JSONEncoder().encode(dead).write(to: folder.appending(path: "req-2.request.json"))
        #expect(LinkTaskFiles.requests(in: folder).isEmpty, "a request whose server is gone is not sent")

        let computers = [("Mac mini", "a"), ("MacBook Air", "b"), ("Mac Studio", "c")].map {
            LinkTaskFiles.Computer(pairing: $0.1, name: $0.0, online: true, lastSeen: nil, claude: true, codex: false,
                                   backgroundAllowed: true, projects: [], runs: [])
        }
        #expect(LinkTaskFiles.computer(named: "mac mini", in: computers)?.pairing == "a")
        #expect(LinkTaskFiles.computer(named: "Air", in: computers)?.pairing == "b")
        #expect(LinkTaskFiles.computer(named: "Mac", in: computers) == nil, "more than one has that word")
    }

    // MARK: Against the hub

    final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Value
        init(_ value: Value) { _value = value }
        var value: Value {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<250 where !(await condition()) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await condition())
    }

    @Test func hubRefusesItsOwnComputer() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let code = try Mobile.parsePairingURL(try await hub.newCode(lan: []))
        var itself = me
        itself.computer = fixture.identity.computer.lowercased()
        let out = try Mobile.controllerRequest(code: code, me: itself, reverse: nil, at: fixture.clock.now)
        let socket = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(out.text), from: socket)
        #expect(socket.closed?.code == 4003)
        #expect(!fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } })
    }

    @Test func linksOverTheLANSocketAndSyncs() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { nil },
            now: { clock.now }, lanWait: 2, pairWait: .seconds(20))
        let shown = Box<String?>(nil)
        let linking = Task { try await client.pair(url: url, reverse: true) { shown.value = $0 } }

        // The hub shows the request as a computer's, with the digits the controller shows.
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        let pending = fixture.events.all.compactMap { if case .pending(let request?) = $0 { request } else { nil } }.first
        #expect(pending?.platform == .macos && pending?.name == "MacBook Air")
        try await waitFor { shown.value != nil }
        #expect(pending?.digits == shown.value)
        await hub.decide(true)

        let record = try await linking.value
        #expect(record.hub == Mobile.LinkRecord.Hub(device: "0123456789abcdef", name: "Mac mini", computer: fixture.identity.computer))
        #expect(record.relay == "https://relay.example" && record.lan == ["127.0.0.1:\(port)"])
        let kept = fixture.store.loadAll().records
        #expect(kept.count == 1 && kept.first?.isComputer == true && kept.first?.phone.computer == myComputer)
        #expect(Mobile.LinkStore(folder: folder, machine: "MAC-B").loadAll().records.map(\.pairing) == [record.pairing])

        // Connected after the press: hello and sync, the hub's state, online on the LAN.
        try await waitFor { await client.states[record.pairing]?.rev != nil }
        let state = await client.states[record.pairing]
        #expect(state?.online == true && state?.route == .lan)

        await client.unpair(record.pairing)
        #expect(await client.links.isEmpty)
        try await waitFor { fixture.store.loadAll().records.isEmpty }
        await client.stop()
    }

    /// The hub answers a session's files under the request's own type, not `reply` (seen 2026-12-06 from the Air:
    /// «Файлы» of a Mac mini session turned until «Тот компьютер не ответил», the answers were dropped on arrival).
    @Test func filesAnswersReachTheOneWhoAsked() async throws {
        struct FilesHandler: Mobile.HubHandler {
            let basic: Mobile.BasicHandler
            func state(for pairing: Mobile.PairingRecord) async -> Mobile.JSONOut { await basic.state(for: pairing) }
            func answer(_ command: Mobile.HubCommand, to message: Mobile.Message, from pairing: Mobile.PairingRecord) async
                -> (Mobile.MessageType, Mobile.JSONOut)? {
                let session = Mobile.JSONOut.string("0123456789abcdef")
                switch command {
                case .sessionDiff: return (.sessionDiff, .object([("session", session), ("files", .array([]))]))
                case .filesList: return (.filesList, .object([("session", session), ("path", .string("")), ("entries", .array([]))]))
                case .filesRead:
                    return (.filesRead, .object([("session", session), ("path", .string("a.txt")), ("offset", .integer(0)),
                                                 ("size", .integer(2)), ("version", .string(String(repeating: "a", count: 64))),
                                                 ("text", .string("hi"))]))
                case .filesWrite:
                    return (.filesWrite, .object([("session", session), ("path", .string("a.txt")),
                                                  ("version", .string(String(repeating: "b", count: 64)))]))
                default: return await basic.answer(command, to: message, from: pairing)
                }
            }
        }
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let clock = fixture.clock, events = fixture.events
        let hub = MobileHub(
            identity: fixture.identity, store: fixture.store,
            handler: FilesHandler(basic: .init(computer: fixture.identity.computer, name: fixture.info.name)), info: fixture.info,
            now: { clock.now }, events: { events.add($0) }, journal: { _ in })
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { nil },
            now: { clock.now }, lanWait: 2, pairWait: .seconds(20))
        let linking = Task { try await client.pair(url: url, reverse: false) { _ in } }
        try await waitFor { events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        let record = try await linking.value
        try await waitFor { await client.states[record.pairing]?.rev != nil }

        let session = ("session", Mobile.JSONOut.string("0123456789abcdef"))
        let asked: [(Mobile.MessageType, [(String, Mobile.JSONOut)])] = [
            (.sessionDiff, [session]),
            (.filesList, [session, ("path", .string(""))]),
            (.filesRead, [session, ("path", .string("a.txt")), ("offset", .integer(0))]),
            (.filesWrite, [session, ("path", .string("a.txt")), ("version", .string(String(repeating: "a", count: 64))),
                           ("edits", .array([.object([("from", .integer(0)), ("to", .integer(2)), ("text", .string("ho"))])]))]),
        ]
        for (type, body) in asked {
            let answer = await client.request(type, body: .object(body), to: record.pairing, timeout: .seconds(3))
            #expect(answer?.t == type, "\(type.rawValue)")
        }
        await client.stop()
    }

    /// The hub's app starts again (seen 2026-12-06 between the Mac mini and the Air): for a few seconds nothing answers
    /// in the LAN, the link goes to the relay's socket — which stays open whether the hub is there or not — and the
    /// LAN has to be tried again from there, or the link stays dead until this app starts again.
    @Test func comesBackToTheLANFromTheRelaysSocket() async throws {
        let relay = try QuietRelay()
        let relayPort = try await relay.start()
        defer { relay.stop() }
        var fixture = MobileHubTests.Fixture()
        fixture.info.relay = "http://127.0.0.1:\(relayPort)"
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let auth = Mobile.RelayAuth(url: fixture.info.relay, device: "1111222233334444", token: "token")
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { auth },
            now: { clock.now }, lanWait: 0.4, lanRetry: 0.3, pairWait: .seconds(20))
        let linking = Task { try await client.pair(url: url, reverse: nil) { _ in } }
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        let record = try await linking.value
        try await waitFor { await client.states[record.pairing]?.route == .lan }

        // The hub's app quits: the link is on the relay's socket, where no hub answers.
        server.stop()
        try await waitFor { await client.states[record.pairing]?.online == false }
        try await waitFor { relay.opened > 0 }

        // It starts again on the same port, and the link is back in the LAN without anything else happening.
        let again = try MobileLANServer(hub: hub, port: port, loopbackOnly: true)
        _ = try await again.start()
        defer { again.stop() }
        try await waitFor { await client.states[record.pairing]?.online == true }
        #expect(await client.states[record.pairing]?.route == .lan)
        await client.stop()
    }

    /// The relay closes the link's socket with 4402 (beyond the free tier, no Pro): the relay is left out for the pause,
    /// not asked again every few seconds, and the LAN is tried as before.
    @Test func aLinkRefusedForProOnTheRelayKeepsTryingTheLAN() async throws {
        let relay = try QuietRelay(closing: Mobile.CloseCode.proRequired.rawValue)
        let relayPort = try await relay.start()
        defer { relay.stop() }
        var fixture = MobileHubTests.Fixture()
        fixture.info.relay = "http://127.0.0.1:\(relayPort)"
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let auth = Mobile.RelayAuth(url: fixture.info.relay, device: "1111222233334444", token: "token")
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { auth },
            now: { clock.now }, lanWait: 0.4, lanRetry: 0.3, pairWait: .seconds(20))
        let linking = Task { try await client.pair(url: url, reverse: nil) { _ in } }
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        let record = try await linking.value
        try await waitFor { await client.states[record.pairing]?.route == .lan }

        // The hub's app quits: the link goes to the relay, which refuses it for Pro.
        server.stop()
        try await waitFor { relay.opened > 0 }
        try await Task.sleep(for: .seconds(3))
        #expect(relay.accepted == 1, "the relay is left out after 4402, not tried after 1 s and 2 s")

        // The LAN is still tried: the hub's app starts again and the link is back.
        let again = try MobileLANServer(hub: hub, port: port, loopbackOnly: true)
        _ = try await again.start()
        defer { again.stop() }
        for _ in 0..<150 where await client.states[record.pairing]?.online != true {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await client.states[record.pairing]?.online == true)
        #expect(await client.states[record.pairing]?.route == .lan)
        #expect(relay.accepted == 1)
        await client.stop()
    }

    /// The relay is down (500 to everything: its free plan's daily limit): the link leaves the relay out for the pause,
    /// and the LAN is tried as before.
    @Test func aLinkWhoseRelayIsDownKeepsTryingTheLAN() async throws {
        let relay = try RefusingRelay(status: 500)
        let relayPort = try await relay.start()
        defer { relay.stop() }
        var fixture = MobileHubTests.Fixture()
        fixture.info.relay = "http://127.0.0.1:\(relayPort)"
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let auth = Mobile.RelayAuth(url: fixture.info.relay, device: "1111222233334444", token: "token")
        let outage = Mobile.RelayOutage()
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { auth },
            now: { clock.now }, lanWait: 0.4, lanRetry: 0.3, pairWait: .seconds(20),
            downPause: .init(first: .seconds(600), cap: .seconds(600)), outage: outage)
        let linking = Task { try await client.pair(url: url, reverse: nil) { _ in } }
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        let record = try await linking.value
        try await waitFor { await client.states[record.pairing]?.route == .lan }

        // The hub's app quits: the link goes to the relay, which is down.
        server.stop()
        try await waitFor { relay.upgrades > 0 }
        // Without the pause the relay was asked again about every 4 s (the LAN, then the relay, 1 s, 2 s, 4 s apart).
        try await Task.sleep(for: .seconds(9))
        #expect(relay.upgrades == 1, "the relay is left out after 500, not tried again with the usual backoff")
        #expect(outage.pausedUntil(fixture.info.relay) != nil)

        // The LAN is still tried: the hub's app starts again and the link is back.
        let again = try MobileLANServer(hub: hub, port: port, loopbackOnly: true)
        _ = try await again.start()
        defer { again.stop() }
        for _ in 0..<150 where await client.states[record.pairing]?.online != true {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await client.states[record.pairing]?.online == true)
        #expect(await client.states[record.pairing]?.route == .lan)
        #expect(relay.upgrades == 1)
        #expect(relay.calls.isEmpty)
        await client.stop()
    }

    // MARK: Pairing through the relay

    /// A pairing with a hub that has no LAN address, through `relay`; how it ended comes from `outcome`.
    private struct RelayPairing {
        let fixture: MobileHubTests.Fixture
        let hub: MobileHub
        let secret: [UInt8]
        let url: String
        let folder: URL
        let client: MobileLinkClient
        let outcome: Task<Result<Mobile.LinkRecord, MobileLinkClient.Failure>, Never>

        func cleanUp() {
            outcome.cancel()
            fixture.cleanUp()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func pairing(
        through relay: MailboxRelay, wait: Duration = .seconds(20), proPause: Duration = .seconds(600),
        downPause: Mobile.RelayDownPause = .init(first: .seconds(600), cap: .seconds(600)),
        outage: Mobile.RelayOutage = .init(), recorded: Bool = false
    ) async throws -> RelayPairing {
        let url = "http://127.0.0.1:\(try await relay.start())"
        if recorded { outage.down(url, status: 500, retryAfter: nil, pause: downPause) }
        var fixture = MobileHubTests.Fixture()
        fixture.info.relay = url
        let hub = fixture.hub()
        let code = try await hub.newCode(lan: [])
        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        let me = me, clock = fixture.clock
        let auth = Mobile.RelayAuth(url: url, device: "1111222233334444", token: "token")
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { auth },
            now: { clock.now }, pairWait: wait, proPause: proPause, downPause: downPause, outage: outage)
        let outcome = Task { () async -> Result<Mobile.LinkRecord, MobileLinkClient.Failure> in
            do throws(MobileLinkClient.Failure) {
                return .success(try await client.pair(url: code, reverse: nil) { _ in })
            } catch {
                return .failure(error)
            }
        }
        return RelayPairing(
            fixture: fixture, hub: hub, secret: try Mobile.parsePairingURL(code).secret, url: url, folder: folder,
            client: client, outcome: outcome)
    }

    /// 4402 with a pause longer than the code is waited for (as in the app: 10 min against 5): the pairing ends at once
    /// with a reason, on one socket.
    @Test func aPairingRefusedForProEndsWhenThePauseOutlivesTheCode() async throws {
        let relay = try MailboxRelay { _ in .close(Mobile.CloseCode.proRequired.rawValue) }
        defer { relay.stop() }
        let started = ContinuousClock.now
        let pairing = try await pairing(through: relay, wait: .seconds(8))
        defer { pairing.cleanUp() }
        #expect(await pairing.outcome.value.failure == .unreachable)
        #expect(ContinuousClock.now - started < .seconds(6), "not a silent wait for the timeout")
        #expect(relay.upgrades == 1)
    }

    /// 4402 with a pause that fits: the next socket only after it, not after 2 s.
    @Test func aPairingRefusedForProWaitsAPauseThatFits() async throws {
        let relay = try MailboxRelay { _ in .close(Mobile.CloseCode.proRequired.rawValue) }
        defer { relay.stop() }
        let pairing = try await pairing(through: relay, proPause: .seconds(5))
        defer { pairing.cleanUp() }
        try await waitFor { relay.upgrades == 1 }
        try await Task.sleep(for: .milliseconds(3500))
        #expect(relay.upgrades == 1, "no socket after 2 s")
        try await waitFor { relay.upgrades == 2 }
    }

    /// 500 to the upgrade: the outage is recorded for every socket, the next try comes after its pause.
    @Test func aPairingWhoseRelayIsDownWaitsAndRecordsTheOutage() async throws {
        let relay = try MailboxRelay { _ in .status(500) }
        defer { relay.stop() }
        let outage = Mobile.RelayOutage()
        let pairing = try await pairing(
            through: relay, downPause: .init(first: .seconds(5), cap: .seconds(5)), outage: outage)
        defer { pairing.cleanUp() }
        try await waitFor { outage.pausedUntil(pairing.url) != nil }
        try await Task.sleep(for: .milliseconds(3500))
        #expect(relay.upgrades == 1, "no socket after 2 s")
        try await waitFor { relay.upgrades == 2 }
    }

    /// An outage another socket recorded holds the pairing's socket back too, and it goes on once that socket opened.
    @Test func aPairingWaitsOutAnOutageAnotherSocketRecorded() async throws {
        let relay = try MailboxRelay { _ in .status(404) }
        defer { relay.stop() }
        let outage = Mobile.RelayOutage()
        let pairing = try await pairing(
            through: relay, downPause: .init(first: .seconds(15), cap: .seconds(15), recheck: .milliseconds(100)),
            outage: outage, recorded: true)
        defer { pairing.cleanUp() }
        try await waitFor { relay.sealed != nil }
        try await Task.sleep(for: .seconds(1))
        #expect(relay.upgrades == 0)
        outage.up(pairing.url)
        try await waitFor { relay.upgrades == 1 }
    }

    /// An outage that outlives the code: said at once, with no request for the person there to press on.
    @Test func aPairingEndsWhenARecordedOutageOutlivesTheCode() async throws {
        let relay = try MailboxRelay { _ in .status(404) }
        defer { relay.stop() }
        let pairing = try await pairing(through: relay, wait: .seconds(4), recorded: true)
        defer { pairing.cleanUp() }
        #expect(await pairing.outcome.value.failure == .unreachable)
        #expect(relay.upgrades == 0 && relay.sealed == nil)
    }

    /// A pairing that was cancelled (another code was pasted) opens no more sockets.
    @Test func aCancelledPairingLeavesTheRelayAlone() async throws {
        let relay = try MailboxRelay { _ in .status(404) }
        defer { relay.stop() }
        let pairing = try await pairing(through: relay, wait: .seconds(6))
        defer { pairing.cleanUp() }
        try await waitFor { relay.upgrades == 1 }
        pairing.outcome.cancel()
        try await Task.sleep(for: .seconds(1))
        #expect(relay.upgrades <= 2)
    }

    /// The usual pairing: 404 until the press there, tried every 2 s, then the hub's `pair.accept` from the mailbox.
    @Test func aPairingThroughTheRelayIsLinkedAfterThePress() async throws {
        let accept = Box<String?>(nil)
        let relay = try MailboxRelay { _ in accept.value.map { .text($0) } ?? .status(404) }
        defer { relay.stop() }
        let outage = Mobile.RelayOutage()
        let pairing = try await pairing(through: relay, outage: outage)
        defer { pairing.cleanUp() }
        try await waitFor { relay.upgrades == 2 }
        #expect(outage.pausedUntil(pairing.url) == nil)
        let sealed = try #require(relay.sealed)
        let socket = MobileHubTests.FakeConnection()
        let request = JSONOut.object([("rv", .string(Mobile.rendezvous(secret: pairing.secret))), ("sealed", .string(sealed))])
        await pairing.hub.received(request.bytes, from: socket)
        await pairing.hub.decide(true)
        let frame: String = try #require(socket.sent.last)
        accept.value = frame
        let record = try await pairing.outcome.value.get()
        #expect(record.hub.name == "Mac mini" && record.relay == pairing.url)
        #expect(await pairing.client.links.map(\.pairing) == [record.pairing])
        await pairing.client.stop()
    }

    /// The hub's app quits and the socket to it stays open on this side (seen 2026-12-06 on the Air: «Established»
    /// minutes after the Mac mini's app was gone), so nothing is ever read from it again. A ping without an answer has
    /// the socket closed and the link opened again.
    @Test func aSocketWhoseHubIsGoneIsOpenedAgain() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let proxy = try FreezingProxy(to: port)
        let through = try await proxy.start()
        defer { proxy.stop() }
        let url = try await hub.newCode(lan: ["127.0.0.1:\(through)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { nil },
            now: { clock.now }, lanWait: 2, pingEvery: 0.3, pingWait: 0.3, pairWait: .seconds(20))
        let linking = Task { try await client.pair(url: url, reverse: nil) { _ in } }
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        let record = try await linking.value
        try await waitFor { await client.states[record.pairing]?.route == .lan }

        // Nothing more comes through the sockets that are open, and none of them closes.
        let before = proxy.accepted
        proxy.freeze()
        try await waitFor { proxy.accepted > before }
        try await waitFor { await client.states[record.pairing]?.online == true }
        #expect(await client.states[record.pairing]?.route == .lan)
        await client.stop()
    }

    @Test @MainActor func onlyAPairingCodeIsTakenFromTheClipboard() {
        #expect(MobileLinks.codeOnClipboard("  aihubbar://pair?v=1&h=x \n") == "aihubbar://pair?v=1&h=x")
        #expect(MobileLinks.codeOnClipboard("https://example.com") == nil)
        #expect(MobileLinks.codeOnClipboard(nil) == nil)
        #expect(MobileLinks.codeOnClipboard("aihubbar://pair?" + String(repeating: "a", count: 3000)) == nil)
    }
}

/// A relay that takes a pairing's socket and says nothing: the hub is not there. With `closing`, it closes each socket
/// with that code as soon as it is open (4402: the relay's «needs Pro»), after `greeting` if there is one.
final class QuietRelay: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "quiet-relay")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var count = 0
    private var acceptedCount = 0
    private let closing: UInt16?
    private let greeting: String?

    /// WebSockets opened.
    var opened: Int { lock.withLock { count } }
    /// Every connection that came, a plain HTTP call too (it never opens as a WebSocket).
    var accepted: Int { lock.withLock { acceptedCount } }

    init(closing: UInt16? = nil, greeting: String? = nil) throws {
        self.closing = closing
        self.greeting = greeting
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.setClientRequestHandler(queue) { protocols, _ in
            NWProtocolWebSocket.Response(status: .accept, subprotocol: protocols.first)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { connections.append(connection); acceptedCount += 1 }
            let closing = closing, greeting = greeting
            connection.stateUpdateHandler = { [weak self] state in
                guard case .ready = state else { return }
                self?.lock.withLock { self?.count += 1 }
                guard let closing else { return }
                if let greeting {
                    let text = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                    connection.send(content: Data(greeting.utf8), contentContext: text, isComplete: true, completion: .contentProcessed { _ in })
                }
                let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
                metadata.closeCode = closing == 1000 ? .protocolCode(.normalClosure) : .privateCode(closing)
                let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
                connection.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
            }
            connection.start(queue: queue)
            receive(on: connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let done = NSLock()
            nonisolated(unsafe) var answered = false
            listener.stateUpdateHandler = { [listener] state in
                let first = done.withLock { () -> Bool in
                    if answered { return false }
                    switch state {
                    case .ready, .failed: answered = true; return true
                    default: return false
                    }
                }
                guard first else { return }
                if case .failed(let error) = state { continuation.resume(throwing: error) }
                else { continuation.resume(returning: listener.port?.rawValue ?? 0) }
            }
            listener.start(queue: queue)
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] _, _, _, error in
            if error == nil { self?.receive(on: connection) }
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }
}

/// A relay that answers every request, a socket's upgrade too, with a plain HTTP `status` (500: Cloudflare's free
/// plan once the day's Durable Objects requests are spent; 429 with `retryAfter`; 404 for an ordinary refusal). Each
/// connection carries one request; their paths are kept, upgrades told apart.
final class RefusingRelay: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let upgrade: Bool
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "refusing-relay")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var heard: [Request] = []
    private let status: Int
    private let retryAfter: Int?

    var requests: [Request] { lock.withLock { heard } }
    /// Sockets' upgrades asked for.
    var upgrades: Int { requests.filter(\.upgrade).count }
    /// Plain HTTP calls (a repair's, a refresh's).
    var calls: [String] { requests.filter { !$0.upgrade }.map(\.path) }

    init(status: Int, retryAfter: Int? = nil) throws {
        self.status = status
        self.retryAfter = retryAfter
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { connections.append(connection) }
            connection.start(queue: queue)
            read(connection, Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            let done = NSLock()
            nonisolated(unsafe) var answered = false
            listener.stateUpdateHandler = { [listener] state in
                let first = done.withLock { () -> Bool in
                    if answered { return false }
                    switch state {
                    case .ready, .failed: answered = true; return true
                    default: return false
                    }
                }
                guard first else { return }
                if case .failed(let error) = state { continuation.resume(throwing: error) }
                else { continuation.resume(returning: listener.port?.rawValue ?? 0) }
            }
            listener.start(queue: queue)
        }
    }

    /// The request's head, then the answer; the connection closes after it.
    private func read(_ connection: NWConnection, _ head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            let head = head + (data ?? Data())
            guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil { connection.cancel() } else { read(connection, head) }
                return
            }
            let text = String(decoding: head[..<end.lowerBound], as: UTF8.self)
            let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let upgrade = text.lowercased().contains("upgrade: websocket")
            lock.withLock { heard.append(Request(path: path, upgrade: upgrade)) }
            var answer = "HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n"
            if let retryAfter { answer += "Retry-After: \(retryAfter)\r\n" }
            connection.send(content: Data((answer + "\r\n").utf8), isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

/// A relay for a pairing: takes the request into its mailbox (201) and answers each socket's upgrade as `answer` says
/// for its number (from 1) — an HTTP status, or an open socket that is closed with a code or given one text.
final class MailboxRelay: @unchecked Sendable {
    enum Answer: Sendable {
        case status(Int), close(UInt16), text(String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mailbox-relay")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var count = 0
    private var posted: String?
    private let answer: @Sendable (Int) -> Answer

    /// Sockets' upgrades asked for.
    var upgrades: Int { lock.withLock { count } }
    /// The sealed request in the mailbox.
    var sealed: String? { lock.withLock { posted } }

    init(answer: @escaping @Sendable (Int) -> Answer) throws {
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { connections.append(connection) }
            connection.start(queue: queue)
            read(connection, Data())
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await state in states {
            if case .failed(let error) = state { throw error }
            if case .ready = state { break }
        }
        return listener.port?.rawValue ?? 0
    }

    private func read(_ connection: NWConnection, _ data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] more, _, done, error in
            guard let self else { return }
            let data = data + (more ?? Data())
            if !respond(connection, data) {
                if done || error != nil { connection.cancel() } else { read(connection, data) }
            }
        }
    }

    /// Whether the request was whole and answered.
    private func respond(_ connection: NWConnection, _ data: Data) -> Bool {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return false }
        var headers: [String: String] = [:]
        for line in String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let key = headers["sec-websocket-key"] else {
            let body = data[end.upperBound...]
            guard body.count >= Int(headers["content-length"] ?? "") ?? 0 else { return false }
            let sealed = (try? Mobile.parseJSON(Array(body)))?.object?["sealed"]?.string
            lock.withLock { posted = sealed ?? posted }
            refuse(connection, 201)
            return true
        }
        let number = lock.withLock { count += 1; return count }
        let frame: Data
        switch answer(number) {
        case .status(let status):
            refuse(connection, status)
            return true
        case .close(let code):
            frame = Data([0x88, 2, UInt8(code >> 8), UInt8(code & 0xFF)])
        case .text(let text):
            let bytes = Data(text.utf8)
            let length = bytes.count < 126 ? [UInt8(bytes.count)] : [126, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]
            frame = Data([0x81] + length) + bytes
        }
        let proof = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(proof)\r\nSec-WebSocket-Protocol: aihb.v1\r\n\r\n"
        connection.send(content: Data(head.utf8) + frame, completion: .contentProcessed { _ in })
        return true
    }

    private func refuse(_ connection: NWConnection, _ status: Int) {
        let answer = "HTTP/1.1 \(status) Answer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(answer.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }
}

/// A TCP pipe to a local port whose open connections can be frozen: they stay open and carry nothing more, as a
/// socket does when the other side's app is gone without a word. Connections made after that work.
final class FreezingProxy: @unchecked Sendable {
    private final class Pipe: @unchecked Sendable {
        let near: NWConnection, far: NWConnection
        private let lock = NSLock()
        private var frozen = false

        init(near: NWConnection, far: NWConnection) {
            self.near = near
            self.far = far
        }

        func freeze() { lock.withLock { frozen = true } }

        func start(on queue: DispatchQueue) {
            near.start(queue: queue)
            far.start(queue: queue)
            carry(from: near, to: far)
            carry(from: far, to: near)
        }

        private func carry(from: NWConnection, to: NWConnection) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
                guard let self, !lock.withLock({ frozen }) else { return }
                if let data, !data.isEmpty { to.send(content: data, completion: .contentProcessed { _ in }) }
                if done || error != nil {
                    near.cancel()
                    far.cancel()
                } else {
                    carry(from: from, to: to)
                }
            }
        }
    }

    private let listener: NWListener
    private let target: UInt16
    private let queue = DispatchQueue(label: "freezing-proxy")
    private let lock = NSLock()
    private var pipes: [Pipe] = []

    var accepted: Int { lock.withLock { pipes.count } }

    init(to target: UInt16) throws {
        self.target = target
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] near in
            guard let self, let port = NWEndpoint.Port(rawValue: target) else { return }
            let pipe = Pipe(near: near, far: NWConnection(host: .ipv4(.loopback), port: port, using: .tcp))
            lock.withLock { pipes.append(pipe) }
            pipe.start(on: queue)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let done = NSLock()
            nonisolated(unsafe) var answered = false
            listener.stateUpdateHandler = { [listener] state in
                let first = done.withLock { () -> Bool in
                    if answered { return false }
                    switch state {
                    case .ready, .failed: answered = true; return true
                    default: return false
                    }
                }
                guard first else { return }
                if case .failed(let error) = state { continuation.resume(throwing: error) }
                else { continuation.resume(returning: listener.port?.rawValue ?? 0) }
            }
            listener.start(queue: queue)
        }
    }

    func freeze() {
        lock.withLock { pipes }.forEach { $0.freeze() }
    }

    func stop() {
        listener.cancel()
        lock.withLock { pipes }.forEach { $0.near.cancel(); $0.far.cancel() }
    }
}
