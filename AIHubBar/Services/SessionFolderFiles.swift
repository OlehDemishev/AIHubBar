import CryptoKit
import Foundation

/// The files of a session's folder for another device (SPEC-remote-sessions stage 4, protocol README «Files of a
/// session»): its entries, a file a page at a time with its version, edits against that version, what the session
/// changed and a file's diff. Every path is relative to the session's own folder and resolved here: nothing outside
/// it, nothing through a link out of it, nothing in `.git/`, no secret names.
enum SessionFolderFiles {
    /// Why the hub refuses, as the wire's `reply.error.code`.
    enum Refusal: String, Error, Equatable {
        case notFound = "not_found"
        case notAllowed = "not_allowed"
        case invalid
        case changed
        case busy
        case failed
        /// A hub too old to know the message.
        case unknown
    }

    /// Text files up to this many bytes are edited; larger ones and other files are shown, not edited.
    static let editLimit = 1_048_576
    /// The most bytes of a file in one `files.read` page.
    static let pageBytes = Mobile.filePageText
    /// A page's text once encoded stays under this, so the frame passes a link's 64 KB.
    static let pageEncoded = 56_000
    static let listPage = 1000
    /// Files past this are shown as binary: not decoded as text.
    static let textLimit = 20 * 1_048_576
    static let diffFiles = 500

    // MARK: Paths

    /// Names never listed, read or written: keys, the files that usually hold them and the folders of keys. Compared
    /// without case, as the Mac's disk finds them.
    static func isSecret(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == ".env" || lower.hasPrefix(".env.") { return true }
        if [".netrc", ".npmrc", ".pypirc", ".dev.vars", ".git-credentials", ".ssh", ".gnupg", ".aws"].contains(lower) { return true }
        if ["id_rsa", "id_ecdsa", "id_ed25519"].contains(where: { lower.hasPrefix($0) }) { return true }
        return ["pem", "key", "p8", "p12", "pfx", "keystore", "jks", "mobileprovision"].contains((lower as NSString).pathExtension)
    }

    /// `.git` in any case: on the Mac's disk `.GIT/hooks` is `.git/hooks`.
    static func isGit(_ name: String) -> Bool { name.lowercased() == ".git" }

    static func isRefused(_ relative: String) -> Bool {
        relative.split(separator: "/").contains { isGit(String($0)) || isSecret(String($0)) }
    }

    /// A folder whose files a session may show: not the disk's root, not the home folder or a folder above it — a
    /// session started there would open every file of the person's to another device.
    static func isSessionFolder(_ folder: String, home: String = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()) -> Bool {
        let real = { (path: String) in URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
        let root = real(folder)
        let home = real(home)
        return root != "/" && root != home && !home.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// The real place of `path` inside `folder`: its links followed, and refused when that lands outside the folder,
    /// in `.git/` or on a secret name. A path that doesn't exist yet is resolved through its folder.
    static func resolve(_ path: String, in folder: String) throws(Refusal) -> URL {
        guard Mobile.isPath(path), !isRefused(path) else { throw .notAllowed }
        guard isSessionFolder(folder) else { throw .notAllowed }
        let root = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else { throw .notFound }
        guard !path.isEmpty else { return root }
        let target = root.appending(path: path)
        let real: URL
        if FileManager.default.fileExists(atPath: target.path) {
            real = target.resolvingSymlinksInPath()
        } else {
            real = target.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: target.lastPathComponent)
        }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard real.path.hasPrefix(rootPath) else { throw .notAllowed }
        guard !isRefused(String(real.path.dropFirst(rootPath.count))) else { throw .notAllowed }
        return real
    }

    // MARK: files.list

    struct Entry: Equatable, Sendable {
        enum Kind: String, Sendable { case file, dir, link }
        let name: String
        let kind: Kind
        let size: Int64?
        let modified: Date?
    }

    /// A folder's entries, folders first, then by name; `.git` and secret names left out.
    static func list(_ path: String, in folder: String, after: String?) throws(Refusal) -> (entries: [Entry], more: Bool) {
        let url = try resolve(path, in: folder)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw .notFound }
        guard isFolder.boolValue else { throw .invalid }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)
        } catch {
            throw .failed
        }
        let entries = items.compactMap { item -> Entry? in
            let name = item.lastPathComponent
            guard !isGit(name), !isSecret(name), (1...255).contains(name.unicodeScalars.count),
                  let values = try? item.resourceValues(forKeys: Set(keys)) else { return nil }
            let kind: Entry.Kind = values.isSymbolicLink == true ? .link : values.isDirectory == true ? .dir : .file
            return Entry(name: name, kind: kind, size: kind == .file ? values.fileSize.map(Int64.init) : nil, modified: values.contentModificationDate)
        }
        .sorted { ($0.kind == .dir ? 0 : 1, $0.name) < ($1.kind == .dir ? 0 : 1, $1.name) }
        let rest: [Entry]
        if let after, let index = entries.firstIndex(where: { $0.name == after }) {
            rest = Array(entries[(index + 1)...])
        } else {
            rest = entries
        }
        return (Array(rest.prefix(listPage)), rest.count > listPage)
    }

    // MARK: files.read

    struct Page: Equatable, Sendable {
        let size: Int
        let version: String
        let offset: Int
        let text: String?
        let more: Bool
        let editable: Bool
    }

    static func version(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// UTF-8 text with no NUL byte; anything else is shown as binary.
    static func isText(_ data: Data) -> Bool {
        data.count <= textLimit && !data.contains(0) && String(data: data, encoding: .utf8) != nil
    }

    /// Whether `index` starts a character (or is the end).
    static func isBoundary(_ data: Data, _ index: Int) -> Bool {
        index == data.count || (index >= 0 && index < data.count && data[data.startIndex + index] & 0xC0 != 0x80)
    }

    static func read(_ path: String, in folder: String, offset: Int) throws(Refusal) -> Page {
        let url = try resolve(path, in: folder)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw .notFound }
        guard !isFolder.boolValue else { throw .invalid }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw .failed
        }
        return try page(of: data, offset: offset)
    }

    /// One page from byte `offset`: at most `pageBytes`, cut on a character, smaller when its encoded text would be
    /// too long for a frame (escapes).
    static func page(of data: Data, offset: Int) throws(Refusal) -> Page {
        let version = version(of: data)
        guard isText(data) else {
            guard offset == 0 else { throw .invalid }
            return Page(size: data.count, version: version, offset: 0, text: nil, more: false, editable: false)
        }
        guard offset <= data.count, isBoundary(data, offset) else { throw .invalid }
        var length = min(pageBytes, data.count - offset)
        while true {
            var end = offset + length
            while end > offset, !isBoundary(data, end) { end -= 1 }
            let text = String(decoding: data[(data.startIndex + offset)..<(data.startIndex + end)], as: UTF8.self)
            if Mobile.JSONOut.string(text).bytes.count <= pageEncoded || end - offset <= 4 {
                return Page(size: data.count, version: version, offset: offset, text: text, more: end < data.count,
                            editable: data.count <= editLimit)
            }
            length = (end - offset) / 2
        }
    }

    // MARK: files.write

    /// Applies the edits to the version they were made from and writes the file whole (aside, then over it), keeping
    /// its mode. Returns the new version.
    static func write(_ request: Mobile.FilesWrite, in folder: String) throws(Refusal) -> String {
        guard !request.edits.isEmpty else { throw .invalid }
        let url = try resolve(request.path, in: folder)
        let manager = FileManager.default
        var isFolder: ObjCBool = false
        let exists = manager.fileExists(atPath: url.path, isDirectory: &isFolder)
        if isFolder.boolValue { throw .invalid }
        let old: Data
        if let version = request.version {
            guard exists else { throw .changed }
            do {
                old = try Data(contentsOf: url)
            } catch {
                throw .failed
            }
            guard Self.version(of: old) == version else { throw .changed }
            guard isText(old), old.count <= editLimit else { throw .notAllowed }
        } else {
            guard !exists else { throw .changed }
            var parentIsFolder: ObjCBool = false
            guard manager.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &parentIsFolder),
                  parentIsFolder.boolValue else { throw .notFound }
            old = Data()
        }
        let new = try applied(request.edits, to: old)
        guard new.count <= editLimit else { throw .notAllowed }
        let mode = (try? manager.attributesOfItem(atPath: url.path))?[.posixPermissions]
        do {
            try new.write(to: url, options: .atomic)
            if let mode { try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        } catch {
            throw .failed
        }
        return version(of: new)
    }

    /// The bytes with each range replaced: ascending, not overlapping, inside the data and on character boundaries.
    static func applied(_ edits: [Mobile.FilesWrite.Edit], to data: Data) throws(Refusal) -> Data {
        var result = Data()
        var end = 0
        for edit in edits {
            guard edit.from >= end, edit.to >= edit.from, edit.to <= data.count,
                  isBoundary(data, edit.from), isBoundary(data, edit.to) else { throw .invalid }
            result.append(data[(data.startIndex + end)..<(data.startIndex + edit.from)])
            result.append(Data(edit.text.utf8))
            end = edit.to
        }
        result.append(data[(data.startIndex + end)...])
        return result
    }

    // MARK: session.diff

    struct Change: Equatable, Sendable {
        enum Status: String, Sendable { case added, modified, deleted, renamed }
        let path: String
        let status: Status
        let from: String?
        let added: Int?
        let removed: Int?
        var binary: Bool { added == nil }
    }

    /// `git diff -z --name-status -M` and `git diff -z --numstat -M` from the same base, joined by path.
    static func changes(nameStatus: String, numstat: String) -> [Change] {
        var counts: [String: (Int?, Int?)] = [:]
        var fields = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let head = fields.popFirst(), !head.isEmpty {
            let parts = head.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { break }
            let path: String
            if parts[2].isEmpty {
                // A rename: the old and the new path follow.
                _ = fields.popFirst()
                path = fields.popFirst() ?? ""
            } else {
                path = parts[2]
            }
            counts[path] = (Int(parts[0]), Int(parts[1]))
        }
        var result: [Change] = []
        var items = nameStatus.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let letter = items.popFirst(), !letter.isEmpty {
            let status: Change.Status
            var from: String?
            switch letter.first {
            case "A": status = .added
            case "D": status = .deleted
            case "R", "C":
                status = letter.first == "R" ? .renamed : .added
                from = items.popFirst()
            default: status = .modified
            }
            guard let path = items.popFirst(), !path.isEmpty else { break }
            if letter.first == "C" { from = nil }
            let count = counts[path]
            result.append(Change(path: path, status: status, from: from, added: count?.0, removed: count?.1))
        }
        return result
    }

    /// What the session changed since it started, committed or not, new files included; nil outside a git work tree.
    static func changes(in folder: String, since start: Date?) async -> [Change]? {
        guard (try? await GitService.run(["rev-parse", "--is-inside-work-tree"], in: folder, timeout: .seconds(10))) != nil else { return nil }
        let base = await SessionChangesStore.base(folder: folder, since: start)
        guard let names = try? await GitService.run(["diff", "-z", "--name-status", "-M", base], in: folder, timeout: .seconds(20)),
              let numstat = try? await GitService.run(["diff", "-z", "--numstat", "-M", base], in: folder, timeout: .seconds(20)) else { return nil }
        var result = changes(nameStatus: names, numstat: numstat)
        let untracked = (try? await GitService.run(["ls-files", "-z", "--others", "--exclude-standard"], in: folder, timeout: .seconds(20))) ?? ""
        for path in untracked.split(separator: "\0").map(String.init) where !result.contains(where: { $0.path == path }) {
            let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appending(path: path))
            let lines = data.flatMap { isText($0) && $0.count <= editLimit ? String(decoding: $0, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).count - ($0.last == 0x0A ? 1 : 0) : nil }
            result.append(Change(path: path, status: .added, from: nil, added: lines, removed: lines.map { _ in 0 }))
        }
        return result.filter { !isRefused($0.path) && Mobile.isPath($0.path) }
    }

    /// One file's unified diff from the `@@` lines on, cut to a page.
    static func diff(_ path: String, in folder: String, since start: Date?) async throws(Refusal) -> (text: String, cut: Bool) {
        let url = try resolve(path, in: folder)
        guard let changes = await changes(in: folder, since: start), let change = changes.first(where: { $0.path == path }) else { throw .notFound }
        let base = await SessionChangesStore.base(folder: folder, since: start)
        let raw: String
        if change.status == .added, change.from == nil,
           (try? await GitService.run(["ls-files", "--error-unmatch", "--", path], in: folder, timeout: .seconds(10))) == nil {
            // A new file git doesn't track yet: every line added.
            guard let data = try? Data(contentsOf: url), isText(data) else { return ("", false) }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            let body = (data.last == 0x0A ? lines.dropLast() : lines[...])
            raw = "@@ -0,0 +1,\(body.count) @@\n" + body.map { "+\($0)\n" }.joined()
        } else {
            var arguments = ["diff", "-M", base, "--"]
            if let from = change.from { arguments.append(from) }
            arguments.append(path)
            guard let text = try? await GitService.run(arguments, in: folder, timeout: .seconds(20)) else { throw .failed }
            raw = text.range(of: "\n@@").map { String(text[text.index(after: $0.lowerBound)...]) } ?? (text.hasPrefix("@@") ? text : "")
        }
        return cut(raw)
    }

    /// At most `filePageText` code points and a frame's worth once encoded.
    static func cut(_ text: String) -> (text: String, cut: Bool) {
        var scalars = text.unicodeScalars.count
        guard scalars > Mobile.filePageText || Mobile.JSONOut.string(text).bytes.count > pageEncoded else { return (text, false) }
        var result = String(text.unicodeScalars.prefix(Mobile.filePageText))
        scalars = result.unicodeScalars.count
        while Mobile.JSONOut.string(result).bytes.count > pageEncoded, scalars > 0 {
            scalars /= 2
            result = String(result.unicodeScalars.prefix(scalars))
        }
        return (result, true)
    }
}
