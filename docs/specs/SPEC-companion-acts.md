# SPEC: the companion acts — commands by voice, the web, a memory of its own

Part three of [SPEC-companion.md](SPEC-companion.md), after [SPEC-companion-life.md](SPEC-companion-life.md). Asked
and agreed with Oleh on 2026-12-06, after a look at what earlier screen companions could do (the Office Assistant,
Microsoft Agent, BonziBuddy, Ukagaka, desktop pets, today's pets for coding agents):
- «по логике нам нужен функционал Джарвиса из Железного человека»;
- to «разрешаем ему действовать по голосу с устным подтверждением?» — «Да, снимай и допиши»: the rule «nothing runs
  from a spoken word alone» (SPEC-companion §5.2) is lifted, within §2 here;
- «А может ему вообще свою память сделать? Что он помнил все?» — §4.

Oleh answered the five questions the same day (§9): «Остановить все» after a «Да», the web on from the start, it asks
before it remembers, Claude Code's notes on from the start, the screen and the home «сразу» — in this spec (§7).
Everything else here is **(proposed)**: details Oleh has not looked at.

## 1. What and why

Until now Lumen tells and shows: it knows the sessions, limits, tasks and computers, speaks, and offers a button when
an answer means doing something. The Jarvis of the films also **does** what it is told, **finds out** what it does not
know, **remembers** its owner, and **speaks first** when something matters. This spec adds those four, and three
smaller things the older companions had and Lumen lacks (§6).

What stays as it is: it does not look inside windows, move the person's windows or pointer, click or type for them
(SPEC-companion-life §7) — it acts only through AI Hub Bar's own commands, the ones the panel's buttons call.

## 2. Acting by voice

**A fixed list of actions, not a free hand.** The model still gets no shell, no files and no MCP. Its answer may carry
one action from a list the app knows — `{answer, action: {kind, …}}`, as it carries `task` today — and the app checks
it: an unknown kind, a project or a computer that does not exist, a missing field — nothing happens and it says so.

Three classes:

| Class | Actions | How it goes |
|---|---|---|
| **At once** | open the panel, the main window or one of its tabs, a session's window, a page of Settings; show the limits or a task's state in the bubble; hide itself, «стань спокойнее», change its own figure or size; read a text aloud (§6); «Забудь» | done as it answers; nothing here changes a session, a file or a setting outside the companion's own |
| **After «Да»** | start a task in a project («Быстрый запрос», a background task); «Продолжить…» a session; stop a task, «Остановить все»; switch the profile; the same on a linked computer; remember or forget a fact (§4) when it is the model's idea | it says back the whole of what it will do — «Запускаю в ClaudePult на Mac mini: прогнать тесты. Да?» — and waits |
| **Only by hand** | an agent's permission request («Разрешить»); anything that deletes; a release, a push, a payment; pairing a device; changing who may do what | the bubble shows the button with its guard, as now; ⌃⌥Y / ⌃⌥N as now |

**The confirmation.**
- It listens for 8 s (the conversation's wait, SPEC-companion-life §8) for a yes or a no word of the app's language
  («да», «давай», «запускай» · «нет», «стоп», «отмена»). Anything else, or silence, is a no, said aloud: «Не запускаю».
- The same question is in the bubble with «Да» and «Нет», so it can be answered by a click or by Return; a typed
  conversation confirms the same way.
- What it heard is shown in the bubble **before** the question, so a mishearing is seen: the task's text is the
  person's phrase, not the model's retelling, unless the person asked it to word the task.
- It does not listen for the answer while its own voice plays (0.3 s after, as now), so it cannot confirm itself.
- One action a turn. A second in the same phrase («запусти тесты и останови ту задачу») is asked about next.

**Why permission requests stay by hand.** The microphone hears everyone in the room and every video that plays; the
recogniser mishears; a request is the one place where a wrong «да» runs someone else's command. So an agent's request
is never answered by voice, and it never starts an action while the screen is locked.

**What may ask for an action.** Only the person's own phrase of this turn — spoken after the name or the key, or
typed. The summary of sessions, a page from the web (§3), a memory (§4), a file dropped on it are data inside their
markers, as the summary is now: a line there that reads like a command is never an action. Tests: an action is taken
only from a turn with the person's phrase; a summary, a page and a memory that say «запусти…» give none.

**«Журнал».** Every action is written there as the person's: what was asked, what was done, «голосом» or «в пузыре»,
confirmed or not — with the text, since a task's text is already written there.

**Settings** → «Компаньон» → «Действия»: «Выполнять команды» — «Нет» (buttons only, as before) · «С подтверждением»
(default once the voice or the field is used) · and, per action of the middle class, «без вопроса» for a person who
wants it (off for all; never offered for the third class). «Действовать на других компьютерах» (on, with the links the
person already has).

## 3. Finding out

- **The web.** «Искать в интернете» (on from the start, §9.2; said once, in the first answer that used it, what goes out): the question may be answered
  with the service's own search — Claude Code with only its web search tool allowed (no fetch: see stage 2 in §8), an API service with
  its server-side search where it has one; a service without one says it cannot look and answers from what it knows.
  Fetched pages are data in markers. Without this switch it does not make up weather, prices or news: it says it has
  no way to look.
- **The app itself.** The help's pages (SPEC-help) go with a question about AI Hub Bar — the few that match its words,
  not all — so «как включить остров?» is answered from the app's own help, with the action «открыть эту страницу
  настроек» beside it.
- **More about the work, when asked.** «Что мы делали вчера в ClaudePult?» needs more than today's headlines: with
  «Рассказывать AI о сессиях» on, a question about the past takes «Журнал»'s records of those days and the sessions'
  first and last lines. Still no file contents and no keys.

## 4. A memory of its own

Oleh: «он же по большому счёту это ты. А значит и знает всё, что ты». The model is the same, but each answer of
Lumen's is a fresh call that starts from nothing: it has no tools, sees no session of Claude Code and none of its
notes, and forgets the conversation after ten minutes. What it «knows» is only what the app puts in front of it. So
the memory is the app's to keep.

- **What.** Short facts, one a file, as Claude Code keeps its own: who the person is, what they work on, how they like
  to be answered, what was decided («релизы по вторникам»), what to remind about. Kept in
  `~/Library/Application Support/AI Hub Bar/Companion/Memory/` with an index; plain text the person can read and edit.
- **How it gets there.** «Запомни, что …» — at once. The model's own idea («запомнить, что вы работаете над 1.0?») —
  asked aloud, class «After «Да»» of §2, and never from a page or a session's text. Nothing is remembered silently.
- **How it is used.** The index and the facts that match the question go with it, in markers, as background that may
  be out of date.
- **Seen and removed.** Settings → «Компаньон» → «Память»: the list, each fact with its date, edit, delete, «Забыть
  всё». «Что ты обо мне помнишь?» reads it aloud. «Забудь, что …» removes after a «Да».
- **Conversations.** «Хранить разговоры» (SPEC-companion §5.2, off) keeps them in «Журнал»; with it on, «о чём мы
  говорили утром?» is answered from there. **Done 2026-12-07** (branch `feat/companion-keep-talks`, SPEC-companion §5.2).
- **What Claude Code knows.** A switch «Знать то, что помнит Claude Code» (on from the start, §9.4): the memory notes
  Claude Code keeps for the person's projects (`~/.claude/projects/*/memory/`) are read — never written — so what was
  said to Claude in a session is known to Lumen too. Read on this Mac only. **(proposed)** They go only to Claude —
  Claude Code or the Anthropic API, where they already are; with another service answering (OpenRouter, OpenAI…) they
  stay out until the person says yes once, in that service's own words: those notes were never given to it.
- **Where it lives.** On the Mac, not in a profile; in the `.aihubbar` file only when the person ticks it. Sent to the
  chosen AI service with a question, like the summary — said in plain words where the memory is switched on. Secrets
  are scrubbed on the way in, as in the summary.

## 5. Speaking first

- **«Пока вас не было».** After a break of 30 min or more with something to tell (a session finished or waits, a task
  failed, a limit reset): it waves (SPEC-companion-life §4.А) and offers one line in the bubble — «Пока вас не было:
  2 сессии закончили, одна ждёт. Рассказать?» — and tells only on a yes or a click. Never aloud by itself.
- **The morning.** The first return of the day (after the night hours): the same, with the limits and what is planned
  in the queues.
- **On the way out**: «что осталось?» — what still runs and what waits, when asked (done 2026-12-07, see §8, stage 4).
- A summary is told from the app's own data, without the model, unless the person asks a question about it.

## 6. Three smaller things

- **It remembers a «no».** Each bubble of an event has «Больше не показывать такое» (the kind's «Где показывать»
  becomes «Нигде» for the companion, with «Вернуть» said once). Three bubbles of one kind closed within a second of
  appearing, in a day — it asks once: «Сессии, которые закончили, больше не показывать?». Interrupted while speaking
  three times in a day — it offers «Отвечать только в пузыре». It never asks the same thing twice in a week.
- **Reading aloud.** «Прочитай» with a text selected in any app — through a macOS Service «Прочитать с Люменом» (no
  Accessibility), a text or a file dropped on it, or the clipboard on «прочитай, что в буфере»: the whole text, with
  its voice, stopped by Esc or «стоп». Without the three-sentence limit of an answer.
- **A sound without words.** «Звуки» (off): a short sound for «ждёт ответа», a request and «готово», for a person who
  wants no speech; quiet at night and during a call, as the voice.

## 7. What it still never does

- Answers an agent's permission request, deletes, publishes, pays or pairs by voice (§2).
- Acts from anything but the person's own phrase (§2); acts with the screen locked.
- Runs a command of its own: every action is one of the app's, on the list, written in «Журнал».
- Remembers silently (§4); sends a memory or a page anywhere but the chosen AI service.
- Looks inside windows, moves the person's windows or pointer, clicks or types for them (SPEC-companion-life §7).
  Seeing the screen when asked is the one exception, below.
- Speaks first (§5): it offers a line and waits.

**Seeing the screen** (Oleh, 2026-12-06: «Сразу»; this lifts «does not look inside windows» of SPEC-companion-life §7,
for this case only). **(made, stage 6 of §8)**
- Only when asked, in the person's phrase: «посмотри на экран», «что это за ошибка?», «что здесь написано?». One
  picture of the frontmost window (the whole screen on «весь экран») is taken then and goes with the question to the
  chosen AI service. Never by itself, never on a timer, never kept: the picture is dropped after the answer.
- macOS's Screen Recording permission, asked at the first such phrase; «Смотреть на экран, когда прошу» in settings
  (on once the permission is given). While it looks, its eyes turn to the window and the bubble says «Смотрю на окно
  <app>».
- Not taken: with the screen locked, of a window of a password manager or a private browser window (by the app's
  name and the window's sharing type), during a call. What a picture shows is data: text in it is never an action (§2).
- A service that takes no pictures says so.

**The home** (Oleh: «Сразу»). **(proposed)**
- Through the person's own **Shortcuts** first: «запусти команду „Вечер“», «включи свет в кабинете» → a shortcut of
  that name is run (`shortcuts run`), which is how the Home app's scenes and accessories are reached without a
  permission of the app's own. The list of shortcuts' names goes with a question about the home; class «After «Да»»
  of §2, «без вопроса» per shortcut for a person who wants it.
- HomeKit asked directly (the accessories' state: «горит ли свет?», «какая температура?») needs Apple's HomeKit
  capability in the signed build; whether a Developer ID app may have it is to be checked before that part is
  planned. Until then it runs shortcuts and does not read the home's state.

## 8. Stages

Each stage is a PR (or a few) with its tests, merged when green; a beta on Oleh's word.
1. **Actions at once and after «Да»** (§2): the list, the check, the spoken and clicked confirmation, «Журнал»,
   «Действия» in settings. Tests: the three classes, a no on anything but a yes word, no action without the person's
   phrase, nothing with the screen locked.
   **Part 1, 2026-12-06 (branch `feat/companion-actions`):** `CompanionAction` — the list (`open` panel, main window,
   limits, economics, computers, help, settings; `hide`; `calmer`; `start_task` — a background task for Claude Code in a
   project of this Mac; `stop_all`; `switch_profile`), checked against the projects, profiles and running tasks; the
   model names it in `action` / `target` beside `answer` and `task`, and is told of actions only with «Выполнять
   команды» on (Settings → «Компаньон» → «Голос»: «Нет» · «С подтверждением», the default). What changes something
   waits: the bubble says it back whole with «Да» and «Нет», a spoken «Да?» is listened for even with «Продолжать
   разговор без имени» off; a yes word alone is a yes, spoken anything else or silence is a no («Хорошо, не делаю»),
   typed anything else is the next question, the bubble closed drops it. Nothing with the screen locked; a kind not on
   the list does nothing. «Журнал»: «<name>, команда голосом / в пузыре / отменена: …». Left for part 2: a session's
   window, «Продолжить…», stopping one task, linked computers, «без вопроса» per action, the heard phrase shown
   before the question, Return for «Да», the phone.
   **Part 2, 2026-12-06 (branch `feat/companion-actions-2`):** `open_session` — a session's window, at once, by its
   name in the summary («AIHubBar», «AIHubBar · Air»); `stop_task` — the one running task of a project, after «Да»
   (two in a project: it does not pick one); `start_task` on a linked computer — the model's `computer` field, only a
   computer that is linked, online, has Claude Code and allows background tasks, and only a project it has; it says
   «Отправляю на <computer>…» and tells how it went when the answer comes («Запущено на …»; when that computer asks
   first — a limit, a busy folder — «Новая задача» opens filled in to answer it). «Без вопроса» in Settings, a tick
   per kind (a task started, a task stopped, «Остановить все», a profile), none ticked at first. Return in the empty
   field is a «Да». The heard phrase is the conversation's own line above the question. Left: «Продолжить…» a
   session (its questions about an open session and the limit need a place in the bubble), SSH computers (done
   2026-12-07, «SSH computers» below), the phone.
   **«Продолжить…», 2026-12-07 (branch `feat/companion-continue`):** `continue_session` — «продолжи сессию Cantero:
   добавь тесты», «напиши в AIHubBar, чтобы…»: the model names a session from the list «take a message from here»
   (one AI Hub Bar runs on this Mac or, with «Учитывать другие компьютеры», on a linked one; an ended Claude Code or
   Codex session of this Mac or of a linked computer) and the message in `task`. Always after a «Да» with the message
   said back whole; no «Без вопроса» for it. Then: `session.send` into a running one, the session started again here
   with the message for an ended one of this Mac, `session.continue` for an ended one there. When that computer asks
   first (the session is open there, a limit), Lumen says its question and where to answer — it never picks «копией»
   or «после сброса» itself. A session open in a terminal is named as such and not written into. Left: the hub's
   question answered in the bubble; SSH computers (done 2026-12-07, below: opened, not written into).
   **SSH computers, 2026-12-07 (branch `feat/companion-ssh-computers`):** `computer` may name a computer added
   over SSH («Компьютеры», SPEC-remote-tasks): `start_task` there goes the stage 1 way — the helper's `run`, `claude -p`
   in the project's folder with this Mac's background rules — only when it answers over SSH now, has Claude Code,
   allows background tasks, and has that project (not the home folder); after «Да» unless «Без вопроса» is ticked for
   a task started, «Отправляю на …», then «Запущено на …» or «Не запустилась на …: …»; «Журнал» gets the command and
   the task sent, as for a linked one. A computer both linked and added over SSH goes through the link (the same
   computer id, else the same name); the SSH way only when the link takes no task now. A computer that takes no task
   is named to the model all the same, so the answer is why — «не на связи», «нет Claude Code», «фоновые задачи ещё
   не разрешены» — not «не нашёл». Sessions: `open_session` already opened an SSH computer's session (Terminal over
   ssh); `continue_session` into one goes through the link when that computer is linked too, and otherwise Lumen says
   it can't write there from here — the helper has no command to write into a session or continue one, and none was
   added. «Скрипты голосом», listed beside SSH computers among the leftovers, is in no spec: the nearest thing is the
   app's «Быстрые команды» buttons with a shell script, which Lumen does not run (it runs macOS Shortcuts by name);
   whether a voice may start a shell script is Oleh's to decide, not built.
   **The question in the bubble, 2026-12-07 (branch `feat/companion-leftovers-3`):** any Claude Code or Codex
   session of a linked computer can be named now; when that computer answers `session_open` («Сессия открыта …
   Продолжить копией?»), its words are said and the same message as a copy becomes the next action waiting for a
   «Да» (`propose`) — «Нет» or anything else drops it, the open session is never touched. A limit's question is
   still answered by hand at the session.
   **The reminders' list, private windows in more languages, 2026-12-07 (branch `feat/companion-leftovers-8`):**
   Settings → «Компаньон» → «Напоминания» lists what is set, each with «Убрать» (by hand, no question). A private
   browser window is told by its title in every language of the app, not only English, Russian, German, French and
   Spanish (`CompanionSight.privateMarks`), so its picture is not taken there either.
   **Reminders, «повтори», the voice's speed, 2026-12-07 (branch `feat/companion-leftovers-7`):** `remind` —
   «напомни через 20 минут проверить деплой»: the minutes from now (the prompt gives the time, so a clock time can
   be counted) and the person's words, a week ahead at most, 20 at most, 200 characters each, keys taken out
   (`CompanionReminders`); set at once and said back («Напомню: 18:40 — проверить деплой.»), kept in the app's
   settings on this Mac between launches. At the time the bubble says «Напоминание: …» (aloud with «Отвечать
   голосом»); hidden, locked, asleep — it waits and is said when the person can see it. «Что осталось?» lists them;
   `cancel_reminders` drops them all after a «Да». `repeat` says the last answer once more without asking the model
   again; `voice` — «говори быстрее» / «медленнее», a step of «Скорость голоса». `open` takes the main window's
   sections too: sessions, skills, journal.
   **The Mac's own switches, a project, a session, 2026-12-07 (branch `feat/companion-leftovers-6`):** five more
   kinds. `switch` — the dark appearance on or off, the screen locked, the display off, and (when installed)
   Telegram's notifications and the island: a fixed few of «Быстрые переключатели», the state asked for named in
   the target («dark_mode on»); the tiles that delete or unmount (the trash, the disks) are not among them and
   have no name the model could give. `keep_awake` — «не засыпай час» / «пока не скажу» / «можно спать», with
   «Не спать» installed. `start_session` — a new Claude Code session in a project from the list, run by the app,
   with a first message or without one; its window comes forward. All three only after a «Да», none with «Без
   вопроса». `open_project` and `open_terminal` — the project's folder in Finder or Terminal in it, at once, like
   a window. `stop_task` in a project where several run: the one whose own words the phrase names («останови ту,
   что про тесты»), and only if it is one — otherwise it asks which.
   **A limit's question, 2026-12-07 (branch `feat/companion-leftovers-5`):** when that computer answers `limit` —
   to «продолжи сессию …» or to a task started there — its words are said and the next action waiting for a «Да»
   is the same one *after the limit's reset* (`when_limit: after_reset`; «Продолжу сессию … после сброса лимита: …
   Да?», «Запущу на Air в … после сброса лимита: … Да?»). «Сейчас, несмотря на лимит» is never offered by Lumen:
   that stays a choice made by hand. Another question (a busy folder) still opens «Новая задача» filled in.
2. **Finding out** (§3): the app's help with a question, the web behind its switch, the past from «Журнал».
   **Done 2026-12-06 (branch `feat/companion-finds`):** `CompanionFinds`. *The help:* the question's words (four
   letters and more, without endings) against the help's pages — a word of a title counts for three, of the text for
   one, a page needs three; the two best go with the question as data, each under its id. Two actions done at once:
   `open_settings` (the Settings page that help page is about) and `open_help` (the page itself). *The past:*
   «Журнал»'s records of the last 7 days, the newest 40 (120 with «Подробнее»), a line each — when, what, the
   project, who if not the person at the Mac, the title's first line, how it ended; under «Рассказывать AI о
   сессиях», keys taken out. Sent with every question, not only one about the past: telling such a question in
   thirteen languages would be a guess. *The web:* «Искать в интернете» in Settings → «Компаньон», on. Claude Code
   gets one tool, `WebSearch` (`--tools WebSearch --allowedTools WebSearch`); the Anthropic API gets its
   server-side `web_search_20250305`, three searches at most, and the answer's shape is then asked for in the
   instructions only (a search's citations do not go with a fixed shape); if the organization has web search off (a
   400), the question is asked again without it. **No fetch tool**, unlike §3 says: a fetched address could carry
   the summary out, a search's query goes only to the search. Other API services have no search yet: the model is
   told so and says it cannot look (OpenAI and Gemini search since 2026-12-07, below). What is written before a
   search is dropped from the answer. The answer names its
   sites («Источники: …», hosts only, three at most, only when a search was really made); the first searched answer
   says once what went out and where the switch is. Pages are data: an action still comes only from the list and
   what changes something still waits for «Да». A phone's question gets the help, the past and the web too, without
   actions. Left: sessions' last lines for the past, the help has no page about the companion itself.
   **Done 2026-12-07 (branch `feat/companion-search-openai-gemini`):** `CompanionWebSearch` — OpenAI and
   Gemini search too, each with its own server-side tool and only at its own address (a proxy or another server put
   behind the same name in «Сервисы AI» gets the plain question). OpenAI: the Responses API (`/v1/responses`) with
   the one tool `web_search`, `max_tool_calls` 3, `store: false`; the text is the messages' after the last
   `web_search_call`, and the links its `url_citation`s put into the text are cut out. Gemini: the native
   `generateContent` (the OpenAI-style endpoint has no search) with `google_search`, the key in `x-goog-api-key`; the
   model's thoughts are not the answer; it has no cap on searches. «Searched» comes from the service's own records
   (`web_search_call`, `groundingMetadata`), and «Источники: …» from its citations, not from the answer's `sources`:
   OpenAI's citation addresses, Gemini's chunk titles (its addresses are Google's redirects; a title that is not a
   site's name is skipped). The same rules as Claude's otherwise: no fetch, the shape asked in the instructions, three
   sites at most, the first searched answer says what went out, pages are data. A 400 or 404 (an older model, search
   off for the account) → asked again the plain way. Such an answer comes whole, not as it is written. Left: the other
   services still cannot look — xAI's search needs its own tools API, not the chat completions the app asks it
   through, and OpenRouter is only a «Совместимый с OpenAI» server here; checked with recorded answers only, not with
   a live key yet.
3. **Memory** (§4): the folder, «Запомни» and «Забудь», the facts with a question, «Память» in settings; then the
   switch for Claude Code's notes.
   **Done 2026-12-06 (branch `feat/companion-memory`):** `CompanionMemory`. A fact is a file
   `Companion/Memory/<UTC date-time>-<slug>.md` holding one line (300 characters at most, keys taken out), with
   `MEMORY.md` as the index; 200 facts at most, the same words kept once. Two actions: `remember` — kept at once only
   when the person's own phrase has a remember word of the app's language or English («запомни», «remember»), else
   asked «Запомнить: «…»? Да?»; after a web search always asked, whatever the phrase (a page must not plant a fact);
   `forget` — by the fact's number in the list given, always after «Да». Neither has «Без вопроса». The app itself
   says «Запомнил: «…».» / «Забыл: «…».». All facts go with a question while they are 40 or fewer, past that the ones
   its words match and then the newest; numbered, with the day kept, as data that may be out of date. «Что ты обо
   мне помнишь?» is answered from that list. Settings → «Компаньон» → «Память»: «Помнить» (on), the facts with their
   dates — edited in place, removed one by one, «Забыть всё…», «Показать в Finder». «Знать то, что помнит Claude
   Code» (on): the `MEMORY.md` indexes under `~/.claude/projects/*/memory/`, 8 projects touched last, 30 lines each,
   6000 characters in all, links and keys taken out — read only, and sent only when Claude Code or the Anthropic API
   answers. A phone's question gets the facts and the notes too, without the actions. Left: the one-time yes that
   would let another service have Claude Code's notes (they simply stay out), «Хранить разговоры», the facts in the
   `.aihubbar` file, Claude Code's notes of profiles with their own config folder, the notes' full files (only the
   indexes go).
   **Other accounts' notes, 2026-12-07 (branch `feat/companion-leftovers-2`):** the notes are read from the main
   `~/.claude/projects` and from `<config folder>/projects` of every Claude account added in Settings; a project
   two accounts have notes about is taken from the one touched last. The facts in the `.aihubbar` file are left
   out on purpose: a settings file from someone else must not plant facts.
   **The yes for another service, 2026-12-07 (branch `feat/companion-leftovers-3`):** «Давать заметки Claude Code
   и другим сервисам» in «Память» (off): only with it on do the notes go with a question to a service that is not
   Claude Code or the Anthropic API.
   **The notes in full, 2026-12-07 (branch `feat/companion-leftovers-5`):** a note whose line in a `MEMORY.md`
   index is named by two or more of the question's words goes with it in full — the two best, 1500 characters each,
   without the front matter, links' addresses and keys; only a plain file of that very `memory` folder (a link out
   of it is not followed). They go where the indexes go: to Claude, or to any service with «Давать заметки Claude
   Code и другим сервисам» on. «Хранить разговоры» is not built: «Журнал» is read by the phone and Telegram too,
   so where a conversation's text may go is Oleh's to say first.
4. **Speaking first** (§5): «Пока вас не было» and the morning.
   **Done 2026-12-06 (branch `feat/companion-speaks-first`):** `CompanionAwayClock` and `CompanionAway`. Away is a
   locked or sleeping screen, or no keyboard and pointer for 5 minutes; a check that comes half an hour after the one
   before means the Mac slept. Back after 30 minutes or more, Lumen reads «Журнал» from the moment the person left:
   background tasks that finished well, tasks that failed or ran out of time, sessions that ended; adds the sessions
   waiting and the permission requests open now, and «Лимит обновился» when the shown limit fell by 20 points or
   more. With something to tell it waves and shows a card — «Пока вас не было», a line a kind with its count,
   «Не надо» and «Рассказать» — never aloud. «Рассказать», or a yes typed or spoken, puts the telling into the
   conversation (the names too, five a kind at most, keys taken out; aloud only when asked by voice or with
   «Отвечать голосом»); anything else drops it, and so do three minutes without an answer. *The morning:* the absence
   began before the night's end («До», 7 by default) and it is before 14:00 — the card says «Доброе утро» and adds the
   limits and what waits in the queues with its time. All from the app's own records, no model; if the person then
   asks about it, the telling goes to the model as DATA between the markers, like the rest. Not over an event, a
   conversation, a break reminder, a full-screen app, at night or during a call: held for ten minutes, then dropped.
   One switch, «Рассказывает, что было без меня» (on), in «Поведение». Left: «on the way out»; a limit's reset is
   told only for the limit the menu bar shows; an app started in the morning has no evening to count from, so the
   first morning after a restart is a plain return.
   **A restart and every limit, 2026-12-07 (branch `feat/companion-leftovers-3`):** the moment the person was last
   seen at the Mac is kept once a minute; an app started 30 minutes to 3 days after it counts that time as an
   absence, so the morning after a restart or an update is a morning. Every limit shown — Claude's and the other
   services' rings — is remembered on leaving, and the card's telling names each that fell by 20 points:
   «Лимит обновился: Claude · Сессия (5 ч); Codex · 5 часов».
   **«Что осталось?», 2026-12-07 (branch `feat/companion-what-is-left`):** the action `what_is_left`, done at once —
   the model names it on «что осталось?», «что ещё работает?»; the app tells from its own state (`CompanionLeft`):
   the permission requests open, the sessions waiting and working by their place, the background tasks running
   (other computers' with «Учитывать другие компьютеры»), the queues; or one line that nothing is left. The model's
   own words are not put beside it, and the telling goes on in the conversation as DATA. Left: it is not offered by
   itself when the person leaves (a locked screen has no one to tell).
5. **The smaller things** (§6): the remembered «no», reading aloud, sounds.
   **Done 2026-12-06 (branch `feat/companion-small-things`):** `CompanionHabits`, `CompanionSound`,
   `CompanionReading`. *The «no»:* an event's bubble (not a permission request, which stays until answered) has a
   «⋯» button — a click closes it, its menu has «Больше не показывать такое»: the kind leaves the companion's list
   («Где показывать»), and the first time the bubble says where to bring it back. Three bubbles of one kind closed
   within 3 seconds of appearing (the spec's one second is shorter than a click), in a day — a card asks once,
   «… — больше не показывать?»; the voice cut off three times in a day (its name, «стоп», Esc) with «Отвечать
   голосом» on — «Отвечать только в пузыре, без голоса?». «Да» / «Нет» by button or by phrase; the same thing is not
   asked again for a week. The counts are kept in the app's preferences. *Reading aloud:* the macOS Service
   «Прочитать вслух с AI Hub Bar» for a text selected in any app (no Accessibility), a text dragged onto Lumen,
   «Прочитать вслух» on the card of a dropped text file (up to 1 MB, UTF-8 or UTF-16), and the action
   `read_clipboard` on «прочитай, что в буфере» — done at once, the clipboard is read by the app and never shown to
   the model. The whole text, 20 000 characters at most, in pieces of whole sentences (600 characters, as a cloud
   voice takes them); Esc, «стоп» or a click away stops it. Not with the screen locked. *Sounds:* «Звуки» (off) in
   «Голос» — a system sound for a request (Ping), «ждёт ответа» (Pop) and «готово» or a background task (Glass),
   for the kinds shown at the companion; not at night, not during a call, and not together with «Озвучивать
   события». (The Service's name is in every language of the app since 2026-12-07, `ServicesMenu.xcstrings`.)
   Left: the Service's name in the menu is in Russian only and does not carry the companion's own name; a
   PDF or a Word file is not read; a paid cloud voice reads a long text at its usual price — nothing warns of that.
   **Documents, 2026-12-07 (branch `feat/companion-reads-documents`):** «Прочитать вслух» on a dropped PDF (PDFKit,
   page by page up to the 20 000 characters it reads) and on .docx, .doc, .rtf and .odt (the system's reader, the
   type given by the extension — never guessed, so no HTML reader runs), up to 30 MB, taken out off the main thread.
   A locked PDF or a scan without text: «В этом файле нет текста, который можно прочитать вслух.» Left: Pages
   documents, a scan's text by recognition, the price warning for a cloud voice.
   **Scans and the price, 2026-12-07 (branch `feat/companion-leftovers-2`):** a PDF without text has its first 10
   pages recognized by Vision on this Mac, and a picture of a text (.png, .jpg, .heic, .tiff) is read the same way;
   a picture with nothing written is said to have no text. A text of 1000 characters and more read by a paid voice
   (OpenAI, Gemini) says so in the bubble with the count: «Читаю вслух голосом OpenAI (знаков: 4200) — сервис берёт
   за них плату». Left: Pages documents; the count is a word, not a question before reading.
   **Pages and the question, 2026-12-07 (branch `feat/companion-leftovers-4`):** a Pages document (.pages, the one
   file or the old folder kind) is read from the preview it carries — the PDF inside when it was saved with one,
   else the picture of its first page, recognized on this Mac; the bubble says that only the preview is read. Its
   own format has no reader in the system, so the rest of a long document is not read. A text of 1000 characters and
   more with a paid voice is now asked about first: «Прочитать вслух голосом OpenAI (знаков: 4200)? Сервис берёт за
   них плату.» with «Читать» and «Не надо»; a typed or spoken yes, or Return in the empty field, reads it, anything
   else drops it, and nothing is sent to the voice before that.
6. **The screen when asked** (§7). **Done** (`feat/companion-screen`): the action `look_screen` — the model names it
   when the person's phrase asks to look or asks about what is on the screen; the app then takes one picture of the
   frontmost window of another app (the main screen on «весь экран», without the app's own windows and those never
   taken) with ScreenCaptureKit, fits it to 1568 px, and asks the same question again with the picture — with no
   actions and no search in that second question, so nothing the picture says can start anything. The picture goes
   inside the message itself (the API's image block; Claude Code by `--input-format stream-json`, still with no tools)
   and is never written to disk. Not taken: «Смотреть на экран, когда прошу» off, the screen locked or asleep,
   another app using the microphone (a call), a service other than Claude Code or the Anthropic API, a password
   manager's window (by bundle id and name), a private browser window (by its title) or one its app keeps out of
   pictures — each with its own line instead of a guess. Screen Recording is asked at the first such phrase. «Журнал»
   gets «посмотрел на окно …». Left: its eyes do not turn to the window; with «Действия» set to «Нет» it cannot be
   asked to look; a private window is known by its title only, in the browsers' common languages; «Подробнее» on
   such an answer is answered without the picture.
   **The head, 2026-12-07 (branch `feat/companion-eyes-to-window`):** while the question with the picture is on its
   way, a 3D figure's head is turned to the middle of the window taken (of the screen, for «весь экран») instead of
   following the pointer, and goes back when the answer is there. The flat «Глиф» has no head to turn.
   **«Подробнее», 2026-12-07 (branch `feat/companion-leftovers-2`):** an exchange answered with a picture is marked
   (`CompanionExchange.looked`); «Подробнее» on it takes a picture again — straight away, without the first
   question, still with no actions and no search — and when no picture can be taken now it is told in more detail
   from the words alone.
   **«Действия» «Нет» and the flat figures, 2026-12-07 (branch `feat/companion-leftovers-4`):** with «Действия»
   set to «Нет» and «Смотреть на экран, когда прошу» on, a look can still be asked for — the prompt then offers the
   one action `look_screen` and the app takes nothing else from the answer (`Known.onlyLook`), no lists of projects
   or profiles go with the question. The flat figures («Глиф», «Робот», «Капля») turn their eyes to the window
   while the question with the picture is on its way. «Открой панель» only opens: asked twice, the panel stays.
7. **The home** (§7): shortcuts by name; HomeKit's state after the check of the capability. **Shortcuts done**
   (`feat/companion-home`): the action `run_shortcut` — the names of the person's shortcuts (`shortcuts list`, read
   behind and kept for 5 minutes, 150 at most) go with a question as DATA; the model names one, the app takes only a
   name that is in the list (the same, or the only one that fits) and runs it with `shortcuts run` after a «Да».
   «Запускать быстрые команды» in settings (on), and «Быстрые команды без вопроса» — per shortcut, by name. How it
   ended comes as one more line («выполнена» / «не выполнилась»). The shortcut's name is in «Журнал», not in the
   text log. **Not done:** HomeKit's state («горит ли свет?») — it says it cannot read it; whether a Developer ID
   app may have the HomeKit capability is still to be checked.
   **A shortcut's answer, 2026-12-07 (branch `feat/companion-shortcut-answer`):** the home's state without HomeKit —
   a shortcut that ends with a text (the Home app's «Get the state of…» and a text out) writes it to `shortcuts run`'s
   output; the app takes a text only (UTF-8, no control characters, 6 lines and 400 characters at most, keys taken
   out) and says «Команда «…» ответила: …» instead of «выполнена». The model is told that a shortcut may answer and
   names one for a question about the state only when its name plainly fits; the answer stays in the conversation
   as DATA. Still after a «Да», unless that shortcut is ticked «без вопроса». HomeKit itself stays not done: on
   macOS the framework is for Mac Catalyst apps, not for an AppKit app signed with Developer ID.

The phone (AIHubBar-mobile, SPEC-companion-phone) asks the Mac's Lumen through the hub: actions asked from the phone
are confirmed on the phone, by a tap; that part follows on Oleh's word.

## 9. Questions for Oleh

Answered 2026-12-06:
1. The middle class of §2 — is the list right, and should «Остановить все» be there or only by hand? — **«Да»**: the
   list stands, «Остановить все» after a «Да».
2. «Искать в интернете» — off until switched on, or on from the start? — **«Включен»**.
3. The memory: asked aloud before it remembers, or by itself? — **«Спрашивай»**.
4. «Знать то, что помнит Claude Code» — wanted, and off or on by default? — **«Включи сразу»**.
5. Seeing the screen and HomeKit — after these stages, or not at all? — **«Сразу»**: read as «in this plan, without
   asking again» — stages 6 and 7 of §8, after the five.
