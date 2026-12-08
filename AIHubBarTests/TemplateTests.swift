import Foundation
import Testing
@testable import AIHubBar

struct GitScannerTests {
    private func sh(_ args: [String], in dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", dir.path, "-c", "user.name=T", "-c", "user.email=t@example.com"] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }

    @Test func scansReposLikeReportPy() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "aihubbar-git-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "Alpha")
        try FileManager.default.createDirectory(at: repo.appending(path: "docs"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "not-a-repo"), withIntermediateDirectories: true)
        try sh(["init", "-q", "-b", "main"], in: repo)
        try """
        # Status

        <!-- summary:start -->
        **Stage:** beta
        **Updated:** 2026-10-30

        **Now:**
        - [ ] polishing

        **Next:**
        - release

        **Needs Anna:**
        - pick a name
        <!-- summary:end -->

        ## 2026-10-29 — First step (branch `a`)
        ## 2026-10-30 — Second step
        """.write(to: repo.appending(path: "docs/STATUS.md"), atomically: true, encoding: .utf8)
        try "a".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try sh(["add", "."], in: repo)
        try sh(["commit", "-q", "-m", "init"], in: repo)
        try "b".write(to: repo.appending(path: "b.txt"), atomically: true, encoding: .utf8)

        let report = try #require(await GitScanner.report(projectsDirectory: root.path, fetch: false))
        #expect(report.projects.map(\.name) == ["Alpha"])
        let project = try #require(report.projects.first)
        #expect(project.branch == "main")
        #expect(project.dirty == 1)
        #expect(project.health == .red)
        #expect(project.attention.contains { $0.text == "1 файл не закоммичено (ветка main)" })
        #expect(project.attention.contains { $0.text == "нужно от вас: pick a name" }, "any «Needs …» label")
        #expect(project.status?.summary?.stage == "beta")
        #expect(project.status?.summary?.now == ["polishing"])
        #expect(project.status?.latestEntry?.title == "Second step")
        #expect(project.openPRs == nil, "no remote, no PR lookup")
        #expect(report.diskFreeBytes != nil)

        try sh(["add", "."], in: repo)
        try sh(["commit", "-q", "-m", "b"], in: repo)
        try "changed".write(to: repo.appending(path: "docs/STATUS.md"), atomically: true, encoding: .utf8)
        let second = try #require(await GitScanner.report(projectsDirectory: root.path, fetch: false)?.projects.first)
        #expect(second.health == .green || second.health == .yellow)
        #expect(second.attention.contains { $0.text == "изменения в STATUS.md не закоммичены" }, "the first porcelain line keeps its leading space")
    }

    @Test func ciAndWords() {
        #expect(GitScanner.ciState([]) == "none")
        #expect(GitScanner.ciState([["conclusion": "SUCCESS"], ["status": "IN_PROGRESS"]]) == "pending")
        #expect(GitScanner.ciState([["conclusion": "SUCCESS"], ["conclusion": "FAILURE"]]) == "fail")
        #expect(GitScanner.ciState([["state": "SUCCESS"]]) == "ok")
        #expect([1, 2, 5, 11, 21, 22].map(Plural.files) == ["файл", "файла", "файлов", "файлов", "файл", "файла"])
        #expect(StatusText.summary("no markers") == nil)
    }
}

@MainActor
struct ProfileTemplateTests {
    @Test func builtInTemplatesLoad() throws {
        let templates = ProfileTemplate.loadAll(language: .ru)
        #expect(templates.map(\.id) == ["developer", "video", "texts", "research", "social", "utilities", "custom"])
        let video = try #require(templates.first { $0.id == "video" })
        #expect(video.mode.stages.first == "идея")
        #expect(video.mode.commands.map(\.title).contains("Хуки"))
        #expect(video.mode.permissions == .filesOnly)
        #expect(templates.first { $0.id == "research" }?.mode.permissions == .filesAndWeb)
        #expect(templates.first { $0.id == "social" }?.mode.calendar == .contentPlan)
        if case .gitBuiltin = templates[0].mode.source {} else { Issue.record("developer uses the built-in scanner") }
        for template in templates {
            for command in template.mode.commands {
                #expect(!command.task.isEmpty && !command.output.isEmpty, "\(template.id)/\(command.id)")
                if let service = command.service { #expect(AIService(id: service) != nil) }
            }
        }
    }

    @Test func addsAModeFromATemplate() throws {
        let name = "aihubbar-templates-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        let dir = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        let template = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "video" })
        let mode = store.add(template, folder: NSHomeDirectory() + "/Videos")
        #expect(store.currentID == mode.id)
        #expect(store.enabledIDs.contains(mode.id))
        #expect(mode.source == .folders("~/Videos"))
        #expect(settings.activeSource == .folders("~/Videos"))
        #expect(settings.sharedRules == nil)
        #expect(store.add(template, folder: "/tmp").name == "Видео 2")

        let developer = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "developer" })
        store.add(developer, folder: NSHomeDirectory() + "/Code")
        #expect(settings.activeSource == .gitBuiltin(projects: "~/Code"))
        #expect(settings.shows(.projects))
    }
}

struct SharedRulesPromptTests {
    @Test func promptsWithoutRulesNameNoRulesFile() {
        for command in [ClaudeCommand.nextStep, .customTask("Сделай X"), .finishSession] {
            #expect(!command.prompt(sharedRules: nil, language: .ru).contains("~/"))
            #expect(command.prompt(sharedRules: "", language: .ru) == command.prompt(sharedRules: nil, language: .ru))
            #expect(command.prompt(sharedRules: "~/Code/RULES.md", language: .ru).contains("~/Code/RULES.md"))
        }
        #expect(ClaudeCommand.customTask("Сделай X").prompt(sharedRules: nil, language: .ru).hasPrefix("Задача: Сделай X."))
        #expect(Session.taskTitle(ClaudeCommand.nextStep.prompt(sharedRules: nil, language: .ru)) == "Следующий шаг")
        #expect(Session.taskTitle(ClaudeCommand.customTask("Сделай X").prompt(sharedRules: nil, language: .ru)) == "Сделай X")
        #expect(Session.taskTitle(ClaudeCommand.customTask("Сделай Y").prompt(sharedRules: "~/Code/RULES.md", language: .ru)) == "Сделай Y")
    }

    @Test func everyLanguageFillsTheRules() {
        for language in ContentLanguage.allCases {
            let shared = SharedRulesPrompts.of(language)
            for text in [shared.nextStep, shared.customTask, shared.finishSession] {
                #expect(text.contains("{rules}"), "\(language)")
            }
            #expect(shared.customTask.contains("{task}"), "\(language)")
            let task = ClaudeCommand.customTask("T42").prompt(sharedRules: "~/R.md", language: language)
            #expect(task.contains("T42") && task.contains("~/R.md") && !task.contains("{"), "\(language)")
            #expect(Session.taskTitle(task) == "T42", "\(language)")
        }
    }
}
