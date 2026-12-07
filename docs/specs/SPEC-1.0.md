# SPEC: version 1.0 — the main window, a new design and the mobile app

Oleh, 2026-11-29: «Давай перенесем план. и выпустим версию 1.0 с полностью обновленным и дизайном и приложением
мобильным и всеми доработанными функциями, а учитывая что сейчас мы можем паралельно делать на более чем одном
компьютере - можно делать мобильное на Эир».

So the mobile app moves from 1.1 into 1.0, and 1.0 waits for it. Promotion (docs/LAUNCH.md) starts with 1.0.

Then, asked «как выполнить лучше и универсальнее? Не только для Эпл но и для виндовс и андроид?», Oleh chose
(2026-11-29, «Да, под Expo»): one protocol and one relay for every platform, one Expo app for iPhone, iPad and
Android. This is the one exception to «all in Swift» (2026-11-26): the Mac app itself stays Swift.

## What 1.0 is

1. **The main window («пульт»)** — an app of its own (Dock, ⌘Tab) with sections: computers, sessions and tasks, skills,
   economics, limits. The menu bar panel stays the quick look. Stage 4's «Компьютеры» window becomes one of its
   sections.
2. **The new design** — one design for the main window, the panel and the mobile app: the same names, colours (a
   colour per computer), states and icons, so a session looks the same on the Mac and on the phone. Shared as design
   tokens (colours, sizes, names), not as code. Drawn and agreed with Oleh before the code (mock-ups first), then the
   panel and Settings follow it.
3. **The mobile app (iPhone, iPad, Android)** — a controller for the hub (stage 5 of SPEC-remote-tasks): sessions and
   background tasks of every computer, «Разрешить / Отклонить» on a permission request, a task sent to any computer,
   limits and economics, push notifications. It never holds a project or a worker's key.
4. **Everything merged so far finished** — the rest of stage 4 (SPEC-remote-tasks), the open live checks in STATUS,
   translations read by people.
5. **SECURITY-CHECKLIST** over the protocol, the relay, the pairing and the mobile app, `docs/SECURITY-AUDIT.md`
   updated.
6. **«Компаньон»** (Oleh, 2026-12-04: «До 1.0»; docs/specs/SPEC-companion.md) — a small character on the Mac's
   desktop whose moods show the agents, limits and computers, answering to its name and to any question by voice;
   stages 0–4 of its spec (Windows and the phone on Oleh's word).

0.x releases go on as before — on Tuesday, on Oleh's word — so what is done reaches people before 1.0. The mobile app
goes to TestFlight and Google Play's internal testing first.

## One protocol, one relay

What makes it work everywhere is the wire, not the UI: JSON messages over WebSocket, pairing by a QR code on the
computer, every message sealed end to end (libsodium); on the same network the phone talks to the computer directly,
from any network through our relay, which forwards sealed messages, never reads them and sends the pushes.

**Closed** (Oleh, 2026-11-29): the mobile app, the relay, the protocol's spec and everything about money live in a
private repository and are described only there; the app is given away free, not under MIT. Only the Mac's side of the
protocol is here, in Swift inside the Mac app, with a copy of the protocol's test vectors for its tests.

## The mobile app

- **Expo (React Native, TypeScript)**, in the private repository: one code base for iPhone, iPad and Android. Generated `ios/` and
  `android/` are not kept (they are cleaned up after 45 minutes idle); native changes go through `app.json` and config
  plugins.
- **What only one platform has** is a small native module through a config plugin: on iOS a Live Activity and the
  Dynamic Island for a running task and a home screen widget (Swift); on Android an ongoing notification and a widget.
- **Screens:** «Ждёт вас» first (permission requests, with the buttons also in the push and on the lock screen);
  sessions and tasks of every computer in one list, a colour per computer; «Новая задача» — project, computer, agent,
  text or dictation; limits and economics; computers and pairing; settings. iPad and Android tablets: a sidebar and
  two columns.
- **Tried on** the iOS simulator and the Android emulator on the Air, then Oleh's iPhone 17 Pro Max, iPad mini 6 and
  Xiaomi 11T.

## The computers

- **The Mac** — the hub's side of the protocol in Swift inside the Mac app (a local server, the relay client, the QR
  code), made on the Mac mini once the protocol is agreed.
- **Windows and Linux** — the same side in Rust in `desktop/` (Tauri), when Oleh resumes Windows; then the same phone
  controls the RedmiBook. `desktop/` can also be a controller: a Windows laptop seeing the Mac's sessions through the
  relay.

## Two computers at once

- **The Mac mini** — the Mac app: the main window, the new design, stage 4, the hub's side of the protocol, releases.
- **The MacBook Air** — the protocol, the relay and the mobile app, in the private repository `AIHubBar-mobile`. Checked 2026-11-29: macOS 27.2.1, Xcode with the iOS 27
  simulator, 109 GB free, `~/Projects/ClaudePult` on `main`; Node, Android Studio and an emulator are to be installed
  there. A session is started with `+` → the Air → ClaudePult in the panel (a Debug build from main until 0.16), Oleh
  types the Air's password once for the keychain.

So the two don't collide: the Air session works only in the private repository, never in
`AIHubBar/`; each side in its own `.claude/worktrees/<name>` and branch; the Air session writes its own journal entries
in STATUS, and the header's «Now» lines are changed by whoever merges. A change to the protocol after it is agreed is a
PR of its own that both sides read.

## Money

Decided with Oleh on 2026-11-29 and kept in the private repository, like everything about money. The Mac app stays
free and open (MIT); nothing of it is closed.

## The order

1. The mobile spec (written on the Air, agreed with Oleh 2026-11-29, in the private repository). At the same time on the Mac mini: the main window's mock-ups and the design tokens.
2. The protocol with its test vectors; the Mac's side in Swift on the Mac mini, the phone's in TypeScript on the Air.
3. The mobile app on the same network: pairing, sessions, permissions, tasks — on iPhone and Android against the
   Mac mini.
4. The relay and push: the same from any network, the computer and the phone both behind NAT.
5. The paid part (kept in the private repository); the store pages, TestFlight and internal testing.
6. SECURITY-CHECKLIST, then 1.0 together: the Mac app and the mobile app.

## To agree with Oleh

- the main window and the new design: mock-ups before code;
- «Компаньон»: its name, and one of the three characters from the mock-up, before code;
- the store side only Oleh can do (both accounts are paid, 2026-11-29): Apple — the Paid Apps agreement, bank and tax
  in App Store Connect, the App Small Business Program, the App ID and the APNs key; Google — the payments profile and
  a Firebase project for FCM; the accounts for the paid part.
