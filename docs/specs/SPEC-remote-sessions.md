# SPEC: sessions on other computers — read them, work in them

Asked by Oleh on 2026-12-03 («Надо исполнить чтение и редактирование сессий на других компьютерах»), with his
answers: to see **the conversation and a summary**; «editing» is **all of it** — «за планшетом / телефоном /
ноутбуком я мог продолжить работу с Claude Code, как будто я сижу за ним, такой был замысел с самого начала»; on
**Mac ↔ Mac, the phone and iPad, and Windows**. **Draft — the decisions at the end are Oleh's.**

## The example

Claude Code works on the Mac mini in MeisterHub. Oleh is on the sofa with the iPad. He opens «Сессии», taps the
session, reads what Claude did in the last hour — its answers, the commands it ran, the files it changed — types «теперь
добавь тесты на пустой календарь» and watches the answer come in, approves an `npm test` on the way. Later, at the
Air, he opens the same session in the main window and goes on there.

## What exists today

- Every computer's sessions as rows (state, task, what it does, context), on the Mac, the phone, another Mac (the link
  or SSH) and Windows. Permission requests are answered from anywhere (`approval.answer`).
- «Продолжить…» (`session.continue`, AIHubBar #899): a new instruction to a session as a background run
  (`claude -p --resume`, `codex exec resume`); a session open in a terminal is continued as a **copy**, since nothing
  can type into another app's terminal window. The run's log is readable (`run.log`), the session's own conversation
  is not.
- Nothing shows a session's conversation, not even on its own Mac.

## Two kinds of session

The whole spec rests on one fact: AI Hub Bar can **read** any session, but can **write** only into a session whose
process it owns.

1. **A terminal session** — started by the person in Terminal, iTerm, an IDE. Its conversation is a file
   (Claude Code: the JSONL at the hooks' `transcript_path`; Codex: `~/.codex/sessions/…/rollout-*.jsonl`), so it can be
   read from anywhere, live. Its permission requests already come to the app through the hooks. Writing into it is
   «Продолжить…» as today: in place once it is no longer open there, a copy while it is.
2. **A session in AI Hub Bar** («в пульте») — started by the app (from the main window, the phone, another computer,
   or taken over from a terminal session, below). Claude Code runs as
   `claude -p --input-format stream-json --output-format stream-json --replay-user-messages` (the mode the Agent SDK
   uses): the process stays, takes the person's messages on stdin and gives every message, tool call and result as a
   line. The hub keeps it running, so any device can type into it, stop the answer in progress, and read it as it
   comes. The conversation is the same Claude Code session (same id, same transcript file): `claude --resume` in a
   terminal opens it later as usual. Codex: through `codex app-server` (experimental in 0.173.0 — checked before its
   stage; until then Codex sessions are read and continued as today).

**Taking a terminal session over** («Продолжить здесь»): when it is not running there (`ended`, `done`, or the person
closed the window), the hub resumes it as a session in AI Hub Bar, in place. While it is open in a terminal, the app
says so and offers the copy, as «Продолжить…» does now — two processes must never write one session.

## Stage 1 — reading (Mac first)

- **The session's screen**: the summary on top — agent, computer, project and worktree, state, task, what it does now,
  context, time, the files changed in its folder (`git status` / `git diff --stat`) — and the conversation under it:
  the person's messages, the agent's answers (Markdown), each tool call as one line («Bash: npm test», «Edit:
  src/calendar.ts») that opens to its input and result, errors, compactions. Newest at the bottom, live while the
  session runs, older pages on scrolling up.
- **Where**: the main window, «Сессии и задачи» — the chosen session on the right (design D), for this Mac's sessions
  as well as other computers'; the phone and iPad — a row opens the screen (two columns on the iPad); the panel's row —
  «Открыть» goes to the main window.
- **The wire** (a PR in `AIHubBar-mobile` that both sides read, as for the relay): `session.log {session, before?,
  limit?}` → `session.log {lines, more, cursor}`, each line `{kind: user | assistant | tool | result | error | note, at,
  text, tool?}` cut on the hub (a result to 2 KB, an answer to 16 KB, the page to 60 KB — under the link's 64 KB);
  `patch` says a session has new lines (`log_rev`). Over SSH the helper reads the same lines (`session-log`). The hub
  reads only the transcript file its hooks named for that session, never a path from the wire.
- Claude Code and Codex in stage 1; Copilot and Antigravity show the summary only until their files are known.

## Stage 2 — working in a session

- **The field at the bottom** of the session's screen. In a session in AI Hub Bar the text goes straight in
  (`session.send {session, text ≤16000}`); the answer comes in as it is written. «Стоп» stops the answer in progress
  (`session.interrupt`), the session stays. In a terminal session the field is «Продолжить…» with its question about
  the copy, as today.
- **Permission requests and the agent's questions** in the conversation itself, where they are asked: «Разрешить» /
  «Отклонить» as today; a question with options (Claude Code's `AskUserQuestion`) as buttons — to check how
  stream-json mode gives it before the stage.
- **A new session** anywhere: «Новая сессия» — computer, project, agent, the first message — starts a session in AI
  Hub Bar there (`session.start`), unlike «Новая задача», which is a background run that ends.
- **Sessions in AI Hub Bar survive the app**: the hub restarts a crashed process with `--resume`; quitting the app asks
  whether to end running sessions or leave them to be resumed at the next launch.
- **Mac ↔ Mac**: the same commands through the link (SPEC-computers-relay stage 2 takes them over) or over SSH.

## Stage 3 — managing

Rename (the app's own title for the session; Claude Code's name is not touched), end a session in AI Hub Bar, hide a
session from the lists, and delete its transcript — deletion only on that computer itself, after a confirmation that
says it can't be undone (never from the phone).

## Stage 4 — files

The files the session changed with their diff, read-only, from anywhere (`session.diff`); then the project's files to
look through, read-only. Changing files by hand from another device is not planned: the agent changes them, the
person tells it what to do (decision 4).

## Windows

`desktop/` gets each stage after the Mac's, in sessions on the laptop: the hub's side (its sessions readable and
writable from the Mac and the phone) and the controller's (Mac and phone sessions seen from Windows).

## Security

- Conversations carry code, paths, command output and sometimes secrets. They travel only sealed end to end (the
  link, the relay, SSH), are kept on a phone only in memory (no cache on disk), and a page is cut on the hub.
- Typing into a session runs an agent on that computer, so it follows the rule for `task.start` from the phone and
  `run_task` from MCP (docs/SECURITY-AUDIT.md), and decision 3 below.
- «Журнал» on the computer writes every message sent into its sessions from elsewhere: who, which session, the time
  (not the text).

## Order and checks

The wire PR first (`AIHubBar-mobile`: `session.log`, `log_rev`, `session.send`, `session.interrupt`, `session.start`,
later `session.diff`, with vectors), then stage 1 on the Mac (the reader for Claude Code and Codex with fixtures from
real transcripts, the screen, the hub's side), the phone's screen, Mac ↔ Mac; then stage 2 the same way; stage 3 and 4
after. Each stage checked live: the Mac mini's session read and written from the Air and the iPad, then the Air on
the iPhone's hotspot.

## Decisions (Oleh's)

1. **Sessions in AI Hub Bar** as above — the app owns the process in stream-json mode and shows its own conversation
   view; a terminal session stays read-only plus «Продолжить…» / «Продолжить здесь». The alternative: the app runs
   sessions in its own terminal and mirrors the screen as text — Claude Code exactly as in a terminal (slash commands
   included), but poor on a phone and much more work. Proposed: stream-json.
2. **How much of a conversation goes to another device**: the last 200 lines at once and older pages on scrolling,
   results cut to 2 KB — or the whole conversation at once. Proposed: pages.
3. **Who may type into a session from another device** without a click on that computer: always, for paired devices
   (as the phone's «Разрешить» now), or only where that computer allows it — a switch in its Settings «Работа с
   сессиями с других устройств», off by default. Proposed: the switch, on after pairing a device of the same
   account.
4. **Files**: read-only (changed files with diffs, then browsing), no editing by hand from another device. Proposed:
   yes.
