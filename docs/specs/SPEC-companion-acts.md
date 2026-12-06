# SPEC: the companion acts — commands by voice, the web, a memory of its own

Part three of [SPEC-companion.md](SPEC-companion.md), after [SPEC-companion-life.md](SPEC-companion-life.md). Asked
and agreed with Oleh on 2026-12-06, after a look at what earlier screen companions could do (the Office Assistant,
Microsoft Agent, BonziBuddy, Ukagaka, desktop pets, today's pets for coding agents):
- «по логике нам нужен функционал Джарвиса из Железного человека»;
- to «разрешаем ему действовать по голосу с устным подтверждением?» — «Да, снимай и допиши»: the rule «nothing runs
  from a spoken word alone» (SPEC-companion §5.2) is lifted, within §2 here;
- «А может ему вообще свою память сделать? Что он помнил все?» — §4.

Everything else here is **(proposed)**: Oleh agreed to the direction and the order of §8, not to the details. §9 holds
the questions.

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

- **The web.** «Искать в интернете» (off until switched on; said once what goes out): the question may be answered
  with the service's own search — Claude Code with only its web search and fetch tools allowed, an API service with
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
  говорили утром?» is answered from there.
- **What Claude Code knows.** A switch «Знать то, что помнит Claude Code» (off): the memory notes Claude Code keeps
  for the person's projects (`~/.claude/projects/*/memory/`) are read — never written — so what was said to Claude in
  a session is known to Lumen too. Read on this Mac only.
- **Where it lives.** On the Mac, not in a profile; in the `.aihubbar` file only when the person ticks it. Sent to the
  chosen AI service with a question, like the summary — said in plain words where the memory is switched on. Secrets
  are scrubbed on the way in, as in the summary.

## 5. Speaking first

- **«Пока вас не было».** After a break of 30 min or more with something to tell (a session finished or waits, a task
  failed, a limit reset): it waves (SPEC-companion-life §4.А) and offers one line in the bubble — «Пока вас не было:
  2 сессии закончили, одна ждёт. Рассказать?» — and tells only on a yes or a click. Never aloud by itself.
- **The morning.** The first return of the day (after the night hours): the same, with the limits and what is planned
  in the queues.
- **On the way out** (later): «что осталось?» — what still runs and what waits, when asked.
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
  Seeing the screen and the home's devices (HomeKit) are not in this spec: each is a permission and a risk of its
  own, to be asked about after the stages below.
- Speaks first (§5): it offers a line and waits.

## 8. Stages

Each stage is a PR (or a few) with its tests, merged when green; a beta on Oleh's word.
1. **Actions at once and after «Да»** (§2): the list, the check, the spoken and clicked confirmation, «Журнал»,
   «Действия» in settings. Tests: the three classes, a no on anything but a yes word, no action without the person's
   phrase, nothing with the screen locked.
2. **Finding out** (§3): the app's help with a question, the web behind its switch, the past from «Журнал».
3. **Memory** (§4): the folder, «Запомни» and «Забудь», the facts with a question, «Память» in settings; then the
   switch for Claude Code's notes.
4. **Speaking first** (§5): «Пока вас не было» and the morning.
5. **The smaller things** (§6): the remembered «no», reading aloud, sounds.

The phone (AIHubBar-mobile, SPEC-companion-phone) asks the Mac's Lumen through the hub: actions asked from the phone
are confirmed on the phone, by a tap; that part follows on Oleh's word.

## 9. Questions for Oleh

1. The middle class of §2 — is the list right, and should «Остановить все» be there or only by hand?
2. «Искать в интернете» — off until switched on, or on from the start?
3. The memory: is «asked aloud before it remembers» right, or should it remember by itself and show what it kept?
4. «Знать то, что помнит Claude Code» — wanted, and off or on by default?
5. Seeing the screen and HomeKit — after these stages, or not at all?
