import Foundation

/// Another computer whose agent sessions the panel shows, reached with the person's own `ssh` (their keys, their
/// `~/.ssh/config`): a Mac, a Linux server or a VM. AI Hub Bar keeps no password and opens no port.
struct RemoteMachine: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    /// Shown beside its sessions; empty — the host.
    var name: String
    /// What `ssh` is given: a host from `~/.ssh/config`, or `user@host`.
    var host: String
    var isOn = true
    /// Reached with AI Hub Bar's own key (`AppSSHKey`), put there by the one login with a password in Terminal
    /// (`RemoteSetup`): that key runs only the helper's gate there, so the helper is replaced through Terminal too.
    var usesAppKey = false
    /// Its colour in the panel, an index into `MachineColor.palette`; nil — picked by its place in the list.
    var color: Int?

    var title: String {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? host : name
    }

    /// A host `ssh` can take as one plain word: nothing that reads as an option, a space or shell syntax.
    static func isValidHost(_ host: String) -> Bool {
        host.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]{0,62}(@[A-Za-z0-9][A-Za-z0-9_.:-]{0,252})?/) != nil
            || host.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.:-]{0,252}/) != nil
    }

    /// The `ssh` arguments for this computer: with AI Hub Bar's key when that is how it is reached.
    func sshArguments(remote: String, keepAlive: Bool = false) -> [String] {
        SSHCommand.arguments(host: host, remote: remote, keepAlive: keepAlive, identity: usesAppKey ? AppSSHKey.privateKey.path : nil)
    }
}

extension RemoteMachine {
    private enum CodingKeys: String, CodingKey { case id, name, host, isOn, usesAppKey, color }

    /// Computers saved before a field was added keep working: a missing or mistyped field takes its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "",
                  host: (try? c.decodeIfPresent(String.self, forKey: .host)) ?? "")
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? id
        isOn = (try? c.decodeIfPresent(Bool.self, forKey: .isOn)) ?? true
        usesAppKey = (try? c.decodeIfPresent(Bool.self, forKey: .usesAppKey)) ?? false
        color = (try? c.decodeIfPresent(Int.self, forKey: .color)).flatMap { $0 }
    }

    /// The saved list. A field of the wrong type takes its default and an entry that is not an object is skipped,
    /// so one bad value never empties the whole list.
    static func saved(in defaults: UserDefaults, forKey key: String) -> [RemoteMachine] {
        (defaults.decoded([Lossy<RemoteMachine>].self, forKey: key) ?? []).compactMap(\.value)
    }
}

/// Where a session runs when it is not this Mac (`Session.machine`).
struct SessionMachine: Equatable, Sendable {
    var id: String
    var name: String
    var host: String
}

/// The `ssh` command lines AI Hub Bar uses. Never a password prompt (`BatchMode`): a computer that needs one, or
/// whose key this Mac has not seen, fails with ssh's own words and the person connects once in Terminal.
/// With AI Hub Bar's own key `BatchMode` is spelled out instead: it would also forbid the one question the app does
/// answer, the key's passphrase (`AppSSHKey.askpass`). Only the key signs in, and an unknown host key is refused.
enum SSHCommand {
    /// The demo copy (`DemoMode`) shows a sample computer and must not reach any: there every ssh call fails at once.
    static var executable: String { DemoMode.isActive ? "/usr/bin/false" : "/usr/bin/ssh" }

    /// `ssh <options> -- <host> <remote command>`; the remote command is one word for the other computer's shell.
    static func arguments(host: String, remote: String, keepAlive: Bool = false, identity: String? = nil) -> [String] {
        var arguments = ["-T", "-o", "ConnectTimeout=10"]
        if let identity {
            arguments += ["-i", identity, "-o", "IdentitiesOnly=yes", "-o", "PreferredAuthentications=publickey",
                          "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no",
                          "-o", "StrictHostKeyChecking=yes", "-o", "NumberOfPasswordPrompts=1"]
        } else {
            arguments += ["-o", "BatchMode=yes"]
        }
        if keepAlive { arguments += ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2"] }
        return arguments + ["--", host, remote]
    }

    static func helper(_ command: String) -> String { "python3 \(RemoteScript.helperPath) \(command)" }

    /// Single quotes for the other computer's shell (sh, bash, zsh, fish alike).
    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The helper's answer: the JSON object on the last line of what it printed; nil when that line is anything else.
    static func reply(_ stdout: String) -> [String: Any]? {
        guard let line = stdout.split(whereSeparator: \.isNewline).last else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    /// The line typed into Terminal here: an interactive `ssh` into the session's folder, optionally running a
    /// command there through the person's login shell (so `claude` is on its PATH).
    /// An agent started over ssh on a Mac: Claude Code keeps its sign-in in the login keychain, which an ssh session
    /// finds locked («Not logged in»). It is unlocked first — the person types that Mac's password in Terminal, once
    /// per login session there — and the step is skipped where it is unlocked already or there is no `security` (Linux).
    static func withKeychain(_ command: String) -> String {
        // In single quotes for the shell there: a straight quote in a translation would end them.
        let note = String(localized: "AI Hub Bar: агенту нужна Связка ключей этого Mac — введите его пароль, чтобы открыть её.")
            .replacingOccurrences(of: "'", with: "’")
        return "if command -v security >/dev/null 2>&1 && ! security show-keychain-info login.keychain-db >/dev/null 2>&1; "
            + "then echo; echo '\(note)'; security unlock-keychain login.keychain-db; fi; \(command)"
    }

    static func terminalCommandLine(host: String, folder: String, run command: String? = nil) -> String {
        let shell = command.map { "exec \"$SHELL\" -lic \(quote($0))" } ?? "exec \"$SHELL\" -l"
        let remote = folder.isEmpty ? shell : "cd \(quote(folder)) && \(shell)"
        // The demo copy: Terminal says so instead of reaching the sample computer.
        if DemoMode.isActive { return "echo 'AI Hub Bar demo: no connection to other computers'" }
        return "ssh -t -- \(ShellQuote.quote(host)) \(ShellQuote.quote(remote))"
    }

    /// What ssh said, as one line for the person: its last line, without the «ssh: » prefix.
    static func reason(stderr: String, exitCode: Int32) -> String {
        let line = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") } ?? ""
        let text = line.hasPrefix("ssh: ") ? String(line.dropFirst(5)) : line
        return text.isEmpty ? "ssh: \(exitCode)" : String(text.prefix(200))
    }

    /// No python3 there: a shell that cannot find it, or a Mac whose python3 waits for the Command Line Tools.
    static func lacksPython(stderr: String) -> Bool {
        stderr.contains("python3") && (stderr.contains("not found") || stderr.contains("No such file"))
            || stderr.contains("xcode-select") || stderr.contains("No developer tools")
    }

    /// The helper is not on the other computer (yet, or any more).
    static func isMissingHelper(stderr: String) -> Bool {
        stderr.contains("remote.py") && (stderr.contains("No such file") || stderr.contains("can't open file"))
    }
}

/// One line of the helper's `watch`: everything the other computer has to show right now.
struct RemoteSnapshot: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        var session: Session
        /// Whether the agent's process is still there, as the helper saw it; nil when the hook recorded none.
        var alive: Bool?
        /// How full the session's context is (0…1), read from its journal there (format 4); nil when unknown.
        var context: Double?
        /// The agent waits for a command of its own there (format 6): not «stuck», however quiet.
        var busy: Bool?
        /// What the session changed in its folder there (format 6, git).
        var changes: SessionChanges?

        private enum CodingKeys: String, CodingKey { case alive, context, busy, changes }

        private struct ChangedFile: Decodable {
            var path: String
            var added: Int?
            var removed: Int?
            var new: Bool?
        }

        init(session: Session, alive: Bool?, context: Double? = nil, busy: Bool? = nil, changes: SessionChanges? = nil) {
            self.session = session
            self.alive = alive
            self.context = context
            self.busy = busy
            self.changes = changes
        }

        init(from decoder: Decoder) throws {
            session = try Session(from: decoder)
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            alive = try? c?.decodeIfPresent(Bool.self, forKey: .alive)
            // A share, so anything outside 0…1.5 is not one.
            context = (try? c?.decodeIfPresent(Double.self, forKey: .context)).flatMap { $0 }.flatMap { (0...1.5).contains($0) ? $0 : nil }
            busy = (try? c?.decodeIfPresent(Bool.self, forKey: .busy)).flatMap { $0 }
            // Shown as text only: one line each, a sane length, no absolute paths (git gives them relative).
            changes = (try? c?.decodeIfPresent([ChangedFile].self, forKey: .changes)).flatMap { $0 }.map { files in
                SessionChanges(files: files.prefix(300).compactMap { file in
                    guard !file.path.isEmpty, file.path.count <= 500, !file.path.hasPrefix("/"),
                          !file.path.contains(where: \.isNewline) else { return nil }
                    return SessionChanges.File(path: file.path, added: file.added.map { max(0, $0) }, removed: file.removed.map { max(0, $0) },
                                               isNew: file.new == true)
                })
            }
        }
    }

    /// A folder on that computer to start an agent in (format 3).
    struct Project: Decodable, Equatable, Hashable, Sendable {
        var path: String
        var name: String

        /// The home folder, which the helper lists last as `~`: no repository, so a task there gets no worktree.
        var isHome: Bool { name == "~" }
    }

    /// Which agents can be started there.
    struct Agents: Decodable, Equatable, Sendable {
        var claude = false
        var codex = false
        /// Claude Code can run there unattended (format 8): a Mac with the `claude setup-token` token, or Linux.
        var background = false

        init(claude: Bool = false, codex: Bool = false, background: Bool = false) {
            self.claude = claude
            self.codex = codex
            self.background = background
        }

        /// A helper of a later version may name more agents or leave one out: what is missing is «not there».
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            claude = (try? c.decodeIfPresent(Bool.self, forKey: .claude)) ?? false
            codex = (try? c.decodeIfPresent(Bool.self, forKey: .codex)) ?? false
            background = (try? c.decodeIfPresent(Bool.self, forKey: .background)) ?? false
        }

        private enum CodingKeys: String, CodingKey { case claude, codex, background }
    }

    /// A background task the other Mac sent there (format 8, SPEC-remote-tasks stage 1).
    struct Run: Decodable, Equatable, Identifiable, Sendable {
        enum State: String, Decodable, Sendable { case running, succeeded, failed, stopped }
        var id: String
        var folder: String
        var branch: String?
        var started: Date?
        var finished: Date?
        var state: State
        /// The agent's last answer (at most 400 characters there). Untrusted text: shown, never run.
        var summary: String?
        var cost: Double?
        var logSize: Int
        /// What it was asked, as the helper kept it (format 9; one line, 200 characters at most). Untrusted text.
        var task: String?
        /// Format 12: its worktree there is gone — tidied, nothing left to fetch.
        var tidied = false
        /// Format 12: it changed something that was never fetched; the worktree there goes at `expires`.
        var pending = false
        var expires: Date?
        /// Format 15: the folder the run worked in (its worktree), while it is there — its session resumes there.
        var workdir: String?
        var project: String { (folder as NSString).lastPathComponent }

        private enum CodingKeys: String, CodingKey { case id, folder, branch, started, finished, state, summary, cost, task, tidied, pending, expires, workdir, logSize = "log_size" }

        /// `aihubbar/<start of the run's id>`, as the helper makes it.
        static func isRunBranch(_ name: String) -> Bool {
            name.range(of: "^aihubbar/[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            guard id.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not a run id")
            }
            folder = try c.decode(String.self, forKey: .folder)
            // The helper names a run's branch itself. «Забрать ветку» writes a branch of this name into the project
            // here, so no other name is taken from that computer: `main` or `*` would replace the person's own branches.
            branch = (try? c.decodeIfPresent(String.self, forKey: .branch)).flatMap { $0 }.flatMap { Self.isRunBranch($0) ? $0 : nil }
            started = (try? c.decodeIfPresent(Double.self, forKey: .started)).flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
            finished = (try? c.decodeIfPresent(Double.self, forKey: .finished)).flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
            state = (try? c.decode(State.self, forKey: .state)) ?? .failed
            summary = (try? c.decodeIfPresent(String.self, forKey: .summary)).flatMap { $0 }.map { String($0.prefix(400)) }
            cost = (try? c.decodeIfPresent(Double.self, forKey: .cost)).flatMap { $0 }
            logSize = max(0, (try? c.decodeIfPresent(Int.self, forKey: .logSize)).flatMap { $0 } ?? 0)
            task = (try? c.decodeIfPresent(String.self, forKey: .task)).flatMap { $0 }
                .map { String($0.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(200)) }
            tidied = (try? c.decodeIfPresent(Bool.self, forKey: .tidied)).flatMap { $0 } ?? false
            pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)).flatMap { $0 } ?? false
            expires = (try? c.decodeIfPresent(Double.self, forKey: .expires)).flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
            workdir = (try? c.decodeIfPresent(String.self, forKey: .workdir)).flatMap { $0 }.flatMap { $0.hasPrefix("/") ? $0 : nil }
        }
    }

    var format: Int
    var sessions: [Entry]
    var requests: [ApprovalRequest]
    var projects: [Project] = []
    var agents = Agents()
    var runs: [Run] = []
    /// That computer's own id (format 16): its AI Hub Bar's `computer` from `hub.json`, else one its helper keeps — the
    /// phone sees it as the same computer whether paired with it or through this Mac. nil from an older helper.
    var computer: String?

    private enum CodingKeys: String, CodingKey { case format, sessions, requests, projects, agents, runs, computer }

    init(format: Int = RemoteScript.format, sessions: [Entry] = [], requests: [ApprovalRequest] = [], projects: [Project] = [], agents: Agents = Agents()) {
        self.format = format
        self.sessions = sessions
        self.requests = requests
        self.projects = projects
        self.agents = agents
    }

    /// A record the helper could not have written well (a half-written file, a newer hook) is skipped, not fatal.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        sessions = (c.lossyArray(.sessions) as [Entry])
        requests = (c.lossyArray(.requests) as [ApprovalRequest])
        // Only plain absolute folders: a path is put into a shell command there, quoted, but never an option or a URL.
        projects = (c.lossyArray(.projects) as [Project])
            .filter { $0.path.hasPrefix("/") && !$0.path.contains("\n") && !$0.name.isEmpty }
            .prefix(40).map { $0 }
        agents = (try? c.decodeIfPresent(Agents.self, forKey: .agents)) ?? Agents()
        runs = (c.lossyArray(.runs) as [Run])
        // Only a UUID, as AI Hub Bar and the helper make them: it goes to the phone as an id.
        computer = (try? c.decodeIfPresent(String.self, forKey: .computer)).flatMap { $0 }.flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
    }

    static func parse(line: Data) -> RemoteSnapshot? {
        try? JSONDecoder().decode(RemoteSnapshot.self, from: line)
    }

    /// The sessions as this Mac shows them, each marked with its computer.
    func entries(on machine: RemoteMachine) -> [RemoteSnapshot.Entry] {
        let place = SessionMachine(id: machine.id, name: machine.title, host: machine.host)
        return sessions.map { entry in
            var entry = entry
            entry.session.machine = place
            return entry
        }
    }

    /// Only for sessions this same computer reported: it cannot ask in the name of another one's session.
    func requests(on machine: RemoteMachine) -> [ApprovalRequest] {
        let own = Set(sessions.map(\.session.id))
        return requests.filter { own.contains($0.sessionID) }.map { request in
            var request = request
            request.machineID = machine.id
            // The helper there takes only allow or deny: a question or a plan is answered where it is asked.
            return request.elsewhere(plan: 0).withoutQuestions
        }
    }
}

/// What a project on another computer needs before work (the helper's `inspect`, SPEC-remote-tasks stage 2 part 3b):
/// install steps its files call for, tools it uses, node's version. Shown with «Установить»; nothing runs by itself.
struct ProjectNeeds: Decodable, Equatable, Sendable {
    struct Step: Decodable, Equatable, Identifiable, Sendable {
        var key: String
        var kind: String
        /// The folder inside the project, "" for its root.
        var dir: String
        /// The file that calls for it: package-lock.json, Podfile…
        var why: String
        var command: String
        var tool: String
        var toolFound: Bool
        var install: String
        var done: Bool
        var id: String { key }

        private enum CodingKeys: String, CodingKey { case key, kind, dir, why, command, tool, install, done, toolFound = "tool_found" }
    }

    struct Tool: Decodable, Equatable, Sendable {
        var name: String
        var why: String
        var found: Bool
        var install: String
    }

    struct Node: Decodable, Equatable, Sendable {
        var want: String
        var have: String?
    }

    var steps: [Step] = []
    var tools: [Tool] = []
    var node: Node?

    var pending: [Step] { steps.filter { !$0.done } }
    var missingTools: [Tool] { tools.filter { !$0.found } }
    /// The project asks for another major version of node than the one there.
    var nodeMismatch: Bool { node.map { $0.have != $0.want } ?? false }
    var isEmpty: Bool { pending.isEmpty && missingTools.isEmpty && !nodeMismatch }

    static func parse(_ stdout: String) -> ProjectNeeds? {
        guard let line = stdout.split(whereSeparator: \.isNewline).last else { return nil }
        return try? JSONDecoder().decode(ProjectNeeds.self, from: Data(line.utf8))
    }
}
