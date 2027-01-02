# SPEC: the session window — read a whole session on the Mac and work in it

Asked by Oleh on 2026-12-24: «надо переделать так, чтобы в нашем приложении на компьютере можно было читать всю сессию
и выполнять действия, как будто находишься в самом Claude Code», and, told that a session open elsewhere can't be
written to and would have to be moved: «Нет, давай сделаем, чтобы можно было писать одновременно». This changes
decision 1 of [SPEC-remote-sessions](SPEC-remote-sessions.md) (a terminal session stays read-only). The same day he added:
«надо сделать так, чтобы (при включенном компьютере конечно) можно было продолжать сессии на маке в Claude Code, так было
задумано с самого начала, и так же начинать новые сессии. И не на одном компьютере но и на всех соединенных». So every
stage below covers the phone and all connected computers, not this Mac alone. **State: stage 1 agreed
2026-12-25 («Начинай этап 1») and merged on the Mac (#1189) and the phone (AIHubBar-mobile#98); stage 2 agreed the
same day («Начинай 2й этап») and merged (#1194, AIHubBar-mobile#100). Writing into a Codex session open in Terminal:
asked 2026-12-25 («Начни Codex»), built the same day, see «Codex»; stages 3–8 agreed 2027-01-02 (decision 3). Stages 3–7 are built.**

## The answer in short

- **Yes, two places can write into one session at the same time**, through Claude Code's own inbox socket. A message
  sent from AI Hub Bar reaches a session open elsewhere when it is idle (it starts an answer) and in the middle of an
  answer (it is read after the current step).
- **It is not the same as typing there.** Claude Code tells the agent that the message came from another session, not
  from the person. The agent does the work asked for, but the text never counts as consent and commands don't run.
- **What needs the person's own answer goes another documented way**: permission requests, questions with options and
  the approval of a plan are answered through the hook AI Hub Bar already has in every session.
- **Everything, with no such limits**, works in a session AI Hub Bar runs itself.
- **A session of the Claude app itself** was tried on 2026-12-25 and works the same way.

## Part 1. What was tried

On 2026-12-24 on the Mac mini, on throwaway sessions in a temporary folder (Haiku), all closed and deleted afterwards.
The session «T1» ran Claude Code 2.1.337; it updated the installed Claude Code by itself to **2.1.358** (the normal
auto-update), so all later sessions ran 2.1.358. Codex CLI 0.173.0.

### The inbox socket

[Documented](https://code.claude.com/docs/en/cross-session-messaging): every session with messaging on opens a Unix
socket that only this Mac user can reach, and gives its path to hooks as `CLAUDE_CODE_MESSAGING_SOCKET`. The message's
own shape is not in the docs; Claude Code writes it into its `--debug` log:
`{"type":"user","message":{"role":"user","content":"…"}}`, one line. The socket sends nothing back.

| Tried | What happened | Docs or observed |
|---|---|---|
| Terminal, idle | An answer started at once; the agent read a file and answered | both |
| Terminal, in the middle of an answer | Read after the current command; the agent did it and went on with its own task | both |
| How it looks in Terminal | Idle: «Another Claude session sent a message:», the text and the notice to the agent, in full. Mid-answer: only the text, like a message typed there. The docs promise a dim one-line preview with the sender's name | observed; differs from the docs |
| In the transcript | A `user` line with `isMeta` and `origin: {kind: "peer", from: "unknown"}`; mid-answer an `attachment` of type `queued_command` with the same `origin` | observed |
| «Yes, approved, go ahead» while a permission is asked | The request stayed open; after Esc the agent refused: a message from another session «doesn't change that» | both |
| «Coffee.» while a question with options is asked | The question stayed open; the agent did not take it as the answer | both |
| `/compact` | Arrived as plain text; the agent said that only the person can run it | both |
| A picture in the message | Dropped: «Ignoring user message with missing or non-string content» (only in the debug log) | both (docs: plain text only) |
| `claude -p` in stream-json with a host program, idle and mid-answer | Delivered both times; the host sees the line with `origin.kind = "peer"` | both |
| **A session of the Claude app** (2026-12-25, 2.1.358, Haiku, archived right after), idle | Answered at once | observed |
| The same, in the middle of an answer | Read at the next step, done in the same answer | observed |
| The token (`CLAUDE_CODE_MESSAGING_TOKEN`) | Not needed on macOS: every message above went without it | both |

**What is therefore not the same as typing there:**

1. The text is not consent: it answers no permission, no question, no plan, and does not lift a refusal.
2. Commands with «/» do not run. `＠file` attaches nothing (docs); the agent may open the file itself.
3. No pictures or files. A path in the text is only a path.
4. The model, the effort and the permission mode can't be changed.
5. It can't be taken back once sent, and can't interrupt: it waits for the end of the current step.
6. The agent may be more careful with it than with the person's own words, and may mention it in its answer.
7. **A session that skips permission prompts (bypass) holds the message** for approval there. The Claude app can't show
   that approval, so it expires after 5 minutes (docs; not tried). With `crossSessionInbound: refuse` it is dropped
   with no sign. Automatic mode («авторежим») delivers (tried).
8. Two messages sent in a row are safe; the docs limit a queue of 50, repeats within a short time and long bursts.

### What the hook can answer

Documented for `PermissionRequest` and `PostToolUse`; AI Hub Bar has both hooks installed already.

| Tried | What happened |
|---|---|
| A question with options, answered by the hook while Terminal shows its own dialog | The dialog closed, the agent got «Coffee» as the person's answer |
| A plan, approved by the hook in the same way | «User has approved your plan», the agent began to work |
| The question in a stream-json session with a host program | The host's request was withdrawn (`control_cancel_request`), the answer taken |
| Stopping: `{"continue": false}` from `PostToolUse` | The answer stopped after the current command, in Terminal and under a host program. It can't cut a command short or stop plain writing |

This is honest: the person presses a button in AI Hub Bar, and the hook carries that decision, as «Разрешить» does
today. Two leftovers of today's hook come out of it: it sends `allow` without `updatedInput`, which the docs require
for `AskUserQuestion` and `ExitPlanMode`, and its card shows a question without the options.

### The ways compared

| Way | Two places write? | What works from AI Hub Bar | Limits |
|---|---|---|---|
| **Inbox socket + hooks** | Yes, into a session already open anywhere on this Mac | Messages; permissions, questions, plans; stop after a step | The eight points above. The message's shape is observed, not promised |
| **Session run by AI Hub Bar** (`claude -p`, stream-json; in the app today) | Yes: the Mac, phone and other computers all write through AI Hub Bar | Everything. Tried: pictures, `＠file`, «/» commands (55 listed at the start), model, effort, permission mode, plan and its approval, text as it is written. Stop: in the app since 2026-12-04 | Not open in Terminal or the Claude app at the same time |
| **`claude --bg` + `claude attach`** | Yes, fully: two windows attached to one session both typed as the person | Everything, but only as a terminal screen | Research preview. No documented way to send text from a program; AI Hub Bar would need a terminal inside. A Terminal session gets there by `/bg`; the docs say nothing of the Claude app |
| **Remote Control** | Yes, fully (docs): Terminal or the Claude app, claude.ai and the phone | Nothing: no documented way in for another app | Goes through Anthropic's servers, which keep the transcript while connected. Not tried |
| **Channels** | Yes (docs) | Messages and permissions, no questions or plans | Research preview; the session must be **started** with a flag, for our own channel `--dangerously-load-development-channels`. Not for sessions already open. Not tried |
| **`claude --resume` beside an open session** | No | — | Two processes write one file. Never. Claude Code 2.1.358 does not stop it (tried 2026-12-25), so AI Hub Bar does |

### Codex

- **Run by AI Hub Bar** (`codex app-server`, in the app today): as now; `turn/steer` adds text to an answer in progress
  (docs).
- **Open in Terminal**: `codex queue --thread <id> --message <text>` is an official command. Text only; it waits for
  the end of the answer. Codex adds no notice that it is from elsewhere. Permissions come through the hook, as today.
- The Codex desktop app was not tried.

Tried again on 2026-12-25 (codex-cli 0.173.0, throwaway sessions in an empty temporary folder, GPT-6-Luna, low):

| Tried | What the command said | What happened |
|---|---|---|
| Open and idle | `Queued message <id> for thread <thread>.` on stdout, exit 0 | Shown in Terminal as typed there, answered within seconds |
| In the middle of an answer (a command running) | the same | Waited in `~/.codex/queue_1.sqlite`, then ran as the next message |
| **Closed** (`/quit`) | **the same, exit 0** | **Stayed in the queue with no sign. It ran when the session was opened again** (`codex resume`) |
| An id that does not exist, and a session with no message yet | `Error: … no rollout found for thread id …`, exit 1 | Nothing queued |
| Text starting with `-` as `--message <text>` | `error: unexpected argument '-n' found`, exit 2 | Nothing queued. As `--message=<text>` it is taken |
| Several lines | `Queued message …` | Arrives whole |
| Text starting with `!` | `Queued message …` | Plain text to the agent: no shell command runs |
| `/new` in the same Terminal, then queue into the earlier thread | `Queued message …` | The process still holds the earlier thread and answers it in the background (not on the screen) |
| A `codex` without the command (simulated by an unknown command) | `error: unexpected argument '--thread' found`, exit 2 | — |

Two things Codex does that the way is built on:

- A process keeps `$CODEX_HOME/thread-writer-locks/<thread>.lock` open and locked while it holds a thread. `/quit`
  removes the file, a killed process leaves it behind: AI Hub Bar asks whether the session's own process has it open,
  not whether the file is there.
- A queued message can be taken back: `thread/queue/delete {threadId, queuedSubmissionId}` of `codex app-server`, for a
  client that asks for `capabilities.experimentalApi`. Answers `{deleted: false}` when it is gone already.

Checked the same day on a Debug copy of its own (its own bundle id and home) with a throwaway session: a message sent
from the window while the session ran a command reached it after the answer and showed as «Вы · AI Hub Bar»; a terminal
closed with a message waiting had it taken back, with the line under the conversation and in «Журнал»; «Продолжить
здесь» then went on with the closed session through `app-server`, with the same id and file. The session's record in that
copy was written by hand: the link from a trusted Codex hook to the list was not tried, nor a permission card, nor the
phone and a second Mac over a real link.

**How AI Hub Bar does it** (`CodexQueue`, the same field and the same `session.send` as for Claude Code):

- A session takes a message when it is this Mac's, not over, has a Terminal (`tty`), the process of its hook's record
  keeps its thread's lock open and is an interactive Codex (not `exec`, `review` or a server; a command line that can't
  be read counts as not), and that process has no newer record. A device needs one thing more, the session's mode
  («Security»).
- The text goes as `From AI Hub Bar: …`, one `--message=` argument, at most 16 000 characters, no control characters but
  the line break and the tab; `CODEX_HOME` is the folder whose lock was checked; 15 seconds to answer. The mark is how a
  person in Terminal sees where it came from, and how the conversation and the phone tell that it arrived (`via: "hub"`).
- While the message waits, AI Hub Bar looks every 3 seconds: a session closed before reading it has the message taken
  back, the field says so and «Журнал» records it.
- The look has three answers: waiting, gone, or can't tell (the database is busy or unreadable; the immutable reading,
  which misses what is in the `-wal`, is used only when there is none). «Can't tell» keeps watching. A message that
  isn't taken back is tried 4 times, 5 seconds apart; if it still is there, a red line under the conversation and a
  record in «Журнал» say that it stays in Codex's queue and will run when the session is opened again.
- Left: the line about a message that stayed is not kept over a restart of AI Hub Bar. AI Hub Bar quit while a message still waits, and Codex closed after that, leaves it in the queue for the next
  opening. After `/new` and before the first message there, the text goes to the earlier conversation in the background
  of that window. A session whose hooks were never trusted in Codex (`/hooks`) is not in the list, so nothing can be
  written into it.

### Antigravity

Tried 2026-12-25 with `agy` 1.6.4, Oleh's sign-in, on throwaway conversations.

| Way | What happens |
|---|---|
| `agy acp` (Agent Client Protocol, JSON-RPC over stdio) | **Works.** `session/new`, `session/load` with the history replayed, model, thinking level and mode; `session/request_permission` before a command with allow / deny: refused, the command did not run; allowed, it did. A new process goes on with a closed conversation, one begun in Terminal too, and Terminal goes on with one begun here |
| `agy -p --conversation <id>` into a conversation open in Terminal | **Harmful.** The answer goes to the second process, the window shows nothing, and the message was gone from the conversation once the window wrote its next turn |
| `agy server` with `agy --server` windows | Meant for several windows on one conversation, but there is no command to send from outside (`--server` is interactive only). **Starting it resumes every conversation a restart had interrupted**, whatever its age: three of another project, ten days and older, started working by themselves. AI Hub Bar never starts it, nor `agy remote-control` (the same mode by agy's changelog) |

- **Is it open elsewhere**: `~/.gemini/antigravity-cli/presence/<id>.lock` is held by the process that has the
  conversation open; an unheld or missing file means closed. AI Hub Bar has to look before it goes on with one.
- **So**: Antigravity as an agent AI Hub Bar runs itself — new sessions and going on with closed ones, with permissions —
  is possible through `agy acp`. Writing into a conversation open in Terminal is not.
- **Tried when it was built** (2026-12-26, agy 1.6.4):
  - `agy acp` takes no presence lock; a Terminal window takes it. Both keep `conversations/<id>.db` open, and
    `session/load` succeeds while another process has it: agy refuses nobody, so AI Hub Bar looks.
  - A second `session/prompt` during a turn is taken, and the **first** request is answered `end_turn` at once while the
    work goes on. While a permission or a question waits it is refused (-32603). `session/cancel` ends the turn and kills
    the running command; a closed stdin ends agy and its command.
  - Signed out: `session/new` answers -32000, no browser opens. An unknown conversation: -32002.
  - Questions come as `elicitation/create` when the client says it takes forms.
  - `session/load` does not bring the model back; agy's transcript names it (`"model"` of the planner's records).
  - In the mode `default` a command, a new file and an edit are asked about, inside the folder and outside it, trusted
    folders included.
- **Not tried**: `agy --hub`, a permission «always allow» given in a Terminal conversation and then gone on
  with here.

### What was not tried

- A bypass session, Remote Control and channels: from the docs only.
- «Всегда в этом проекте», «Утвердить, правки без вопросов» (`updatedPermissions`) and «Вернуть с замечанием»
  (`deny` with a message): documented for the hook, not tried. PDF files in stream-json: not tried.

### Recommendation

| Session | The way | In plain words |
|---|---|---|
| Run by AI Hub Bar | stream-json, as now, with the full field | Everything works |
| Open in the Claude app | inbox + hooks | Write, allow, answer, approve, stop after a step. Commands, pictures, model and mode stay in Claude |
| Open in Terminal | the same | The same, with Terminal in place of Claude |
| Closed | «Продолжить здесь» | Becomes a session AI Hub Bar runs |
| Codex in Terminal | `codex queue` + hook | Write and allow. The message waits for the end of the answer |

`claude --bg` is worth another look once it leaves preview: it is the only way where both places are truly equal.

## Part 2. The window

Pictures of a prototype on demo data (HTML, outside the product's code): `build/session-window/`, each in dark and light.

1. `1-claude-app` — a session open in the Claude app, working; a message sent from here, another waiting
2. `2-hosted-permission` — a session run by AI Hub Bar; a diff, a subagent, a background command, a permission
3. `3-terminal-plan` — a session open in Terminal; an answered question and a plan to approve
4. `4-claude-app-question` — a question with options, the details pane open
5. `5-composer` — the full field: a picture, a file, the menu of commands
6. `6-search` — search in the conversation of a closed session
7. `7-new-session` — a new session: the computer, the project there, the agent, the first message

**Direction: a transcript, not a chat.** One column of text with a margin on the left that says who wrote, from where and
when. The person's words are heavier, the agent's are plain text, tools are one quiet line each. No bubbles. Colours,
type, radii and keys are design D's (`docs/design/tokens.json`).

- **Layout.** «Сессии и задачи»: the sidebar, the list (292 pt), the conversation in the rest. The sheet «Переписка»
  goes. Today's inspector becomes a details pane (268 pt) on a button: plan, agents and commands, changes, context.
  Closed by default; in a narrow window it lies over the conversation. Background tasks keep their detail view.
- **Reading.** The whole conversation, newest at the bottom, live; scrolled up, it stays put and «К последнему» shows.
  ⌘F searches the whole of it, folded output too, with marks beside the scroller. A row of similar steps folds into one
  («Прочитано 4 файла»).
- **Who and from where.** «Вы · приложение Claude», «Вы · Терминал», «Вы · AI Hub Bar», «Вы · iPhone»; a message of
  another session of Claude has that session's name. A `peer` line counts as ours only if AI Hub Bar sent that text into
  that session (its own record of a text's hash and time), otherwise it says «другая сессия».
- **In place.** Permission, question and plan are cards where they were asked; answered, they fold into one line with
  the answer and where it was given. ⌘↩ allows, ⌘⌫ declines. The same request also open elsewhere: the first answer
  counts.
- **Task list**: one strip over the field («3 из 5 · Тест на совпадающие товары»), a click opens the details.
- **Code changes**: a diff under the step, folded past 12 lines; «Файлы» as today.
- **The field.** ↩ sends, ⇧↩ is a new line, ⌘. stops. In a session AI Hub Bar runs: pictures and files by drag, paste and
  the clip; `＠` for the project's files; `/` for the commands Claude Code lists; model, effort, permission mode; messages
  sent while it answers wait in a visible queue that AI Hub Bar holds, so they can be changed or removed.
- **In a session open elsewhere** the field says it in one sentence, always there: the agent gets the text as a message
  from AI Hub Bar, not from the person; it is not a permission; commands don't work. The model and mode are shown as text
  with «меняются в Claude».
- **Sent is not yet delivered.** The socket confirms nothing, so the message shows «Отправлено» until its line appears in
  the transcript, then «Дошло до агента в 14:09». Not there after a minute in an idle session: «Не подтверждено:
  посмотрите в Claude».

### Each action, by session

| Action | Run by AI Hub Bar | Open in the Claude app ¹ | Open in Terminal | Where it can't |
|---|---|---|---|---|
| Read, live, search, diff | yes | yes | yes | — |
| Write a message | yes, as the person | yes, as a message from AI Hub Bar | same | bypass mode: the field is off, «Напишите в Claude: эта сессия задерживает сообщения со стороны» |
| Message while it answers | queue, can be changed | read after the step, can't be taken back | same | — |
| Allow / decline | yes | yes, as today | yes, as today | — |
| Question with options | yes, as today | yes, through the hook | yes, through the hook | — |
| Plan: approve / return | yes | yes, through the hook | yes, through the hook | — |
| «Стоп» | at once | «Остановить после шага» | same | the button says «после шага» |
| Pictures, files | yes | no | no | drop shows «Картинку можно добавить в Claude» |
| `＠file` | yes | the path goes as text | same | — |
| «/» commands | yes | no | no | typing «/» shows «Команды работают только в Claude» with «Открыть» |
| Model, effort, mode | yes | shown only | shown only | «меняются в Claude» / «в Терминале» |
| Task list, subagents, background commands | see; stopping one: to be checked | see | see | — |

¹ Writing was checked in the Claude app itself on 2026-12-25; the hook answers were checked in Terminal and under a host program.

### Every agent alike, on Windows

Oleh, 2027-01-02: a session looks and works the same whoever's agent it is, also for people who never installed Claude. On
Windows there is one conversation view and one set of cards for Claude Code, Codex and Antigravity; the differences left are
the agents' own. (The Mac's table is the next section.)

| On Windows | Claude Code | Codex | Antigravity |
|---|---|---|---|
| Read, live, search, similar steps in one line, failures in red | yes | yes; a failed command is told by its exit code | yes |
| Outputs put to their calls | by the call's id | by the call's id | in order: agy names no call |
| A new session here, writing, «Стоп» | yes | yes | yes |
| Going on with a closed one, here or in a terminal | yes | yes | yes |
| Permission and question cards above the field | yes | yes | yes |
| Permission of a session open elsewhere | yes, through the hook | yes, through the hook | no: agy has no hook this app uses, answer in agy |
| Plan: approve / return | no card yet (stage 4) | no plan to approve | no plan to approve |
| Writing into a session open elsewhere | yes (stage 8), once its hook has spoken and its permission mode is known; never with prompts skipped | the same words | the same words |
| A session open elsewhere stands in the list | with its hooks | with its hooks | no, only those run here |
| Project tasks («Следующий шаг», «Завершить», later) | yes | yes, in the background; the only choice without Claude Code | in a terminal |
| A new task on another computer | yes | over the internet, as that computer offers | no |

Without Claude Code nothing asks to install it or sign in to it: «Быстрый запрос» starts with the agent that is there, the
sidebar shows that service's limit, and empty places name the agents one can connect.

### Every agent alike, on the Mac

One view and one set of parts, for Claude Code, Codex and Antigravity; each agent's records and events are translated into
one model (`SessionTranscript`, `SessionWork`, `HostedField`, `ApprovalRequest`). «Run here» — AI Hub Bar runs the session;
«open elsewhere» — it is open in Terminal or the agent's own app. Checked live 2027-01-02 on Claude Code 2.1.358,
codex-cli 0.180.0 and agy 1.6.7, with throwaway conversations.

| On the Mac | Claude Code | Codex | Antigravity |
|---|---|---|---|
| Read, live, search, steps in one line, failures, pictures as a mark | yes | yes; its script steps (`exec`) read as the command or the patch they are | yes |
| The diff under a step | yes | yes, from the patch | yes, from the edit's own text; a new file is all added |
| The task strip | `TodoWrite`, tasks | `update_plan`, where the model has it (the one tried had not) | `update_steps` |
| Background commands and subagents | listed, «Остановить» where run here | not listed: its records name none | listed; not stoppable, agy has no request for it |
| Session run here: new, go on, «Стоп», the line of waiting messages | yes | yes; «send now» goes into the running answer (`turn/steer`) | yes; «send now» ends the answer first |
| The text as it is written | yes | yes | yes |
| Model and effort | yes | yes | yes; another model sets the effort anew |
| Mode | asks, accepts edits, plan | the same three: policy and sandbox | the same three |
| `/` commands | yes, `/` | its skills, `$`; its own `/` commands live in its window only | yes, `/` |
| Files and pictures | yes | yes | yes |
| Permission and question cards | yes | yes | yes |
| Plan: approve or give back | yes | yes: approved, it goes on in «asks» | yes, the same |
| Session open elsewhere: seen in the list | yes, the hook | yes, the hook | yes, from agy's own list: Terminal, the Gemini app, the Antigravity app (`~/.gemini/antigravity`) |
| Session open elsewhere: write | yes, its inbox | yes, `codex queue` or held until it is free | **no**: two processes would write one conversation; the field says so |
| Session open elsewhere: permissions | yes, the hook | yes, the hook | **no**: agy has no hook this app uses; answer there |
| Session open elsewhere: questions, plans | yes, the hook | **no**: its hook has neither; answer there | **no**, answer there |
| «Остановить после шага» | yes | **no**: its hooks can't end an answer | **no** |
| From the phone and other computers: start, go on, write, model, effort, «asks» and «plan» | yes | yes | yes, where agy asks before it acts; else a sentence says why not |
| Background tasks, overnight, «Быстрый запрос» without a window | yes | yes | **no**: `agy -p` can't be held to rules; in Terminal |
| Limits | session, week | its windows | its quota |

**Without Claude Code** the app is complete: «Новая сессия» offers the installed agents, the last used first; the first start
asks for any service; the sessions' page shows Claude's tracking only where Claude is; the limit at the foot of the
main window is the main service's. With no agent at all «Новая сессия» says what it needs.

**Rights of a paired device** are as before: «asks» and «plan». An Antigravity session is started, gone on with or written into
from a device only while agy asks before commands and edits (`AntigravityAccess`, and its mode).

**Gemini CLI, looked at once** (0.73.0, 2027-01-02): `gemini --acp` speaks the same protocol (version 1, `session/load`,
pictures). With a personal Google account `session/new` is refused: «no longer supported… migrate to Antigravity». It
also offers `authenticate` with a Gemini API key, Vertex AI or a gateway; not tried, there is no paid key here. The process and
the protocol would be shared with `HostedAntigravity`, but not the rest: its conversations are other files, so reading, diffs,
the list, «open elsewhere» and the key's place would be new. Not a small addition. **Antigravity stays the Google way**;
Gemini CLI waits for people who ask for it with a key.

### The phone and every connected computer

The phone never talks to Claude. It is paired with AI Hub Bar on a computer and talks to it directly on the same network,
or through the relay, which only sees sealed frames. That computer sends its list, conversations and requests; a text
typed on the phone goes to AI Hub Bar there, which gives it to the session; Claude Code works on that computer. Another Mac
is a controller in the same way. So the computer must be on and awake with AI Hub Bar running, and a device can do in a
session what that computer itself can.

| From the phone or another computer | Today | After this spec |
|---|---|---|
| Start a session on any connected computer | yes: `session.start`, the hub's side on the Mac and Windows; since stage 2 by one «Новая» (⌘N on the Mac) with the computer first (picture 7) | the same, with the full field |
| Write into a session AI Hub Bar runs there | yes: `session.send` | the same, with the full field |
| Write into a session open there in the Claude app or Terminal | since stage 1, by the same `session.send`: the hub passes it to the inbox. A phone's app from before it still offers «Продолжить…» with a copy | the same |
| Go on with a closed session there | since stage 2, `session.resume`: a live session, in place | the same |
| Permissions | yes | yes |
| Questions, plans | questions, in sessions AI Hub Bar runs | in open sessions too (stage 4) |

It stays one Claude Code session throughout: the same id and the same file. Started from the phone and ended there, it opens
later in Terminal with `claude --resume`; whether the Claude app lists it was not checked. From the iPhone and iPad the
live pass over a real network is still to be done (STATUS), so «today» rests on the code and the Mac ↔ Mac pass of
2026-12-21.

### What stage 1 adds to the wire

Two optional fields; a device that doesn't know them behaves as before, so the Mac's side can go first.

- A row of `sessions` may say `inbox: true`: the session is open elsewhere on that computer and takes messages. `session.send`
  goes in as a message from AI Hub Bar; `reply {ok}` means the session's process took it, not that the agent has read
  it. `session.interrupt` and `session.end` stay `not_allowed`. Never together with `writable`.
- A line of `session.log` may say `via: "hub"`: the person's message that came in this way. It appears once the agent has
  read it, so a client shows its own «Отправлено» until then.

### Stage 2: going on and starting anywhere

- **On the wire.** A row of `sessions` may say `resumable: true`: closed, open nowhere the hub can see. `session.resume
  {session, text, when_limit?}` goes on with it as a session AI Hub Bar runs, with the same id and file. The row turns
  `writable` and `session.send` takes over. A hub from before never says `resumable`, so nobody asks it.
- **What counts as closed**, asked at that moment on the computer itself: no live process in Claude Code's own list of
  open sessions (`<config>/sessions/<pid>.json`), the hook's record says the session is over, AI Hub Bar neither runs it
  nor is about to, and no background task goes on with it. Both sources are needed: with two processes on one session,
  the end of one writes «ended» over the other (tried 2026-12-25). A session not known to be closed is refused.
- **Opened elsewhere afterwards** (the person clicks it in Claude or resumes it in Terminal): AI Hub Bar looks every few
  seconds and lets its own process go at once, even in the middle of an answer.
- **Another account's session** (its transcript under another config folder) goes on with that `CLAUDE_CONFIG_DIR`.
- **How far back**: the last ten closed Claude Code sessions of the past week, besides those that ended in the last 15 minutes; Codex
  only among the latter.
- **Permissions**: a session goes on with the permission mode of the settings, not with the one it had; what needs asking
  is asked by AI Hub Bar's cards.
- **A new session**: «Новая» on the Mac and the phone, the computer first. A computer reached only over SSH has no AI
  Hub Bar to run a session: it takes background tasks, as before.
- **Not in this stage**: «В отдельной ветке» for a session, and the parts of the full field (stage 5).

Tried again on 2026-12-25 with **codex-cli 0.180.0**: a plain `codex` is now a client of a background service
(`codex app-server --listen unix:// --managed-daemon`), and the service holds the thread, its lock included. So the
lock no longer names a window, and the hooks of such a session would record the service's pid and no `tty`
(read from the process tree; not seen with trusted hooks).

| Tried | What happened |
|---|---|
| Queue into a thread whose window is closed, while the service holds it | The service runs it with no window at once |
| Window closed in the middle of an answer | The answer goes on in the service, a queued message runs after it |
| Busy thread | A queued message runs after the whole answer |
| A thread with no window | The service drops it after about 60 s; a message queued then stays until it is opened again |
| `codex -c …` | No service: the window holds its own lock, as before |
| `/new` | Asks where to run the new conversation; until that is answered the window has the earlier one. Then both threads name the window until the earlier one is dropped, about 60 s |
| A second window on the same thread | The service keeps naming the first |
| `codex queue` with no service running | Does not start one |

**With the service** (`CodexDaemon`, `CodexWindows`, `CodexHeld`):

- **The window of a thread.** Each window serves its own tools to the service at `http://127.0.0.1:<port>/mcp`, the
  server `codex_tui` of `mcpServerStatus/list`. The window is the one process of this user named `codex`, with a
  terminal, that listens on that loopback port. AI Hub Bar does not connect to the port. Subagents' threads are not
  counted; two threads naming one window is a no.
  Only that server is asked for (`serverName`): asked for all of a thread's servers, the service reads its settings again
  and may connect to them (750 ms and 398 KB a thread on 0.180.0, 2 ms and 7 KB by name).
- **The service is only asked.** AI Hub Bar connects to `app-server-control/app-server-control.sock` in Codex's folder
  only when the socket is there and is this user's, checks the other end's user, and never starts, updates or stops
  the service. The methods: `initialize`, `thread/loaded/list`, `thread/read` without turns, `mcpServerStatus/list`,
  `thread/queue/delete`. 10 seconds to answer, off the main thread; every 10 s while there is an open Codex row, every
  5 s while such a conversation is on screen, every 3 s while a message waits. An unknown or missing field is a no, never a guess.
- **Busy means AI Hub Bar holds the message** (`codex queue` would run it even with no window). It is shown under the
  conversation with «Отменить», several keep their order, and before sending the window, the state and, for a device,
  the session's mode are read again. A window closed, or gone to another conversation, gives the text back with a line
  and a record in «Журнал». A quit keeps the texts (`codex-held.json`, 0600) and shows them as not sent at the next
  launch; nothing is sent by itself after a restart.
- **Without the service** the lock is the way, as above.
- **A row of the service's session** is over once no window shows its thread. A service that does not answer changes
  nothing.
- **A click on such a row** goes to its window: the row takes the window's `tty` and its `TERM_PROGRAM` (that one variable
  of the window's process), not the service's, whose own is wherever it was first started from.
- **A Codex window is not a local server**: it listens on a port, so «Локальные серверы» leaves every `codex` out and
  refuses to stop one.

Left, and not closed:

- The window can close between the check and `codex queue`: the service then runs the message with no window. A message
  still queued is taken back.
- An answer once started goes on after its window closes: that is Codex's own.
- A device that sent a message which then waited is not told when it does not go: the line and «Журнал» are on the Mac.
- About 60 s after a window closes, the thread is still «open elsewhere», and «Продолжить здесь» refuses.
- `codex_tui` is Codex's own detail, not a promise, and the service updates itself: a change there means no field.
- Rows still come from the hooks. Until they are trusted in Codex, a Terminal session is not in the list. 0.180.0 asks
  about them in each new window; «Continue without trusting» saves nothing. Sessions read from the service itself are
  a task of their own.
- Not tried live: a row put there by a trusted hook, `/new` in the middle of an answer, `/resume` inside a window.

### Stage 3, as built

- The sheet «Переписка» is gone: a click on a session shows its conversation in the main part, and the chosen one stays
  while its row turns into a request and back. A draft is kept for each session while the app runs.
- **Who and from where.** Claude Code writes down how each message came (`entrypoint`, `origin`). AI Hub Bar keeps the
  hash, the time and the device of what it sent (`sent.json`, 0600, never the text). A message with its mark and no such
  record is shown as another session's.
- A task's schedule, a background command's end and a shortened conversation's summary are quiet notes, not the person's words.
- On the wire: a line of `session.log` also says `via: "app" | "terminal" | "session"`, `name` and `of` (the call a
  result belongs to).

### Stage 4, as built

- The hook puts a question's options or the plan into its request (`questions`, `plan`), or says it is answered there only
  (`there_only`: a preview, a text too long, a shape not known). The answer goes back with the input unchanged but for
  `answers`; a plan is approved with its own input, or refused with what to change. A plain «Разрешить» answers neither:
  the app refuses it, and so does the hook.
- A session that acts without asking (bypass, or a mode before the plan that isn't known) is answered on this Mac only
  (`this_mac`): other devices see the question with «Ответьте там, где открыта сессия».
- On the wire: a request's `plan` (to 8,000 characters) and `there_only`; `approval.answer` with `plan: true` or `message`.

### Stage 5, as built

- **Checked on Claude Code 2.1.358** (2027-01-02, one short turn): `initialize` lists commands and models with their
  efforts, free of charge, at any time; `set_model`, `set_permission_mode`, `apply_flag_settings {effortLevel}` and
  `get_settings` answer at once; `--include-partial-messages` gives the text as it is written.
- The field: pictures (drop, paste, the clip; up to ten), files as `@path`, `/` for Claude Code's commands, menus for
  model, effort and mode, kept over a restart. What is written while it answers waits in a visible line on this Mac.
- **Modes offered: «asks», «accepts edits», «plan».** Nothing here switches permission prompts off.
- On the wire: a row's `field`, `session.field`, `session.set`. A paired device may choose a model, an effort and the two
  modes that ask (`default`, `plan`). «Accepts edits» is `not_allowed` from a device: it would let Claude act with fewer
  questions than today. Oleh decides whether it may.
- A message from a device goes in at once, as before. Pictures and files go from this Mac only.

### Stage 6, as built

- **Diffs** come from what Claude Code writes beside a result (`structuredPatch`, a new file's text, `bashEditDiff` of a
  command) and from Codex's `apply_patch`. Twelve lines, the rest on a click. A row of similar steps stays one line with
  «+21 −9»; opened, each step has its diff.
- **The strip** over the field: «2 из 5», the step under way, «в фоне: 2». It opens the details, where subagents and background
  commands are listed.
- What runs is read from the transcript: a call, its task id, and the notice of its end (`queue-operation`). What an
  earlier process of Claude Code left is not counted.
- **Stopping one** works where AI Hub Bar runs the session: `stop_task {task_id}`, checked on 2.1.358. Not for a subagent the
  answer waits for; «Стоп» ends that.
- On the wire: `diff` in a line of `session.log`, `session.work`, `session.stop_work` (a smaller right than
  `session.interrupt`, which devices have).

### Stage 7, as built

- «Остановить после шага» leaves an empty file named by the session in `stops/` (0700). The hook finds it when a step of that
  session ends, removes it and prints `{"continue": false}`. Pressed again before that, the button takes it back.
- **Checked on 2.1.358** (2027-01-02): no `Stop` event follows, so the hook itself writes that the session is free. After
  a failed step Claude Code ignores `continue` (`PostToolUseFailure`), and in a subagent it ends nothing: the note waits
  for the session's next finished step. An answer that ends by itself, a new message or an hour make it void.
- **Security.** The note can only end an answer. Its name must be a session id, nothing in it is read, and the hook
  prints nothing else. A session AI Hub Bar runs never looks at it.
- On the wire: a row's `stops_after_step` and `stopping`; `session.interrupt` on such a session means this.

## Security

- **Codex takes a queued message as the person's own**, under the permissions of that session. So a paired device (the
  phone, another Mac) may not write into a session with no sandbox unless its `approval_policy` is `untrusted`, or into
  one whose mode can't be read. Without a sandbox Codex 0.173.0 runs a command not marked dangerous with no question
  under `on-request` and the granular policy too (`render_decision_for_unmatched_command` in `core/src/exec_policy.rs`).
  A device may write when the policy is `untrusted`, or the sandbox is known to hold: `sandbox_policy.type` `read-only`
  or `workspace-write`, and a `permission_profile`, if there, `managed` with a `restricted` file system that does not
  give write access to the root. `danger-full-access`, `external-sandbox`, a `disabled`, `unrestricted` or external
  profile are no sandbox; where the two fields disagree the freer counts; neither field, or a value not known, is «can't
  be read». The mode is the newest `turn_context` or
  `thread_settings_applied` of the session's file, read from its end. It decides the row's `inbox` and is read anew at
  `session.send`. From this Mac's window such a session takes a message, and the line under the field says it does
  almost everything without asking. A mode changed while a message already waits is not looked at again.
  Tried on codex-cli 0.173.0: `thread/settings/update` writes `thread_settings_applied` at once, with no answer in
  between; the change through Terminal's own `/permissions` was not tried.
- **Codex's background service** is another program of this user, on a socket in Codex's folder. AI Hub Bar reads
  only the list, a thread's state without its turns and its tool servers, and takes back its own queued message. The
  address in an answer is taken only when it is loopback, and only to find the listening process; nothing is sent to it.
- **Antigravity** (`AntigravityAccess`). agy runs without a question under `toolPermission` `always-proceed` or
  `proceed-in-sandbox`, under a saved `allow` rule (`settings.json`, the shared `config.json`, a project's file) and when
  a `PreToolUse` hook answers `auto_approve`. A paired device writes only into a conversation where none of that can be
  true: any tool hook, of a plugin or of the folder, an unknown value, a file that doesn't read, or a conversation a
  Terminal window has had (its lock file is there; it may keep what was allowed «for this conversation») is «can't be
  told», and refused like «free». From this Mac it takes a message; where it is known to be free, a line under the field
  says so. AI Hub Bar always sets the mode `default`, offers only «allow once», and never changes agy's settings.
  A message that waited is checked again before it goes.
  **On a Mac with the «Data Agent Kit» plugin of Antigravity every conversation is refused to devices**: it installs a
  `PreToolUse` hook for all tools. Answering the permission cards from a device is not affected.
- **Never pretend to be the person.** The text goes as Claude Code's message from elsewhere, starting «From AI Hub Bar:»
  (into Codex too, whose own queue adds no mark).
  AI Hub Bar adds nothing that claims consent, presses no keys in other apps, and never runs a second process on an open
  session's file.
- **The token is not touched on the Mac.** macOS does not need it, so the hook does not read, store or log it. The hook stores only
  the socket's path in the session's record, which already holds its process id.
- **The right session.** Before writing: the path is a socket of this user, and the process at its other end
  (`LOCAL_PEERPID`) is the session's own `claude_pid`. Otherwise nothing is sent.
- **From another device** the rule of SPEC-remote-sessions holds: a paired device may write, pairing is the consent,
  «Отвязать» takes it back. The hub decides which way a text goes, never the device.
- **Only the person's own send.** No automatic message goes into a session through this: not from Lumen, a rule or MCP,
  without a decision of its own.
- **Hook answers carry one decision** for the one request shown, with the tool's input unchanged except the chosen
  answers. A request the card can't show whole is not answered from here.
- «Журнал» records who sent a message into which session and when, not its text. Files dropped on the field are read only
  on sending.
- **It may change.** The message's shape is observed, not promised. The app watches the conversation for the message and
  says when the agent did not visibly read it.
- **Sessions without permission prompts (bypass) are left out** of stage 1: Claude Code holds the message for an approval
  that the Claude app can't show.
- The model rule: Opus plans and checks the security of stages 1, 2, 4 and 7; Sonnet writes the code from this plan.

### Windows: how the token gets to the app (way C, Oleh's yes and built 2027-01-02)

On Windows a session's inbox is a named pipe, and a message needs the session's token
(`CLAUDE_CODE_MESSAGING_TOKEN`). Claude Code gives it to what it starts, so the hook has it and AI Hub Bar does not.
Whoever holds it can write into that open session as «another session» — no more than that: it answers no permission
(see above). It lives as long as the session's process.

| Way | For | Against |
|---|---|---|
| A. The hook writes it into the session's record | Simplest | In the open in a file: backups, sync, any program, a log sent for help. **No** |
| B. The hook writes it sealed with DPAPI (`dpapi.rs`), in a file of its own | Survives a restart of the app | Stays on disk after a crash; any program of the same Windows user can have it opened |
| **C. The hook hands it to the running app over a pipe; the app keeps it in memory only** | Never on disk, gone with the app or the session | After a restart of the app a session can't be written into until its next hook (a prompt, a tool call, an end of answer) |
| D. The app reads the environment of Claude's process | No hook | Reading another process's memory is what malware does: antivirus alarms, breaks with any update. **No** |
| E. No token: the hook itself brings the waiting text in its answer | The token stays where it is | Works only while the agent is busy; an idle session, the usual case, never gets it |
| F. Claude Code's own `*.key` file beside its registry of processes (seen on the laptop, never opened) | No hook | Undocumented, someone else's secret, may change any day. **No** |

**Chosen: C**, with these rules (`desktop/core/src/inbox.rs`, the hook's `hand_over`):

1. A pipe of its own, `\\.\pipe\AIHubBar-inbox-<user's SID>`, made with `FILE_FLAG_FIRST_PIPE_INSTANCE` (nobody can
   have taken the name first; if somebody did, the feature is off and says so), an access list with this user only, and
   `PIPE_REJECT_REMOTE_CLIENTS`.
2. The hook checks who listens before it says anything: `GetNamedPipeServerProcessId` → the program's path must be the
   `AIHubBar.exe` beside the hook. It opens the pipe with `SECURITY_IDENTIFICATION`, so the other end can't act as it.
3. The app checks who speaks: the client is the `claudepult-hook.exe` beside it, started by the `claude_pid` it names.
4. One line goes over: session id, process id, pipe name, token. No answer is needed; the hook waits at most 200 ms and
   never holds Claude up.
5. In memory only, one token for a session, wiped when its process ends. Never in a record, the log, «Журнал», a crash
   report or the phone protocol; its type prints as `***`.
6. Before each message: the process at the session pipe's other end is that session's `claude_pid`, as on the Mac.
7. The rest is the Mac's: only the person's own send, never a session without permission prompts, never an automatic one.

What this does not protect from: a program already running as the same Windows user can start a debugger on Claude
itself. B would not stop it either, and it could read more there than the token.

Found on the laptop (Claude Code 2.1.318, a throwaway session with its own config folder): hooks get both variables
already at `SessionStart`; the pipe is `\\.\pipe\LOCAL\cc-msg-<32 hex>`, the token 32 characters. The first line must be
`{"type":"auth","token":"…"}`, then the message as on the Mac. Without that line, or with a wrong token, Claude Code
closes the pipe at once; with the right one it stays open and says nothing, which is how AI Hub Bar tells them apart.

What follows from it:

- With the token Claude Code takes the message for one of the session's own children and would not hold it for approval
  in a session that skips permission prompts. So AI Hub Bar itself refuses such sessions, and those whose mode isn't
  known: the hook keeps `permission_mode` in the record (as the Mac's) and forgets it at a new `SessionStart`, which
  doesn't name it. A session just opened therefore takes messages from its first prompt on. A mode switched with
  Shift+Tab is known at the next hook, as on the Mac.
- The app holds the Claude process open while it keeps its token, so the process's number can't pass to another one.
- The pipe takes no program of lowered trust (a browser's sandbox).

## Stages, each its own PR

What a stage needs on the wire goes first, as a PR in the phone's repository; the phone's screens follow each stage.

1. **Write into an open session, from this Mac, the phone and other computers**, in today's «Переписка». The check on a
   throwaway session of the Claude app: done 2026-12-25. The hook stores the socket's path (hook format 8) and the permission mode;
   `SessionInbox` sends; the field with its sentence, «Отправлено» / «Дошло»; the hub's `session.send` uses the same way
   instead of refusing. The smallest step that gives what Oleh asked for.
2. **Go on and start anywhere**: «Продолжить здесь» on a closed session of any connected computer, as a live session; one
   «Новая» with the choice of computer, on the Mac and the phone. The hub checks that the session is open nowhere there.
3. **The conversation in the main part of the window**: the layout, the margin with who and from where, ⌘F, the details
   pane; the sheet goes.
4. **Questions and plans in open sessions**: the hook returns answers and the plan's approval; cards in place, and on the
   phone.
5. **The full field** for sessions AI Hub Bar runs: pictures, files, `＠`, `/`, model, effort, mode, the queue, text as it
   is written.
6. **Work in sight**: diffs under steps, the task strip, subagents and background commands.
7. **Stop after a step** in open sessions.
8. **Windows** catches up in sessions on the laptop. Its inbox is a named pipe that requires the token, so stage 1 there
   needed a security decision of its own, how the token gets from the hook to the app without being written in the open:
   «Windows: how the token gets to the app». Built 2027-01-02.

**Right after 0.18.0** (Oleh, 2026-12-25: later, but in the next plan), before the rest of the list:

- **Codex**: writing into a session open in Terminal through `codex queue` (taken out of stage 7), and a live check of
  going on with a closed one. Built 2026-12-25, see «Codex».
- **Antigravity**: built 2026-12-26 on this Mac (`HostedAntigravity`): among the agents of «New session» when `agy` is
  installed, and a closed conversation of the past week is gone on with from its window. Offered (at most ten) are only
  the ones a person had: those AI Hub Bar ran itself, and those agy titled and did not mark `non_top_level`, none in a
  temporary folder. On the Mac mini most of a week's conversations are `agy -p` runs of scripts and agents (92, about 4
  by hand): agy 1.6.4 marks its own `non_top_level`, earlier ones have neither the mark nor a title. A conversation
  another program ran over `agy acp` has no title and is not offered. A permission card shows the command, the file,
  else the tool's name with its inputs, never agy's or the model's words about the call. A message that doesn't go
  (the session ended or was let go, agy refused it, a device may no longer write) stays under the conversation with why,
  to copy. One written while a card waits is held there too (`HostedSessions.held`) and can be cancelled until the answer.
  A new conversation takes agy's default model; one gone on with gets its last model back where the transcript names it.
  Open elsewhere = another `agy` holds its database or its lock (this app's own processes left out); it is looked at
  before going on, before every message and every few seconds, and then AI Hub Bar lets go. Opening a conversation it
  runs in Terminal ends its process first. Gemini CLI has `--resume` and `--acp`, but Google refuses its sign-in for
  personal accounts.
  Built 2027-01-02: **the phone and other computers** (see «Every agent alike, on the Mac»), pictures, the plan card. Left:
  **writing into one open in Terminal** — not possible with agy 1.6.4.

Each stage: unit tests with fixtures from real lines, a look at the Debug copy in dark and light, 13 languages.

## Decisions (Oleh's)

1. **The way for sessions open elsewhere**: messages through the inbox, answers through the hook, with the limits above.
   **Oleh, 2026-12-25: yes, stage 1.**
2. **One throwaway session in the Claude app** for the check: done 2026-12-25 as stage 1's first step.
3. **Stages 3–8**: agreed by Oleh on 2027-01-02, by voice: all the code that is left, in parallel sessions; the session
   window was named to him as part of it. The Mac's stages 3–7 are one session's, stage 8 (Windows) another's.
