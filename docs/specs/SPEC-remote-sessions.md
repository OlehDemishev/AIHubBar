# SPEC: sessions on other computers — read them, work in them

Asked by Oleh on 2026-12-03 («Надо исполнить чтение и редактирование сессий на других компьютерах»), with his
answers: to see **the conversation and a summary**; «editing» is **all of it** — «за планшетом / телефоном /
ноутбуком я мог продолжить работу с Claude Code, как будто я сижу за ним, такой был замысел с самого начала»; on
**Mac ↔ Mac, the phone and iPad, and Windows**. **Agreed the same day** with the four decisions at the end.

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
   terminal opens it later as usual. Codex: through `codex app-server` (JSON-RPC over stdio, experimental in 0.173.0;
   checked live 2026-12-04), run with `--disable hooks` — AI Hub Bar writes the session's row itself, so the person's
   Codex hooks (trusted in `/hooks` or not) open no second card; its approvals and `requestUserInput` questions are the
   same cards as Claude's, its rollout file is the conversation.

**Taking a terminal session over** («Продолжить здесь»): when it is not running there (`ended`, `done`, or the person
closed the window), the hub resumes it as a session in AI Hub Bar, in place. While it is open in a terminal, the app
says so and offers the copy, as «Продолжить…» does now — two processes must never write one session.

## Stage 1 — reading (Mac first)

- **The session's screen**: the summary on top — agent, computer, project and worktree, state, task, what it does now,
  context, time, the files changed in its folder (`git status` / `git diff --stat`) — and the conversation under it:
  the person's messages, the agent's answers (Markdown), each tool call as one line («Bash: npm test», «Edit:
  src/calendar.ts») that opens to its input and result, errors, compactions. Newest at the bottom, live while the
  session runs. The whole conversation comes when the screen opens (decision 2), newest part first, so the bottom
  shows at once while the rest arrives.
- **Where**: the main window, «Сессии и задачи» — the chosen session on the right (design D), for this Mac's sessions
  as well as other computers'; the phone and iPad — a row opens the screen (two columns on the iPad); the panel's row —
  «Открыть» goes to the main window.
- **The wire** (a PR in `AIHubBar-mobile` that both sides read, as for the relay): `session.log {session, before?}` →
  a series of `session.log {lines, more, cursor}` frames until the whole conversation is there, each line `{kind: user
  | assistant | tool | result | error | note, at, text, tool?}`; nothing is cut (decision 2) — a text longer than a
  frame goes in parts of one line (`part`), a frame stays under the link's 64 KB. `patch` says a session has new lines
  (`log_rev`), and only the new lines follow. Through the relay a long conversation is sent only while the device is
  online (its queue holds 2 MiB for a device away). Over SSH the helper reads the same lines (`session-log`). The hub
  reads only the transcript file its hooks named for that session, never a path from the wire.
- Claude Code and Codex in stage 1; Copilot and Antigravity show the summary only until their files are known.

## Stage 2 — working in a session

- **The field at the bottom** of the session's screen. In a session in AI Hub Bar the text goes straight in
  (`session.send {session, text ≤16000}`); the answer comes in as it is written. «Стоп» stops the answer in progress
  (`session.interrupt`), the session stays. In a terminal session the field is «Продолжить…» with its question about
  the copy, as today.
- **Permission requests and the agent's questions** in the conversation itself, where they are asked: «Разрешить» /
  «Отклонить» as today; a question with options (Claude Code's `AskUserQuestion`) as buttons — stream-json asks it as
  `can_use_tool` and takes the choice back in `updatedInput.answers` (checked 2026-12-04; the wire: AIHubBar-mobile#45).
- **A new session** anywhere: «Новая сессия» — computer, project, agent, the first message — starts a session in AI
  Hub Bar there (`session.start`), unlike «Новая задача», which is a background run that ends.
- **Sessions in AI Hub Bar survive the app**: the hub restarts a crashed process with `--resume`; quitting the app asks
  whether to end running sessions or leave them to be resumed at the next launch.
- **Mac ↔ Mac**: the same commands through the link (SPEC-computers-relay stage 2 takes them over) or over SSH.

## Stage 3 — managing

Rename (the app's own title for the session), pin, end a session in AI Hub Bar, hide a session from the lists (on the
phone «Архивировать», with a list to bring it back), and delete its transcript.

**Changed on Oleh's word, 2026-12-31:**

- **Deleting from the phone too** (it was only on that computer itself). An ended session that AI Hub Bar doesn't run;
  a confirmation on the device names the session; the file goes to that computer's Trash, never erased for good; the
  journal names the device.
- **The same in the Claude app, as far as it is supported.** A name given in AI Hub Bar reaches Claude Code with the
  person's next message, by the documented `sessionTitle` of a `UserPromptSubmit` hook
  (code.claude.com/docs/en/hooks), once, so a later name given in Claude stays. For pinning, archiving and deleting
  a session of the Claude app its documentation gives another program no way (checked 2026-12-31: Desktop, CLI,
  hooks, deep links, Agent SDK); the app's private files are not written and its window is not driven.

## Stage 4 — files

From any device (decision 4): the files the session changed with their diff (`session.diff`); the project's files to
look through (`files.list`, `files.read`); and editing a text file by hand (`files.write`) — a plain editor on the
Mac and Windows, a simpler one on the phone and iPad.

- Only inside that session's project folder (its worktree included): the hub resolves the path itself, follows no
  link out of the folder, and refuses `.git/` and files the project's `.gitignore` names as secrets (`.env*`, keys).
- A write names the version it was made from (a hash); if the file changed on that computer meanwhile — by the agent
  or the person — the write is refused and the editor shows both. Text files up to 1 MB; others are shown, not edited.
- Never while the session's agent is answering: the editor says so and waits, so the person and the agent don't
  change one file at once.
- «Журнал» on that computer writes every file written from elsewhere (who, which file, the time).

## Windows

`desktop/` gets each stage after the Mac's, in sessions on the laptop: the hub's side (its sessions readable and
writable from the Mac and the phone) and the controller's (Mac and phone sessions seen from Windows).

## Security

- Conversations carry code, paths, command output and sometimes secrets. They travel only sealed end to end (the
  link, the relay, SSH), are kept on a phone only in memory (no cache on disk), and a page is cut on the hub.
- Typing into a session runs an agent on that computer. Paired devices may do it with no click there (decision 3),
  as the phone's «Разрешить» does now: pairing is the consent, «Отвязать» takes it back.
- «Журнал» on the computer writes every message sent into its sessions from elsewhere: who, which session, the time
  (not the text).

## Order and checks

The wire PR first (`AIHubBar-mobile`: `session.log`, `log_rev`, `session.send`, `session.interrupt`, `session.start`,
later `session.diff` and `files.list` / `files.read` / `files.write`, with vectors), then stage 1 on the Mac (the reader for Claude Code and Codex with fixtures from
real transcripts, the screen, the hub's side), the phone's screen, Mac ↔ Mac; then stage 2 the same way; stage 3 and 4
after. Each stage checked live: the Mac mini's session read and written from the Air and the iPad, then the Air on
the iPhone's hotspot.

## Decisions (Oleh's)

1. **Sessions in AI Hub Bar** as above — the app owns the process in stream-json mode and shows its own conversation
    view; a terminal session stays read-only plus «Продолжить…» / «Продолжить здесь». (Not chosen: the app's own
   terminal mirrored as text.) **Oleh: stream-json.** Changed 2026-12-24 («давай сделаем,
   чтобы можно было писать одновременно»): writing into a session open elsewhere is in
   [SPEC-session-window](SPEC-session-window.md).
2. **How much of a conversation goes to another device**: **Oleh: the whole conversation at once**, nothing cut (not
   chosen: the last 200 lines and pages).
3. **Who may type into a session from another device** without a click on that computer: **Oleh: always, for paired
   devices**, as the phone's «Разрешить» now (not chosen: a switch in that computer's Settings).
4. **Files**: **Oleh: look and edit** — changed files with diffs, browsing, and editing by hand from another device,
   with the limits in stage 4 (not chosen: read-only).
