# SPEC: the companion — a small character on the Mac's screen that you can talk to

Asked by Oleh on 2026-12-04: «Мы можем сделать "джарвиса" на экране мака как тамагочи? От нашей программы?», then
«Сначала спека». **Answered the same day** (§11): all three characters to a mock-up; voice — yes, and more: it answers
to its name and to any question, about the work or not; **before 1.0**; island or companion or both — the person
chooses; other computers — yes. The same day, from the mock-up: the character is **«Глиф»**, its name **«Люмен»**. Points still marked **(proposed)** are details Oleh
has not looked at; the character's look is chosen from the mock-up (§10, stage 0).

«Джарвис» is the working nickname in conversation only. JARVIS is Marvel's character, so the product gets its own name
and its own character.

## 1. What it is and why

A new optional module, **«Компаньон»** (working name, `ModuleKind.companion`): a small animated character that lives
on the desktop, always above windows, and shows with its mood and gestures what the agents and the limits are doing.
Click it — it says what happened and offers the one action that matters; drop a file on it — it offers the profile's AI
commands; call it by name — it listens and answers, by voice and in its bubble (§5).

Why AI Hub Bar needs it, beside the island at the notch (SPEC-notch.md):
- **The Mac mini has no notch.** The island there is only the pill, which appears for an event and is gone at rest.
  The companion is visible on any Mac, any screen, all the time.
- **At a glance, from across the room.** A sleeping, working or waving character reads faster than a ring and a dot,
  and it can sit where Oleh looks (the corner of the big LG monitor), not only at the top edge.
- **The tamagotchi part comes from real data, nothing invented.** It gets «hungry» when a limit runs out and «eats»
  when it resets; it «sweats» when the context or the Mac's memory is full. There is no care routine, no chores, no
  guilt: nothing dies, nothing needs feeding by hand.
- **The «Джарвис» part.** A voice in the room that knows what the agents, limits and computers are doing and can talk
  about anything else too.

The companion is **another face of the same events**, not a second panel: it reads the island's queue
(`NotchEventQueue`, SPEC-notch §3.2) and the same session, limit and resource stores the panel uses.

**Part of 1.0** (Oleh, 2026-12-04: «До 1.0»): stages 0–4 of §10 go into SPEC-1.0's plan; Windows and the phone (stage
5) on Oleh's word.

## 2. Where it sits and how the window works

- **Window.** The island's recipe (SPEC-notch §2): a borderless `NSPanel`, `.nonactivatingPanel` (never takes focus;
  the bubble's text field takes it only while typed into), transparent,
  `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`, SwiftUI inside
  through `NSHostingView`. Level `.floating` — above ordinary windows, below the menu bar and the island.
- **Size.** About 100 pt tall by default; «Размер»: small 78 · medium 100 · large 134 (it also follows «Масштаб
  интерфейса»; 40% up from 56 · 72 · 96 on 2026-12-05). The speech bubble grows beside it, up to ~360 pt wide.
- **Mouse.** Only the character's own shape and its bubble take clicks; everything around it passes through (the
  island's `NotchHostingView` hit-testing, reused). No Accessibility or Screen Recording permission.
- **Place.** Dragged anywhere with the mouse; it remembers the screen and the corner it is nearest to, so after a
  screen change it returns to the same corner of the same screen (or of the main screen if that one is gone). Default:
  the bottom right corner of the main screen, above the Dock.
- **Getting out of the way.** While something else is being dragged near it, it fades to 30 % and lets the drop
  through unless the drop is on it (proposed). «Спрятать на час» in its menu; «Компаньон» in «Быстрые переключатели»
  and in the panel's header, like «Скрыть остров».
- **Full-screen apps.** Hidden over a full-screen app on that screen, except for a permission request or «ждёт
  ответа» — the island's rule (SPEC-notch §5), the same `CGWindowList` check. Called by name, it appears there too.
- **Screen sharing and recording.** Nothing special: it shows like any window; «Спрятать» is one click.

## 3. Moods — what it shows, from which data

One mood at a time; the most important wins, in this order. Every mood is a short looping animation plus one entry
animation when it starts.

| Mood | When | Data it comes from | What it does |
|---|---|---|---|
| **Слушает** | it was called by name or its key is held (§5) | the voice part | turns to the person, an ear or a level meter glows |
| **Думает / говорит** | an answer is on its way or being spoken | the voice part | thinking dots, then the mouth or face moves with the speech |
| **Зовёт** | a permission request is open | `ApprovalFiles` (as the island, SPEC-notch §4) | waves with both arms, a «!» above; the bubble opens by itself with the request |
| **Ждёт** | a session waits for an answer | `Session.State.waiting` | turns to the screen, taps its foot; the bubble «ClaudePult ждёт ответа» for 6 s |
| **Застрял?** | an agent may be stuck | `NotificationKind.stuck` | scratches its head |
| **Потеет** | the context of a working session ≥ 85 %, or the Mac is short of memory or disk | `NotificationKind.context`, `.resources` | wipes its forehead; bigger drops the closer to the edge |
| **Голодный** | a limit ≥ 90 % (the one the menu bar shows) | the limits store, the same thresholds as `NotificationKind.limits` | slumps, holds its stomach; the bubble says when it resets |
| **Ест** | a limit just reset (it was ≥ 70 %) | the same store, the reset moment | eats something for ~3 s, then back to its usual mood |
| **Работает** | at least one session is running or a background task is going | `Session.State.running`, background tasks | types on a tiny laptop; with several, a small number on the laptop |
| **Радуется** | a session or a background task just finished | the island's «Сессия закончила», `background` | a short jump, then back; it carries the island's line «Готово: ClaudePult · 3/3 · 12 мин» |
| **Скучает** | nothing running, the Mac in use | — | looks around, blinks now and then |
| **Спит** | nothing running and no input for 10 min, or night hours | `CGEventSource.secondsSinceLastEventType` | sleeps, «z z z»; wakes up when called by name |

- **Other computers** (Oleh: yes). Sessions, tasks and limits of linked computers (SPEC-computers-relay,
  SPEC-remote-sessions) count too; their bubble line carries the computer's name and colour, and the voice can be
  asked about them (§5). A switch «Учитывать другие компьютеры», on by default.
- **Nothing invented.** No mood without a source. If a service gives no «waiting» signal (Antigravity), the companion
  does not guess.

### 3.1 Island, companion or both

Oleh: «Настраивает сам пользователь. И там и там.» Each kind of event (the island's list, SPEC-notch §3.2) has a choice
**«Где показывать»: «В острове» · «У компаньона» · «И там и там» · «Нигде»**, in one table in the companion's settings
(and the same table in the island's, so it is one setting seen from two places).
- An event shown in both: the island's banner and the companion's bubble appear together; an answer to a request in
  one closes it in the other (they read the same `ApprovalFiles`).
- An event not shown at the companion still changes its mood; only the bubble is left out.
- Defaults (proposed): on a Mac with a notch and the island installed — requests and waiting in both, the rest in the
  island; with no island — everything at the companion.
- Notifications keep their own switches (SPEC-notch §4: «вместо уведомлений» counts the companion as a place where the
  request is seen, when it is visible).

## 4. Talking to it with the mouse

- **Hover** — a tooltip with the summary line: «2 сессии работают · лимит 64 % · сброс в 16:40».
- **Click** — the bubble with the current event and its buttons, the same as the island's banner (SPEC-notch §3.2):
  «Открыть», for a request «Отклонить» / «Разрешить» with the island's guard (live after ~0.6 s and a pointer move;
  the companion is under the pointer more often than the notch, so the guard matters more). With nothing happening —
  up to three sessions and the limits, and the field «Спросить…» (§5).
- **Double-click** — «Быстрый запрос» (SPEC-quick-prompt), on the current profile.
- **A file dropped on it** — the island's file card (SPEC-notch §9, stage 5): the profile's AI commands and «Своя
  задача».
- **Right-click** — a small menu: «Спрятать на час», «Спрятать», «Размер», «Не слушать» (while the wake word is on),
  «Настройки компаньона…».
- **Answering requests** — only by an explicit click; ⌃⌥Y / ⌃⌥N act on a request the companion shows, as on the island,
  if they are switched on. The companion itself never allows anything.

## 5. Voice and conversation — the «Джарвис» part

Oleh, 2026-12-04: «Делать, ещё и настройки должны быть, чтобы он откликался на своё имя и отвечал на любые вопросы, как
по делу, так и нет». All of it is off until switched on in the module's settings; the first switch asks for the
microphone and speech recognition permissions, and nothing listens before that.

### 5.1 Calling it

- **By name.** The character's name is **«Люмен»** by default (Oleh, 2026-12-04); the person can rename it. With «Откликаться на
  имя» on, the Mac listens for the name **on the device**: `SpeechAnalyzer` with `DictationTranscriber` on macOS 26 and later
  (`SpeechTranscriber` has no Russian, Ukrainian, Polish, Arabic or Indonesian), `SFSpeechRecognizer` with
  `requiresOnDeviceRecognition` on macOS 14–15 and where the analyzer's model can't be had (a dedicated keyword spotter
  only if this costs too much energy, §7). Nothing heard before the name leaves the Mac or is kept.
- **By a key.** Hold a key (default ⌃⌥Space, changeable) — always works, also with «Откликаться на имя» off.
- **By typing.** The bubble's field «Спросить…»: the same conversation, without voice.
- After the name it turns to the person (mood «Слушает») and takes the phrase until a pause of ~1 s; «Имя, стоп» or
  Esc stops it. A wrong wake-up is cheap: if nothing follows the name within 4 s it goes back to its mood.
- **Not listening** while the screen is locked or asleep, during a call or screen sharing (proposed; to be checked how
  to tell a call reliably — the microphone used by another app), at night hours if «Спит ночью» is on, and while
  «Не слушать» is chosen. macOS's own orange microphone dot shows while it listens; the character shows a small ear.
- The name must be two or three syllables and not a common word, so it does not wake up from conversation; settings
  warn about a name that is too short.

### 5.2 Answering

- **Any question.** About the work («сколько осталось лимита?», «что сейчас делает сессия в ClaudePult?», «что
  нового на Mac mini?», «какая задача упала ночью?») and not about it («какая погода в выходные», «переведи фразу»,
  «расскажи анекдот»).
- **Who answers.** The AI service chosen for the companion (`AIService`, the same list as a profile's: Claude Code
  through `claude -p` on the person's subscription, or an API with the person's key — Anthropic, OpenRouter and the
  others in «Сервисы AI»), default — the current profile's. A quick model is the default for speech (latency matters
  more than depth); «Подробнее» in the bubble asks again with the bigger one (proposed).
- **What it knows about the work.** With each question goes a short read-only summary of the state: sessions (project,
  state, current action, last prompt's first line), background tasks, limits and their resets, linked computers and
  their sessions, today's «Журнал» headlines. No file contents, no transcripts, no keys. A switch «Рассказывать AI о
  сессиях» (on by default) leaves the summary out, and then it answers only general questions well.
- **No tools, no acting by itself.** The model is asked as the skill reviewer asks it (`SkillReviewer`: `--tools ""`,
  no settings, no MCP, an empty folder). When the answer means doing something («запусти тесты в ClaudePult»,
  «разреши запрос»), the bubble offers it as a button — «Отправить как задачу…» opens «Быстрый запрос» filled in, a
  request shows its own «Разрешить» with the guard. Nothing runs from a spoken word alone.
  **Lifted 2026-12-06** (Oleh: «Да, снимай и допиши»): an action from a fixed list may be done by voice, most after a
  spoken «Да»; an agent's request stays by hand — [SPEC-companion-acts.md](SPEC-companion-acts.md) §2. The web and the
  app's help with a question — §3 there.
- **Answer by voice and in the bubble.** The bubble shows the text as it comes; the voice reads it — `AVSpeechSynthesizer`,
  the best voice installed for the app's language (Premium / Enhanced if downloaded; Personal Voice if the person allows
  it). Long answers: the first two or three sentences are spoken, the rest is in the bubble with «Читать дальше».
  **«Чей голос»** (2026-12-05, Oleh: «Голос OpenAI»): «macOS» (default) or «OpenAI» — OpenAI's `gpt-4o-mini-tts` with
  the person's OpenAI key from «Сервисы AI», a voice of its list (marin by default), the speed applied on playback.
  What is spoken goes to OpenAI and is billed by OpenAI; pieces are fetched as soon as they are queued and played in
  order. Without the key, the network or on OpenAI's error, macOS says that piece and the rest, and OpenAI is tried
  again after a minute (the reason goes to the log, never the key).
  **«Gemini»** (2026-12-05, Oleh: «Gemini TTS»): Google's `gemini-3.8-flash-lite-tts` with the person's Gemini key from
  «Сервисы AI», a voice of its list (Sulafat by default), the same fallback to macOS as OpenAI's. Free within Google's
  free tier, where Google may use the text to improve its products; paid otherwise.
  **«Piper»** (2026-12-05, Oleh: «Piper»): free and offline — Piper's Russian voices Денис and Дмитрий (CC0; Ирина's
  licence is unknown, Руслан's non-commercial), spoken by sherpa-onnx's command-line tool (Apache-2.0) as a separate
  program, never linked in: its espeak-ng is GPL. Tool (sherpa-onnx v1.13.8, 20 MB; 2.x has no espeak-ng and reads no Russian) and voice (67 MB) are downloaded only on «Скачать голос»
  from k2-fsa/sherpa-onnx's GitHub releases, checked against the SHA-256 kept in the app and unpacked to
  `~/Library/Application Support/AI Hub Bar/Piper`; «Удалить голос» removes it (and the tool with the last voice).
  One piece is made at a time; until the voice is there, or in another language than Russian, macOS speaks.
  **«Supertonic»** (2026-12-06, Oleh: «добавить Supertonic 3»): free and offline, Supertone's Supertonic 3 (code MIT,
  weights OpenRAIL-M) through the same sherpa-onnx tool — one download (int8, 129 MB, SHA-256 `82fa96f9…c427`) with ten
  voices, «Женский голос 1–5» (`--sid` 0–4) and «Мужской голос 1–5» (5–9), «Женский голос 1» by default. It speaks 31
  languages, all of the app's: `--lang` is the app's language (pt-BR → `pt`); in another language macOS speaks. Eight
  flow steps, about five times faster than real time on the Mac mini (RTF 0.19 with two threads). When Gemini or
  OpenAI fall back, a ready Piper or Supertonic voice that speaks the language is taken before macOS.
  Commands and paths are not read aloud character by character.
- **A conversation** (2026-12-06): after an answer it listens for a follow-up without its name, and the bubble shows the
  conversation as a short chat — [SPEC-companion-life.md](SPEC-companion-life.md) §8–9.
- **A memory of its own** (2026-12-06): facts kept on the Mac, seen and removed by the person —
  [SPEC-companion-acts.md](SPEC-companion-acts.md) §4.
- **A short memory.** The last ~10 exchanges are kept in memory for follow-ups («а на Air?»), dropped after 10 minutes
  of silence or on «Забудь». Nothing is written to disk unless «Хранить разговоры» is on (Settings → «Компаньон» →
  «Память», off); then each question and answer go to «Журнал» (Oleh 2026-12-07: «В «Журнал», как в спеке» — the
  phone and Telegram `/journal` read it), keys taken out, the question up to 300 characters and the answer up to 1000,
  one conversation as one thread (`talk:` key). Kept talks of the last 7 days go with a question as DATA beside the
  work's records (alone when «Рассказывать AI о сессиях» is off), never the conversation under way; a phone's question
  is kept by that phone. Done 2026-12-07 (branch `feat/companion-keep-talks`).
- **Spoken events.** Apart from questions, chosen events can be spoken on their own: «Сессия в ClaudePult закончила»,
  «Claude просит разрешение: Bash» — by the tool's name, never the whole command.
- **Personality.** Short, friendly, a little dry, in the app's language; a system prompt with its name and manner, which
  the person can add to in settings («Характер») (proposed).

### 5.3 Privacy and cost

- **Beta, and the cost said at the switch** (Oleh, 2026-12-24): the module carries «бета», and switching it on asks
  first, «Включить» or «Отмена», in three short sentences: answers use the subscription's limits; a service on the
  person's API key that answers or speaks charges its rates, search included; moods and events are free —
  DECISIONS.md.
- Listening for the name is on the device; only the phrase after the name, the summary of §5.2 and the conversation so
  far go to the chosen AI service — said once, in plain words, when the voice is switched on.
- Every answer counts in «Экономика AI» like the app's other model calls, under «Компаньон».
- In «Журнал»: that a question was asked and which service answered (not the text, unless «Хранить разговоры»: then
  the question and the answer, «Прочее» in its filters).

## 6. The character

- **Our own.** Not a copy or a look-alike of any existing character, mascot or game (Clippy, Marvel, Tamagotchi's own
  creatures, Claude's or other companies' mascots).
- **The look follows design D** (SPEC-1.0, the graphite and glass of the main window): a small object made of the same
  materials, a soft glow for live state in the app's state colours (blue working, orange waiting, green done), so it
  sits well next to the panel and the island. Three directions went to the mock-up; **Oleh chose «Глиф»** (2026-12-04):
  1. **Глиф** — the ✦ of the menu bar grown into a small creature: a glass star with eyes; the most «ours».
  2. **Робот** — a small graphite robot with a screen for a face; the face shows the mood; closest to «Джарвис».
  3. **Капля** — a soft glass blob that changes shape; the least literal, the calmest.
- **How it is drawn.** Vector, in SwiftUI (`Canvas` and shapes), with springs for movement — no video, no sprite
  sheets, no third-party animation runtime (proposed; Rive or Lottie only if the mock-up proves SwiftUI cannot do it).
  Sharp at every size and «Масштаб интерфейса».
- **«Персонаж»** (2026-12-05, Oleh: «Да, добавь»): «Глиф» (default), «Робот» and «Капля» as a choice in Settings →
  «Компаньон» and its right-click menu, drawn from the mock-up's shapes; the name, voice, moods and what goes with
  them are the same for all — only the body, the face and where the things beside it stand differ (the robot's eyes
  and mouth glow on its screen; the drop slowly stretches and squashes). The name stays «Люмен» whichever it is.
- **«Искра»** (2026-12-05, Oleh: «Доработай одного» → «Искра», then «В приложение»): the fourth choice, an original
  graphite egg-shaped robot with a black glass visor, two light-strip eyes, floating hands and a light ring at the waist —
  drawn in real 3D by SceneKit (`SparkModel`, `SparkFigure`), the one exception to «Vector, in SwiftUI» above. Its lights
  take the mood's colour; the eyes blink, squint and close; the head turns, nods and tilts; it hovers, hops when happy and
  shakes when sweating. The `SCNView` draws a frame only when the `TimelineView` gives a new pose (no continuous
  rendering), takes no clicks, and the halo, the mood's extras and the bubble stay in the `Canvas` as for the others.
  The same pose twice draws nothing, the lights' materials are set only when their colour or strength changes, and
  SceneKit's own display link is held to 30 frames a second. Release, working mood, the same minute: ~2.5 % CPU (it
  was ~3.9 % in 0.17.0-beta.18), «Глиф» 1.5–3.7 %.
- **«Бит», «Скаут», «Чип»** (2026-12-06, Oleh sent three renders of white robots: «сделай это 3D модели. В качестве
  компаньона»): three more 3D choices after «Искра», our own takes on those looks, built the same way from SceneKit's
  shapes (`RobotModels.swift` on a shared `FigureModel`, which «Искра» now also uses). **Бит** — a big round white head
  with a wide black visor, two glowing rings for eyes, dark headphones, a collar and a blue tie, a light button on the
  chest, short arms with two claws. **Скаут** — a dark visor with two glowing discs, a ring of light in each ear, an
  orange core on the chest, a tablet in the left hand, sneakers with orange laces. **Чип** — big eyes in cyan rims,
  brows and a smile, cyan headphones and trim, a small screen on the chest, both hands up as if talking. They stand on
  their feet: the hover becomes a small bob and a hop; their arms open as the pose lifts the hands (happy, waving
  while working); the eyes and one or two lights take the mood's colour, the tie, the orange core and the cyan keep
  their own. Moods, halo, extras, bubble and the drawing rules (a frame only on a new pose, 30 fps cap) are as for
  «Искра».
- **Life on the screen** (2026-12-06): «Ретро», «Официант», «Пиксель» from cubes, actions, walking over windows and the
  Dock — [SPEC-companion-life.md](SPEC-companion-life.md).
- **Later** (proposed): the character's colour follows the profile's colour.

## 7. Energy

The island's rule (SPEC-notch §2): nothing runs on a timer at rest.
- The looping animation of a mood runs only while that mood lasts and only while the window is visible
  (`occlusionState`); «Спит» and «Скучает» use a slow loop (a blink every few seconds), drawn by `TimelineView` with a
  low rate, paused when the screen sleeps or the Mac is locked.
- Mood changes come from the stores' own updates; the «no input for 10 min» check is one timer, run only while the mood
  could become «Спит».
- **Listening for the name** is the one thing that runs all the time while it is on; it stops in the cases of §5.1. To
  be measured in its stage: CPU and «Energy Impact» with listening on, on the Mac mini and on the Air on battery. If it
  is too much, the plan B is a small on-device keyword model for the name only, with the transcriber started after it.
- Checks: with the companion at rest and listening off, CPU ≤ the app without it + 0.5 % on the Mac mini, no extra
  wake-ups on the Air on battery.

## 8. Settings

Settings → «Модули» → «Компаньон»:
- show it: on / off; on which screen (main · a chosen screen); size;
- moods: «Спит ночью» with the hours (default 23:00–08:00), «Учитывать другие компьютеры»;
- «Где показывать» per kind of event (§3.1);
- **voice and conversation** (§5): the name; «Откликаться на имя»; the key; the AI service and model; «Рассказывать AI
  о сессиях»; the voice and its speed; which events to speak; «Хранить разговоры»; «Характер»;
- «Сбросить место» — back to the default corner.

First install: no setup window; it appears in the default corner and its first bubble says «Я здесь. Перетащите меня
куда удобно» (proposed). The voice part has its own short first step when switched on (§5.3). In the setup assistant — a
tick «Компаньон»; the template «Разработчик с Claude» ticks it itself on a Mac with no notch (proposed).

Not in a profile and not in the `.aihubbar` file: it depends on the Mac and its screens, like the island
(SPEC-notch §6). The name and «Характер» are the exception — they travel with the settings file (proposed).

## 9. Accessibility, languages, what not to do

- **VoiceOver:** one element, «Компаньон: работает, 2 сессии»; a mood change is announced only for a request or
  «ждёт ответа», like the island. The bubble's buttons are labelled; its answers are read by VoiceOver when the
  companion's own voice is off.
- **Reduce Motion:** no loops and no jumps — the mood is a still pose, changed with a fade.
- **Increase Contrast:** an outline around the character and the bubble.
- Every text in the String Catalog, all the app's languages; it listens and speaks in the app's language (proposed: a
  separate «Язык разговора» if people ask).
- **Not to do:** private APIs; Accessibility or Screen Recording permissions; telemetry; sending what is heard before
  the name; the companion clicking, typing or allowing anything by itself; mini-games or chores to keep it alive; a
  second panel (the island's rule, SPEC-notch §8). Since 2026-12-06 it may do one of the app's own actions when told
  to (SPEC-companion-acts §2); clicking, typing and allowing a request by itself stay forbidden.

## 10. Stages

Each stage: a branch, the checks, an install, a live look on the Debug copy (memory: UI check before release), STATUS,
PR. Stages 0–4 are part of 1.0.

0. **Mock-up.** The three directions of §6 animated in an artifact page: each in its moods (Спит, Работает, Ждёт /
   Зовёт, Голодный, Радуется, Слушает / говорит), on a dark and a light desktop, at 56 and 96 pt, with the bubble. Oleh
   picks one; that becomes the character. **Drawn 2026-12-04:** https://claude.ai/artifact/5jpwPS7fpMYm6nrjnxBkdo — the
   three side by side in six moods, 56 / 96 / large, dark and light, with the bubble.
1. **The companion on the Mac.** The module, the window, dragging and the remembered place, the moods of §3 from this
   Mac's data, hover, click with the bubble and its buttons, double-click → «Быстрый запрос», the right-click menu,
   «Спрятать», settings §8 without the voice, Reduce Motion and VoiceOver, the energy check §7. Tests: the mood order
   from given states, the place after a screen change, the guard on «Разрешить».
2. **More of it.** «Где показывать» per event with the island (§3.1), files dropped on it, other computers, night hours,
   «Компаньон» in «Быстрые переключатели» and the panel's header, the assistant's tick. **Part 1, 2026-12-04 (branch `feat/companion-places`):** «Где
   показывать» per event — one table in both modules' settings, the companion's list `nil` until changed (its default
   follows whether the island is on); «Учитывать другие компьютеры» — sessions, requests and SSH computers' tasks, the
   bubble's lines with the computer's name. **Part 2, 2026-12-04 (branch `feat/companion-more`):** a file or folder dropped
   on Lumen — the island's card of the profile's AI commands in its bubble («Файл на Люмена — AI-команды» in its
   settings); the tile «Люмен» in «Быстрые переключатели» and a sparkle in the panel's header, both «Спрятать Люмена»;
   the assistant offers «Компаньон» on every Mac and the template «Разработчик с Claude» ticks it on a Mac without a
   notch. Left: «вместо уведомлений» counting the companion.
   **«Только у компаньона», 2026-12-07 (branch `feat/companion-leftovers-5`):** «Запросы и ожидание — только у
   компаньона» in «Где показывать» (off): while Lumen is seen on screen and shows that kind, the system
   notification of a request or a wait does not come; hidden, the screen locked or asleep — it comes as usual.
   The island's own switch works as before, and either one keeps the notification back.
3. **Conversation.** The field «Спросить…», the state summary, the AI service, answers in the bubble and spoken,
   follow-ups, buttons instead of actions, spoken events, «Экономика» and «Журнал». The key to talk (⌃⌥Space).
   Tests: the summary has no file contents or keys, an action is only ever a button.
   **Part 1, 2026-12-04 (branch `feat/companion-talk`), typed:** «Спросить…» in the bubble opened by a click; the
   summary (`CompanionTalk.summary`: sessions with their place, state, action and the task's first line, background tasks,
   limits; keys scrubbed; inside nonce markers as data); Claude Code (`claude -p`, no tools, an empty folder) or the
   Anthropic API with the person's key, as the skills ask, `claude-haiku-5-5` at low effort; the answer as JSON
   `{answer, task}`, a task only as «Отправить как задачу…» → «Быстрый запрос» filled in; the last ten exchanges for
   follow-ups, forgotten after 10 minutes or on «Забыть», never on disk; «Рассказывать AI о сессиях»; the API's tokens in
   «Экономика AI», a line in «Журнал». Left for part 2: the voice (`AVSpeechSynthesizer`), ⌃⌥Space, spoken events, the
   service and model picker («Подробнее»), «Характер», the moods «Думает / говорит», streaming the answer, «Экономика» under
   its own name.
   **Part 2, 2026-12-04 (branch `feat/companion-voice`), the voice:** Settings → «Компаньон» → «Голос», all off by
   default: «Отвечать голосом» (the first three sentences, without code, commands, paths or links —
   `CompanionSpeech.spoken`), «Озвучивать события» (the events that get a bubble here, queued, a request as «<project>
   просит разрешение: <tool>», never its command; quiet at night hours), «Говорить, удерживая клавишу» with the key
   (⌃⌥Space, ⌃⌥L or ⌃⌥M; a warning when the panel's key is the same) — the first switch asks for the microphone and
   speech recognition. Held: `SFSpeechRecognizer` on the device only (`requiresOnDeviceRecognition`; no recognition for
   the language — said in plain words), the bubble shows what it hears; let go: the text is asked like a typed question
   and answered aloud. `AVSpeechSynthesizer` with the best installed voice for the app's language (premium, enhanced,
   then default; the region wins a tie), «Проверить голос». The moods «Слушает» (a level meter), «Думает» (thought dots)
   and «Говорит» (the mouth and sound arcs) come before every other and show over a full-screen app. Esc or closing the
   bubble stops the voice. The release's entitlements get `com.apple.security.device.audio-input`. Left: the service and
   model picker, «Характер», streaming, «Экономика» under its own name, the voice's speed and choice, a real level meter,
   Personal Voice, the usage texts in other languages (Info.plist is Russian only).
   **The last three, 2026-12-07 (branch `feat/companion-plans-end`):** the meter of «Слушает» is real — the tap of the
   held key gives how loud the microphone hears about ten times a second (`CompanionSpeech.level(rms:)`, −50…−10 dB),
   and the four bars stand that tall; only the number leaves the audio thread, no sound is kept. «Говорить моим
   голосом» under «Чей голос: macOS» — the person's Personal Voice, asked of macOS once when switched on; it speaks
   only when there is one for the app's language, never by itself. The usage texts macOS shows when it asks for the
   microphone, speech recognition, Focus, the local network and Terminal are in all 13 languages
   (`InfoPlist.xcstrings`). Measured on the Mac mini (0.17.0-beta.35, «Откликаться на имя» on, «Ретро» walking
   «Живо», 50 s of `top`): 5–18 % of one core, 12 % on average — listening and the 3D figure together, not told
   apart. Still not done: not listening while the screen is shared (macOS gives an app no way to know), the same
   measurement on the Air on battery.
   **Part 3, 2026-12-04 (branch `feat/companion-character`):** «Разговор» → «Кто отвечает» — «Автоматически» (Claude Code,
   else the Anthropic key), Claude Code, Anthropic API or any API service with a key in «Сервисы AI» (its model from
   there; `APIClient` takes the instructions apart now — Anthropic's `system`, the others' first message); «Модель» for
   Claude — Haiku 5.5 (default), Sonnet 5.5, Opus 5.5; «Подробнее» in the bubble asks the last question again one model
   up with room for a long answer and replaces the short one; «Характер» — the person's words about tone, added after
   the rules (cut at 600 characters); «Скорость голоса»; the API's tokens marked `source: companion` and shown as «Из них
   «Компаньон»» under «Расход по API». Left: streaming the answer.
   **Part 4, 2026-12-05 (branch `feat/companion-stream`):** the answer streams from Claude Code (`stream-json` with
   partial messages) and the Anthropic API (server-sent events): the bubble shows the question and the answer's words
   as they are written (taken out of the unfinished JSON — `CompanionStream.answer(soFar:)`), and an answer said aloud
   starts at the first finished sentence, the rest queued as it comes, within the same three sentences and 320
   characters. Other API services still answer whole. Left: streaming from the other services.
   **The other services stream too, 2026-12-07 (branch `feat/companion-leftovers-5`):** an OpenAI-style service
   (OpenAI, Gemini, xAI, DeepSeek, a compatible server…) is asked with `stream` and `stream_options.include_usage`
   (`APIClient.stream`): the bubble shows the words as they come and the voice starts at the first sentence. A
   server that refuses the stream's fields (400, 422) or answers whole all the same is read as before.
   **Part 5, 2026-12-05 (branch `feat/companion-openai-voice`):** «Чей голос» in «Голос» — macOS or OpenAI (§5.2),
   with the voice picker and a note when no OpenAI key is stored. Not heard live yet: this Mac has no OpenAI key.
   **Part 6, 2026-12-05 (branch `feat/companion-piper-voice`):** «Piper» as the third choice (§5.2) — the voices, the
   download with its progress, the checksum and removal.
   **Part 7, 2026-12-05 (branch `feat/companion-gemini-voice`):** «Gemini» as the fourth choice (§5.2, Oleh: «Gemini
   TTS») — Google's `gemini-3.8-flash-lite-tts` with the person's Gemini key (`x-goog-api-key`), the voice picker (30
   ready voices, Sulafat by default), the manner in `speech_metadata.style`, a WAV answer or bare PCM wrapped as WAV.
   On Gemini's free tier Google may use the spoken text to improve its products — said in the help. The phone keeps
   its own voice. Not heard live yet: this Mac has no Gemini key.
   **Part 8, 2026-12-06 (branch `feat/voice-supertonic`):** «Supertonic» as the fifth choice (§5.2) — ten voices in
   one download, the app's language passed to the model.
4. **By name.** Listening for the name on the device, the cases it stops, renaming and the warning for a short name,
   the energy measurement of §7 (plan B if needed).
   **Part 1, 2026-12-04 (branch `feat/companion-name`):** Settings → «Компаньон» → «Имя»: the name (empty — «Люмен» in
   the app's language; a warning under two syllables or over four — `CompanionWake.warning`) and «Откликаться на имя»,
   off by default, its first switch asking for the microphone and recognition. `CompanionWakeListener`: the microphone
   open, `SFSpeechRecognizer` on the device only with the name as a contextual string, started afresh every 50 s and
   after each phrase so nothing heard piles up; the name found in the text a letter off at most for a word of five
   letters or more (`CompanionWake.phrase`), the phrase after it until a pause of 1.2 s, the name with nothing after it
   given up after 4 s; «<name>, стоп» stops the voice and closes the bubble. On the name: «Слушает», the voice stops, the
   bubble shows the phrase; the phrase is asked as a spoken question. Not listening: at night hours, the screen asleep or
   locked, hidden or «Спрятать на час», the talk key held, while it thinks or speaks (it would hear itself), while
   another app records from a microphone (Core Audio's process list, checked every 10 s, macOS 14.2+). A small ear by its
   side while it listens; «Не откликаться на имя» in its menu. The prompt calls it by its name. Left: the energy
   measurement of §7 with the permission given (Mac mini, the Air on battery), screen sharing, the name in the bubble's
   and the menu's texts (done in #998, #1001).
   **SpeechAnalyzer, 2026-12-05 (branch `feat/companion-speech-analyzer`):** on macOS 26+ the name is listened for by
   `SpeechAnalyzer` with `DictationTranscriber` (short-form, volatile results, frequent finalization; the name as a
   contextual string; the model kept lingering between rounds). The locale's model, if not on the Mac, is asked for
   once through `AssetInventory`; if it can't be had, `SFSpeechRecognizer` listens as before. The microphone's buffers
   are converted to the analyzer's format; rounds still start afresh every 50 s and after each phrase; a round that
   fails within 2 s waits before the next (`CompanionWake.quickFailure`).
5. **Elsewhere — on Oleh's word.** Windows (`desktop/`, a transparent always-on-top Tauri window with the same
   character drawn in the web view); the phone and iPad: a widget and Live Activity with the same moods, and the
   conversation in the mobile app (AIHubBar-mobile).
   **The phone, agreed 2026-12-05** (AIHubBar-mobile docs/SPEC-companion-phone.md, on Oleh's «Этап 5 на телефоне»): where
   it shows is the person's choice (over every screen, the top of «Обзор», off — off at first), drawn live, the Mac
   answers through the link, voice from the start (the phone's or the Mac's, OpenAI's included), the widget and the
   Live Activity's face. **The Mac's hub, 2026-12-05 (branch `feat/companion-hub`):** `companion {name, figure, answers,
   voice}` in the `hub` row; `companion.ask` answered by `CompanionController.answerAway` — the bubble's prompt, summary
   and «Характер» with the phone's conversation, the bubble untouched — in pieces (the whole text so far, at most four a
   second, `MobileAppState.stream`), one question at a time per pairing (`busy`); `companion.speech` through the Mac's
   OpenAI voice in 44 KB parts; «Журнал» says who asked, never the text. Windows answers both `not_allowed`.

**Where to check live.** The Mac mini with the LG monitor (no notch: the main case); the Air for the battery checks
and next to the notch's island.

## 11. Questions for Oleh

Answered 2026-12-04:
- the character — all three directions to the mock-up (§6, §10 stage 0);
- the voice — yes, with its name and any questions (§5);
- when — before 1.0 (§1, §10);
- island and companion — the person chooses per event, both is allowed (§3.1);
- other computers — yes (§3).

- the character — **«Глиф»**, the name — **«Люмен»** (from the mock-up and the list below).

The names that were proposed:
1. **The name** — Oleh: «Предложи варианты». The default name of the character (the person can rename it, §5.1); the
   module stays «Компаньон». Two or three syllables, not a common word in Russian or English, easy for the recogniser,
   ours (not a known product or character). Proposed:
   - **Люмен** (Lumen) — light, the glow of live state; fits «Глиф».
   - **Зефир** (Zephyr) — soft and calm; fits «Капля».
   - **Оникс** (Onyx) — the graphite of design D; fits «Робот».
   - **Кварк** (Quark) — small, quick, a little nerdy; fits any.
   - **Пульсик** — from «пульт», the app's own word, homely, tamagotchi-like; Russian only, other languages would
     get a translation.
