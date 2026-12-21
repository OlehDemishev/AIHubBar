import Foundation
import Testing
@testable import AIHubBar

/// The files of a session for another device (SPEC-remote-sessions stage 4): paths kept inside the session's folder,
/// a folder's entries, a file in pages with its version, edits against that version, the changes and a file's diff,
/// and the hub's answers.
@MainActor
struct SessionFolderFilesTests {
    /// A project folder in the temporary directory.
    final class Project {
        let url = FileManager.default.temporaryDirectory.appending(path: "session-files-\(UUID().uuidString)").resolvingSymlinksInPath()
        var path: String { url.path }

        init() {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func write(_ relative: String, _ text: String) throws {
            let file = url.appending(path: relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        func text(_ relative: String) -> String? {
            try? String(contentsOf: url.appending(path: relative), encoding: .utf8)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Paths

    @Test func pathsStayInsideTheFolder() throws {
        #expect(Mobile.isPath("") && Mobile.isPath("README.md") && Mobile.isPath("AIHubBar/Views/Календарь.swift") && Mobile.isPath("a..b"))
        for bad in ["/etc/passwd", "a//b", "a/", "./a", "a/../b", "..", "a\\b"] { #expect(!Mobile.isPath(bad), "\(bad)") }
        #expect(SessionFolderFiles.isSecret(".env") && SessionFolderFiles.isSecret(".env.local") && SessionFolderFiles.isSecret("AuthKey.p8")
                && SessionFolderFiles.isSecret("id_ed25519.pub") && !SessionFolderFiles.isSecret("environment.swift"))

        let project = Project()
        try project.write("ok.txt", "ok")
        try project.write(".git/config", "[core]")
        try project.write(".env", "TOKEN=1")
        let outside = Project()
        try outside.write("secret.txt", "nope")
        try FileManager.default.createSymbolicLink(at: project.url.appending(path: "out"), withDestinationURL: outside.url)
        #expect(try SessionFolderFiles.resolve("ok.txt", in: project.path).lastPathComponent == "ok.txt")
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.resolve("out/secret.txt", in: project.path) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.resolve(".git/config", in: project.path) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.resolve(".env", in: project.path) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.resolve("../x", in: project.path) }
        #expect(throws: SessionFolderFiles.Refusal.notFound) { try SessionFolderFiles.resolve("a", in: project.path + "/nowhere") }
    }

    /// The Mac's disk ignores case: `.GIT/hooks` is `.git/hooks`, `.ENV` is `.env`. Folders of keys and more key files
    /// are refused like `.env`.
    @Test func gitAndSecretsWhateverTheirCase() throws {
        let project = Project()
        try project.write(".git/hooks/pre-commit", "#!/bin/sh")
        try project.write(".ssh/config", "Host x")
        try project.write(".dev.vars", "KEY=1")
        try project.write("ok.txt", "ok")
        for path in [".GIT/hooks/pre-commit", ".Git/config", ".SSH/config", ".dev.vars", ".DEV.VARS", ".aws/credentials", ".gnupg/x", ".git-credentials"] {
            #expect(throws: SessionFolderFiles.Refusal.notAllowed, "\(path)") { try SessionFolderFiles.resolve(path, in: project.path) }
        }
        let write = Mobile.FilesWrite(session: "s", path: ".GIT/hooks/pre-commit", version: nil, edits: [.init(from: 0, to: 0, text: "x")])
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.write(write, in: project.path) }
        #expect(try SessionFolderFiles.list("", in: project.path, after: nil).entries.map(\.name) == ["ok.txt"])
    }

    /// A session started in the home folder, above it or at the root shows no files: they would be all the person's.
    @Test func noFilesOfTheHomeFolderOrAbove() throws {
        let project = Project()
        let home = project.url.appending(path: "home").path
        #expect(SessionFolderFiles.isSessionFolder(home + "/Projects/app", home: home))
        #expect(!SessionFolderFiles.isSessionFolder(home, home: home) && !SessionFolderFiles.isSessionFolder(home + "/", home: home))
        #expect(!SessionFolderFiles.isSessionFolder(project.path, home: home) && !SessionFolderFiles.isSessionFolder("/", home: home))
        #expect(SessionFolderFiles.isSessionFolder(project.path + "/homework", home: home), "a name that only starts like the home's")
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.resolve("", in: NSHomeDirectory()) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try SessionFolderFiles.list("", in: "/", after: nil) }
    }

    // MARK: files.list

    @Test func aFolderListsFoldersFirstWithoutGitAndSecrets() throws {
        let project = Project()
        try project.write("b.txt", "b")
        try project.write("a.txt", "aa")
        try project.write("Sources/x.swift", "x")
        try project.write(".git/HEAD", "ref")
        try project.write(".env.local", "K=1")
        let list = try SessionFolderFiles.list("", in: project.path, after: nil)
        #expect(list.entries.map(\.name) == ["Sources", "a.txt", "b.txt"] && !list.more)
        #expect(list.entries[1].kind == .file && list.entries[1].size == 2 && list.entries[0].size == nil)
        #expect(try SessionFolderFiles.list("", in: project.path, after: "a.txt").entries.map(\.name) == ["b.txt"])
        #expect(throws: SessionFolderFiles.Refusal.notFound) { try SessionFolderFiles.list("nothing", in: project.path, after: nil) }
        #expect(throws: SessionFolderFiles.Refusal.invalid) { try SessionFolderFiles.list("a.txt", in: project.path, after: nil) }
    }

    // MARK: files.read

    @Test func aFileIsReadInPagesCutOnACharacter() throws {
        let project = Project()
        // Two-byte letters: a page of 48000 bytes would end inside one if not cut on a character.
        let text = String(repeating: "я", count: 30_001)
        try project.write("big.txt", text)
        let first = try SessionFolderFiles.read("big.txt", in: project.path, offset: 0)
        #expect(first.more && first.editable && first.size == 60_002)
        let firstText = try #require(first.text)
        let second = try SessionFolderFiles.read("big.txt", in: project.path, offset: first.offset + firstText.utf8.count)
        #expect(!second.more && second.version == first.version)
        #expect(firstText + (second.text ?? "") == text)
        #expect(throws: SessionFolderFiles.Refusal.invalid) { try SessionFolderFiles.read("big.txt", in: project.path, offset: 1) }
        #expect(throws: SessionFolderFiles.Refusal.notFound) { try SessionFolderFiles.read("none.txt", in: project.path, offset: 0) }
    }

    @Test func aBinaryFileIsShownNotEdited() throws {
        let project = Project()
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: project.url.appending(path: "shot.png"))
        let page = try SessionFolderFiles.read("shot.png", in: project.path, offset: 0)
        #expect(page.text == nil && !page.editable && page.version.count == 64)
    }

    @Test func aPageOfQuotesStillFitsAFrame() throws {
        let data = Data(String(repeating: "\"", count: 48_000).utf8)
        let page = try SessionFolderFiles.page(of: data, offset: 0)
        #expect(Mobile.JSONOut.string(page.text ?? "").bytes.count <= SessionFolderFiles.pageEncoded && page.more)
    }

    // MARK: files.write

    private func write(_ path: String, version: String?, _ edits: [(Int, Int, String)], in project: Project) throws(SessionFolderFiles.Refusal) -> String {
        try SessionFolderFiles.write(Mobile.FilesWrite(session: "s1", path: path, version: version,
                                                       edits: edits.map { .init(from: $0.0, to: $0.1, text: $0.2) }), in: project.path)
    }

    @Test func editsApplyToTheVersionTheyWereMadeFrom() throws {
        let project = Project()
        try project.write("README.md", "# Пульт\nстрока\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: project.url.appending(path: "README.md").path)
        let version = try SessionFolderFiles.read("README.md", in: project.path, offset: 0).version
        let start = "# Пульт\n".utf8.count
        let new = try write("README.md", version: version, [(2, 2, "AI "), (start, start + "строка".utf8.count, "line")], in: project)
        #expect(project.text("README.md") == "# AI Пульт\nline\n")
        #expect(new == SessionFolderFiles.version(of: Data("# AI Пульт\nline\n".utf8)))
        let mode = try FileManager.default.attributesOfItem(atPath: project.url.appending(path: "README.md").path)[.posixPermissions] as? Int
        #expect(mode == 0o640)
        // The old version again: the file changed meanwhile.
        #expect(throws: SessionFolderFiles.Refusal.changed) { try write("README.md", version: version, [(0, 0, "x")], in: project) }
    }

    @Test func badEditsAndNewFilesAreChecked() throws {
        let project = Project()
        try project.write("a.txt", "привет")
        let version = SessionFolderFiles.version(of: Data("привет".utf8))
        #expect(throws: SessionFolderFiles.Refusal.invalid) { try write("a.txt", version: version, [(1, 1, "x")], in: project) }
        #expect(throws: SessionFolderFiles.Refusal.invalid) { try write("a.txt", version: version, [(4, 6, "x"), (2, 4, "y")], in: project) }
        #expect(throws: SessionFolderFiles.Refusal.invalid) { try write("a.txt", version: version, [(0, 100, "x")], in: project) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) {
            try write("a.txt", version: version, [(0, 0, String(repeating: "x", count: SessionFolderFiles.editLimit))], in: project)
        }
        #expect(throws: SessionFolderFiles.Refusal.changed) { try write("a.txt", version: nil, [(0, 0, "x")], in: project) }
        #expect(throws: SessionFolderFiles.Refusal.notFound) { try write("no/b.txt", version: nil, [(0, 0, "x")], in: project) }
        #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try write(".env", version: nil, [(0, 0, "K=1")], in: project) }
        _ = try write("notes.md", version: nil, [(0, 0, "Заметки\n")], in: project)
        #expect(project.text("notes.md") == "Заметки\n")
    }

    // MARK: session.diff

    @Test func gitsZeroSeparatedListsBecomeChanges() {
        let names = "M\0Sources/a.swift\0R087\0old.txt\0new.txt\0D\0gone.txt\0A\0shot.png\0"
        let numstat = "3\t1\tSources/a.swift\0" + "1\t1\t\0old.txt\0new.txt\0" + "0\t4\tgone.txt\0" + "-\t-\tshot.png\0"
        let changes = SessionFolderFiles.changes(nameStatus: names, numstat: numstat)
        #expect(changes == [
            .init(path: "Sources/a.swift", status: .modified, from: nil, added: 3, removed: 1),
            .init(path: "new.txt", status: .renamed, from: "old.txt", added: 1, removed: 1),
            .init(path: "gone.txt", status: .deleted, from: nil, added: 0, removed: 4),
            .init(path: "shot.png", status: .added, from: nil, added: nil, removed: nil),
        ])
        #expect(changes[3].binary)
    }

    private func git(_ arguments: [String], in project: Project) async throws {
        _ = try await GitService.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments, in: project.path)
    }

    @Test func aSessionsChangesAndAFilesDiffComeFromGit() async throws {
        let project = Project()
        try project.write("a.txt", "one\ntwo\n")
        try await git(["init", "-q"], in: project)
        try await git(["add", "."], in: project)
        try await git(["commit", "-qm", "start"], in: project)
        try project.write("a.txt", "one\nтри\n")
        try project.write("new.md", "a\nb\n")
        try project.write(".env", "K=1")
        let changes = try #require(await SessionFolderFiles.changes(in: project.path, since: nil))
        #expect(changes.map(\.path).sorted() == ["a.txt", "new.md"])
        #expect(changes.first { $0.path == "new.md" } == .init(path: "new.md", status: .added, from: nil, added: 2, removed: 0))
        let diff = try await SessionFolderFiles.diff("a.txt", in: project.path, since: nil)
        #expect(diff.text.hasPrefix("@@ ") && diff.text.contains("-two\n+три\n") && !diff.cut)
        let added = try await SessionFolderFiles.diff("new.md", in: project.path, since: nil)
        #expect(added.text == "@@ -0,0 +1,2 @@\n+a\n+b\n")
        await #expect(throws: SessionFolderFiles.Refusal.notAllowed) { try await SessionFolderFiles.diff(".env", in: project.path, since: nil) }
    }

    // MARK: The hub

    private func addSession(_ id: String, folder: String, state: String, to mac: MobileJournalTests.Mac) async throws {
        let row: [String: Any] = [
            "session_id": id, "cwd": folder, "project": "Ambo", "state": state, "updated_at": Date().ISO8601Format(),
            "prompt_at": Date().ISO8601Format(),
        ]
        let sessions = mac.folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: row).write(to: sessions.appending(path: "\(id).json"))
        mac.sessions.reload()
        for _ in 0..<200 where !mac.sessions.items.contains(where: { $0.id == id }) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func answer(_ command: Mobile.HubCommand, on mac: MobileJournalTests.Mac) async -> (Mobile.MessageType, [String: Mobile.JSON])? {
        let message = Mobile.Message(t: .reply, id: "m1", re: nil, at: 0, b: [:])
        guard let (type, body) = await mac.state.answer(command, to: message, from: MobileJournalTests.Mac.phone) else { return nil }
        guard case .object(let fields) = try? Mobile.parseJSON(body.bytes) else { return nil }
        return (type, fields)
    }

    @Test func thePhoneReadsAndWritesASessionsFiles() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let project = Project()
        try project.write("README.md", "привет\n")
        try await addSession("s1", folder: project.path, state: "ended", to: mac)

        let list = try #require(await answer(.filesList(session: "s1", path: "", after: nil), on: mac))
        #expect(list.0 == .filesList && list.1["entries"]?.array?.count == 1)
        let read = try #require(await answer(.filesRead(session: "s1", path: "README.md", offset: 0), on: mac))
        #expect(read.0 == .filesRead && read.1["text"]?.string == "привет\n" && read.1["editable"]?.bool == true)
        let version = try #require(read.1["version"]?.string)

        let edit = Mobile.FilesWrite(session: "s1", path: "README.md", version: version, edits: [.init(from: 0, to: 0, text: "# ")])
        let written = try #require(await answer(.filesWrite(edit), on: mac))
        #expect(written.0 == .filesWrite && written.1["version"]?.string == SessionFolderFiles.version(of: Data("# привет\n".utf8)))
        #expect(project.text("README.md") == "# привет\n")
        #expect(mac.lines == ["Mobile: file README.md written in session s1 (Ambo) from «iPhone Олега»"])
        // «Журнал» on this computer has it too: who, which session, which file — not the text.
        #expect(mac.noted.count == 1 && mac.noted[0].session == "s1" && mac.noted[0].from == "iPhone Олега")
        #expect(mac.noted[0].words.contains("README.md") && !mac.noted[0].words.contains("привет"))

        let again = try #require(await answer(.filesWrite(edit), on: mac))
        #expect(again.0 == .reply && again.1["error"]?.object?["code"]?.string == "changed")
        let secret = try #require(await answer(.filesRead(session: "s1", path: ".env", offset: 0), on: mac))
        #expect(secret.1["error"]?.object?["code"]?.string == "not_allowed")
        let unknown = try #require(await answer(.filesList(session: "nobody", path: "", after: nil), on: mac))
        #expect(unknown.1["error"]?.object?["code"]?.string == "not_found")
    }

    @Test func aFileIsNotWrittenWhileTheAgentAnswers() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let project = Project()
        try project.write("a.txt", "a")
        try await addSession("s2", folder: project.path, state: "running", to: mac)
        let edit = Mobile.FilesWrite(session: "s2", path: "a.txt", version: SessionFolderFiles.version(of: Data("a".utf8)),
                                     edits: [.init(from: 1, to: 1, text: "b")])
        let answer = try #require(await answer(.filesWrite(edit), on: mac))
        #expect(answer.0 == .reply && answer.1["error"]?.object?["code"]?.string == "busy")
        #expect(project.text("a.txt") == "a" && mac.lines.isEmpty)
    }
}
