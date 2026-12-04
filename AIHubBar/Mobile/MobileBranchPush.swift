import Foundation

// «Забрать ветку» for a computer that sees this one through the relay (SPEC-computers-relay stage 2): a link carries
// frames of at most 64 KB, so no git bundle goes through it. This Mac pushes the run's branch to the project's own
// remote instead — what the run left uncommitted committed first, as the SSH helper does (`send_branch`) — and the
// other computer fetches it from there.

extension Mobile {
    enum BranchPush: Equatable, Sendable {
        case pushed
        /// The project has no `origin`: the branch can only be taken over SSH, in one network.
        case noRemote
        case failed(String)
    }

    nonisolated static func pushRunBranch(folder: String, branch: String, task: String) async -> BranchPush {
        guard FileManager.default.fileExists(atPath: folder) else { return .failed("no folder") }
        // Never a prompt for a password: a push that needs one fails instead of hanging.
        let environment = ["GIT_TERMINAL_PROMPT": "0"]
        func git(_ arguments: [String], timeout: Duration = .seconds(60)) async -> ProcessResult? {
            try? await ProcessRunner.run("/usr/bin/git", ["-C", folder] + arguments, environment: environment, timeout: timeout)
        }
        func detail(_ result: ProcessResult?) -> String {
            String((result?.stderrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))
        }
        guard let remote = await git(["remote", "get-url", "origin"]), remote.exitCode == 0,
              !remote.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noRemote }
        if let status = await git(["status", "--porcelain"]), status.exitCode == 0,
           !status.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = task.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let message = "AI Hub Bar: " + (line.count > 60 ? line.prefix(60) + "…" : line)
            let email = await git(["config", "user.email"], timeout: .seconds(10))
            let identity = email?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? [] : ["-c", "user.name=AI Hub Bar", "-c", "user.email=aihubbar@localhost"]
            let added = await git(["add", "-A"], timeout: .seconds(120))
            guard added?.exitCode == 0 else { return .failed("git add: " + detail(added)) }
            let committed = await git(identity + ["commit", "-q", "-m", message], timeout: .seconds(120))
            guard committed?.exitCode == 0 else { return .failed("git commit: " + detail(committed)) }
        }
        let pushed = await git(["push", "-q", "origin", "refs/heads/\(branch):refs/heads/\(branch)"], timeout: .seconds(300))
        guard pushed?.exitCode == 0 else { return .failed("git push: " + detail(pushed)) }
        AppLog.action("Branch \(branch) pushed to the project's remote for a computer that sees this Mac", says: String(localized: "Ветка \(branch) отправлена в репозиторий проекта для компьютера, который видит этот Mac"))
        return .pushed
    }
}
