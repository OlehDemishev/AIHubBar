import AppKit
import Foundation
import Testing
@testable import AIHubBar

/// The full field of a Claude Code session AI Hub Bar runs (SPEC-session-window stage 5).
@MainActor struct HostedFieldTests {
    @Test func whatClaudeCodeListsIsRead() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"aihubbar-list","response":{"commands":[{"name":"compact","description":"Shorten","argumentHint":"[what]"}],"models":[{"value":"default","resolvedModel":"claude-opus-5-6","displayName":"Default","supportedEffortLevels":["low","high"]},{"value":"haiku","resolvedModel":"claude-haiku-5-5","displayName":"Haiku 5.5"}],"current_permission_mode":"default"}}}"#
        guard case .field(let change) = HostedStream.event(Substring(line)) else { Issue.record("not the field's"); return }
        var field = HostedField()
        field.apply(change)
        #expect(field.commands.map(\.id) == ["compact"] && field.models.map(\.id) == ["default", "haiku"] && field.mode == "default")
        field.apply(.model("claude-haiku-5-5"))
        #expect(field.current?.id == "haiku")
        func event(_ line: String) -> HostedStream.Event { HostedStream.event(Substring(line)) }
        #expect(event(#"{"type":"system","subtype":"status","permissionMode":"plan"}"#) == .field(.mode("plan")))
        #expect(event(#"{"type":"system","subtype":"status","status":"requesting"}"#) == .other)
        #expect(event(#"{"type":"control_response","response":{"subtype":"success","request_id":"a","response":{"applied":{"model":"m","effort":"low"}}}}"#) == .field(.applied(model: "m", effort: "low")))
        #expect(event(#"{"type":"control_response","response":{"subtype":"error","request_id":"aihubbar-mode","error":"No"}}"#) == .field(.refused(request: "aihubbar-mode", why: "No")))
        #expect(event(#"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Red"}}}"#) == .text("Red"))
        #expect(event(#"{"type":"stream_event","parent_tool_use_id":"t1","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Red"}}}"#) == .other)
        #expect(event(#"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}}"#) == .textBegan)
    }

    @Test func menusFinishWhatIsTyped() {
        #expect(HostedField.typing("/com") == .command("com") && HostedField.typing("/compact now") == nil)
        #expect(HostedField.typing("look at @src/Vi") == .file("src/Vi") && HostedField.typing("me@example.com") == nil && HostedField.typing("") == nil)
        #expect(HostedField.finished("look at @Vi", file: "src/View.swift") == "look at @src/View.swift ")
        #expect(HostedField.finished("@a", file: "my notes/a.md") == "@\"my notes/a.md\" ")
        #expect(HostedField.files(["src/long/View.swift", "View.swift", "docs/MyView.md", "View/other.txt", "x"], for: "view")
            == ["View.swift", "src/long/View.swift", "docs/MyView.md", "View/other.txt"])
        #expect(HostedField.mention(URL(fileURLWithPath: "/p/app/src/a.txt"), folder: "/p/app") == "@src/a.txt")
        #expect(HostedField.mention(URL(fileURLWithPath: "/p/app2/a.txt"), folder: "/p/app") == "@/p/app2/a.txt")
    }

    @Test func aPictureIsMadeToFit() throws {
        func png(_ side: Int) throws -> Data {
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try #require(rep.representation(using: .png, properties: [:]))
        }
        let small = try png(20)
        let kept = try #require(HostedPicture(source: .data(small), name: "a").encoded())
        #expect(kept.type == "image/png" && kept.data == small)
        let large = try #require(HostedPicture(source: .data(try png(3000)), name: "b").encoded())
        #expect(large.type == "image/jpeg" && NSBitmapImageRep(data: large.data)?.pixelsWide == HostedPicture.sideLimit)
        #expect(HostedPicture(source: .data(Data("no".utf8)), name: "c").encoded() == nil)
        #expect(HostedPicture(source: .file(URL(fileURLWithPath: "/nowhere.png")), name: "d").ready() == nil)
    }

    @Test func whatIsWrittenHidesOnceTheConversationHasIt() {
        let entries = SessionTranscript.entries(SessionTranscript.lines(fromJSONL: #"{"type":"assistant","message":{"content":[{"type":"text","text":"Red and walnut"}]}}"#))
        #expect(ConversationWriting.shown("Red and", entries: []) == "Red and")
        #expect(ConversationWriting.shown("Red and walnut", entries: entries) == nil)
        #expect(ConversationWriting.shown("  ", entries: []) == nil)
    }

    /// Answers each message only when told to by a file, and takes the changes of the field.
    private func fakeClaude(in folder: URL) throws -> URL {
        let script = folder.appending(path: "claude")
        try """
        #!/usr/bin/python3 -I
        import json, os, sys, threading, time
        here = os.path.dirname(sys.argv[0])
        out = open(os.path.join(here, "got.jsonl"), "a")
        out.write(json.dumps({"argv": sys.argv[1:]}) + "\\n"); out.flush()
        for line in sys.stdin:
            out.write(line); out.flush()
            message = json.loads(line)
            if message["type"] == "user":
                def end(text):
                    while not os.path.exists(os.path.join(here, "go-" + text)): time.sleep(0.02)
                    print(json.dumps({"type": "result"}), flush=True)
                content = message["message"]["content"]
                threading.Thread(target=end, args=(content if isinstance(content, str) else content[-1]["text"],), daemon=True).start()
            elif message["request"]["subtype"] == "interrupt":
                print(json.dumps({"type": "result"}), flush=True)
            elif message["request"]["subtype"] == "set_permission_mode":
                print(json.dumps({"type": "system", "subtype": "status", "permissionMode": message["request"]["mode"]}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func started() throws -> (HostedSessions, URL, String) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "field-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hosted = HostedSessions()
        let claude = try fakeClaude(in: folder)
        hosted.claudePath = { claude.path }
        hosted.approvalsDirectory = folder.appending(path: "approvals")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        hosted.directory = folder.appending(path: "hosted")
        return (hosted, folder, try hosted.start(folder: folder.path, project: "Ambo", text: "one"))
    }

    @Test func messagesWaitInLineAndCanBeTakenBack() async throws {
        let (hosted, folder, id) = try started()
        defer { try? FileManager.default.removeItem(at: folder) }
        for text in ["two", "three", "four"] { hosted.say(id, HostedQueued(text: text)) }
        #expect(hosted.queued[id]?.map(\.text) == ["two", "three", "four"])
        let second = try #require(hosted.queued[id]?[1].id)
        #expect(hosted.unqueue(second, in: id)?.text == "three")
        FileManager.default.createFile(atPath: folder.appending(path: "go-one").path, contents: nil)
        await wait { hosted.queued[id]?.map(\.text) == ["four"] }
        #expect(hosted.queued[id]?.map(\.text) == ["four"] && hosted.sessions[id]?.answering == true)
        // «Стоп» leaves what waits to the person.
        hosted.interrupt(id)
        await wait { hosted.sessions[id]?.answering == false }
        #expect(hosted.queued[id]?.map(\.text) == ["four"])
        // A session that ends gives it back.
        hosted.end(id)
        await wait { !hosted.isHosted(id) }
        #expect(hosted.queued[id] == nil && hosted.returned[id]?.map(\.text) == ["four"])
    }

    @Test func theModeIsKeptAndTheFreeOneIsNotTurnedOn() async throws {
        let (hosted, folder, id) = try started()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!hosted.choose(.mode("bypassPermissions"), in: id))
        #expect(hosted.choose(.mode("plan"), in: id) && hosted.choose(.model("haiku"), in: id))
        await wait { hosted.sessions[id]?.mode == "plan" }
        #expect(hosted.fields[id]?.mode == "plan")
        let kept = try JSONDecoder().decode([HostedSessions.Kept].self, from: Data(contentsOf: hosted.directory.appending(path: "sessions.json")))
        #expect(kept.first?.mode == "plan" && kept.first?.model == "haiku")
        let arguments = HostedStream.arguments(session: id, resume: true, model: "haiku", effort: "low", mode: "plan")
        #expect(arguments.suffix(8) == ["--model", "haiku", "--effort", "low", "--permission-mode", "plan", "--resume", id])
        let got = try String(contentsOf: folder.appending(path: "got.jsonl"), encoding: .utf8)
        #expect(!got.contains("bypassPermissions"))
        hosted.end(id)
        await wait { !hosted.isHosted(id) }
    }

    @Test func aDeviceMayOnlyChooseAModeThatAsks() throws {
        var field = HostedField(model: "haiku", effort: "low", mode: "acceptEdits")
        field.models = [HostedField.Model(id: "haiku", resolved: nil, title: "Haiku 5.5", about: "", efforts: ["low", "high"])]
        field.commands = [HostedField.Command(id: "compact", about: String(repeating: "a", count: 300), hint: "")]
        let bytes = Mobile.message("session.field", body: Mobile.sessionField(session: "s-1", field), id: String(repeating: "a", count: 32), at: 1)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else {
            Issue.record("not read back")
            return
        }
        let read = MobileLinks.field(message)
        #expect(read.modes == ["default", "plan"] && read.field.model == "haiku" && read.field.mode == "acceptEdits")
        #expect(read.field.models == field.models && read.field.commands.first?.about.count == 120)
    }
}
