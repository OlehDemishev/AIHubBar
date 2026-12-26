import Foundation

/// A message AI Hub Bar keeps itself for now. For a Codex window until Codex is free: in Codex's own queue it would run
/// with no window once the window is closed (docs/specs/SPEC-session-window.md, «Codex»). For an Antigravity session run
/// here until its card is answered (`HostedAntigravity`, `window` 0): agy takes none meanwhile. Kept in a file so that
/// a quit doesn't lose it — and after a launch it is only shown, never sent.
struct CodexHeld: Codable, Identifiable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable { case windowClosed, appQuit, noSandbox, failed }

    var id = UUID()
    let thread: String
    /// As it goes (`SessionInbox.cleaned`), without the mark in front. Never logged.
    let text: String
    /// The window it was written for: it goes to no other.
    let window: Int32
    let fromDevice: Bool
    /// The session's file, for a device's message (`CodexAccess`).
    var transcript: String?
    var at = Date.now
    /// Why it never went; nil while it waits.
    var reason: Reason?
    /// What Codex said, for `failed`.
    var detail: String?

    var words: String {
        switch reason {
        case .windowClosed, nil: String(localized: "Не отправлено: эту сессию в окне Codex закрыли раньше.")
        case .appQuit: String(localized: "Не отправлено: AI Hub Bar закрыли раньше.")
        case .noSandbox:
            String(localized: "Не отправлено: у Codex больше нет песочницы или режим не читается, писать с устройства нельзя.")
        case .failed: detail ?? CodexQueue.Failure.refused.errorDescription ?? ""
        }
    }
}

extension HostedSessions {
    private var heldURL: URL { directory.appending(path: "codex-held.json") }
    /// A window has to look closed this many times in a row: the service forgets a thread for a moment when it restarts.
    static let closedReadings = 3
    static let returnedLasts: TimeInterval = 7 * 24 * 3600

    /// Into a Codex window the service holds (`takesMessage` said yes): at once when Codex is free and nothing waits,
    /// else in turn. Nil — taken, else why not.
    func hold(_ text: String, for item: SessionStore.Item, fromDevice: Bool) async -> String? {
        let id = item.id
        let cleaned = SessionInbox.cleaned(text)
        guard !cleaned.isEmpty else { return CodexQueue.Failure.refused.errorDescription }
        guard codexPath() != nil else { return CodexQueue.Failure.noCodex.errorDescription }
        let window: CodexWindow, idle: Bool
        switch codexWindows.state?.reading(id) {
        case .idle(let shown): (window, idle) = (shown, true)
        case .busy(let shown): (window, idle) = (shown, false)
        default: return CodexQueue.Failure.notOpen.errorDescription
        }
        let entry = CodexHeld(thread: id, text: cleaned, window: window.pid, fromDevice: fromDevice,
                              transcript: item.session.transcriptPath)
        let first = held[id]?.isEmpty != false && heldPumps[id] == nil
        held[id, default: []].append(entry)
        saveHeld()
        guard first, idle else {
            pumpHeld(id)
            return nil
        }
        // The caller hears how it went: a failure leaves the text where it was written.
        return await withCheckedContinuation { continuation in
            heldAnswers[entry.id] = continuation
            pumpHeld(id)
        }
    }

    /// «Отменить»: the text of a message still waiting, back to the person.
    func cancelHeld(_ id: UUID, in thread: String) -> String? {
        guard let entry = take(id, in: thread) else { return nil }
        answer(id, nil)
        return entry.text
    }

    /// A message for an Antigravity session whose card waits.
    func keepHeld(_ text: String, for thread: String, fromDevice: Bool, first: Bool = false) {
        let entry = CodexHeld(thread: thread, text: text, window: 0, fromDevice: fromDevice)
        held[thread] = first ? [entry] + (held[thread] ?? []) : (held[thread] ?? []) + [entry]
        saveHeld()
    }

    func dropHeld(_ id: UUID, in thread: String) { _ = take(id, in: thread) }

    /// All that waits there, waiting no more.
    func takeHeld(_ thread: String) -> [CodexHeld] {
        guard let entries = held.removeValue(forKey: thread) else { return [] }
        saveHeld()
        return entries
    }

    func dismissReturned(_ id: UUID, in thread: String) {
        returned[thread]?.removeAll { $0.id == id }
        if returned[thread]?.isEmpty == true { returned[thread] = nil }
        saveHeld()
    }

    /// At launch: what waited when the app ended is only shown.
    func restoreHeld() {
        let kept = (try? JSONDecoder().decode([CodexHeld].self, from: Data(contentsOf: heldURL))) ?? []
        for var entry in kept where Date.now.timeIntervalSince(entry.at) < Self.returnedLasts
            && returned[entry.thread]?.contains(where: { $0.id == entry.id }) != true {
            let waited = entry.reason == nil
            if waited { entry.reason = .appQuit }
            returned[entry.thread, default: []].append(entry)
            if waited { journalReturned(entry) }
        }
        if !kept.isEmpty { saveHeld() }
    }

    /// Everything waiting and returned, private to this user.
    func saveHeld() {
        let kept = (Array(returned.values) + Array(held.values)).flatMap { $0 }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: heldURL)
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(kept).write(to: heldURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: heldURL.path)
        } catch {
            AppLog.error("Waiting messages were not saved: \(error.localizedDescription)")
        }
    }

    // MARK: Sending in turn

    private func pumpHeld(_ thread: String) {
        guard heldPumps[thread] == nil else { return }
        heldPumps[thread] = Task { @MainActor [weak self] in await self?.deliverHeld(thread) }
    }

    /// One message at a time, each only once the window is there and Codex is free.
    private func deliverHeld(_ thread: String) async {
        defer { heldPumps[thread] = nil }
        var closed = 0
        while let next = held[thread]?.first, !quitting {
            let state = await codexWindows.refresh()
            // Cancelled while it was asked.
            guard held[thread]?.first?.id == next.id else { continue }
            guard codexWindows.isWindowAlive(next.window) else { return giveBackAll(thread) }
            var free = false
            switch state?.reading(thread) {
            case .idle(let window) where window.pid == next.window: (closed, free) = (0, true)
            case .busy(let window), .shared(let window), .unreadable(let window):
                closed = window.pid == next.window ? 0 : closed + 1
            case .idle, .closed: closed += 1
            case nil: break
            }
            if closed >= Self.closedReadings { return giveBackAll(thread) }
            guard free else {
                answer(next.id, nil)
                try? await Task.sleep(for: queueWatchInterval)
                continue
            }
            if next.fromDevice {
                // As the file is now: the mode may have changed while it waited.
                let access = await CodexAccess.now(transcript: next.transcript)
                guard held[thread]?.first?.id == next.id else { continue }
                if access != .limited {
                    AppLog.info("Message from a device into Codex session \(thread) refused: no sandbox, or its mode can't be read")
                    if let entry = take(next.id, in: thread) { giveBack(entry, .noSandbox) }
                    continue
                }
            }
            guard let entry = take(next.id, in: thread) else { continue }
            await deliver(entry)
            try? await Task.sleep(for: queueWatchInterval)
        }
    }

    private func deliver(_ entry: CodexHeld) async {
        guard let executable = codexPath() else { return giveBack(entry, .failed, CodexQueue.Failure.noCodex.errorDescription) }
        let message: String?
        do {
            message = try await CodexQueue.send(SessionInbox.prefix + entry.text, thread: entry.thread, executable: executable,
                                                home: codexHome)
        } catch {
            AppLog.error("Message into open Codex session \(entry.thread) not sent: \(error)")
            return giveBack(entry, .failed, error.localizedDescription)
        }
        answer(entry.id, nil)
        withdrawn[entry.thread]?.remove(entry.text)
        AppLog.info("Message sent into open session \(entry.thread)")
        guard let message else { return }
        await settle(message, of: entry)
    }

    /// An idle Codex takes it within a moment. One still queued because Codex got busy, or because its window closed, is
    /// taken back at once; a busy one's waits here again.
    private func settle(_ message: String, of entry: CodexHeld) async {
        for _ in 0..<Self.settleLooks {
            if await queuedState(message) == .gone { return }
            try? await Task.sleep(for: settleInterval)
        }
        let state = await codexWindows.refresh()
        let waiting = await queuedState(message) == .waiting
        var busy = false
        if case .busy? = state?.reading(entry.thread) { busy = true }
        let gone = !codexWindows.isWindowAlive(entry.window) || state?.reading(entry.thread) == .closed
        let home = codexHome, thread = entry.thread
        let delete = { @Sendable in
            await Task.detached(priority: .userInitiated) { CodexDaemon.delete(message, thread: thread, home: home) }.value
        }
        if waiting, busy || gone {
            switch await delete() {
            case .deleted:
                guard !gone else { return giveBack(entry, .windowClosed) }
                held[thread, default: []].insert(entry, at: 0)
                saveHeld()
                return
            case .notThere: return
            case .failed: break
            }
        }
        Task { @MainActor [weak self] in
            await self?.watch(message, text: entry.text, thread: thread, isOpen: {
                guard let self, self.codexWindows.isWindowAlive(entry.window) else { return false }
                return await self.codexWindows.refresh()?.reading(thread) != .closed
            }, delete: delete)
        }
    }

    private func take(_ id: UUID, in thread: String) -> CodexHeld? {
        guard let index = held[thread]?.firstIndex(where: { $0.id == id }), let entry = held[thread]?.remove(at: index) else { return nil }
        if held[thread]?.isEmpty == true { held[thread] = nil }
        saveHeld()
        return entry
    }

    private func answer(_ id: UUID, _ problem: String?) {
        heldAnswers.removeValue(forKey: id)?.resume(returning: problem)
    }

    private func giveBackAll(_ thread: String) {
        for entry in held[thread] ?? [] {
            if let entry = take(entry.id, in: thread) { giveBack(entry, .windowClosed) }
        }
    }

    /// Back to whoever waits for the answer, else to the session's window.
    private func giveBack(_ entry: CodexHeld, _ reason: CodexHeld.Reason, _ detail: String? = nil) {
        var entry = entry
        entry.reason = reason
        entry.detail = detail
        if heldAnswers[entry.id] != nil { return answer(entry.id, entry.words) }
        returned[entry.thread, default: []].append(entry)
        saveHeld()
        journalReturned(entry)
    }

    /// A message AI Hub Bar could not send to a session it runs (Antigravity): shown in its window like one Codex's
    /// queue gave back, with why.
    func returnUnsent(_ text: String, to thread: String, fromDevice: Bool, reason: CodexHeld.Reason = .failed, why: String? = nil) {
        let entry = CodexHeld(thread: thread, text: text, window: 0, fromDevice: fromDevice, reason: reason, detail: why)
        returned[thread, default: []].append(entry)
        saveHeld()
        journalReturned(entry)
    }

    private func journalReturned(_ entry: CodexHeld) {
        ActionJournal.record(.other, keys: [ActionJournal.sessionKey(entry.thread)], detail: entry.words, origin: .mac)
    }
}
