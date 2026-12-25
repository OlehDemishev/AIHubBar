import Darwin
import Foundation

/// Writing into a Codex session open in Terminal on this Mac, through Codex's own `codex queue`
/// (docs/specs/SPEC-session-window.md, «Codex»; checked on codex-cli 0.173.0). The command succeeds for a closed session
/// too, and the message then waits for whoever opens the session next. So AI Hub Bar asks first who holds the thread,
/// and takes the message back when the session is closed before reading it; one it can't take back it says so about.
/// The text is never logged.
enum CodexQueue {
    enum Failure: LocalizedError, Equatable {
        /// The session's process no longer has the thread open.
        case notOpen
        case noCodex
        /// A `codex` without the `queue` command.
        case outdated
        /// Nothing was said in the thread yet: Codex has no file of it to queue into.
        case noMessages
        case timedOut
        case refused

        var errorDescription: String? {
            switch self {
            case .notOpen: String(localized: "Сообщение не отправлено: сессия там закрылась или не отвечает.")
            case .noCodex: String(localized: "Сообщение не отправлено: Codex на этом Mac не найден.")
            case .outdated: String(localized: "Сообщение не отправлено: этот Codex не умеет принимать сообщения. Обновите его.")
            case .noMessages:
                String(localized: "Сообщение не отправлено: в этой сессии ещё ничего не писали. Напишите первое сообщение в Терминале.")
            case .timedOut: String(localized: "Codex не ответил вовремя: посмотрите в Терминале, дошло ли сообщение.")
            case .refused: String(localized: "Сообщение не отправлено: Codex его не принял.")
            }
        }
    }

    static let defaultHome = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
    static let timeout: Duration = .seconds(15)

    /// `codex queue` takes a session's name too: only an id is passed, so the text lands in the very thread meant.
    static func isThreadID(_ id: String) -> Bool { UUID(uuidString: id) != nil }

    /// The text goes as one `--message=` argument, so one that starts with «-» is not read as an option.
    static func arguments(thread: String, text: String) -> [String] { ["queue", "--thread", thread, "--message=\(text)"] }

    /// «Queued message <id> for thread <thread>.» — the id of the queued message, to take it back by.
    static func queuedID(_ output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init).drop { $0 != "message" }.dropFirst().first
            .flatMap { isThreadID($0) ? $0 : nil }
    }

    /// Why `codex queue` ended with an error, from what it wrote.
    static func failure(_ errors: String) -> Failure {
        // An older `codex` takes «queue» for a prompt and stumbles over `--thread`.
        if errors.contains("unexpected argument '--thread'") || errors.contains("unrecognized subcommand") { return .outdated }
        if errors.contains("no rollout found") { return .noMessages }
        return .refused
    }

    /// Queues `text` for `thread`; the queued message's id, when Codex named it.
    static func send(_ text: String, thread: String, executable: String, home: URL) async throws(Failure) -> String? {
        guard isThreadID(thread), !text.isEmpty else { throw .refused }
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(executable, arguments(thread: thread, text: text),
                                                 environment: ["CODEX_HOME": home.path], timeout: timeout)
        } catch ProcessError.timedOut {
            throw .timedOut
        } catch {
            throw .noCodex
        }
        guard result.exitCode == 0 else { throw failure(result.stderrText) }
        return queuedID(result.stdoutText)
    }

    // MARK: Who has the thread open

    /// Whether process `pid` has `thread` open in an interactive Codex: it keeps
    /// `thread-writer-locks/<thread>.lock` open while it holds the thread.
    static func holds(pid: Int32, thread: String, home: URL = defaultHome) -> Bool {
        guard pid > 0, isThreadID(thread) else { return false }
        var lock = stat()
        guard stat(home.appending(path: "thread-writer-locks/\(thread).lock").path, &lock) == 0,
              hasOpen(pid: pid, device: lock.st_dev, inode: lock.st_ino) else { return false }
        return isInteractive(arguments(of: pid))
    }

    /// `codex exec` and `review` end with their answer, the servers belong to another app: none reads the queue later.
    /// A command line that couldn't be read says nothing, so it is a no.
    static func isInteractive(_ arguments: [String]) -> Bool {
        !arguments.isEmpty && !arguments.dropFirst().contains { ["exec", "review", "app-server", "mcp-server", "exec-server"].contains($0) }
    }

    private static func hasOpen(pid: Int32, device: dev_t, inode: ino_t) -> Bool {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        // Room for what it opens in between.
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        guard used > 0 else { return false }
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        return files.prefix(Int(used) / stride).contains { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return false }
            let found = info.pvip.vip_vi.vi_stat
            return found.vst_ino == inode && found.vst_dev == UInt32(bitPattern: device)
        }
    }

    /// The process's command line; empty when it can't be read.
    static func arguments(of pid: Int32) -> [String] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        return parsedArguments(Array(buffer.prefix(size)))
    }

    /// `KERN_PROCARGS2`: the count, the executable's path, zeros, then that many arguments, each ending with a zero.
    static func parsedArguments(_ buffer: [UInt8]) -> [String] {
        let header = MemoryLayout<Int32>.size
        guard buffer.count > header else { return [] }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var rest = buffer.dropFirst(header).drop { $0 != 0 }.drop { $0 == 0 }
        var arguments: [String] = []
        while arguments.count < count, !rest.isEmpty {
            let argument = rest.prefix { $0 != 0 }
            arguments.append(String(decoding: argument, as: UTF8.self))
            rest = rest.dropFirst(argument.count + 1)
        }
        return arguments
    }

    // MARK: A message not read yet

    enum Queued: Equatable {
        case waiting, gone
        /// The queue couldn't be read this time: not the same as the message being gone.
        case unknown
    }

    /// Whether the message still waits in Codex's queue (`queue_<N>.sqlite`); read only.
    static func queued(_ message: String, home: URL) -> Queued {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        let newest = names.compactMap { name -> (Int, String)? in
            guard name.hasPrefix("queue_"), name.hasSuffix(".sqlite"),
                  let number = Int(name.dropFirst("queue_".count).dropLast(".sqlite".count)) else { return nil }
            return (number, name)
        }.max { $0.0 < $1.0 }
        guard let newest, let rows = SQLiteReader.knownRows(home.appending(path: newest.1),
                                                           "SELECT 1 FROM queued_items WHERE id = ?", [.text(message)])
        else { return .unknown }
        return rows.isEmpty ? .gone : .waiting
    }

    enum Deletion: Equatable {
        case deleted
        /// Codex read it, or someone else took it out.
        case notThere
        case failed
    }

    /// Takes a queued message back through `codex app-server` (`thread/queue/delete`).
    @MainActor
    static func delete(_ message: String, thread: String, executable: String, home: URL, errorURL: URL) async -> Deletion {
        var environment = ProcessRunner.environment()
        environment["CODEX_HOME"] = home.path
        do {
            let connection = try CodexConnection(executable: executable, folder: home.path, environment: environment, errorURL: errorURL)
            defer { connection.close() }
            _ = try await connection.call(timeout: timeout) {
                CodexAppServer.initialize($0, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
                                          experimental: true)
            }
            connection.send(CodexAppServer.notification("initialized"))
            let result = try await connection.call(timeout: timeout) {
                CodexAppServer.queueDelete($0, thread: thread, message: message)
            }
            guard let deleted = (try? JSONSerialization.jsonObject(with: result) as? [String: Any])?["deleted"] as? Bool else {
                return .failed
            }
            return deleted ? .deleted : .notThere
        } catch {
            AppLog.error("Codex queue: a message was not taken back: \(error.localizedDescription)")
            return .failed
        }
    }
}

extension HostedSessions {
    /// `SessionInbox.takes` with this Mac's Codex: what the window shows a field for and the hub marks `inbox`.
    func takesMessage(_ item: SessionStore.Item, among items: [SessionStore.Item]) -> Bool {
        SessionInbox.takes(item, among: items, holdsThread: holdsThread)
    }

    var holdsThread: (Int32, String) -> Bool {
        codexHolds ?? { [codexHome] in CodexQueue.holds(pid: $0, thread: $1, home: codexHome) }
    }

    /// What the hub marks `inbox` for a device: `takesMessage`, and not a Codex session with no sandbox that runs commands
    /// without asking, or whose mode can't be read (`CodexAccess`).
    func takesFromDevice(_ item: SessionStore.Item, among items: [SessionStore.Item]) -> Bool {
        takesMessage(item, among: items) && (item.session.agent != .codex || codexAccess(of: item.session) == .limited)
    }

    /// Into a Codex session open in Terminal (`takesMessage` said yes).
    func queue(_ text: String, into id: String, pid: Int32) async throws(CodexQueue.Failure) {
        guard let executable = codexPath() else { throw .noCodex }
        let cleaned = SessionInbox.cleaned(text)
        guard !cleaned.isEmpty else { throw .refused }
        let message = try await CodexQueue.send(SessionInbox.prefix + cleaned, thread: id, executable: executable, home: codexHome)
        withdrawn[id]?.remove(cleaned)
        guard let message else { return }
        // Closed by now or later, before it reads the message: taken back, so it doesn't run when the session is opened again.
        Task { @MainActor [weak self] in await self?.watch(message, text: cleaned, thread: id, pid: pid, executable: executable) }
    }

    /// Until Codex reads the message; a session closed first has it taken back, tried a few times.
    private func watch(_ message: String, text: String, thread: String, pid: Int32, executable: String) async {
        let home = codexHome
        func queued() async -> CodexQueue.Queued {
            await Task.detached(priority: .utility) { CodexQueue.queued(message, home: home) }.value
        }
        while true {
            if await queued() == .gone { return }
            if !holdsThread(pid, thread) { break }
            try? await Task.sleep(for: queueWatchInterval)
        }
        let errors = directory.appending(path: "codex-queue.stderr.log")
        for attempt in 1...Self.queueDeleteAttempts {
            switch await CodexQueue.delete(message, thread: thread, executable: executable, home: home, errorURL: errors) {
            case .deleted:
                withdrawn[thread, default: []].insert(text)
                AppLog.info("Codex session \(thread) closed before reading a queued message: taken back")
                ActionJournal.record(.other, keys: [ActionJournal.sessionKey(thread)],
                                     detail: String(localized: "Сообщение убрано из очереди Codex: сессию закрыли раньше"), origin: .mac)
                return
            case .notThere:
                return
            case .failed:
                guard attempt < Self.queueDeleteAttempts else { break }
                try? await Task.sleep(for: queueRetryInterval)
                if await queued() == .gone { return }
            }
        }
        stuck[thread, default: []].insert(message)
        AppLog.error("Codex session \(thread): a queued message was not taken back and stays in Codex's queue")
        ActionJournal.record(.other, keys: [ActionJournal.sessionKey(thread)],
                             detail: String(localized: "Сообщение осталось в очереди Codex: убрать его не удалось"), origin: .mac)
        // The line stays while the message does.
        while await queued() != .gone {
            try? await Task.sleep(for: queueWatchInterval * 10)
        }
        stuck[thread]?.remove(message)
    }
}
