# SPEC: the companion's life on the screen — actions, windows, the Dock, conversation

Part two of [SPEC-companion.md](SPEC-companion.md). Asked and agreed with Oleh on 2026-12-06, in this order:
- the figures: «Давай попробуем Ретро и эти два, отрисуй их поплотнее» (two renders of his: a floating white robot with
  a tray, a pixel robot with a helmet), then «Давай последние три и все три режима»;
- what it does: «предлагай действия … Все варианты», then «Окей, все оставляем» — every action of §4 stays;
- what it never does (§7): «Полностью согласен» — it does not move the person's windows or pointer, click for them or
  look inside windows;
- «расписать, что он будет делать, как он будет делать, чтобы пользователь мог сам настроить» (§10);
- the answers animated, a conversation kept without calling it again after each answer, and a comic bubble with small
  circles leading to it (§8, §9).

Points marked **(proposed)** are details Oleh has not looked at; §13 holds his answers of 2026-12-06 («Так, отвечаем на
вопросы … Начинай»).

## 1. What and why

Lumen stops being a figure that stands in its corner and becomes a small creature that lives on the screen: it walks
along the bottom of the screen and the Dock, stands and sits on windows, climbs their sides, hangs under them, hops over
the Dock's icons, knocks on the glass. Its moves carry meaning first: a session waiting for an answer — it goes to that
window and knocks; a task done — it jumps. Random walks are a choice of the person's, not the default (§10).

The rest of SPEC-companion stands: its moods (§3 there), the bubble's buttons, the voice, the energy rule (§7 there:
nothing runs on a timer at rest), what it may never do (§9 there).

## 2. The figures

Three new choices in «Персонаж», drawn from cubes («voxels»), our own takes on the looks Oleh chose:
- **«Ретро»** — an old TV for a head (a framed screen with the face, two knobs, a speaker grille, two antennas), a cream
  body with a panel of pixel lights, a backpack, jointed arms and legs. Walks with a waddle.
- **«Официант»** — floats (no legs): a wide round head with a black visor and smiling eyes, a spring for a neck, an egg
  body with a small screen on the chest, thin dark arms; a tray with a cup in one hand, a red towel over the other. Flies
  instead of walking.
- **«Пиксель»** — a white helmet with a dark face and two tall eyes, headphones, a dark suit with a light chest, light
  boots. Runs and jumps far; over long distances it falls apart into pixels and gathers again where it goes.

How they are made:
- A part (head, body, each arm, each leg) is cubes on a grid of 0.022 of its height, built in code from boxes, balls,
  rods and cylinders, and turned into **one mesh of its outer faces only** with a colour per cube — one draw call per
  part and material. Balls are shaded in four steps by their own roundness, as a pixel drawing is, or they read flat
  from the front. The eyes are a part of their own, just in front of the face, so they blink.
- **Rendered small and scaled up without smoothing** (proposed: a third of the box's pixels): sharper pixels, and a
  fraction of the cost; no multisampling. The other 3D figures keep theirs.
- The eyes and one or two lights take the mood's colour (as «Искра»); the rest keeps its own colours.
- «Глиф» stays the default; «Робот», «Капля», «Искра» stay. «Бит», «Скаут», «Чип» leave the picker but stay in the
  code, to be animated later (§13.1); a person who has one chosen keeps it, shown in the picker until they pick another.

## 3. How it moves: parts, poses, actions

- **A skeleton of parts on hinges:** body, head, eyes, each arm (and hand), each leg. A pose says each hinge's angle and
  the body's place and lean; it is worked out from the time, as now (`FigurePose`), so it is exact, testable and stops
  when the window is hidden.
- **Elbows** (2026-12-06): an arm is an upper arm on the shoulder's hinge and a forearm on the elbow's; a pose gives
  each elbow's bend. «Ретро» and «Пиксель» have them; a figure without an elbow ignores the bend.
- **Its laptop** (2026-12-06): while a session works a figure that can sit sits with the laptop on its knees and types.
  It is put away the moment it walks, climbs, rides or is carried: it never stands on it and never moves with it.
- **A window's corner** (2026-12-06) is a move of its own: hang on the edge, pull up, a leg over, stand. A window is
  left by its side the same way backwards (over the corner, down the side by hand); by a jump only where the top's end
  is open.
- **Actions over the mood.** An action (§4) is a few key poses with eased moves between them (a jump: crouch, take off,
  the top, land, squash, stand) or a cycle from a formula (a step, a climb, a swing). The mood's pose is underneath: it
  walks while «Ждёт ответа» with its lights pulsing orange.
- **Its window moves with it.** The companion's panel is moved along the action's path by the same clock; the figure
  turns where it goes (3D turns for free; the flat figures slide and hop, §4.Б).
- **Physics is a formula,** not an engine: a jump and a fall are arcs; a throw keeps the pointer's speed; a landing
  squashes, the head lags a little.
- **Frames only while something moves:** up to 30 a second during an action, none at rest. A walk is short (seconds),
  then it stands again.
- **«Уменьшить движение»**, night hours, a full-screen app, a call, the screen locked: no walking or jumping — it stays
  where it is and only changes its mood, as now.

## 4. What it can do

Marked **(AX)** — needs the system's Accessibility permission, which AI Hub Bar already asks for «Раскладка»; everything
else needs no permission.

**А. On the spot, between things.** Stretches, yawns, looks round; scratches its head, looks at its watch, taps a foot;
sits with its legs hanging; lies down and curls up to sleep; waves when the person comes back (the screen unlocked or
after a break); while the person types a lot it moves to the corner of the screen and sits quietly.

**Б. Moving.** Steps, runs when it is urgent; jumps — a crouch before, a squash after, a double jump or a somersault
when happy; falls with a tumble and an «ой», then dusts itself off; climbs up and down an edge; hangs by its hands,
swings and drops; rides a window the person drags, holding on and looking round. Each its own way: «Ретро» waddles,
«Официант» flies, «Пиксель» runs and over long distances falls into pixels and gathers again.

**В. Other apps' windows.** Stands and walks on a window's top edge, sits on its title bar; climbs its sides; hangs under
its bottom edge; peeks from behind its edge (half hidden); leans over the top edge into the window as if reading what
the agent does; falls when the window is moved, minimised or closed; hops onto the window the person makes active;
knocks on the window that waits for the person (a terminal with a session waiting for an answer).

**Г. The Dock, the desktop, the menu bar.** Walks along the Dock's edge and the menu bar's lower edge; sits beside AI Hub
Bar's own item in the menu bar; (AX) hops over the Dock's icons and sits on an app's icon; (AX) knocks on the icon of
the app where a session waits; (AX) sits on a project's folder on the desktop while a session runs in it; on a MacBook
with a notch it dives into the island when an event goes there and jumps back out (SPEC-notch).

**Д. The glass and the pointer.** Knocks on the glass — turns to the person, knocks, a ripple runs over the screen;
breathes on the glass and draws a face with a finger that fades; follows the pointer with its eyes; jumps aside when
the pointer rushes at it; gives a high five when the pointer touches its palm.

**Е. The person.** Swings its legs while carried; thrown with a swing, it flies in an arc and lands; catches a file
dropped on it and «digests» it (the drop's card as now, now with its animation); hides during a call; falls asleep at
night.

**Ж. The work** — §5.

**З. Each its own.** «Ретро»: static on its screen when stuck; «switches channels» — the face gives way to the event's
symbol or the limit's percentage for a moment; straightens its antennas when listening. «Официант»: brings a cup after
long work — a reminder to take a break (§10); wipes the screen with its towel; bows when a task is done. «Пиксель»:
falls into pixels and gathers elsewhere; jumps in eight-bit style with sparks when happy; straightens its headphones
when listening.

## 5. Events → actions

| Event | What it does |
|---|---|
| A permission request | runs to the session's window (or, AX, its app's icon) and knocks, then turns to the person; the bubble with «Разрешить» as now |
| A session waits for an answer | sits on that session's window swinging its legs, glancing at the person |
| An agent works | sits on the terminal's window typing on its laptop |
| A task done | a jump or a somersault; «Официант» brings the tray; «Ретро» shows a tick on its screen |
| Stuck or an error | scratches its head, spreads its arms |
| A context nearly full | sweats, fans itself |
| A limit near its end | sits sadly on the Dock's edge |
| A limit reset | eats |
| A computer or a phone connects | waves towards the edge of the screen |
| Called by name | turns, comes closer to the middle of the screen |
| Speaking | gestures (§8) |

**Which window is the session's.** A session's terminal app is known from its hooks (the app that runs `claude`/`codex`:
Terminal, iTerm, Ghostty, Warp, VS Code, Cursor…, kept with the session); the window is that app's frontmost window on
the screen, or the one whose title has the project's folder name when titles are readable (AX). When unsure, it goes to
the app's icon (AX) or knocks on the glass where it stands. It never guesses a window of another app.

## 6. Reading the screen

- **Windows:** `CGWindowListCopyWindowInfo` with `.optionOnScreenOnly` — each window's bounds, layer, owner and order,
  no permission needed (titles are not read without Screen Recording, and are not needed). Counted: ordinary windows
  (layer 0), on screen, at least 200 × 120 points, not AI Hub Bar's own, not full-screen. A top edge is a perch only
  where no window above covers it; it walks along the visible parts.
- **How often:** read once before an action; while it stands on a window, again 4 times a second to follow the window
  and to fall when it goes (proposed); never at rest on the desktop. With AX on, the system's window-moved notifications
  replace the polling for the window it stands on.
- **«Behind» is drawn, not real:** its panel always floats above other windows; peeking from behind an edge cuts the
  figure along that edge.
- **The Dock and the menu bar:** their edges from the screen's `frame` and `visibleFrame`; the Dock's icons (AX) from
  the Dock process's accessibility list (positions and app names); desktop icons (AX) from Finder's desktop.
- **The pointer and typing:** `NSEvent.mouseLocation`; how long since the last key press, from
  `CGEventSource.secondsSinceLastEventType` — no permission, no keys read.
- **Several screens:** it can walk to another screen along a shared edge; it lives on the screen of its place (SPEC-
  companion §2) and comes back.

## 7. What it never does

- Moves the person's windows or pointer, clicks or types for them. (Doing one of the app's own actions when told to,
  since 2026-12-06, is not this: [SPEC-companion-acts.md](SPEC-companion-acts.md) §2.)
- Looks inside windows: no Screen Recording, no window pictures; what happens comes from AI Hub Bar's own events.
  (Since 2026-12-06 one picture of a window when the person asks it to look — SPEC-companion-acts §7; its walks and
  moods still read nothing.)
- Goes into the window where the person types: within 3 s of a key press it keeps off the frontmost window and does not
  start an action there.
- Stands under the pointer; takes clicks around itself (only its shape and its bubble take the mouse, as now).
- Walks or jumps with «Уменьшить движение», at night, over a full-screen app, during a call, with the screen locked.
- Covers the menu bar, the notch or the Dock's icons when the pointer goes there: it steps aside.

## 8. Conversation

**A conversation, not single questions** (Oleh: «он должен выдерживать контекст, а не, ответив на первый вопрос, он
отключается, надо заново нажимать, звать»):
- After it answers, **it keeps listening for a follow-up without its name** for a few seconds (8 by default, §10): the
  ear and «Слушаю…» show; a phrase then goes on the same conversation. It starts listening 0.3 s after its own voice
  stops, so it does not hear itself.
- The conversation ends by silence for those seconds, by «спасибо», «хватит», «всё», «стоп» (and the app's language's
  own), by Esc, or by a click away from the bubble. Then the name or the key is needed again.
- Typed: the field keeps the focus after an answer, so the next question is typed at once.
- **The bubble shows the conversation:** the last exchanges as a short chat (the person's lines on the right, its own on
  the left), scrolling; the answer being written grows in it. The memory is as now: the last 10 exchanges, dropped after
  10 minutes of silence or on «Забудь».
- During a conversation it does not walk away; an event that would send it somewhere waits until the conversation ends
  (a permission request still shows in the bubble at once).

**Answers animated:**
- **Thinking** (the model writes): looks up, taps its chin; the bubble's circles hold three dots that pulse (§9).
- **Speaking:** the face follows the voice's loudness — «Ретро»'s screen shows a moving mouth line, «Официант»'s chest
  screen talks, «Пиксель»'s eyes flicker; the loudness comes from the audio it plays (OpenAI, Gemini, Piper,
  Supertonic) or, for macOS's voice, from the synthesizer's buffers or its word marks.
- **Gestures by the sentence:** a question — tilts its head, opens a palm; an exclamation — hands up; a list — counts on
  its fingers; a long answer — a step to the side and back; the end — a small nod.
- **Listening:** leans in, nods while the person speaks (the microphone's level), straightens its antennas or
  headphones.

## 9. The bubble

- **Like a comic's:** a rounded bubble with a tail of three small circles, smaller towards the character's head (Oleh:
  «эти кружочки такие, как будто кто-то говорит в комиксах»). The circles are for the conversation only — while it is
  spoken to, thinks and answers (§13.3); its other bubbles (events, a permission, a reminder) keep today's look. The circles follow its head as it moves, and the bubble
  goes to the side with room (as now, above or below, and now left or right).
- While it thinks the bubble holds three pulsing dots; the answer replaces them as it is written.
- It moves with the character; during a conversation the character stays (§8), so the bubble does not chase it.
- The look follows design D: the panel's glass and text, the mood's colour in a thin edge.

## 10. Settings

Settings → «Модули» → «Компаньон», a new group **«Поведение»**, and the same choices in its right-click menu
(«Поведение» ▸), so the person changes them on the figure itself (§13.2):
- **«Гуляет по экрану»:** «Нет» · «Спокойно» — only when something happens (§5) · «Живо» — also by itself now and then.
  Default «Живо», «Иногда» (§13.2).
- **«Как часто»** (with «Живо»): «Редко» · «Иногда» · «Часто».
- **Where:** «По низу экрана и Dock» · «По окнам» · «По значкам Dock и рабочего стола» (asks for Accessibility when
  switched on) · «В остров у чёлки» (on a Mac with a notch and the island on).
- **«Возвращаться на место»:** after a walk it goes back to where the person put it (on by default), or stays where it
  ended.
- **«Ходит к окну, которое ждёт»** (on): the event walks of §5.
- **Little things**, each on by default: «Стучит по экрану», «Рисует на стекле», «Следит за курсором», «Даёт пять»,
  «Машет, когда я вернулся».
- **«Не мешать, когда печатаю»** (on): §7's rule about the frontmost window; off — it may still sit there, never in
  front of the pointer.
- **«Напоминать о перерыве»** — get up, walk a little, as a fitness tracker does (§13.4): off · every 1 h · 1.5 h ·
  2 h of work; default every hour. Work is time with keyboard or pointer use and no pause of 5 min or more; a pause that
  long starts the count again. The reminder is a line in the bubble («Пора встать и пройтись») with «Готово» and
  «Позже» (15 min); later «Официант» brings its cup and the others show their own sign. Not at night, during a call,
  over a full-screen app or while it is spoken to; checked once a minute only while it is on screen and the reminder is
  on. (Focus / «Не беспокоить» is not read: that needs a permission of its own.)
- **Conversation:** «Разговор без имени после ответа» (on) and how long it waits: 5 · 8 · 15 s; «Жесты при разговоре»
  (on).
- Everything here goes with the Mac's settings, not with a profile (SPEC-companion §8).

## 11. Energy

- At rest: as now — nothing runs, no frames, no window reading.
- During an action: frames up to 30 a second at a third of the pixels, the window list read once (and 4 times a second
  only while it stands on a window). To be measured at each stage on the Mac mini and the Air on battery: CPU during a
  walk and over an hour of «Спокойно», against the same hour with «Нет».
- Measured 2026-12-06 on the Mac mini (stage 6). The installed 0.17.0-beta.23 with «Ретро» standing in «Потеет»: 14–25 %
  of a core for the whole app, a quarter of the main thread busy — a lasting mood was drawn 30 times a second without
  end. The Debug demo copy: 17.9 % drawn that way, 4.9 % at rest with `FigureRhythm` (3 s of motion at 12 frames in
  every 10 s, nothing drawn between). The Air on battery is still to be measured.
- Measured 2026-12-06 on the installed 0.17.0-beta.24, both Macs on the mains, the whole app every 5 s for 6 min, the
  mood «Работает»: the Mac mini 13.6 % of a core (9 % in the still stretches, 18 % with motion), the Air 9.1 % (5 %
  and 13 %). A sample of the Mac mini's main thread showed where the still 9 % went, and it was not the figure: 5 % —
  every move of the mouse sent to the app by the global `.mouseMoved` monitors (Lumen's and the island's), 5 % — the
  phone hub asking the volume for its free space every second. Now the pointer is asked for (`PointerMoves`,
  `PointerPace`: 60 times a second while it moves near, 4 at rest far away) and the free space is read twice a minute
  (`Remembered`). The Release demo copy with the pointer circling far from Lumen: 8.5 % before, 4.2 % after — the
  same as with the pointer still. The Air on battery is still to be measured.
- A walk is never longer than a few seconds; «Живо» starts at most one by itself every few minutes («Часто»: about
  every 2 min, «Иногда» 5, «Редко» 15 — proposed).

## 12. Stages

Each stage is a PR (or a few), merged on Oleh's word, then a beta for him to look at before the next.
1. **Conversation and the bubble** (§8 first half, §9): the follow-up without the name, the end words, the chat in the
   bubble, the comic bubble with circles, the settings of §10's «Разговор»; «Бит», «Скаут», «Чип» out of the picker;
   the break reminder as a bubble line (§10). Works for every figure.
2. **The three figures and the skeleton** (§2, §3): «Ретро», «Официант», «Пиксель» from cubes, rendered small; the
   action layer; the answers animated (§8 second half); on the spot (§4.А), the person (§4.Е), the glass and the
   pointer (§4.Д); their own (§4.З) except what needs windows or the Dock.
3. **Walking:** along the bottom of the screen, the Dock's edge and the menu bar (§4.Б, part of §4.Г), the events that
   need no window (§5), «Поведение» (§10).
4. **Windows** (§4.В, §6): perches, climbing, hanging, peeking, falling, riding; the events that go to a window (§5).
5. **The Dock's and the desktop's icons and the island** (§4.Г with AX), the rest of §4.З.

6. **Rest and energy** (§11, measured 2026-12-06): a lasting mood drawn in stretches (`FigureRhythm`), «Потеет» that
   passes, a walk of its own tried again when its turn fell on a moment it may not walk. On the battery or in «Режим
   энергосбережения» — calmer: 20 frames a second, its own walks and idle actions half as often (`CompanionEnergy`).
7. **The elevator** (Oleh, 2026-12-06): a long way across the screen — and later to the other screen — is not run:
   a cabin comes down on its cable, the doors open, it steps in, the cabin leaves; another comes where it goes and
   lets it out. «Ретро» rides; «Пиксель» and the white robots still go in pixels, «Официант» flies. Built from cubes
   as the figures. The sample shown to Oleh 2026-12-06: «Лифт понравился, все хорошо».
8. **Things to climb with** (Oleh): a ladder put against what is low (a Dock icon, a low window), a grapnel swung and
   thrown onto what is high, then up the rope — instead of hands on the bare edge. Sitting anywhere — a window, an
   icon, a folder — is one pose, legs over the edge. Made as `CompanionTool`: by the edge's height — a pull up
   under 0.6 of its size, the ladder up to 2.2, the grapnel above; drawn in a window of its own behind Lumen's.
9. **Put on a window by hand:** let go over a window's top edge, it sits there and rides the window until taken off.
10. **«Ретро»'s screen says more:** how full a session's context is, how many requests wait, a background task's way.
11. **The time of day and Focus:** a stretch in the morning, a yawn in the evening, asleep on a window at night;
    «Спокойно» by itself while macOS's Focus is on. Focus is made as a setting, «Спокойно при фокусировании»
    (off by default; `CompanionFocus`, `CompanionFocusReader`): while a Focus is on it starts no walk of its own.
    macOS answers only a build signed with the «Communication Notifications» capability and its provisioning
    profile, after the person's permission — until the profile is in the keys folder (docs/RELEASE.md «Focus»,
    Oleh's step) the setting is not shown and nothing is asked.
12. **Two screens:** to the other screen, to the window of a session that waits there — by the elevator.
    Made as `CompanionWalk.plan(… here:there:)`: in on this screen's floor, out on that one's where the climb or the
    jump begins; every figure that walks rides between screens, those that fly or go in pixels cross their own way.
    Icons, the menu bar and the island stay those of the screen it stands on.

Stages 6–12 follow Oleh's «Бери сразу все 5» of 2026-12-06 (the three white robots stay in the code for now); each is
a PR merged when green, a beta on his word.

Windows (`desktop/`) and the phone follow later, on Oleh's word (SPEC-companion §10, stage 5).

## 13. Oleh's answers (2026-12-06)

1. «Бит», «Скаут», «Чип»: «остальных убрать, но не из кода, а просто убрать возможность выбора их пока … может мы их
   потом будем анимировать» — out of the picker now, the code stays (§2).
2. Walking: «по умолчанию гуляет по экрану, но можно … правой кнопкой по нему кликнуть и вызвать … его настройки, … там
   спокойный сделать» — default «Живо», and the behaviour's choices in its right-click menu (§10).
3. The circles: «только, когда ему надо отвечать, когда к нему обращаются» — the conversation's bubble only (§9).
4. The break reminder: «можешь включить напоминание о перерыве. Встать, прогуляться, ну, как в трекере» — on by
   default, every hour of work, as a tracker does (§10).
