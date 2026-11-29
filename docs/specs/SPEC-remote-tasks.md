# SPEC: tasks on other computers

Agreed with Oleh on 2026-11-29: «в одном окне, возможно прямо в клоде сказать, чтобы эту задачу мы выполняли на другом
компьютере, а тут мы продолжим другую задачу». It builds on sessions over SSH (parts 1 and 2, the «Добавить компьютер…»
wizard) and leads to the mobile app (iPhone, iPad, Android on Expo), part of 1.0 since 2026-11-29 (SPEC-1.0.md).

## The example

Oleh works with Claude on the Mac mini on task A and says in the chat: «run task B (the layout fix in MeisterHub) on the
Air». Claude sends it there and goes on with task A. B runs on the Air in the background; the Mac mini's panel shows
it; when it ends a notification says how it went, and it can be continued in Terminal.

## Roles

- **The hub**: the Mac running AI Hub Bar that sends the work (the Mac mini here). It keeps the projects, the GitHub
  sign-in and the results.
- **A worker**: a computer added with «Добавить компьютер…» (the Air here; later a Linux server). It runs the agent.
- **A controller**: where the person gives the order: the hub's own panel, a Claude chat through AI Hub Bar's MCP
  server, Quick Prompt, Telegram — and in 1.0 the iPhone or iPad app, which reaches the hub through the relay.
  A controller never needs the project: the hub sends it.

**Roles are not fixed** (Oleh, 2026-11-29: «Роли мы же сможем менять?»). The hub is whichever Mac the work is sent
from, a worker whichever computer it is sent to: today the Mac mini sends and the Air works, tomorrow the Air can send
to the Mac mini, or both at once — each Mac running AI Hub Bar with the other added through «Добавить компьютер…» sees
the other's sessions and can send work there. Nothing to switch.

## Stage 1 — background tasks on a worker

AI Hub Bar already runs background tasks on its own Mac (`RunStore`: the log, the cost, «Остановить», the result). The
same on a worker: `claude -p` in the project's folder there, over SSH, with no Terminal window.

- **Claude's sign-in.** On a Mac, Claude Code keeps it in the login keychain, which an ssh session finds locked, and a
  background run has no one to type the password (see #716 for the interactive case). Oleh agreed (2026-11-29):
  `claude setup-token` is run once on the worker (a step of the wizard: «Разрешить фоновые задачи на этом компьютере»,
  in Terminal there, the sign-in in that Mac's browser). The long-lived token is kept by the helper on the worker
  only, in `~/.aihubbar/claude-token` (mode 0600), passed to `claude -p` as `CLAUDE_CODE_OAUTH_TOKEN`, never sent to
  the hub, removed when the computer is removed. Linux keeps Claude's sign-in in a file: no token needed there.
- **Running.** A helper command `run` takes the folder, the agent and the task (the task on stdin, never on a command
  line); output is the agent's stream, read by the hub like a local run's. `stop` ends it. A run always works in a
  branch of its own (`aihubbar/<short task>`), in a worktree when the project is a git repository.
- **The gate.** For a computer set up with AI Hub Bar's restricted key, `run`, `stop` and the stage 2 commands are added
  to the gate with strict arguments. Running a prompt is what the agent can do there anyway; nothing else opens.

## Stage 2 — the project on the worker

When the project is not there, «Перенести проект на <компьютер>» (also offered when a task is sent to a missing
project). Oleh's choice (2026-11-29): **from GitHub; when that fails, from the hub itself.**

1. **From GitHub.** The worker checks `git ls-remote <origin>`; if it can read, `git clone` into `~/Projects/<name>`.
2. **From the hub.** When the worker can't read the repository (private, no GitHub sign-in there, or a controller such
   as the iPad that has no copy): the hub makes a `git bundle` of the repository with its history and streams it over
   ssh to the helper (`receive-bundle`), which clones from it. Through the gate too; no GitHub sign-in on the worker.
   Uncommitted changes are not sent: the worker gets the last commit, and the hub says so when there are any.
3. **Dependencies.** From the project's files (`SkillProjectStack` already reads them): `npm install` / `pnpm install`,
   `pod install`, `swift package resolve`, `pip install -r requirements.txt`, `bundle install`… run there.
4. **Tools** (Xcode, xcodegen, node or python of the right version) are checked, never installed silently: what is
   missing is listed with its command (`brew install xcodegen`); Xcode is the person's to install.
5. **Secrets** (`.env`, keys, anything ignored that looks like configuration) are never copied by themselves: the hub
   lists them and asks per file. Nothing is the default.

**Oleh's answers on part 3 (2026-11-29):**
- *Dependencies* — shown, then asked: after a project is brought, the window lists what its files call for («npm ci — по
  package-lock.json») with «Установить»; nothing runs without it, and only commands from a fixed list.
- *Secrets* — the choice is remembered: the first time a list of ignored configuration files with nothing ticked; what was
  ticked for a project and a computer goes with later transfers there by itself (changeable), mode 0600 there.
- *Tidying a worker* — a finished run's worktree and branch go once the hub has the branch («Забрать ветку» → `fetched`),
  ten minutes after a run that changed nothing, seven days after one whose changes were never taken (the hub warns a day
  before); «Убрать с …» in the run's menu at any time, asked in the row when the changes were not taken. Done in format 12.
- *Rights there* — as this Mac's background tasks: the «Код: git, сборки, PR» rules (git without rewriting history,
  npm/pnpm/swift/xcodebuild/xcodegen/pytest/make…, no push to main); Bash beyond that list stays closed. This was already
  so since stage 1 (`BackgroundPermissions.arguments` with its default profile).

**The results come back through the hub.** The run's branch is fetched by the hub straight from the worker over ssh
(`git fetch`), into the project here, where it can be read, merged or pushed to GitHub with the hub's own sign-in.

## Stage 3 — saying it in Claude

AI Hub Bar's MCP server (read-only today: limits, sessions, background tasks) gets actions:
`run_task(computer, project, task)` → the run's id; `task_status(id)` → state, the summary, the branch;
`list_computers()` → the computers with their projects and agents. Added to Claude Code (`claude mcp add aihubbar …`)
and to the Claude app, so «run this on the Air» works in the chat; the client asks the person before each call, as
for any MCP tool. The same order from Quick Prompt («Где выполнить»: this Mac or a computer), the panel's «+» and
Telegram (`/run <computer> <project> <task>`).

**Done (2026-11-29):** `AIHubBar --mcp` has `list_computers`, `run_task` (the one tool not marked read-only; a project
only on this Mac is brought from Quick Prompt, not from MCP) and `task_status`, reaching the computers over ssh itself
with the app's settings; Telegram has `/run <computer> <project> <task>` (a computer by its name, its address or one
word of its name). Quick Prompt («Где выполнить») came with stage 1; the panel's «+» starts an interactive agent there.

### Where a worker's answers go

To the hub that sent the work (Oleh asked, 2026-11-29): a macOS notification («Задача на MacBook Air готова» with the
summary; «завершилась с ошибкой», «ждёт разрешения»); the run's row in the panel (state, summary, cost, log, «Забрать
ветку», «Продолжить в Терминале»); Telegram when it is on, as for local background runs today; the changes as a branch
in the project on the hub. A Claude chat that sent it learns the result by asking (`task_status`): MCP can't write
into a chat by itself, so «wait for the Air's task, then we go on» has Claude check. In 1.0 the phone gets a push.

## Stage 4 — seeing and steering

A worker's run is a row like a local background run: its log, «Остановить», the cost, «завис», «готово» with the
summary, «Продолжить в Терминале» (`claude --resume` there, #716's keychain step), «Забрать ветку». The UI proposed on
2026-11-29 comes with it, as **a window of its own** (Oleh: «Мне нравится отдельное окно»), opened from the panel (the
«Ещё» menu and the computer chips) and from Settings like «Экономика AI»: «Компьютеры» with a card per computer (state, agents, projects, «Новая
сессия», «Фоновая задача», «Перенести проект»), computer chips in the panel's sessions block, a small window to start
work, a one-time hint when a Mac shows up in the network, a help topic.

**Two sections in the sessions block** (Oleh, 2026-11-29: first «в общем списке… отличаться цветом, ну и сортировкой»,
then «делились на два: одно на этом компьютере, и ниже или выше раздел с сессиями/задачами на других компьютерах»):
«На этом Mac» on top, as today; below it «На других компьютерах» with the workers' sessions and background runs —
with more than one computer, a sub-heading per computer in its colour («MacBook Air · 2»). Each computer has a colour
of its own (a thin strip at the row's left edge, its name tag; picked by itself, changeable in the «Компьютеры»
window). The section folds like the panel's blocks; it is not there while no computer is added. Its heading counts
«ждут ответа» in orange, so a waiting remote row is seen even folded (the notification comes anyway). The order inside
each section floats: «ждут ответа» on top, then by the last sign of life, newest first.

## Stage 5 — the iPhone and iPad (1.0, see SPEC-1.0.md)

The app is a controller for the hub through the relay, end-to-end encrypted: it lists the hub's and the workers'
sessions, answers permission requests and sends tasks — «run B on the Air» from the phone goes the stage 1–3 way. The
app never holds a project or a key of the workers. Monetisation idea (Oleh, 2026-11-29): free on the same network,
paid for access from any network.

## Order and checks

Stage 1, then 2, then 3 (what Oleh asked for: «say it in Claude»), then 4; 5 is part of 1.0 (SPEC-1.0.md), made on the Air. Each stage is checked live with
the MacBook Air, as SSH was on 2026-11-29. SECURITY-CHECKLIST before 1.0 ships, and again for the token on the worker
and the new gate commands.
