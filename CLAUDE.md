# Working in this repository with Claude Code

These rules add to `~/Projects/CLAUDE.md` (STATUS.md, branches, end of session) and do not replace it.

## Other sessions in the same project

Several sessions work here at once: the main checkout, `.claude/worktrees/*`, the Windows laptop, the MacBook Air. Their branches meet yours in `main`, so look at them before you start and again before you merge. It takes a minute; don't ask Oleh about it, decide and go on.

1. **Before starting a task**, see what the others are doing:
   - `git fetch -q origin`, `git worktree list`, and `git status -sb` in the main checkout;
   - `gh pr list --state open --json number,headRefName,title,updatedAt`;
   - the app's list of sessions (`list_sessions`), when the tool is there;
   - for each open branch, the files it changes: `git diff --name-only origin/main...origin/<branch>`, against the files your task will touch.
2. **Decide in one line and go on:**
   - no shared files except `docs/STATUS.md` and `Localizable.xcstrings` → go on;
   - the same files, different parts → go on, keep your change narrow, and expect to merge `origin/main` before merging;
   - the same function or view, changed in different ways → build on top of the other branch once it is merged, or take another part of the task first. Ask Oleh only if neither is possible.
   Say what you found in your next message to Oleh, in one sentence.
3. **Shared files.** `docs/STATUS.md` (the journal) and `AIHubBar/Resources/Localizable.xcstrings` change in almost every PR. Only insert into them: a new journal entry on top, keys added in place. On a conflict, keep both sides (the newer entry on top) and rebuild the catalog by keys. Don't ask Oleh about it.
4. **Before `gh pr merge`**, check `gh pr view <n> --json mergeable`. On `CONFLICTING`: merge `origin/main`, resolve as above, run the checks again and wait for CI again. CI's macOS runner is shared and runs one job at a time, so a wait in the queue is not a hang: tell Oleh how long it will take.
5. **Never** switch branches, stash or commit in a checkout whose branch or changes are not yours. Work in `.claude/worktrees/<name>`, and remove it after the merge.
