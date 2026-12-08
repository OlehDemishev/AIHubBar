import Foundation
@testable import AIHubBar

/// Folders tests need, made fresh in the temporary directory: nothing depends on what this Mac has in its home
/// folder (docs/specs/SPEC-refactor.md §7).
enum TestFolders {
    /// A developer profile in `directory` (a profiles folder): git repositories in `~/Projects` with «Общие правила»,
    /// so `ProfileStore` opens with it as the first profile.
    static func seedDeveloperProfile(in directory: URL, launchMode: LaunchMode? = nil) {
        let profile = Profile(
            name: "Разработчик (мой)", icon: "chevron.left.forwardslash.chevron.right", template: "developer",
            source: .gitBuiltin(projects: "~/Projects"), card: .statusMD, metrics: ["branch", "dirty", "pullRequests", "lastActivity"],
            launchMode: launchMode, permissions: .code, sharedRules: "~/Projects/CLAUDE.md"
        )
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try? encoder.encode(profile).write(to: directory.appending(path: "\(profile.id).json"))
    }
}
