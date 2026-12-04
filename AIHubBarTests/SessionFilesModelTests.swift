import Foundation
import Testing
@testable import AIHubBar

/// The Mac's screen for a session's files: the one edit a draft makes, a large edit cut for a link, and the model
/// reading, saving and meeting a file changed meanwhile, on a session of this Mac.
@MainActor
struct SessionFilesModelTests {
    typealias Project = SessionFolderFilesTests.Project

    // MARK: The edit

    @Test func anEditIsTheBytesThatDiffer() {
        #expect(SessionFilesClient.edit(from: "abc", to: "abc") == (3, 3, ""))
        #expect(SessionFilesClient.edit(from: "hello world", to: "hello there world") == (6, 6, "there "))
        #expect(SessionFilesClient.edit(from: "one two three", to: "one three") == (5, 9, ""))
        #expect(SessionFilesClient.edit(from: "", to: "new") == (0, 0, "new"))
        #expect(SessionFilesClient.edit(from: "old", to: "") == (0, 3, ""))
        // Cyrillic is two bytes a letter: offsets count bytes, the text keeps whole letters.
        #expect(SessionFilesClient.edit(from: "Привет, мир", to: "Привет, весь мир") == (14, 14, "весь "))
        // A repeated letter at the join is not counted twice.
        #expect(SessionFilesClient.edit(from: "aaa", to: "aaaa") == (3, 3, "a"))
        #expect(SessionFilesClient.edit(from: "line\r\nnext", to: "line\nnext") == (4, 5, ""))
    }

    @Test func anEditAppliedGivesTheNewText() throws {
        let pairs = [("let x = 1\nlet y = 2\n", "let x = 10\nlet y = 2\n"), ("Ёлка 🎄", "Ёлки 🎄🎄"), ("a", "b"), ("", "")]
        for (old, new) in pairs {
            let edit = SessionFilesClient.edit(from: old, to: new)
            var bytes = Array(old.utf8)
            bytes.replaceSubrange(edit.from..<edit.to, with: Array(edit.text.utf8))
            #expect(String(decoding: bytes, as: UTF8.self) == new)
        }
    }

    @Test func chunksKeepCharactersWhole() {
        #expect(SessionFilesClient.chunks("", bytes: 4) == [""])
        #expect(SessionFilesClient.chunks("abcdefghij", bytes: 4) == ["abcd", "efgh", "ij"])
        let parts = SessionFilesClient.chunks("ЖЖЖЖЖ", bytes: 5)
        #expect(parts == ["ЖЖ", "ЖЖ", "Ж"])
        #expect(parts.allSatisfy { $0.utf8.count <= 5 } && parts.joined() == "ЖЖЖЖЖ")
        let big = String(repeating: "файл ", count: 20_000)
        let pieces = SessionFilesClient.chunks(big, bytes: 40_000)
        #expect(pieces.count == 5 && pieces.allSatisfy { $0.utf8.count <= 40_000 } && pieces.joined() == big)
    }

    // MARK: The model

    @Test func aFileIsReadEditedAndSaved() async throws {
        let project = Project()
        try project.write("Sources/main.swift", "print(\"hi\")\n")
        let model = SessionFilesModel()
        await model.start(SessionFilesClient(session: "s1", source: .local(folder: project.path, started: nil)))
        #expect(model.entries?.map(\.name) == ["Sources"])

        await model.open(folder: "Sources")
        #expect(model.folder == "Sources" && model.entries?.map(\.name) == ["main.swift"])

        await model.openFile("Sources/main.swift")
        let file = try #require(model.file)
        #expect(file.text == "print(\"hi\")\n" && file.editable)

        model.edit()
        #expect(model.editing && model.draft == file.text)
        model.draft = "print(\"привет\")\n"
        await model.save()
        #expect(!model.editing && model.saved && model.problem == nil)
        #expect(project.text("Sources/main.swift") == "print(\"привет\")\n")
        #expect(model.file?.version != file.version)
    }

    @Test func aFileChangedMeanwhileShowsBothVersions() async throws {
        let project = Project()
        try project.write("notes.md", "first\n")
        let model = SessionFilesModel()
        await model.start(SessionFilesClient(session: "s1", source: .local(folder: project.path, started: nil)))
        await model.openFile("notes.md")
        model.edit()
        model.draft = "first\nmine\n"

        // The agent writes the file meanwhile.
        try project.write("notes.md", "first\ntheirs\n")
        await model.save()
        #expect(model.editing && model.problem == FilesError.refused(.changed).text)
        #expect(model.theirs?.text == "first\ntheirs\n")
        #expect(project.text("notes.md") == "first\ntheirs\n")

        // Another file doesn't open over the unsaved draft.
        await model.openFile("notes.md")
        #expect(model.editing && model.draft == "first\nmine\n")

        await model.keepMine()
        #expect(!model.editing && model.saved && model.theirs == nil)
        #expect(project.text("notes.md") == "first\nmine\n")
    }

    @Test func theirVersionCanReplaceTheDraft() async throws {
        let project = Project()
        try project.write("a.txt", "one\n")
        let model = SessionFilesModel()
        await model.start(SessionFilesClient(session: "s1", source: .local(folder: project.path, started: nil)))
        await model.openFile("a.txt")
        model.edit()
        model.draft = "mine\n"
        try project.write("a.txt", "two\n")
        await model.save()

        model.takeTheirs()
        #expect(model.editing && model.draft == "two\n" && model.theirs == nil && model.problem == nil)
        #expect(model.file?.text == "two\n")
        model.cancel()
        #expect(!model.editing && project.text("a.txt") == "two\n")
    }

    @Test func secretsAndGitStayClosed() async throws {
        let project = Project()
        try project.write(".env", "TOKEN=x\n")
        let model = SessionFilesModel()
        await model.start(SessionFilesClient(session: "s1", source: .local(folder: project.path, started: nil)))
        await model.openFile(".env")
        #expect(model.file == nil && model.problem == FilesError.refused(.notAllowed).text)
    }
}
