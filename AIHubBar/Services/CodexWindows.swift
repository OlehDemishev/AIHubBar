import Darwin
import Foundation
import Observation

/// A `codex` window in a terminal: the process that listens for a thread's tool server.
struct CodexWindow: Equatable, Sendable {
    let pid: Int32
    let tty: String
    /// The program the terminal is in (`TERM_PROGRAM`), as a hook records it for a window without the service.
    var program: String?
}

/// What Codex's background service said at `taken` (`CodexDaemon.state`).
struct CodexDaemonState: Equatable, Sendable {
    enum Activity: Equatable, Sendable { case idle, busy, unknown }

    struct Thread: Equatable, Sendable {
        /// Nil — the window that loaded it is closed, or can't be told.
        var window: CodexWindow?
        var activity: Activity
    }

    /// What a message for a thread can do now.
    enum Reading: Equatable, Sendable {
        case idle(CodexWindow), busy(CodexWindow)
        /// Its window holds more than one thread (after `/new`, until the old one is unloaded): which one shows can't be told.
        case shared(CodexWindow)
        /// What it is doing is not understood.
        case unreadable(CodexWindow)
        case closed
    }

    /// The threads of Terminal windows, subagents' left out.
    var threads: [String: Thread] = [:]
    /// Every thread in the service's memory, another client's too.
    var loaded: Set<String> = []
    var daemonPID: Int32
    var taken: Date

    func reading(_ id: String) -> Reading {
        guard let thread = threads[id], let window = thread.window else { return .closed }
        if threads.values.filter({ $0.window?.pid == window.pid }).count > 1 { return .shared(window) }
        switch thread.activity {
        case .idle: return .idle(window)
        case .busy: return .busy(window)
        case .unknown: return .unreadable(window)
        }
    }
}

/// The service's word with the two checks made as it is used: what `SessionStore` judges a Codex row by.
struct CodexLook: Sendable {
    var state: CodexDaemonState?
    var isWindowAlive: @Sendable (Int32) -> Bool = { CodexProcesses.isCodex($0) }
    var isService: @Sendable (Int32) -> Bool = { CodexDaemon.isService(pid: $0) }

    /// Whether this Mac's row is open, where the service knows better than its recorded process (`alive`). A session it
    /// holds records the service itself, which outlives every window: such a row is over once no window shows it. A word
    /// older than the row's last sign of life, or no word at all, changes nothing.
    func alive(_ session: Session, process alive: Bool?) -> Bool? {
        guard session.agent == .codex, session.machine == nil, let state else { return alive }
        if let window = state.threads[session.id]?.window, isWindowAlive(window.pid) { return true }
        guard alive == true, let pid = session.claudePID, pid == state.daemonPID || isService(pid),
              state.taken > session.updatedAt else { return alive }
        if state.threads[session.id] != nil { return false }
        return state.loaded.contains(session.id) ? alive : false
    }

    /// The row with its window's terminal. The hooks of a session the service holds run in the service: no `tty`, and
    /// the program is the one the service happened to be started from, so a click would open the wrong app.
    func placed(_ session: Session) -> Session {
        guard session.agent == .codex, session.machine == nil, let pid = session.claudePID, isService(pid) else { return session }
        var placed = session
        let window = state?.threads[session.id]?.window.flatMap { isWindowAlive($0.pid) ? $0 : nil }
        placed.tty = window?.tty
        placed.termProgram = window?.program
        return placed
    }
}

/// Which Codex windows there are, as last asked of the service. Asked only while something needs it: a Codex row that is
/// open, a Codex conversation on screen, a message waiting.
@MainActor
@Observable
final class CodexWindows {
    private(set) var state: CodexDaemonState?
    @ObservationIgnored var home = CodexQueue.defaultHome
    /// The unit tests' host never asks the real service.
    @ObservationIgnored var read: @Sendable (URL) -> CodexDaemonState? = { TestHost.isActive ? nil : CodexDaemon.state(home: $0) }
    @ObservationIgnored var isWindowAlive: @Sendable (Int32) -> Bool = { CodexProcesses.isCodex($0) }
    @ObservationIgnored var isService: @Sendable (Int32) -> Bool = { CodexDaemon.isService(pid: $0) }
    /// When it was last asked, answered or not.
    @ObservationIgnored private(set) var asked: Date?
    @ObservationIgnored private var reading: Task<CodexDaemonState?, Never>?

    var look: CodexLook { CodexLook(state: state, isWindowAlive: isWindowAlive, isService: isService) }

    /// An open row of a session the service holds, newer than its word and with no window in it.
    func cantTell(_ item: SessionStore.Item) -> Bool {
        guard SessionStore.needsCodex(item), let pid = item.session.claudePID, isService(pid) else { return false }
        guard let state else { return asked == nil }
        return state.threads[item.id]?.window == nil && item.session.updatedAt >= state.taken
    }

    /// The service's word as of now; nil — it gave none, and `state` keeps the one before.
    @discardableResult
    func refresh() async -> CodexDaemonState? {
        let read = read, home = home, before = reading
        // One at a time, each asked after the call: an answer on its way was asked too early.
        let task = Task.detached(priority: .userInitiated) {
            _ = await before?.value
            return read(home)
        }
        reading = task
        asked = .now
        let new = await task.value
        if reading == task { reading = nil }
        if let new, new.taken >= state?.taken ?? .distantPast { state = new }
        return new
    }

    /// Asked again only when the last time was `interval` ago or more. True — there is a newer word.
    func refreshIfDue(_ interval: TimeInterval) async -> Bool {
        if reading != nil { return false }
        if let asked, Date.now.timeIntervalSince(asked) < interval { return false }
        return await refresh() != nil
    }
}

/// This user's `codex` processes, read through `libproc`.
enum CodexProcesses {
    static func isCodex(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return (path as NSString).lastPathComponent == "codex"
    }

    /// The window listening on a loopback port: exactly one `codex` of this user with a terminal.
    static func window(host: String, port: Int, among pids: [Int32]? = nil,
                       isCodex: (Int32) -> Bool = CodexProcesses.isCodex,
                       terminal: (Int32) -> String? = CodexProcesses.terminal(of:),
                       program: (Int32) -> String? = { CodexQueue.environment("TERM_PROGRAM", of: $0) }) -> CodexWindow? {
        let found = (pids ?? ofThisUser()).filter { isCodex($0) && listens($0, host: host, port: port) }
        guard found.count == 1, let tty = terminal(found[0]) else { return nil }
        return CodexWindow(pid: found[0], tty: tty, program: program(found[0]))
    }

    static func ofThisUser() -> [Int32] {
        let needed = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard needed > 0 else { return [] }
        // Room for what starts in between.
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.stride + 64)
        let used = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard used > 0 else { return [] }
        return pids.prefix(Int(used) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }
    }

    /// The process's controlling terminal; nil — none, or the process is another user's.
    static func terminal(of pid: Int32) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid(),
              info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0, info.e_tdev != UInt32.max,
              let name = devname(dev_t(bitPattern: info.e_tdev), mode_t(S_IFCHR)) else { return nil }
        let device = String(cString: name)
        return device.hasPrefix("tty") ? "/dev/" + device : nil
    }

    static func openFiles(of pid: Int32) -> [proc_fdinfo] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        // Room for what it opens in between.
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        return used > 0 ? Array(files.prefix(Int(used) / stride)) : []
    }

    /// Whether `pid` listens on TCP `port` at the loopback address `host`.
    static func listens(_ pid: Int32, host: String, port: Int) -> Bool {
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        return openFiles(of: pid).contains { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP), info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return false }
            let end = info.psi.soi_proto.pri_tcp.tcpsi_ini
            guard Int(UInt16(truncatingIfNeeded: end.insi_lport).bigEndian) == port else { return false }
            if host == "127.0.0.1" {
                return info.psi.soi_family == AF_INET && end.insi_laddr.ina_46.i46a_addr4.s_addr == INADDR_LOOPBACK.bigEndian
            }
            var address = end.insi_laddr.ina_6
            var loopback = in6addr_loopback
            return host == "::1" && info.psi.soi_family == AF_INET6 && memcmp(&address, &loopback, MemoryLayout<in6_addr>.size) == 0
        }
    }

    /// Whether any `codex` of this user keeps the thread's writer lock open: the service, or a window without it.
    static func anyoneHolds(_ thread: String, home: URL = CodexQueue.defaultHome) -> Bool {
        guard CodexQueue.isThreadID(thread) else { return false }
        var lock = stat()
        guard stat(home.appending(path: "thread-writer-locks/\(thread).lock").path, &lock) == 0 else { return false }
        return ofThisUser().contains { isCodex($0) && CodexQueue.hasOpen(pid: $0, device: lock.st_dev, inode: lock.st_ino) }
    }
}
