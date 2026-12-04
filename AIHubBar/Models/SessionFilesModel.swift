import Foundation

/// Where a session's files are read (SPEC-remote-sessions stage 4): this Mac's folder, or the linked computer it runs on.
enum FilesSource: Equatable, Sendable {
    case local(folder: String, started: Date?)
    case linked(pairing: String)

    /// This Mac's session with a folder, or a linked computer's; nil for a session seen over SSH.
    @MainActor static func of(_ session: Session, links: MobileLinks) -> FilesSource? {
        guard let machine = session.machine else {
            return session.cwd.isEmpty ? nil : .local(folder: session.cwd, started: session.startedAt)
        }
        return links.pairing(forMachine: machine.id).map { .linked(pairing: $0) }
    }
}

/// Why a file wasn't shown or written: the hub's refusal, or no answer from that computer.
enum FilesError: Error, Equatable {
    case refused(SessionFolderFiles.Refusal)
    case noAnswer

    var text: String {
        switch self {
        case .noAnswer: String(localized: "Тот компьютер не ответил.")
        case .refused(let refusal):
            switch refusal {
            case .notFound: String(localized: "Не найдено: файл или сессия уже исчезли.")
            case .notAllowed: String(localized: "Этот файл отсюда не открыть: он вне проекта, в .git или похож на секрет.")
            case .invalid: String(localized: "Правка не подошла к файлу: откройте его заново.")
            case .changed: String(localized: "Файл изменился на том компьютере.")
            case .busy: String(localized: "Агент сейчас отвечает: файл можно изменить, когда он закончит.")
            case .unknown: String(localized: "На том компьютере AI Hub Bar старше: обновите его, чтобы смотреть файлы.")
            case .failed: String(localized: "На том компьютере не получилось.")
            }
        }
    }
}

/// The four requests of stage 4 for one session, against this Mac's folder or through the link.
@MainActor
struct SessionFilesClient {
    let session: String
    let source: FilesSource
    /// Needed only for a linked session.
    var links: MobileLinks?

    /// A file as read whole: its text (nil when it isn't text), the version it was read at, whether it may be edited.
    struct File: Equatable, Sendable {
        let path: String
        let text: String?
        let version: String
        let size: Int
        let editable: Bool
    }

    private func ask(_ type: Mobile.MessageType, _ body: [(String, Mobile.JSONOut)], pairing: String) async throws(FilesError) -> Mobile.Message {
        guard let links, let answer = await links.files(type, body: [("session", .string(session))] + body, on: pairing) else { throw .noAnswer }
        if let refusal = Mobile.refusal(answer) { throw .refused(refusal) }
        return answer
    }

    private static func local<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws(FilesError) -> T {
        do {
            return try await Task.detached(priority: .userInitiated, operation: work).value
        } catch let refusal as SessionFolderFiles.Refusal {
            throw .refused(refusal)
        } catch {
            throw .refused(.failed)
        }
    }

    func changes() async throws(FilesError) -> (changes: [SessionFolderFiles.Change], more: Bool) {
        switch source {
        case let .local(folder, started):
            return try await Self.local {
                let all = await SessionFolderFiles.changes(in: folder, since: started) ?? []
                return (Array(all.prefix(SessionFolderFiles.diffFiles)), all.count > SessionFolderFiles.diffFiles)
            }
        case .linked(let pairing):
            guard let changes = Mobile.changes(try await ask(.sessionDiff, [], pairing: pairing)) else { throw .refused(.failed) }
            return changes
        }
    }

    func diff(_ path: String) async throws(FilesError) -> (text: String, cut: Bool) {
        switch source {
        case let .local(folder, started):
            return try await Self.local { try await SessionFolderFiles.diff(path, in: folder, since: started) }
        case .linked(let pairing):
            guard let diff = Mobile.diff(try await ask(.sessionDiff, [("path", .string(path))], pairing: pairing)) else { throw .refused(.failed) }
            return diff
        }
    }

    /// A folder's entries, every page of them.
    func list(_ path: String) async throws(FilesError) -> [SessionFolderFiles.Entry] {
        var all: [SessionFolderFiles.Entry] = []
        var after: String?
        repeat {
            let page: (entries: [SessionFolderFiles.Entry], more: Bool)
            switch source {
            case .local(let folder, _):
                let from = after
                page = try await Self.local { try SessionFolderFiles.list(path, in: folder, after: from) }
            case .linked(let pairing):
                var body: [(String, Mobile.JSONOut)] = [("path", .string(path))]
                if let after { body.append(("after", .string(after))) }
                guard let answer = Mobile.entries(try await ask(.filesList, body, pairing: pairing)) else { throw .refused(.failed) }
                page = answer
            }
            all += page.entries
            after = page.more ? page.entries.last?.name : nil
        } while after != nil && all.count < 20_000
        return all
    }

    /// The whole file, page by page; read again from the start when it changes on the way.
    func read(_ path: String) async throws(FilesError) -> File {
        for _ in 0..<3 {
            var text = ""
            var offset = 0
            var first: SessionFolderFiles.Page?
            while true {
                let page: SessionFolderFiles.Page
                switch source {
                case .local(let folder, _):
                    let from = offset
                    page = try await Self.local { try SessionFolderFiles.read(path, in: folder, offset: from) }
                case .linked(let pairing):
                    guard let answer = Mobile.page(try await ask(.filesRead, [("path", .string(path)), ("offset", .integer(Int64(offset)))],
                                                                 pairing: pairing)) else { throw .refused(.failed) }
                    page = answer
                }
                if let first, first.version != page.version { break }
                first = first ?? page
                guard let part = page.text else {
                    return File(path: path, text: nil, version: page.version, size: page.size, editable: false)
                }
                text += part
                offset += part.utf8.count
                guard page.more, !part.isEmpty else {
                    return File(path: path, text: text, version: page.version, size: page.size, editable: page.editable)
                }
            }
        }
        throw .refused(.changed)
    }

    /// Writes `text` over the version read; through a link a large change goes in several writes, each against the
    /// version the last one made (a frame holds 64 KB).
    func write(_ path: String, from version: String?, old: String, new: String) async throws(FilesError) -> String {
        let change = Self.edit(from: old, to: new)
        switch source {
        case .local(let folder, _):
            let request = Mobile.FilesWrite(session: session, path: path, version: version,
                                            edits: [.init(from: change.from, to: change.to, text: change.text)])
            return try await Self.local { try SessionFolderFiles.write(request, in: folder) }
        case .linked(let pairing):
            let parts = Self.chunks(change.text, bytes: 40_000)
            var current = version
            var at = change.from
            for (index, part) in parts.enumerated() {
                let edit: Mobile.JSONOut = .object([
                    ("from", .integer(Int64(at))), ("to", .integer(Int64(index == 0 ? change.to : at))), ("text", .string(part)),
                ])
                let answer = try await ask(.filesWrite, [("path", .string(path)), ("version", current.map { .string($0) } ?? .null),
                                                         ("edits", .array([edit]))], pairing: pairing)
                guard let written = Mobile.written(answer) else { throw .refused(.failed) }
                current = written
                at += part.utf8.count
            }
            guard let current else { throw .refused(.failed) }
            return current
        }
    }

    /// The one range of bytes that differs between two texts, cut on characters: what `files.write` replaces.
    nonisolated static func edit(from old: String, to new: String) -> (from: Int, to: Int, text: String) {
        let a = Array(old.unicodeScalars), b = Array(new.unicodeScalars)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        func bytes(_ scalars: ArraySlice<Unicode.Scalar>) -> Int { scalars.reduce(0) { $0 + String($1).utf8.count } }
        let from = bytes(a[..<prefix])
        let to = from + bytes(a[prefix..<(a.count - suffix)])
        var text = String.UnicodeScalarView()
        text.append(contentsOf: b[prefix..<(b.count - suffix)])
        return (from, to, String(text))
    }

    /// A text in parts of at most `bytes` UTF-8 bytes, cut on characters; one empty part for an empty text.
    nonisolated static func chunks(_ text: String, bytes: Int) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        var size = 0
        for scalar in text.unicodeScalars {
            let length = String(scalar).utf8.count
            if size + length > bytes, !current.isEmpty {
                parts.append(String(current))
                current = String.UnicodeScalarView()
                size = 0
            }
            current.append(scalar)
            size += length
        }
        parts.append(String(current))
        return parts
    }
}

/// What the files pane shows: a session's changes or its folders, the chosen file's diff or text, and the editor.
@MainActor
@Observable
final class SessionFilesModel {
    enum Tab: Hashable { case changes, all }

    var tab: Tab = .changes
    private(set) var changes: [SessionFolderFiles.Change]?
    private(set) var changesMore = false
    private(set) var folder = ""
    private(set) var entries: [SessionFolderFiles.Entry]?
    /// The chosen file's path.
    private(set) var selection: String?
    private(set) var diff: (text: String, cut: Bool)?
    private(set) var file: SessionFilesClient.File?
    /// The person's text while editing.
    var draft = ""
    private(set) var editing = false
    /// The file as it is there now, when a write found it changed.
    private(set) var theirs: SessionFilesClient.File?
    private(set) var problem: String?
    private(set) var loading = false
    private(set) var saving = false
    /// Shown after a write went in.
    private(set) var saved = false

    @ObservationIgnored private var client: SessionFilesClient?

    func start(_ client: SessionFilesClient) async {
        self.client = client
        await loadChanges()
        await open(folder: "")
    }

    func loadChanges() async {
        guard let client else { return }
        do {
            let answer = try await client.changes()
            changes = answer.changes
            changesMore = answer.more
        } catch {
            changes = []
            problem = error.text
        }
    }

    func open(folder path: String) async {
        guard let client else { return }
        loading = true
        defer { loading = false }
        do {
            entries = try await client.list(path)
            folder = path
            problem = nil
        } catch {
            problem = error.text
        }
    }

    /// One of the changed files: its diff first.
    func showChange(_ change: SessionFolderFiles.Change) async {
        guard let client, leaveEditing() else { return }
        selection = change.path
        file = nil
        diff = nil
        loading = true
        defer { loading = false }
        do {
            diff = try await client.diff(change.path)
            problem = nil
        } catch {
            problem = error.text
        }
    }

    /// A file whole, to read or edit.
    func openFile(_ path: String) async {
        guard let client, leaveEditing() else { return }
        selection = path
        diff = nil
        file = nil
        theirs = nil
        saved = false
        loading = true
        defer { loading = false }
        do {
            file = try await client.read(path)
            problem = nil
        } catch {
            problem = error.text
        }
    }

    /// Unsaved text is kept: another file opens only once the editor is closed.
    private func leaveEditing() -> Bool {
        guard editing else { return true }
        if let file, draft == file.text { editing = false; return true }
        problem = String(localized: "Сначала сохраните или отмените правку.")
        return false
    }

    func edit() {
        guard let text = file?.text, file?.editable == true else { return }
        draft = text
        editing = true
        saved = false
        theirs = nil
    }

    func cancel() {
        editing = false
        theirs = nil
        problem = nil
    }

    /// Writes the draft over the version it was made from; a file changed there meanwhile is read again and shown
    /// next to the draft (`theirs`).
    func save() async {
        guard let client, let file, let old = file.text, !saving else { return }
        guard draft != old else { editing = false; return }
        saving = true
        defer { saving = false }
        do {
            let version = try await client.write(file.path, from: file.version, old: old, new: draft)
            self.file = SessionFilesClient.File(path: file.path, text: draft, version: version, size: draft.utf8.count, editable: true)
            editing = false
            theirs = nil
            saved = true
            problem = nil
            if changes?.contains(where: { $0.path == file.path }) != true { await loadChanges() }
        } catch .refused(.changed) {
            theirs = try? await client.read(file.path)
            problem = FilesError.refused(.changed).text
        } catch {
            problem = error.text
        }
    }

    /// Their version replaces the draft.
    func takeTheirs() {
        guard let theirs else { return }
        file = theirs
        draft = theirs.text ?? ""
        self.theirs = nil
        problem = nil
    }

    /// The draft goes over their version.
    func keepMine() async {
        guard let theirs else { return }
        file = theirs
        self.theirs = nil
        problem = nil
        await save()
    }
}
