import Foundation
import Testing
@testable import AIHubBar

private func tempHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "aihubbar-remote-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct RemoteMachineTests {
    @Test func aComputerInTheNetworkIsNewUntilItIsAdded() {
        let added = [RemoteMachine(id: "a", name: "Demishev’s MacBook Air", host: "oleh@Demishevs-MacBook-Air.local")]
        let found = [SSHDiscovery.Found(name: "Demishev’s MacBook Air", host: "Demishevs-MacBook-Air.local"),
                     SSHDiscovery.Found(name: "Studio", host: "Studio.local."),
                     SSHDiscovery.Found(name: "Not resolved yet", host: nil),
                     SSHDiscovery.Found(name: "Renamed Air", host: "demishevs-macbook-air.local")]
        #expect(NewComputerHint.unknown(found, machines: added).map(\.name) == ["Studio"],
                "added ones by address (any case, user@ or not) or name; unresolved ones wait")
        #expect(NewComputerHint.unknown(found, machines: []).count == 3)
    }

    @Test func aComputersColourIsItsPlaceUntilOneIsPicked() throws {
        var machines = [RemoteMachine(id: "a", name: "Air", host: "air"), RemoteMachine(id: "b", name: "Mini", host: "mini")]
        #expect(MachineColor.index(for: "a", in: machines) == 0 && MachineColor.index(for: "b", in: machines) == 1)
        machines[1].color = 4
        #expect(MachineColor.index(for: "b", in: machines) == 4, "picked in «Компьютеры»")
        machines[1].color = 13
        #expect(MachineColor.index(for: "b", in: machines) == 1, "an index beyond the palette wraps")
        // Saved before the field existed: no colour; saved with it: kept.
        let old = try JSONDecoder().decode(RemoteMachine.self, from: Data(#"{"id": "x", "name": "Air", "host": "air"}"#.utf8))
        #expect(old.color == nil)
        let picked = try JSONDecoder().decode(RemoteMachine.self, from: try JSONEncoder().encode(machines[0].with(color: 2)))
        #expect(picked.color == 2)
        #expect(MachineColor.names.count == MachineColor.palette.count)
    }

    @Test func hostsSSHTakesAsOneWord() {
        for host in ["air", "oleh@192.168.1.20", "build.example.com", "dev_box-2", "user@host.local"] {
            #expect(RemoteMachine.isValidHost(host), "\(host)")
        }
    }

    @Test func hostsThatWouldReadAsOptionsOrShell() {
        for host in ["", "-oProxyCommand=sh", "a b", "host;rm", "$(id)", "user@", "@host", "a@b@c", "host\n", "`id`", "'x'"] {
            #expect(!RemoteMachine.isValidHost(host), "\(host)")
        }
    }

    @Test func titleFallsBackToTheHost() {
        #expect(RemoteMachine(name: "  ", host: "air").title == "air")
        #expect(RemoteMachine(name: "Ноутбук", host: "air").title == "Ноутбук")
    }

    @Test func sshNeverAsksAndTheHostCannotBeAnOption() {
        let arguments = SSHCommand.arguments(host: "air", remote: "python3 .aihubbar/remote.py watch", keepAlive: true)
        #expect(arguments.contains("BatchMode=yes"))
        #expect(arguments.contains("ServerAliveInterval=15"))
        #expect(Array(arguments.suffix(3)) == ["--", "air", "python3 .aihubbar/remote.py watch"])
        #expect(!SSHCommand.arguments(host: "air", remote: "x").contains("ServerAliveInterval=15"))
        // AI Hub Bar's own key has a passphrase its script answers, which BatchMode would forbid: the rest of
        // BatchMode is spelled out — only the key signs in, and nothing else is asked.
        let own = SSHCommand.arguments(host: "air", remote: "x", identity: "/k/id_ed25519")
        #expect(!own.contains("BatchMode=yes"))
        for option in ["IdentitiesOnly=yes", "PreferredAuthentications=publickey", "PasswordAuthentication=no",
                       "KbdInteractiveAuthentication=no", "StrictHostKeyChecking=yes"] {
            #expect(own.contains(option))
        }
        #expect(Array(own.suffix(3)) == ["--", "air", "x"])
    }

    @Test func terminalLineQuotesTheFolderForBothShells() {
        let line = SSHCommand.terminalCommandLine(host: "air", folder: "/home/me/it's here", run: "claude --resume 'abc'")
        #expect(line.hasPrefix("ssh -t -- $'air' $'"))
        #expect(line.contains(#"cd \'/home/me/it\'\\\'\'s here\' && exec "$SHELL" -lic"#))
        #expect(SSHCommand.terminalCommandLine(host: "air", folder: "") == #"ssh -t -- $'air' $'exec "$SHELL" -l'"#)
    }

    @Test func reasonIsSSHsLastLine() {
        let stderr = "Warning: Permanently added 'air' (ED25519) to the list of known hosts.\nssh: connect to host air port 22: Operation timed out\n"
        #expect(SSHCommand.reason(stderr: stderr, exitCode: 255) == "connect to host air port 22: Operation timed out")
        #expect(SSHCommand.reason(stderr: "", exitCode: 255) == "ssh: 255")
        #expect(SSHCommand.isMissingHelper(stderr: "python3: can't open file '/home/me/.aihubbar/remote.py': [Errno 2] No such file or directory"))
        #expect(!SSHCommand.isMissingHelper(stderr: "Permission denied (publickey)."))
    }

    @Test func snapshotSkipsABrokenRecordAndMarksTheComputer() throws {
        let line = """
        {"format": 1, "sessions": [{"session_id": "a", "cwd": "/srv/app", "state": "waiting", "updated_at": "2026-11-27T10:00:00+00:00", "alive": true}, {"cwd": "/no-id"}, 7],
         "requests": [{"id": "r1", "session_id": "a", "tool": "Bash", "summary": "git push", "created": 100},
                      {"id": "r2", "session_id": "someone-elses", "tool": "Bash", "summary": "rm -rf", "created": 101}]}
        """
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(line.utf8)))
        #expect(snapshot.sessions.map(\.session.id) == ["a"])
        #expect(snapshot.sessions.first?.alive == true)
        let machine = RemoteMachine(id: "m1", name: "Сервер", host: "srv")
        #expect(snapshot.entries(on: machine).first?.session.machine == SessionMachine(id: "m1", name: "Сервер", host: "srv"))
        #expect(snapshot.entries(on: machine).first?.session.placeTitle == "app · Сервер")
        // A request for a session that computer did not report is not shown: it could sit on another one's row.
        #expect(snapshot.requests(on: machine).map(\.id) == ["r1"])
        #expect(snapshot.requests(on: machine).map(\.machineID) == ["m1"])
        #expect(RemoteSnapshot.parse(line: Data("not json".utf8)) == nil)
    }

    @Test func setupResultInWords() {
        let done = RemoteMachines.setupResult(exitCode: 0, stdout: #"{"format": 1, "hook": "installed", "backup": "settings.json.aihubbar-backup-1", "claude": true}"# + "\n", stderr: "")
        #expect(!done.isError)
        #expect(done.text.contains("settings.json.aihubbar-backup-1"))
        let failed = RemoteMachines.setupResult(exitCode: 0, stdout: #"{"format": 1, "error": "the root is not a JSON object"}"#, stderr: "")
        #expect(failed == .init(isError: true, text: "the root is not a JSON object"))
        #expect(RemoteMachines.setupResult(exitCode: 127, stdout: "", stderr: "bash: python3: command not found").isError)
        #expect(RemoteMachines.setupResult(exitCode: 255, stdout: "", stderr: "Permission denied (publickey).").text == "Permission denied (publickey).")
    }
}

struct RemoteSessionMergeTests {
    private func session(_ id: String, state: String, updated: Date) throws -> Session {
        let json = #"{"session_id": "\#(id)", "cwd": "/srv/\#(id)", "state": "\#(state)", "updated_at": "\#(updated.ISO8601Format())"}"#
        return try JSONDecoder().decode(Session.self, from: Data(json.utf8))
    }

    @Test func remoteSessionsJoinTheListByTheSameRules() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let local = SessionStore.Item(session: try session("local", state: "running", updated: now), state: .running, context: 0.4)
        let remote = [
            RemoteSnapshot.Entry(session: try session("waits", state: "waiting", updated: now), alive: true),
            // Its process is gone: ended, and long enough ago to leave the list.
            RemoteSnapshot.Entry(session: try session("gone", state: "running", updated: now.addingTimeInterval(-3600)), alive: false),
            RemoteSnapshot.Entry(session: try session("just-ended", state: "running", updated: now.addingTimeInterval(-60)), alive: false),
            // The same id as a local one (this Mac added as its own «other computer»): shown once.
            RemoteSnapshot.Entry(session: try session("local", state: "done", updated: now), alive: true),
        ]
        let merged = SessionStore.merged(local: [local], remote: remote, now: now)
        #expect(merged.map(\.id) == ["waits", "local", "just-ended"])
        #expect(merged.map(\.state) == [.waiting, .running, .ended])
        #expect(merged[1].context == 0.4)
        #expect(merged[0].context == nil)
        #expect(SessionStore.merged(local: [local], remote: [], now: now) == [local])
    }

    @Test @MainActor func aRemoteAnswerGoesToItsComputer() throws {
        let dir = try tempHome()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir.appending(path: "sessions"), approvalsDirectory: dir.appending(path: "approvals"))
        var sent: [String] = []
        store.decideRemotely = { machine, request, allow in sent.append("\(machine) \(request) \(allow)") }
        store.approvals = [
            "s1": ApprovalRequest(id: "r1", sessionID: "s1", tool: "Bash", summary: "ls", created: 1, machineID: "m1"),
            "s2": ApprovalRequest(id: "r2", sessionID: "s2", tool: "Bash", summary: "ls", created: 1),
        ]
        store.decide(requestID: "r1", allow: true)
        store.decide(requestID: "r2", allow: false)
        #expect(sent == ["m1 r1 true"])
        #expect(store.approvals.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "approvals/r1.decision").path))
        #expect(try String(contentsOf: dir.appending(path: "approvals/r2.decision"), encoding: .utf8) == "deny")
    }
}

/// Runs the real bootstrap and helper with python3 in a home folder of their own, the way `ssh` would.
struct RemoteScriptTests {
    private struct Harness {
        let home: URL
        /// Where the helper keeps its files on this Mac (`root()` in the script).
        var root: URL { home.appending(path: "Library/Application Support/AI Hub Bar") }
        var settings: URL { home.appending(path: ".claude/settings.json") }

        init() throws { home = try tempHome() }

        func python(_ arguments: [String], input: String? = nil, environment: [String: String] = [:],
                    timeout: Duration = .seconds(20)) async throws -> ProcessResult {
            try await ProcessRunner.run("/usr/bin/python3", arguments, currentDirectory: home, input: input.map { Data($0.utf8) },
                                        environment: environment.merging(["HOME": home.path]) { $1 }, timeout: timeout)
        }

        /// What sshd does with AI Hub Bar's key: the forced command, with what the client asked for beside it.
        func gate(_ command: String) async throws -> ProcessResult {
            try await python([RemoteScript.helperPath, "gate"], environment: ["SSH_ORIGINAL_COMMAND": command])
        }

        var authorizedKeys: URL { home.appending(path: ".ssh/authorized_keys") }

        func install(key: String? = nil, environment: [String: String] = [:]) async throws -> [String: Any] {
            let result = try await python(["-"], input: RemoteScript.bootstrap(key: key), environment: environment)
            #expect(result.exitCode == 0, "\(result.stderrText)")
            return try #require(try JSONSerialization.jsonObject(with: Data(result.stdoutText.utf8)) as? [String: Any])
        }

        func helper(_ arguments: [String]) async throws -> [String: Any] {
            let result = try await python([RemoteScript.helperPath] + arguments)
            return try #require(try JSONSerialization.jsonObject(with: Data(result.stdoutText.utf8)) as? [String: Any])
        }

        func check(environment: [String: String]) async throws -> [String: Any] {
            let result = try await python([RemoteScript.helperPath, "check"], environment: environment)
            return try #require(try JSONSerialization.jsonObject(with: Data(result.stdoutText.utf8)) as? [String: Any])
        }

        func readSettings() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        }
    }

    @Test func installMergesTheHookAndKeepsOtherSettings() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        try FileManager.default.createDirectory(at: h.settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = #"{"model": "opus", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#
        try Data(mine.utf8).write(to: h.settings)

        let reply = try await h.install()
        #expect(reply["hook"] as? String == "installed")
        #expect((reply["backup"] as? String)?.hasPrefix("settings.json.aihubbar-backup-") == true)
        let settings = try h.readSettings()
        #expect(settings["model"] as? String == "opus")
        let command = "'\(h.root.path)/hooks/aihubbar-hook.py' --sessions-dir '\(h.root.path)/sessions'"
        // The same entries the app writes on this Mac: this Mac's own check reads them as installed.
        #expect(HookInstaller.status(of: settings, expectedCommand: command) == .installed)
        let stop = try #require((settings["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])
        #expect(stop.count == 2)
        #expect(try String(contentsOf: h.root.appending(path: "hooks/aihubbar-hook.py"), encoding: .utf8) == HookScript.source)
        #expect(FileManager.default.isExecutableFile(atPath: h.home.appending(path: RemoteScript.helperPath).path))

        // A second install changes nothing and makes no second backup.
        let again = try await h.install()
        #expect(again["backup"] is NSNull || again["backup"] == nil)
        #expect(NSDictionary(dictionary: try h.readSettings()).isEqual(to: settings))
    }

    @Test func aComputerWithItsOwnAIHubBarKeepsItsHook() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        let own = HookInstaller.merged([:], command: "'/Users/x/Library/Application Support/AI Hub Bar/hooks/aihubbar-hook.py' --projects-dir '/P'")
        try FileManager.default.createDirectory(at: h.settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: own).write(to: h.settings)

        let reply = try await h.install()
        #expect(reply["hook"] as? String == "kept")
        #expect(NSDictionary(dictionary: try h.readSettings()).isEqual(to: own))
        // Removing the computer from the list takes the helper only: the hook there is not ours to remove.
        _ = try await h.helper(["uninstall"])
        #expect(NSDictionary(dictionary: try h.readSettings()).isEqual(to: own))
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: RemoteScript.helperPath).path))
    }

    @Test func unreadableSettingsStayAsTheyAre() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        try FileManager.default.createDirectory(at: h.settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: h.settings)
        let reply = try await h.install()
        #expect(reply["error"] != nil)
        #expect(try String(contentsOf: h.settings, encoding: .utf8) == "{ not json")
    }

    @Test func uninstallTakesBackWhatInstallPut() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        _ = try await h.helper(["uninstall"])
        #expect(try h.readSettings().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.root.appending(path: "hooks/aihubbar-hook.py").path))
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: RemoteScript.helperPath).path))
    }

    @Test func snapshotCarriesSessionsAndOpenRequests() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        let sessions = h.root.appending(path: "sessions"), approvals = h.root.appending(path: "approvals")
        try FileManager.default.createDirectory(at: approvals, withIntermediateDirectories: true)
        let now = Date.now
        try Data(#"{"session_id": "s1", "cwd": "/srv/app", "state": "waiting", "updated_at": "\#(now.ISO8601Format())", "claude_pid": 999999}"#.utf8)
            .write(to: sessions.appending(path: "s1.json"))
        try Data("{ half".utf8).write(to: sessions.appending(path: "broken.json"))
        let me = ProcessInfo.processInfo.processIdentifier
        try Data(#"{"id": "open", "session_id": "s1", "tool": "Bash", "summary": "git push", "created": \#(now.timeIntervalSince1970), "pid": \#(me)}"#.utf8)
            .write(to: approvals.appending(path: "open.request.json"))
        try Data(#"{"id": "old", "session_id": "s1", "tool": "Bash", "summary": "x", "created": \#(now.timeIntervalSince1970 - 400)}"#.utf8)
            .write(to: approvals.appending(path: "old.request.json"))
        try Data(#"{"id": "dead", "session_id": "s1", "tool": "Bash", "summary": "x", "created": \#(now.timeIntervalSince1970), "pid": 999999}"#.utf8)
            .write(to: approvals.appending(path: "dead.request.json"))

        let result = try await h.python([RemoteScript.helperPath, "snapshot"])
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(result.stdoutText.utf8)))
        #expect(snapshot.format == RemoteScript.format)
        #expect(snapshot.sessions.map(\.session.id) == ["s1"])
        // No such process: the session reads as ended on this Mac.
        #expect(snapshot.sessions.first?.alive == false)
        #expect(snapshot.requests.map(\.id) == ["open"])
    }

    @Test func snapshotReportsThisComputersOwnID() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        func reported() async throws -> String? {
            let result = try await h.python([RemoteScript.helperPath, "snapshot"])
            return try #require(RemoteSnapshot.parse(line: Data(result.stdoutText.utf8))).computer
        }
        // No AI Hub Bar there: an id the helper makes once and keeps in `computer-id`, the same on every run.
        let kept = try #require(try await reported())
        #expect(try String(contentsOf: h.root.appending(path: "computer-id"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) == kept)
        #expect(try await reported() == kept)
        // Its own AI Hub Bar's hub id wins: the computer is the same one the phone sees when paired with it.
        let hub = "6F1C1B8E-2D4A-4C1E-9B7A-0E5D3C2B1A90"
        try FileManager.default.createDirectory(at: h.root.appending(path: "Mobile"), withIntermediateDirectories: true)
        try Data(#"{"device":"0011223344556677","computer":"\#(hub)"}"#.utf8).write(to: h.root.appending(path: "Mobile/hub.json"))
        #expect(try await reported() == hub)
    }

    @Test func decideWritesTheAnswerTheHookWaitsFor() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        #expect(try await h.helper(["decide", "abc-123", "allow"])["ok"] as? Bool == true)
        #expect(try String(contentsOf: h.root.appending(path: "approvals/abc-123.decision"), encoding: .utf8) == "allow")
        #expect(try await h.helper(["decide", "../x", "allow"])["error"] != nil)
        #expect(try await h.helper(["decide", "abc", "maybe"])["error"] != nil)
        #expect(!FileManager.default.fileExists(atPath: h.root.appending(path: "x.decision").path))
    }

    @Test func watchPrintsASnapshotAndKeepsApprovalsAlive() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        // The stream never ends by itself: two seconds are enough for its first line.
        let result = try? await h.python([RemoteScript.helperPath, "watch", "--approvals"], timeout: .seconds(2))
        #expect(result == nil)
        #expect(FileManager.default.fileExists(atPath: h.root.appending(path: "approvals/alive").path))
    }

    @Test func theStreamDeliversWholeLines() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        let stream = RemoteStream(arguments: [h.home.appending(path: RemoteScript.helperPath).path, "watch"], executable: "/usr/bin/python3",
                                  environment: ["HOME": h.home.path])
        let first = AsyncStream<Data> { continuation in
            stream.start(onLine: { continuation.yield($0) }, onEnd: { _, _ in continuation.finish() })
        }
        var snapshot: RemoteSnapshot?
        for await line in first {
            snapshot = RemoteSnapshot.parse(line: line)
            break
        }
        stream.stop()
        #expect(snapshot?.format == RemoteScript.format && snapshot?.sessions.isEmpty == true && snapshot?.requests.isEmpty == true)
    }
}

/// AI Hub Bar's own key: let in by the bootstrap for the gate only, and taken out again by uninstall.
extension RemoteScriptTests {
    private static let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOdQ8Ys6Xh6Q2v7nK0yq3cXbP5b5Hc0wGq1u9z3mJ4oL aihubbar-key:Mac-mini-ab12cd"

    @Test func theKeyIsLetInForTheGateOnly() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        try FileManager.default.createDirectory(at: h.authorizedKeys.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMine me@laptop"
        try Data((mine + "\n").utf8).write(to: h.authorizedKeys)

        let reply = try await h.install(key: Self.key)
        #expect(reply["key"] as? String == "added")
        let lines = try String(contentsOf: h.authorizedKeys, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0] == mine)
        let ours = try #require(lines.last)
        #expect(ours.hasPrefix("restrict,command=\""))
        #expect(ours.contains("remote.py' gate\" ssh-ed25519 "))
        #expect(ours.hasSuffix(" aihubbar-key:Mac-mini-ab12cd"))
        let attributes = try FileManager.default.attributesOfItem(atPath: h.authorizedKeys.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        // Set up again: the same line, not a second one.
        #expect(try await h.install(key: Self.key)["key"] as? String == "kept")
        #expect(try String(contentsOf: h.authorizedKeys, encoding: .utf8).split(separator: "\n").count == 2)

        // Removing the computer takes our line out and leaves the person's own.
        _ = try await h.helper(["uninstall", "--key", "aihubbar-key:Mac-mini-ab12cd"])
        #expect(try String(contentsOf: h.authorizedKeys, encoding: .utf8) == mine + "\n")
    }

    @Test func aKeyThatIsNotOursIsRefused() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        let reply = try await h.install(key: "ssh-ed25519 AAAA x\" ,command=\"sh")
        #expect(reply["error"] != nil)
        #expect(!FileManager.default.fileExists(atPath: h.authorizedKeys.path))
    }

    @Test func theGateRunsOnlyTheHelpersCommands() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install(key: Self.key)

        let check = try await h.gate("python3 .aihubbar/remote.py check")
        #expect(check.exitCode == 0)
        #expect(RemoteReply.parse(check.stdoutText)?.format == RemoteScript.format)
        #expect(try await h.gate("python3 .aihubbar/remote.py decide abc allow").exitCode == 0)

        for refused in ["", "bash -i", "python3 -", "python3 .aihubbar/remote.py gate", "python3 -c 'import os'",
                        "scp -t /tmp", "internal-sftp", "python3 .aihubbar/remote.py 'unterminated"] {
            let result = try await h.gate(refused)
            #expect(result.exitCode == 3, "\(refused)")
        }
    }

    /// One click over SSH (SPEC-computers-relay decision 1): `pair-code` only through the gate, its request left for
    /// the app in `pair-codes`, the app's answer printed and both files gone.
    @Test func pairCodeGoesThroughTheGateToTheApp() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install(key: Self.key)
        let folder = h.root.appending(path: "pair-codes")
        let computer = "B0BA0000-0000-4000-8000-000000000002"
        let command = "python3 .aihubbar/remote.py pair-code --computer \(computer) --name \(SSHCommand.quote("MacBook Air Олега"))"

        // The app's side: answers the first request it finds.
        let seen = Task { () -> PairCodeFiles.Request? in
            for _ in 0..<80 {
                if let request = PairCodeFiles.requests(in: folder).first {
                    PairCodeFiles.answer(request.id, .init(code: "aihubbar://pair?v=1&h=x"), in: folder)
                    return request
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }
        let result = try await h.python([RemoteScript.helperPath, "gate"],
                                        environment: ["SSH_ORIGINAL_COMMAND": command, "SSH_CONNECTION": "10.0.0.5 50000 10.0.0.9 22"])
        let request = try #require(await seen.value)
        #expect(request.computer == computer && request.name == "MacBook Air Олега" && request.gate && request.from == "10.0.0.5")
        #expect(RemoteMachines.pairCodeReply(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
                == .success("aihubbar://pair?v=1&h=x"))
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(left.isEmpty, "the request and the answer are gone")
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        // Not through the gate (the person's own key, or anyone else on that computer): refused before any request.
        let direct = try await h.python([RemoteScript.helperPath, "pair-code", "--computer", computer, "--name", "x"])
        #expect(direct.exitCode == 3 && SSHCommand.reply(direct.stdoutText)?["error"] as? String == "gate only")
        // Strict arguments.
        for bad in ["pair-code --computer nope --name x", "pair-code --computer \(computer) --name ''",
                    "pair-code --computer \(computer) --name x --more", "pair-code --name x --computer \(computer)"] {
            let refused = try await h.gate("python3 .aihubbar/remote.py " + bad)
            #expect(refused.exitCode == 2, "\(bad)")
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)
    }

    @Test func pairCodeRepliesAreRead() {
        #expect(RemoteMachines.pairCodeReply(exitCode: 4, stdout: #"{"error": "no answer"}"#, stderr: "") == .failure(.noAnswer))
        #expect(RemoteMachines.pairCodeReply(exitCode: 2, stdout: #"{"error": "unknown command", "format": 17}"#, stderr: "")
                == .failure(.oldHelper))
        #expect(RemoteMachines.pairCodeReply(exitCode: 5, stdout: #"{"error": "bad computer"}"#, stderr: "") == .failure(.refused("bad computer")))
        #expect(RemoteMachines.pairCodeReply(exitCode: 0, stdout: #"{"code": "https://example.com"}"#, stderr: "") != .success("https://example.com"))
    }

    @Test func aClaudeThatCannotRunIsNotFound() async throws {
        let h = try Harness()
        _ = try await h.install()
        let bin = h.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let env = ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"]
        // What a broken npm install leaves: a small file without the right to run.
        try Data(repeating: 65, count: 500).write(to: bin.appending(path: "claude"))
        try FileManager.default.createDirectory(at: h.home.appending(path: ".claude"), withIntermediateDirectories: true)
        var reply = try await h.check(environment: env)
        #expect(reply["claude"] as? Bool == false, "the settings folder doesn't count when the command is there and broken")
        #expect((reply["claude_broken"] as? String)?.hasSuffix("/.local/bin/claude") == true)
        // A real one: big enough and runnable.
        try Data(repeating: 65, count: 8192).write(to: bin.appending(path: "claude"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
        reply = try await h.check(environment: env)
        #expect(reply["claude"] as? Bool == true)
        #expect(reply["claude_broken"] is NSNull)
        // None at all, but the settings folder: used here, installed somewhere not looked at.
        try FileManager.default.removeItem(at: bin.appending(path: "claude"))
        reply = try await h.check(environment: env)
        #expect(reply["claude"] as? Bool == true && reply["claude_broken"] is NSNull)
        #expect(RemoteReply.parse(#"{"format": 2, "claude": false, "claude_broken": "/opt/homebrew/bin/claude"}"#)?.claudeBroken == "/opt/homebrew/bin/claude")
    }

    @Test func theStreamSaysWhereAnAgentCanBeStarted() async throws {
        let h = try Harness()
        _ = try await h.install()
        for name in ["older", "newer", ".hidden"] {
            try FileManager.default.createDirectory(at: h.home.appending(path: "Projects/\(name)"), withIntermediateDirectories: true)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: h.home.appending(path: "Projects/older").path)
        try "x".write(to: h.home.appending(path: "Projects/plain-file"), atomically: true, encoding: .utf8)
        let bin = h.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data(repeating: 65, count: 8192).write(to: bin.appending(path: "codex"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "codex").path)
        let result = try await h.python([RemoteScript.helperPath, "snapshot"], environment: ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"])
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(result.stdoutText.utf8)), "\(result.stdoutText) \(result.stderrText)")
        #expect(snapshot.format == RemoteScript.format)
        #expect(snapshot.projects.map(\.name) == ["newer", "older", "~"], "folders only, no hidden ones, the newest first, home last")
        #expect(snapshot.projects.first?.path.hasSuffix("/Projects/newer") == true)
        #expect(snapshot.agents == RemoteSnapshot.Agents(claude: true, codex: true), "Claude Code by its settings folder, which the install made; Codex by its command")
    }

    @Test func onlyPlainFoldersAreOffered() throws {
        let line = #"{"format": 3, "sessions": [], "requests": [], "projects": [{"path": "/Users/o/app", "name": "app"}, {"path": "-oProxyCommand=x", "name": "evil"}, {"path": "/a\nb", "name": "two lines"}, {"path": "/x", "name": ""}, {"name": "no path"}], "agents": {"claude": true}}"#
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(line.utf8)))
        #expect(snapshot.projects == [RemoteSnapshot.Project(path: "/Users/o/app", name: "app")])
        #expect(snapshot.agents.claude && !snapshot.agents.codex)
        #expect(RemoteSnapshot.parse(line: Data(#"{"format": 2, "sessions": []}"#.utf8))?.projects == [], "an older helper sends none")
        let command = SSHCommand.terminalCommandLine(host: "air", folder: "/Users/o/my app", run: "claude")
        #expect(command.hasPrefix("ssh -t -- ") && command.contains("air") && command.contains("my app") && command.contains("claude"))
    }

    @Test func theContextIsReadFromTheJournalThere() async throws {
        let h = try Harness()
        _ = try await h.install()
        let sessions = h.root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date.now.ISO8601Format()
        func answer(_ input: Int, read: Int, model: String = "claude-fable-5-2", sidechain: Bool = false) -> String {
            #"{"type": "assistant", "isSidechain": \#(sidechain), "timestamp": "\#(now)", "message": {"model": "\#(model)", "usage": {"input_tokens": \#(input), "cache_creation_input_tokens": 1000, "cache_read_input_tokens": \#(read), "output_tokens": 50}}}"#
        }
        // The last main answer counts: a subagent's after it and a line that isn't JSON are skipped.
        let journal = h.home.appending(path: "a.jsonl")
        try [answer(1000, read: 10_000), answer(9000, read: 130_000), "not json", answer(5, read: 190_000, sidechain: true), ""].joined(separator: "\n")
            .write(to: journal, atomically: true, encoding: .utf8)
        let wide = h.home.appending(path: "b.jsonl")
        try answer(1000, read: 298_000, model: "claude-fable-5-2[1m]").write(to: wide, atomically: true, encoding: .utf8)
        for (id, path, state) in [("a", journal.path, "running"), ("b", wide.path, "waiting"), ("c", journal.path, "ended"), ("d", "relative.jsonl", "running")] {
            try Data(#"{"session_id": "\#(id)", "cwd": "/srv/\#(id)", "state": "\#(state)", "updated_at": "\#(now)", "transcript_path": "\#(path)"}"#.utf8)
                .write(to: sessions.appending(path: "\(id).json"))
        }
        let result = try await h.python([RemoteScript.helperPath, "snapshot"])
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(result.stdoutText.utf8)), "\(result.stderrText)")
        let fills = Dictionary(uniqueKeysWithValues: snapshot.sessions.map { ($0.session.id, $0.context) })
        #expect(fills["a"] == 0.7, "140 000 of 200 000")
        #expect(fills["b"] == 0.3, "300 000 of a million")
        #expect(fills["c"] == .some(nil), "an ended session: not read")
        #expect(fills["d"] == .some(nil), "not an absolute path: not read")

        // On this Mac the row shows it, and an ended one doesn't.
        let running = try #require(snapshot.sessions.first { $0.session.id == "a" })
        var ended = running
        ended.alive = false
        let rows = SessionStore.merged(local: [], remote: [running], now: .now)
        #expect(rows.first?.context == 0.7)
        #expect(SessionStore.merged(local: [], remote: [ended], now: .now).first.map { $0.context == nil } ?? true)
        #expect(RemoteSnapshot.parse(line: Data(#"{"format": 4, "sessions": [{"session_id": "x", "cwd": "/a", "state": "running", "updated_at": "\#(now)", "context": 7}]}"#.utf8))?.sessions.first?.context == nil, "not a share")
    }

    @Test func codexAndCopilotThereGetTheSameHook() async throws {
        let h = try Harness()
        // Codex with the person's own hook; Copilot's settings folder; no Codex command needed.
        let codex = h.home.appending(path: ".codex/hooks.json")
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#.utf8).write(to: codex)
        try FileManager.default.createDirectory(at: h.home.appending(path: ".copilot"), withIntermediateDirectories: true)

        let reply = try await h.install()
        #expect(reply["codex_hook"] as? String == "installed")
        #expect(reply["copilot_hook"] as? String == "installed")
        #expect(reply["codex_backup"] != nil, "the person's file is backed up first")
        let hooks = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as? [String: Any])["hooks"] as? [String: Any]
        let stop = try #require(hooks?["Stop"] as? [[String: Any]]).flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.compactMap { $0["command"] as? String }
        #expect(stop.contains("say done"), "their hook stays")
        #expect(stop.contains { $0.contains("--agent codex") && $0.contains("aihubbar-hook.py") })
        #expect(Set((hooks ?? [:]).keys).isSuperset(of: CodexHooks.events))
        let copilotFile = h.home.appending(path: ".copilot/hooks/aihubbar.json")
        let copilot = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: copilotFile)) as? [String: Any])
        let copilotHooks = try #require(copilot["hooks"] as? [String: [[String: Any]]])
        #expect(Set(copilotHooks.keys) == Set(CopilotHooks.events))
        #expect((copilotHooks["Stop"]?.first?["bash"] as? String)?.contains("--agent copilot") == true)

        // The same hook writes a Codex session the stream then carries, with whose it is.
        let hook = h.root.appending(path: "hooks/aihubbar-hook.py")
        let payload = #"{"session_id": "cx1", "cwd": "/srv/app", "hook_event_name": "UserPromptSubmit", "prompt": "fix it"}"#
        _ = try await h.python([hook.path, "--agent", "codex", "--sessions-dir", h.root.appending(path: "sessions").path], input: payload)
        let snapshot = try #require(RemoteSnapshot.parse(line: Data(try await h.python([RemoteScript.helperPath, "snapshot"]).stdoutText.utf8)))
        #expect(snapshot.sessions.first { $0.session.id == "cx1" }?.session.agent == .codex)

        // Removing the computer takes ours out of both and leaves theirs.
        _ = try await h.helper(["uninstall"])
        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as? [String: Any])
        #expect(String(data: try JSONSerialization.data(withJSONObject: after), encoding: .utf8)?.contains("aihubbar-hook") == false)
        #expect(String(data: try JSONSerialization.data(withJSONObject: after), encoding: .utf8)?.contains("say done") == true)
        #expect(!FileManager.default.fileExists(atPath: copilotFile.path))
    }

    @Test func noCodexNoCodexHook() async throws {
        let h = try Harness()
        // Only this home's folders are looked in: not this Mac's own Codex or Copilot.
        let reply = try await h.install(environment: ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"])
        #expect(reply["codex_hook"] == nil && reply["copilot_hook"] == nil)
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: ".codex").path))
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: ".copilot").path))
    }

    @Test func busyAndChangedFilesAreReadThere() async throws {
        let h = try Harness()
        _ = try await h.install()
        // A repository with a commit from before the session, then a changed file and a new one.
        let repo = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "one\ntwo\n".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        let env = ["GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z", "GIT_AUTHOR_NAME": "t",
                   "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] {
            let result = try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: repo, environment: env, timeout: .seconds(20))
            #expect(result.exitCode == 0, "\(result.stderrText)")
        }
        try "one\nTWO\nthree\n".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try "new".write(to: repo.appending(path: "b.txt"), atomically: true, encoding: .utf8)

        let script = """
        import importlib.util, json, os, subprocess, sys, time
        spec = importlib.util.spec_from_file_location("remote", os.path.expanduser("~/.aihubbar/remote.py"))
        m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
        now = time.time()
        child = subprocess.Popen(["sleep", "5"])
        time.sleep(1.2)
        out = {"etime": [m.etime_seconds("05:03"), m.etime_seconds("1-02:03:04")],
               "busy_since_before": m.busy(os.getpid(), now - 30, time.time()),
               "busy_since_after": m.busy(os.getpid(), now + 100, time.time() + 6),
               "busy_no_pid": m.busy(None, now, time.time()),
               "changes": m.changes(sys.argv[1], "2026-06-01T00:00:00Z", now),
               "not_git": m.changes(os.path.expanduser("~"), None, now)}
        child.kill()
        print(json.dumps(out))
        """
        let result = try await h.python(["-c", script, repo.path])
        let out = try #require(try JSONSerialization.jsonObject(with: Data(result.stdoutText.utf8)) as? [String: Any], "\(result.stderrText)")
        #expect(out["etime"] as? [Int] == [303, 93784])
        #expect(out["busy_since_before"] as? Bool == true, "a command it started after its last sign of life")
        #expect(out["busy_since_after"] as? Bool == false, "only what it started since then counts")
        #expect(out["busy_no_pid"] is NSNull)
        let files = try #require(out["changes"] as? [[String: Any]])
        #expect(files.contains { $0["path"] as? String == "a.txt" && $0["added"] as? Int == 2 && $0["removed"] as? Int == 1 })
        #expect(files.contains { $0["path"] as? String == "b.txt" && $0["new"] as? Bool == true })
        #expect(out["not_git"] is NSNull)
    }

    @Test func remoteChangesAndBusyReachTheRow() throws {
        let now = Date.now.ISO8601Format()
        let line = #"{"format": 6, "sessions": [{"session_id": "r1", "cwd": "/srv/app", "state": "running", "updated_at": "\#(now)", "alive": true, "busy": true, "changes": [{"path": "a.txt", "added": 2, "removed": 1}, {"path": "b.txt", "new": true}, {"path": "/etc/passwd", "added": 1, "removed": 0}, {"path": "two\nlines"}]}]}"#
        let entry = try #require(RemoteSnapshot.parse(line: Data(line.utf8))?.sessions.first)
        #expect(entry.busy == true)
        #expect(entry.changes?.files.map(\.path) == ["a.txt", "b.txt"], "absolute paths and two lines are not shown")
        #expect(entry.changes?.added == 2 && entry.changes?.files.last?.isNew == true)
        let item = try #require(SessionStore.merged(local: [], remote: [entry], now: .now).first)
        #expect(item.busy == true && item.remoteChanges?.files.count == 2)
    }

    @Test func aRemoteAgentGetsTheKeychainUnlockedFirst() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "keychain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A stand-in for macOS's security: locked, as an ssh session finds the login keychain.
        try Data(#"""
        #!/bin/sh
        case "$1" in show-keychain-info) exit 36 ;; unlock-keychain) echo "unlocked $2" ;; esac
        """#.utf8).write(to: dir.appending(path: "security"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "security").path)
        let command = SSHCommand.withKeychain("echo agent")
        let locked = try await ProcessRunner.run("/bin/sh", ["-c", command], environment: ["PATH": "\(dir.path):/usr/bin:/bin"], timeout: .seconds(10))
        #expect(locked.stdoutText.contains("unlocked login.keychain-db"))
        #expect(locked.stdoutText.hasSuffix("agent\n"), "the agent starts after the unlock")
        // Linux: no security at all — straight to the agent.
        let linux = try await ProcessRunner.run("/bin/sh", ["-c", command], environment: ["PATH": "/nonexistent"], timeout: .seconds(10))
        #expect(linux.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) == "agent")
    }

    @Test func aBackgroundTaskRunsThereInABranchOfItsOwn() async throws {
        let h = try Harness()
        _ = try await h.install()
        let env = ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"]
        // A stand-in for claude: a stream-json run that says whether it got the token; «slow» keeps it running.
        let bin = h.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = """
        #!/bin/sh
        echo '{"type":"system","subtype":"init"}'
        [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] && echo '{"type":"assistant","note":"token seen"}'
        case "$2" in *slow*) sleep 30 ;; esac
        echo '{"type":"result","is_error":false,"result":"done: '"$2"'","total_cost_usd":0.12}'
        """ + String(repeating: "\n# padding so it reads as a real command", count: 120) + "\n"
        try fake.write(to: bin.appending(path: "claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
        // A repository with a commit.
        let repo = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "x".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        let git = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] {
            _ = try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: repo, environment: git, timeout: .seconds(20))
        }

        // The token: junk refused, a token kept for this user only.
        #expect(try await h.python([RemoteScript.helperPath, "save-token"], input: "not a token!\n", environment: env).exitCode == 2)
        #expect(try await h.python([RemoteScript.helperPath, "save-token"], input: "sk-ant-oat01-abcdefghijklmnopqrstuvwxyz\n", environment: env).exitCode == 0)
        let token = h.home.appending(path: ".aihubbar/claude-token")
        #expect((try FileManager.default.attributesOfItem(atPath: token.path)[.posixPermissions] as? Int) == 0o600)

        func run(_ id: String, _ arguments: [String]) async throws -> ProcessResult {
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["args": arguments]), as: UTF8.self)
            return try await h.python([RemoteScript.helperPath, "run", id, repo.path, "claude"], input: payload, environment: env)
        }
        func runs() async throws -> [RemoteSnapshot.Run] {
            let out = try await h.python([RemoteScript.helperPath, "snapshot"], environment: env)
            return try #require(RemoteSnapshot.parse(line: Data(out.stdoutText.utf8))).runs
        }
        let base = ["--output-format", "stream-json", "--verbose", "--permission-mode", "dontAsk", "--permission-prompts", "none"]

        // Nothing that skips permissions gets through.
        #expect(try await run("bad1", ["-p", "x", "--dangerously-skip-permissions"]).exitCode == 2)
        #expect(try await run("bad2", ["-p", "x", "--permission-mode", "bypassPermissions"]).exitCode == 2)
        #expect(try await run("bad 3", ["-p", "x"]).exitCode == 2)

        let started = try await run("run1abcd", ["-p", "fix it"] + base)
        #expect(started.exitCode == 0, "\(started.stdoutText) \(started.stderrText)")
        #expect(started.stdoutText.contains("aihubbar/run1abcd"))
        #expect(FileManager.default.fileExists(atPath: repo.appending(path: ".claude/worktrees/aihubbar-run1abcd/a.txt").path))
        var finished: RemoteSnapshot.Run?
        for _ in 0..<40 {
            if let run = try await runs().first(where: { $0.id == "run1abcd" }), run.state != .running { finished = run; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let done = try #require(finished)
        #expect(done.state == .succeeded && done.summary == "done: fix it" && done.cost == 0.12 && done.branch == "aihubbar/run1abcd")
        #expect(done.task == "fix it" && done.project == "app")
        #expect(done.workdir?.hasSuffix(".claude/worktrees/aihubbar-run1abcd") == true, "where its session resumes")
        let log = try await h.python([RemoteScript.helperPath, "run-log", "run1abcd", "0"], environment: env)
        #expect(log.stdoutText.contains("token seen") && log.stdoutText.contains("done: fix it"), "the token reaches the run, the log comes back")

        // What «Быстрый запрос» sends: this Mac's background rules, the run's id as the session id — all accepted there.
        let sent = UUID().uuidString.lowercased()
        let full = try await run(sent, BackgroundPermissions.arguments(prompt: "all of the rules", sessionID: sent))
        #expect(full.exitCode == 0, "\(full.stdoutText) \(full.stderrText)")
        #expect(RemoteMachines.runFailure(exitCode: full.exitCode, stdout: full.stdoutText, stderr: full.stderrText) == nil)

        // A long one is stopped.
        #expect(try await run("run2slow", ["-p", "slow work"] + base).exitCode == 0)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await runs().first { $0.id == "run2slow" }?.state == .running)
        #expect(try await h.python([RemoteScript.helperPath, "stop", "run2slow"], environment: env).exitCode == 0)
        var stopped: RemoteSnapshot.Run.State?
        for _ in 0..<40 {
            stopped = try await runs().first { $0.id == "run2slow" }?.state
            if stopped != .running { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(stopped == .stopped)

        // Removing the computer takes the token and the logs.
        _ = try await h.helper(["uninstall"])
        #expect(!FileManager.default.fileExists(atPath: token.path))
        #expect(!FileManager.default.fileExists(atPath: h.root.appending(path: "remote-runs").path))
    }

    @Test func aProjectComesHereFromABundleAndNeverOverAFolder() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        // The other Mac's repository and the bundle it streams.
        let source = h.home.appending(path: "hub/app")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "x".write(to: source.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        let git = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] {
            _ = try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: source, environment: git, timeout: .seconds(20))
        }
        let bundle = try await RemoteMachines.makeBundle(of: source.path)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let data = try Data(contentsOf: bundle)
        func receive(_ command: String, gated: Bool = false) async throws -> ProcessResult {
            let words = [RemoteScript.helperPath] + (gated ? ["gate"] : try #require(Self.words(command)))
            return try await ProcessRunner.run("/usr/bin/python3", words, currentDirectory: h.home, input: data,
                                               environment: ["HOME": h.home.path, "PATH": "/usr/bin:/bin", "SSH_ORIGINAL_COMMAND": command],
                                               timeout: .seconds(60))
        }

        let first = try await receive("receive-bundle app https://github.com/o/app.git")
        #expect(first.exitCode == 0, "\(first.stdoutText) \(first.stderrText)")
        let target = h.home.appending(path: "Projects/app")
        #expect(RemoteMachines.transferReply(exitCode: first.exitCode, stdout: first.stdoutText, stderr: first.stderrText) == .done(folder: target.path, viaBundle: true))
        #expect(try String(contentsOf: target.appending(path: "a.txt"), encoding: .utf8) == "x")
        let origin = try await ProcessRunner.run("/usr/bin/git", ["remote", "get-url", "origin"], currentDirectory: target, timeout: .seconds(10))
        #expect(origin.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) == "https://github.com/o/app.git", "origin is the project's remote, not the bundle")

        // Never over a folder that is there; names and addresses of another shape are refused.
        let again = try await receive("receive-bundle app")
        #expect(RemoteMachines.transferReply(exitCode: again.exitCode, stdout: again.stdoutText, stderr: again.stderrText) == .exists(folder: target.path))
        #expect(try await receive("receive-bundle ../evil").exitCode == 2)
        #expect(try await receive("receive-bundle app2 file:///etc").exitCode == 2)
        // AI Hub Bar's key may bring a project too.
        let gated = try await receive("receive-bundle 'My App'", gated: true)
        #expect(gated.exitCode == 0, "\(gated.stdoutText) \(gated.stderrText)")
        #expect(FileManager.default.fileExists(atPath: h.home.appending(path: "Projects/My App/a.txt").path))
        let noOrigin = try await ProcessRunner.run("/usr/bin/git", ["remote"], currentDirectory: h.home.appending(path: "Projects/My App"), timeout: .seconds(10))
        #expect(noOrigin.stdoutText.isEmpty, "a project with no remote has none there either")

        // A clone only from an address of the usual shapes, and «no access» when it can't be read (the bundle then).
        let bad = try await h.python([RemoteScript.helperPath, "clone", "app3"], input: #"{"url": "file:///etc"}"#)
        #expect(bad.exitCode == 2)
        let unreadable = try await h.python([RemoteScript.helperPath, "clone", "app3"], input: #"{"url": "https://127.0.0.1:9/nothing.git"}"#)
        #expect(RemoteMachines.transferReply(exitCode: unreadable.exitCode, stdout: unreadable.stdoutText, stderr: unreadable.stderrText) == .noAccess)
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: "Projects/app3").path))
    }

    @Test func aFinishedRunsBranchComesBackWithWhatItLeftUncommitted() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        let env = ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"]
        // A stand-in for claude that writes a file when the task says so, and never commits.
        let bin = h.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = """
        #!/bin/sh
        case "$2" in *write*) echo made > made.txt ;; esac
        echo '{"type":"result","is_error":false,"result":"done","total_cost_usd":0.01}'
        """ + String(repeating: "\n# padding so it reads as a real command", count: 120) + "\n"
        try fake.write(to: bin.appending(path: "claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
        let git = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        func gitRun(_ arguments: [String], in folder: URL) async throws -> ProcessResult {
            try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: folder, environment: git, timeout: .seconds(30))
        }
        // The project on the worker, and the hub's copy of it.
        let repo = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "x".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] { _ = try await gitRun(arguments, in: repo) }
        let hub = h.home.appending(path: "hub-app")
        _ = try await ProcessRunner.run("/usr/bin/git", ["clone", "-q", repo.path, hub.path], timeout: .seconds(30))

        func runTask(_ id: String, _ prompt: String) async throws {
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["args": ["-p", prompt, "--output-format", "stream-json", "--verbose"]]), as: UTF8.self)
            let started = try await h.python([RemoteScript.helperPath, "run", id, repo.path, "claude"], input: payload, environment: env)
            #expect(started.exitCode == 0, "\(started.stdoutText) \(started.stderrText)")
            for _ in 0..<40 {
                let out = try await h.python([RemoteScript.helperPath, "snapshot"], environment: env)
                if let run = RemoteSnapshot.parse(line: Data(out.stdoutText.utf8))?.runs.first(where: { $0.id == id }), run.state != .running { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            Issue.record("the run \(id) did not finish")
        }
        func sendBranch(_ id: String) async throws -> ProcessResult {
            let have = String(decoding: try JSONSerialization.data(withJSONObject: ["have": await RemoteMachines.knownCommits(in: hub.path)]), as: UTF8.self)
            return try await h.python([RemoteScript.helperPath, "send-branch", id], input: have, environment: env)
        }

        try await runTask("wrote123", "write the file")
        let sent = try await sendBranch("wrote123")
        #expect(sent.exitCode == 0, "\(sent.stderrText)")
        let bundle = h.home.appending(path: "back.bundle")
        try sent.stdout.write(to: bundle)
        let fetch = try await gitRun(["fetch", "-q", bundle.path, "+refs/heads/aihubbar/wrote123:refs/heads/aihubbar/wrote123"], in: hub)
        #expect(fetch.exitCode == 0, "\(fetch.stderrText)")
        let shown = try await gitRun(["show", "aihubbar/wrote123:made.txt"], in: hub)
        #expect(shown.stdoutText == "made\n", "what the run left uncommitted comes back committed")
        let message = try await gitRun(["log", "-1", "--format=%s", "aihubbar/wrote123"], in: hub)
        #expect(message.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) == "AI Hub Bar: write the file")

        // A run that changed nothing has nothing to send; an unknown or odd id is refused.
        try await runTask("idle4567", "just look")
        let idle = try await sendBranch("idle4567")
        #expect(RemoteMachines.sendBranchFailure(exitCode: idle.exitCode, stdout: idle.stdoutText, stderr: idle.stderrText) == "Задача ничего не изменила — забирать нечего.")
        #expect(try await sendBranch("nothere1").exitCode == 2)
        #expect(try await sendBranch("../x").exitCode == 2)
        #expect(RemoteMachines.sendBranchFailure(exitCode: 5, stdout: #"{"error": "running"}"#, stderr: "").hasPrefix("Задача ещё идёт"))
    }

    @Test func aFinishedRunsWorktreeIsTidiedAwayWhenTakenIdleOrAWeekOld() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        let env = ["PATH": "/usr/bin:/bin", "AIHUBBAR_CLAUDE_DIRS": "~/.local/bin"]
        let bin = h.home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = """
        #!/bin/sh
        case "$2" in *write*) echo made > made.txt ;; esac
        echo '{"type":"result","is_error":false,"result":"done","total_cost_usd":0.01}'
        """ + String(repeating: "\n# padding so it reads as a real command", count: 120) + "\n"
        try fake.write(to: bin.appending(path: "claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
        let git = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        let repo = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "x".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] {
            _ = try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: repo, environment: git, timeout: .seconds(20))
        }
        // The helper's run states as they will be some time from now.
        func states(after seconds: Double) async throws -> [String: [String: Any]] {
            let code = "import runpy, json, time, sys; ns = runpy.run_path(sys.argv[1]); print(json.dumps(ns['run_states'](time.time() + float(sys.argv[2]))))"
            let out = try await h.python(["-c", code, h.home.appending(path: RemoteScript.helperPath).path, String(seconds)], environment: env)
            let list = try #require(try JSONSerialization.jsonObject(with: Data(out.stdoutText.utf8)) as? [[String: Any]], "\(out.stderrText)")
            return Dictionary(uniqueKeysWithValues: list.compactMap { entry in (entry["id"] as? String).map { ($0, entry) } })
        }
        func runTask(_ id: String, _ prompt: String) async throws {
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["args": ["-p", prompt, "--output-format", "stream-json", "--verbose"]]), as: UTF8.self)
            #expect(try await h.python([RemoteScript.helperPath, "run", id, repo.path, "claude"], input: payload, environment: env).exitCode == 0)
            for _ in 0..<40 {
                if let state = try await states(after: 0)[id]?["state"] as? String, state != "running" { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            Issue.record("the run \(id) did not finish")
        }
        func worktree(_ id: String) -> Bool {
            FileManager.default.fileExists(atPath: repo.appending(path: ".claude/worktrees/aihubbar-\(id.prefix(8))").path)
        }

        try await runTask("idle0001", "just look")
        try await runTask("keep0001", "write a file")
        try await runTask("took0001", "write another")
        let now = try await states(after: 0)
        #expect(now["idle0001"]?["pending"] as? Bool == false, "changed nothing")
        #expect(now["keep0001"]?["pending"] as? Bool == true && now["keep0001"]?["expires"] is Double, "changed something, not taken")
        #expect(worktree("idle0001") && worktree("keep0001"))

        // The other Mac has the branch: the worktree goes at once.
        #expect(try await h.python([RemoteScript.helperPath, "fetched", "took0001"], environment: env).exitCode == 0)
        #expect(!worktree("took0001"))
        #expect(try await states(after: 0)["took0001"]?["tidied"] as? Bool == true)

        // Two days on: the idle one is gone (after ten minutes) and hidden; the untaken one stays, shown.
        let later = try await states(after: 2 * 86400)
        #expect(!worktree("idle0001") && later["idle0001"] == nil)
        #expect(worktree("keep0001") && later["keep0001"]?["pending"] as? Bool == true)
        let branches = try await ProcessRunner.run("/usr/bin/git", ["branch", "--list", "aihubbar/*"], currentDirectory: repo, timeout: .seconds(10))
        #expect(!branches.stdoutText.contains("idle0001") && branches.stdoutText.contains("keep0001"))

        // A week on: the untaken one goes too.
        _ = try await states(after: 8 * 86400)
        #expect(!worktree("keep0001"))
        #expect(try await h.python([RemoteScript.helperPath, "tidy-run", "../x"], environment: env).exitCode == 2)

        // The hub reads what the helper says.
        let line = #"{"format": 12, "sessions": [], "runs": [{"id": "r1", "folder": "/p/app", "state": "succeeded", "branch": "aihubbar/r1", "pending": true, "expires": 1796000000, "tidied": false, "log_size": 1}]}"#
        let run = try #require(RemoteSnapshot.parse(line: Data(line.utf8))?.runs.first)
        #expect(run.pending && !run.tidied && run.expires == Date(timeIntervalSince1970: 1796000000))
        #expect(RemoteRunMessage.expiring(run: run, computer: "Air").title == "Завтра на «Air» уберётся задача: app")
    }

    /// «Забрать ветку» writes a branch of the run's name into the project here. A computer that answers `main`, `*`
    /// or a refspec must not get the person's own branches replaced: only the helper's own names are taken.
    @Test func onlyTheHelpersBranchNamesAreTakenFromAnotherComputer() throws {
        func branch(_ name: String) throws -> String? {
            let line = #"{"format": 16, "sessions": [], "runs": [{"id": "r1", "folder": "/p/app", "state": "succeeded", "branch": "\#(name)", "log_size": 1}]}"#
            return try #require(RemoteSnapshot.parse(line: Data(line.utf8))?.runs.first).branch
        }
        #expect(try branch("aihubbar/7cf3f14d") == "aihubbar/7cf3f14d")
        for name in ["main", "*", "aihubbar/*", "aihubbar/a:refs/heads/main", "aihubbar/../main", "-aihubbar/x", "aihubbar/a b", ""] {
            #expect(try branch(name) == nil, "\(name)")
        }
    }

    @Test func aProjectsNeedsAreShownAndOnlyTheTablesStepsRun() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        // Stand-ins: npm makes node_modules, node says it is 22; no pod, no xcodegen.
        let bin = h.home.appending(path: "tools")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, body) in [("npm", "mkdir -p node_modules && echo installed"), ("node", "echo v22.1.0")] {
            try "#!/bin/sh\n\(body)\n".write(to: bin.appending(path: name), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: name).path)
        }
        let env = ["PATH": "/usr/bin:/bin", "AIHUBBAR_TOOL_DIRS": bin.path]
        let project = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: project.appending(path: "ios"), withIntermediateDirectories: true)
        for (file, text) in [("package-lock.json", "{}"), ("yarn.lock", ""), ("ios/Podfile", "platform :ios"), ("project.yml", "name: App"), (".nvmrc", "v20.11")] {
            try text.write(to: project.appending(path: file), atomically: true, encoding: .utf8)
        }
        func inspect(_ folder: String) async throws -> ProcessResult {
            try await h.python([RemoteScript.helperPath, "inspect", folder], environment: env)
        }

        let needs = try #require(ProjectNeeds.parse(try await inspect(project.path).stdoutText))
        #expect(needs.steps.map(\.key) == ["npm:", "pod:ios"], "one JavaScript installer per folder, the lock that comes first")
        #expect(needs.steps[0].command == "npm ci" && needs.steps[0].toolFound && !needs.steps[0].done)
        #expect(needs.steps[1].command == "pod install" && !needs.steps[1].toolFound && needs.steps[1].install == "brew install cocoapods")
        #expect(needs.tools.first { $0.name == "xcodegen" }?.found == false)
        #expect(needs.node == ProjectNeeds.Node(want: "20", have: "22") && needs.nodeMismatch)

        // Only a step of the table, asked for by its key; a missing tool is said in words.
        let installed = try await h.python([RemoteScript.helperPath, "prepare", project.path, "npm:"], environment: env)
        #expect(RemoteMachines.prepareFailure(exitCode: installed.exitCode, stdout: installed.stdoutText, stderr: installed.stderrText) == nil)
        #expect(try #require(ProjectNeeds.parse(try await inspect(project.path).stdoutText)).steps.first?.done == true)
        let noPod = try await h.python([RemoteScript.helperPath, "prepare", project.path, "pod:ios"], environment: env)
        #expect(RemoteMachines.prepareFailure(exitCode: noPod.exitCode, stdout: noPod.stdoutText, stderr: noPod.stderrText) == "Там нет pod: brew install cocoapods")
        #expect(try await h.python([RemoteScript.helperPath, "prepare", project.path, "rm -rf ~"], environment: env).exitCode == 2)
        #expect(try await inspect("/etc").exitCode == 2, "only a folder inside the home folder")
        #expect(RemoteMachines.prepareFailure(exitCode: 6, stdout: #"{"error": "failed", "tail": "a\nb\nnpm ERR! code E404\nnpm ERR! 404"}"#, stderr: "")
            == "Установка не прошла:\nb\nnpm ERR! code E404\nnpm ERR! 404")
    }

    @Test func configurationFilesAreFoundHereAndWrittenThereForTheUserAlone() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        // Here: a repository with ignored files, some of them configuration.
        let local = h.home.appending(path: "hub/app")
        try FileManager.default.createDirectory(at: local.appending(path: "ios"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: local.appending(path: "node_modules/x"), withIntermediateDirectories: true)
        let files = [".gitignore": ".env\n.env.*\n!.env.example\nnode_modules/\nGoogleService-Info.plist\n*.log\nios/Secrets.xcconfig\n",
                     ".env": "KEY=1\n", ".env.production": "KEY=2\n", ".env.example": "KEY=\n", "node_modules/x/.env": "no\n",
                     "GoogleService-Info.plist": "<plist/>", "build.log": "log", "ios/Secrets.xcconfig": "TOKEN = 3\n"]
        for (path, text) in files { try text.write(to: local.appending(path: path), atomically: true, encoding: .utf8) }
        let git = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        for arguments in [["init", "-q"], ["add", "."], ["commit", "-q", "-m", "first"]] {
            _ = try await ProcessRunner.run("/usr/bin/git", arguments, currentDirectory: local, environment: git, timeout: .seconds(20))
        }
        let found = await RemoteMachines.secretCandidates(in: local.path)
        #expect(Set(found) == [".env", ".env.production", "GoogleService-Info.plist", "ios/Secrets.xcconfig"],
                "ignored configuration only: not the example, not a log, not inside an ignored folder")
        #expect(!RemoteMachines.isSecretLike("README.md") && RemoteMachines.isSecretLike("config/master.key")
                && RemoteMachines.isSecretLike("app/settings.local.json") && !RemoteMachines.isSecretLike("a/b/c/d/.env"))

        // There: written inside the project only, for this user alone.
        let there = h.home.appending(path: "Projects/app")
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        try "old\n".write(to: there.appending(path: ".env"), atomically: true, encoding: .utf8)
        func send(_ entries: [(String, String)]) async throws -> ProcessResult {
            let items = entries.map { ["path": $0.0, "data": Data($0.1.utf8).base64EncodedString()] }
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["files": items]), as: UTF8.self)
            return try await h.python([RemoteScript.helperPath, "receive-secrets", there.path], input: payload)
        }
        let sent = try await send([(".env", "KEY=1\n"), ("ios/Secrets.xcconfig", "TOKEN = 3\n")])
        #expect(sent.exitCode == 0, "\(sent.stdoutText) \(sent.stderrText)")
        #expect(try String(contentsOf: there.appending(path: ".env"), encoding: .utf8) == "KEY=1\n", "a newer copy replaces the old one")
        for path in [".env", "ios/Secrets.xcconfig"] {
            #expect((try FileManager.default.attributesOfItem(atPath: there.appending(path: path).path)[.posixPermissions] as? Int) == 0o600)
        }
        // Nothing outside the project: not up, not absolute, not through a link that leads out.
        try FileManager.default.createDirectory(at: h.home.appending(path: "outside"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: there.appending(path: "out"), withDestinationURL: h.home.appending(path: "outside"))
        for path in ["../evil", "/etc/evil", "out/evil", "a//b"] {
            #expect(try await send([(path, "x")]).exitCode == 2, "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: h.home.appending(path: "outside/evil").path))
        #expect(try await h.python([RemoteScript.helperPath, "receive-secrets", "/etc"], input: #"{"files": [{"path": "x", "data": ""}]}"#).exitCode == 2)
    }

    private static func words(_ command: String) -> [String]? {
        // The test's commands have no quotes but «'My App'», which goes through the gate.
        command.contains("'") ? nil : command.split(separator: " ").map(String.init)
    }

    @Test func theTokenStepAsksForThePasteEvenAfterSetupTokenFailsAndJoinsAWrappedToken() async throws {
        let h = try Harness()
        defer { try? FileManager.default.removeItem(at: h.home) }
        _ = try await h.install()
        // `claude setup-token` as it behaves: shows the token, then exits with an error.
        let bin = h.home.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'Your token: …'\nexit 1\n".write(to: bin.appending(path: "claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
        let token = h.home.appending(path: ".aihubbar/claude-token")
        let script = SessionActions.allowBackgroundScript()
        func step(_ paste: String) async throws -> String {
            let result = try await ProcessRunner.run("/bin/zsh", ["-c", script], currentDirectory: h.home, input: Data(paste.utf8),
                                                     environment: ["HOME": h.home.path, "PATH": "\(bin.path):/usr/bin:/bin"], timeout: .seconds(20))
            return result.stdoutText
        }

        let junk = try await step("not a token!\n")
        #expect(junk.contains("Токен не подошёл"))
        #expect(!FileManager.default.fileExists(atPath: token.path))

        // Pasted over two lines, with a stray space and a carriage return.
        let saved = try await step("sk-ant-oat01-abcdefghij \r\nklmnopqrstuvwxyz\n")
        #expect(saved.contains("Your token") && saved.contains("Готово: фоновые задачи"))
        #expect(try String(contentsOf: token, encoding: .utf8) == "sk-ant-oat01-abcdefghijklmnopqrstuvwxyz\n")

        // A paste in bracketed paste mode, as Terminal sends it after Claude's screen.
        let bracketed = try await step("\u{1B}[200~sk-ant-oat01-zyxwvutsrqponmlkjihgfedcba\u{1B}[201~\n")
        #expect(bracketed.contains("Готово: фоновые задачи"))
        #expect(try String(contentsOf: token, encoding: .utf8) == "sk-ant-oat01-zyxwvutsrqponmlkjihgfedcba\n")

        // Pasted three times over: the first copy is the token.
        let thrice = String(repeating: "sk-ant-oat01-aaaabbbbccccddddeeee", count: 3)
        #expect(try await step(thrice + "\n").contains("Готово: фоновые задачи"))
        #expect(try String(contentsOf: token, encoding: .utf8) == "sk-ant-oat01-aaaabbbbccccddddeeee\n")
    }

    @Test func aTaskThatDidNotStartSaysWhyInWords() {
        #expect(RemoteMachines.runFailure(exitCode: 0, stdout: #"{"ok": true, "branch": "aihubbar/abc"}"#, stderr: "") == nil)
        #expect(RemoteMachines.runFailure(exitCode: 2, stdout: #"{"error": "claude not found"}"#, stderr: "") == "Claude Code на том компьютере не найден.")
        #expect(RemoteMachines.runFailure(exitCode: 2, stdout: #"{"error": "claude broken: no cli.js"}"#, stderr: "")?.hasPrefix("Claude Code на том компьютере установлен не полностью") == true)
        #expect(RemoteMachines.runFailure(exitCode: 2, stdout: #"{"error": "bad arguments"}"#, stderr: "") == "Задача не запустилась: bad arguments")
        #expect(RemoteMachines.runFailure(exitCode: 2, stdout: "", stderr: "python3: can't open file '/Users/o/.aihubbar/remote.py': [Errno 2] No such file or directory")?.contains("Установить") == true)
        #expect(RemoteMachines.runFailure(exitCode: 255, stdout: "", stderr: "ssh: connect to host air port 22: Operation timed out") != nil)
    }

    @Test func aFinishedRemoteTaskIsToldOnceInWords() throws {
        let line = #"{"format": 9, "sessions": [], "runs": [{"id": "r1", "folder": "/Users/o/Projects/MeisterHub", "state": "succeeded", "started": 1795920000, "finished": 1795920100, "summary": "Fixed the <b>layout</b> & tests", "task": "fix the\nlayout", "cost": 0.3, "log_size": 10}, {"id": "bad id", "folder": "/x", "state": "running"}, {"id": "r2", "folder": "/y", "state": "weird"}]}"#
        let runs = try #require(RemoteSnapshot.parse(line: Data(line.utf8))).runs
        #expect(runs.map(\.id) == ["r1", "r2"], "an id of another shape is dropped")
        #expect(runs[0].task == "fix the layout" && runs[0].project == "MeisterHub")
        #expect(runs[1].state == .failed, "an unknown state reads as failed")
        let message = RemoteRunMessage(run: runs[0], computer: "MacBook Air")
        #expect(message.title == "Готово на «MacBook Air»: MeisterHub")
        #expect(message.body == "Fixed the <b>layout</b> & tests")
        #expect(message.telegramHTML.contains("Fixed the &lt;b&gt;layout&lt;/b&gt; &amp; tests"), "the agent's words are escaped for Telegram")
        var stopped = runs[0]
        stopped.state = .stopped
        #expect(RemoteRunMessage(run: stopped, computer: "Air").title == "Остановлено на «Air»: MeisterHub")
    }

    @Test func oneBadValueDoesNotEmptyTheSavedComputers() throws {
        let suite = "remote-machines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = #"[{"id":"a","name":"Air","host":"air.local","color":"3","isOn":"yes"},7,{"id":"b","name":"Mini","host":"mini.local","color":2,"isOn":false}]"#
        defaults.set(Data(saved.utf8), forKey: "remoteMachines")
        let machines = RemoteMachine.saved(in: defaults, forKey: "remoteMachines")
        #expect(machines.map(\.id) == ["a", "b"], "the entry that is not an object is skipped, the others stay")
        #expect(machines[0].host == "air.local" && machines[0].color == nil && machines[0].isOn, "a mistyped field takes its default")
        #expect(machines[1].color == 2 && !machines[1].isOn)
        #expect(RemoteMachine.saved(in: defaults, forKey: "nothing").isEmpty)
    }
}

private extension RemoteMachine {
    func with(color: Int) -> RemoteMachine {
        var copy = self
        copy.color = color
        return copy
    }
}
