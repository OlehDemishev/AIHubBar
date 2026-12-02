import Foundation

/// The demo scene `content`: two campaigns as folder projects with cards, a content plan around today, versions of
/// a draft and a comparison of two services' results. All of it is files in the copy's own home folder, read by the
/// same code as a person's real projects.
enum DemoContent {
    static var directory: String { NSHomeDirectory() + "/Documents/Campaigns" }
    static let campaigns = ["Spring launch", "Newsletter"]
    private static var launch: String { directory + "/" + campaigns[0] }

    @MainActor
    static func show(in app: AppContainer) {
        let now = Date.now
        let stages = app.modes.modes.first?.stages ?? []
        write(now: now, stages: stages)
        takeVersions(app.versionKeeper.store, now: now)
        app.versionKeeper.shown = .init(projectPath: launch)
        app.engine.comparison = .init(title: "Posts", projectPath: launch, files: [
            (label: "Claude", path: launch + "/posts-claude.md"),
            (label: "Codex", path: launch + "/posts-codex.md"),
        ])
        Task {
            await app.folders.refresh()
            await app.calendar.refresh()
        }
    }

    private static func put(_ text: String, _ path: String) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func day(_ offset: Int, from now: Date) -> String {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func write(now: Date, stages: [String]) {
        let strings = ContentLanguage.current.strings
        func label(_ key: ProjectCardFile.Key) -> String { strings.cardLabels[key] ?? key.rawValue }
        func stage(_ index: Int) -> String { index < stages.count ? stages[index] : strings.ideaStatus }

        put("""
        # Spring launch

        \(label(.stage)): \(stage(1))
        \(label(.deadline)): \(day(3, from: now))
        \(label(.publish)): \(day(6, from: now)) 10:00
        \(label(.platform)): Instagram, LinkedIn
        \(label(.mainFile)): brief.md

        """, launch + "/" + strings.cardFile)
        put(brief(edited: false), launch + "/brief.md")
        put("""
        # Posts — Claude

        **Instagram.** Spring is here, and so is Atlas 2.0. Plan a week in two minutes: drag, drop, done. Link in bio.

        **LinkedIn.** Teams lose a day a week to planning. Atlas 2.0 gives it back: one board, every deadline, no \
        status meetings. Early access opens Monday.

        """, launch + "/posts-claude.md")
        put("""
        # Posts — Codex

        **Instagram.** New season, new Atlas. Your week, planned before the coffee is ready. Tap the link to try 2.0.

        **LinkedIn.** Atlas 2.0 is out on Monday. What changed: a shared board, deadlines that move with the plan, \
        and a weekly summary written for you. Join the early access list.

        """, launch + "/posts-codex.md")

        let newsletter = directory + "/" + campaigns[1]
        put("""
        # Newsletter

        \(label(.stage)): \(stage(0))
        \(label(.deadline)): \(day(9, from: now))
        \(label(.mainFile)): issue-12.md

        """, newsletter + "/" + strings.cardFile)
        put("# Issue 12\n\nThree things we learned from the spring launch, and what comes next.\n", newsletter + "/issue-12.md")

        let columns: [ContentPlan.Column] = [.date, .time, .platform, .topic, .status, .file]
        let header = "| " + columns.map { strings.planColumns[$0] ?? $0.rawValue }.joined(separator: " | ") + " |"
        let rows: [(Int, String, String, String, Int)] = [
            (-2, "09:00", "LinkedIn", "Teaser: what is coming", 4),
            (0, "18:00", "Instagram", "Behind the scenes", 3),
            (1, "10:00", "LinkedIn", "Atlas 2.0: the shared board", 2),
            (3, "12:30", "Instagram", "Launch day reel", 1),
            (6, "10:00", "Newsletter", "Issue 12", 0),
            (12, "", "LinkedIn", "Customer story", 0),
        ]
        let lines = rows.map { "| \(day($0.0, from: now)) | \($0.1) | \($0.2) | \($0.3) | \(stage($0.4)) |  |" }
        put(([strings.planTitle, "", header, "|" + String(repeating: " --- |", count: columns.count)] + lines).joined(separator: "\n") + "\n",
            directory + "/" + strings.planFile)
    }

    private static func brief(edited: Bool) -> String {
        """
        # Brief: Atlas 2.0

        Audience: team leads in companies of 10–50 people.
        \(edited ? "Message: a week planned in two minutes, with every deadline on one board." : "Message: planning is faster now.")

        Tone: calm and concrete. No superlatives.
        \(edited ? "Call to action: join the early access list — it opens on Monday.\n" : "")
        """
    }

    /// Two versions, an hour and ten minutes old, then the project as it is «now»: the brief changed, a file appeared.
    private static func takeVersions(_ store: VersionStore, now: Date) {
        _ = try? store.take(projectPath: launch, reason: .beforeRun("Posts"), now: now.addingTimeInterval(-3600))
        put(brief(edited: true), launch + "/brief.md")
        _ = try? store.take(projectPath: launch, reason: .automatic, now: now.addingTimeInterval(-600))
        put("Hashtags: #atlas #planning #spring\n", launch + "/hashtags.md")
        put(brief(edited: true).replacingOccurrences(of: "calm and concrete", with: "warm and concrete"), launch + "/brief.md")
    }
}
