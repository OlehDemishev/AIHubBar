# SPEC: the companion — a small character on the Mac's screen

Asked by Oleh on 2026-12-04: «Мы можем сделать "джарвиса" на экране мака как тамагочи? От нашей программы?», then
«Сначала спека». **Draft, not agreed.** Everything here is **(proposed)** until Oleh answers the questions in §11; the
character's look is chosen from a mock-up after that (§10, stage 0), code comes last.

«Джарвис» is the working nickname in conversation only. JARVIS is Marvel's character, so the product gets its own name
and its own character (§11, question 1).

## 1. What it is and why

A new optional module, **«Компаньон»** (working name, `ModuleKind.companion`): a small animated character that lives
on the desktop, always above windows, and shows with its mood and gestures what the agents and the limits are doing.
Click it — it says what happened and offers the one action that matters; drop a file on it — it offers the profile's AI
commands.

Why AI Hub Bar needs it, beside the island at the notch (SPEC-notch.md):
- **The Mac mini has no notch.** The island there is only the pill, which appears for an event and is gone at rest.
  The companion is visible on any Mac, any screen, all the time.
- **At a glance, from across the room.** A sleeping, working or waving character reads faster than a ring and a dot,
  and it can sit where Oleh looks (the corner of the big LG monitor), not only at the top edge.
- **The tamagotchi part comes from real data, nothing invented.** It gets «hungry» when a limit runs out and «eats»
  when it resets; it «sweats» when the context or the Mac's memory is full. There is no care routine, no chores, no
  guilt: nothing dies, nothing needs feeding by hand.

The companion is **another face of the same events**, not a second panel: it reads the island's queue
(`NotchEventQueue`, SPEC-notch §3.2) and the same session, limit and resource stores the panel uses.

## 2. Where it sits and how the window works

- **Window.** The island's recipe (SPEC-notch §2): a borderless `NSPanel`, `.nonactivatingPanel` (never takes focus),
  transparent, `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`, SwiftUI
  inside through `NSHostingView`. Level `.floating` — above ordinary windows, below the menu bar and the island.
- **Size.** About 72 pt tall by default; «Размер»: small 56 · medium 72 · large 96 (it also follows «Масштаб
  интерфейса»). The speech bubble grows beside it, up to ~320 pt wide.
- **Mouse.** Only the character's own shape and its bubble take clicks; everything around it passes through (the
  island's `NotchHostingView` hit-testing, reused). No Accessibility or Screen Recording permission.
- **Place.** Dragged anywhere with the mouse; it remembers the screen and the corner it is nearest to, so after a
  screen change it returns to the same corner of the same screen (or of the main screen if that one is gone). Default:
  the bottom right corner of the main screen, above the Dock.
- **Getting out of the way.** When the pointer comes close (~40 pt) while dragging something else or while it covers
  a window's button, it fades to 30 % and lets clicks through (proposed). «Спрятать на час» in its menu; «Компаньон»
  in «Быстрые переключатели» and in the panel's header, like «Скрыть остров».
- **Full-screen apps.** Hidden over a full-screen app on that screen, except for a permission request or «ждёт
  ответа» — the island's rule (SPEC-notch §5), the same `CGWindowList` check.
- **Screen sharing and recording.** Nothing special: it shows like any window; «Спрятать» is one click.

## 3. Moods — what it shows, from which data

One mood at a time; the most important wins, in this order. Every mood is a short looping animation plus one entry
animation when it starts.

| Mood | When | Data it comes from | What it does |
|---|---|---|---|
| **Зовёт** | a permission request is open | `ApprovalFiles` (as the island, SPEC-notch §4) | waves with both arms, a «!» above; the bubble opens by itself with the request |
| **Ждёт** | a session waits for an answer | `Session.State.waiting` | turns to the screen, taps its foot; the bubble «ClaudePult ждёт ответа» for 6 s |
| **Застрял?** | an agent may be stuck | `NotificationKind.stuck` | scratches its head |
| **Потеет** | the context of a working session ≥ 85 %, or the Mac is short of memory or disk | `NotificationKind.context`, `.resources` | wipes its forehead; bigger drops the closer to the edge |
| **Голодный** | a limit ≥ 90 % (the one the menu bar shows) | the limits store, the same thresholds as `NotificationKind.limits` | slumps, holds its stomach; the bubble says when it resets |
| **Ест** | a limit just reset (it was ≥ 70 %) | the same store, the reset moment | eats something for ~3 s, then back to its usual mood |
| **Работает** | at least one session is running or a background task is going | `Session.State.running`, background tasks | types on a tiny laptop; with several, a small number on the laptop |
| **Радуется** | a session or a background task just finished | the island's «Сессия закончила», `background` | a short jump, then back; it carries the island's line «Готово: ClaudePult · 3/3 · 12 мин» |
| **Скучает** | nothing running, the Mac in use | — | looks around, blinks now and then |
| **Спит** | nothing running and no input for 10 min, or night hours | `CGEventSource.secondsSinceLastEventType` | sleeps, «z z z» |

- **Other computers.** Sessions of linked computers (SPEC-computers-relay, SPEC-remote-sessions) count too; their
  bubble line carries the computer's name and colour. A switch «Учитывать другие компьютеры», on by default (proposed).
- **Nothing invented.** No mood without a source. If a service gives no «waiting» signal (Antigravity), the companion
  does not guess.
- **Which events at all** — the island's per-kind ticks are reused: an event switched off for the island is off for
  the companion too (proposed; one list of what is worth attention, not two).

## 4. Talking to it

- **Hover** — a tooltip with the summary line: «2 сессии работают · лимит 64 % · сброс в 16:40».
- **Click** — the bubble with the current event and its buttons, the same as the island's banner (SPEC-notch §3.2):
  «Открыть», for a request «Отклонить» / «Разрешить» with the island's guard (live after ~0.6 s and a pointer move;
  the companion is under the pointer more often than the notch, so the guard matters more). With nothing happening —
  the bubble shows up to three sessions and the limits, like the island's card, in short.
- **Double-click** — «Быстрый запрос» (SPEC-quick-prompt), on the current profile.
- **A file dropped on it** — the island's file card (SPEC-notch §9, stage 5): the profile's AI commands and «Своя
  задача».
- **Right-click** — a small menu: «Спрятать на час», «Спрятать», «Размер», «Настройки компаньона…».
- **Answering requests** — only by an explicit click; ⌃⌥Y / ⌃⌥N act on a request the companion shows, as on the island,
  if they are switched on. The companion itself never allows anything.

## 5. Voice — the «Джарвис» part (stage 3)

Off by default; switched on in the module's settings.
- **It speaks.** A chosen set of events is read aloud by the system voice (`AVSpeechSynthesizer`, offline, the voice of
  the app's language): «Сессия в ClaudePult закончила», «Claude просит разрешение: npm test». The text is the same as
  the bubble's; commands are read only by their tool name, never the whole command. Not while the Mac is in a call or
  sharing the screen (proposed; how to detect a call reliably is to be checked in that stage), not at night hours.
- **It listens.** Holding a key (or clicking the microphone in the bubble) records a phrase; `SFSpeechRecognizer` with
  `requiresOnDeviceRecognition = true` turns it into text, which goes into «Быстрый запрос» to be read and sent by hand
  (proposed: never sent without a look). Microphone and speech recognition permissions are asked only when this is
  switched on.
- **No wake word** in this spec: an always-listening microphone is a different product and a privacy question.
- **Answers read aloud** (Claude's reply spoken back) — not in this spec; maybe after stage 3, on Oleh's word.

## 6. The character

- **Our own.** Not a copy or a look-alike of any existing character, mascot or game (Clippy, Marvel, Tamagotchi's own
  creatures, Claude's or other companies' mascots). The name is ours too (§11, question 1).
- **The look follows design D** (SPEC-1.0, the graphite and glass of the main window): a small object made of the same
  materials, a soft glow for live state in the app's state colours (blue working, orange waiting, green done), so it
  sits well next to the panel and the island. Three directions for the mock-up (§10, stage 0) — proposed:
  1. **Глиф** — the ✦ of the menu bar grown into a small creature: a glass star with eyes; the most «ours».
  2. **Робот** — a small graphite robot with a screen for a face; the face shows the mood; closest to «Джарвис».
  3. **Капля** — a soft glass blob that changes shape; the least literal, the calmest.
- **How it is drawn.** Vector, in SwiftUI (`Canvas` and shapes, or a small set of layered SF Symbol-like paths), with
  springs for movement — no video, no sprite sheets, no third-party animation runtime (proposed; Rive or Lottie only if
  the mock-up proves SwiftUI cannot do it). Sharp at every size and «Масштаб интерфейса».
- **Skins later** (proposed): the character's colour follows the profile's colour; more characters are a later wave.

## 7. Energy

The island's rule (SPEC-notch §2): nothing runs on a timer at rest.
- The looping animation of a mood runs only while that mood lasts and only while the window is visible
  (`occlusionState`); «Спит» and «Скучает» use a slow loop (a blink every few seconds), drawn by `TimelineView` with a
  low rate, paused when the screen sleeps or the Mac is locked.
- Mood changes come from the stores' own updates; the «no input for 10 min» check is one timer, run only while the mood
  could become «Спит».
- Check in the stage: CPU of the app with the companion at rest ≤ the app without it + 0.5 % on the Mac mini, and no
  wake-ups on the Air on battery (`powermetrics` / Activity Monitor «Energy Impact»).

## 8. Settings

Settings → «Модули» → «Компаньон»:
- show it: on / off; on which screen (main · the screen with the pointer at launch · a chosen screen);
- size; «Масштаб интерфейса» applies on top;
- moods: «Спит ночью» with the hours (default 23:00–08:00), «Учитывать другие компьютеры»;
- events — the island's list (§3), with a note that it is shared;
- voice (§5): speak — which events; listen — the key;
- «Сбросить место» — back to the default corner.

First install: no setup window (the island needed one for its notification choice; the companion replaces nothing), it
appears in the default corner and its first bubble says «Я здесь. Перетащите меня куда удобно» (proposed). In the setup
assistant — a tick «Компаньон»; the template «Разработчик с Claude» ticks it itself on a Mac with no notch (proposed).

Not in a profile and not in the `.aihubbar` file: it depends on the Mac and its screens, like the island
(SPEC-notch §6).

## 9. Accessibility, languages, what not to do

- **VoiceOver:** one element, «Компаньон: работает, 2 сессии»; a mood change is announced only for a request or
  «ждёт ответа», like the island. The bubble's buttons are labelled.
- **Reduce Motion:** no loops and no jumps — the mood is a still pose, changed with a fade.
- **Increase Contrast:** an outline around the character and the bubble.
- Every text in the String Catalog, all the app's languages; the voice speaks the app's language.
- **Not to do:** private APIs; Accessibility or Screen Recording permissions; telemetry; an always-on microphone; the
  companion clicking or typing anything by itself; mini-games or chores to keep it alive; a second panel (the island's
  rule, SPEC-notch §8).

## 10. Stages

Each stage: a branch, the checks, an install, a live look on the Debug copy (memory: UI check before release), STATUS,
PR.

0. **Mock-up.** The three directions of §6 animated in an artifact page: each in four moods (Спит, Работает, Ждёт /
   Зовёт, Радуется), dark and light desktop, at 56 and 96 pt. Oleh picks one; that becomes the character.
1. **The companion on the Mac.** The module, the window, dragging and the remembered place, the moods of §3 from this
   Mac's data, hover, click with the bubble and its buttons, double-click → «Быстрый запрос», the right-click menu,
   «Спрятать», settings §8, Reduce Motion and VoiceOver, the energy check §7. Tests: the mood order from given
   states, the place after a screen change, the guard on «Разрешить».
2. **More of it.** Files dropped on it, other computers' sessions, night hours, «Компаньон» in «Быстрые
   переключатели» and the panel's header, the assistant's tick.
3. **Voice** (§5): speaking chosen events, listening into «Быстрый запрос».
4. **Elsewhere — on Oleh's word.** Windows (`desktop/`, a transparent always-on-top Tauri window with the same
   character drawn in the web view); the phone and iPad: a widget and Live Activity with the same moods (AIHubBar-mobile).

**Where to check live.** The Mac mini with the LG monitor (no notch: the main case); the Air for the battery check and
next to the notch's island.

## 11. Questions for Oleh

1. **Name.** The module and the character: «Компаньон» as the module and a name of its own for the character
   (proposed), or something else? «Джарвис» stays a nickname only (Marvel's).
2. **Character.** Mock-ups of all three directions of §6 (proposed), or one of them right away?
3. **Voice.** Stage 3 in this plan, or not at all for now?
4. **When.** Before 1.0 as an extra, or after 1.0 (the 1.0 plan in SPEC-1.0 is already full)? Proposed: stage 0 (the
   mock-up) now, stages 1–2 after 1.0's main window and mobile parts, unless Oleh wants it in 1.0 as a showcase feature.
5. **Island and companion together.** On a Mac with a notch both can be on; should events then show on one of them only
   (the island, with the companion just changing its mood) — proposed — or on both?
6. **Other computers.** Should the Mac mini's companion react to the Air's sessions and the other way round (proposed:
   yes, with the computer's name in the bubble)?
