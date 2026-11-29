# SPEC: version 1.0 — the main window, a new design and the mobile app

Oleh, 2026-11-29: «Давай перенесем план. и выпустим версию 1.0 с полностью обновленным и дизайном и приложением
мобильным и всеми доработанными функциями, а учитывая что сейчас мы можем паралельно делать на более чем одном
компьютере - можно делать мобильное на Эир».

So the mobile app moves from 1.1 into 1.0, and 1.0 waits for it. Promotion (docs/LAUNCH.md) starts with 1.0.

Then, asked «как выполнить лучше и универсальнее? Не только для Эпл но и для виндовс и андроид?», Oleh chose
(2026-11-29, «Да, под Expo»): one open protocol and one relay for every platform, one Expo app for iPhone, iPad and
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

0.x releases go on as before — on Tuesday, on Oleh's word — so what is done reaches people before 1.0. The mobile app
goes to TestFlight and Google Play's internal testing first.

## One protocol, one relay

What makes it work everywhere is the wire, not the UI:

- **The protocol** — `protocol/` in the repository: an open spec, JSON messages over WebSocket. Pairing by a QR code
  on the computer, X25519 keys exchanged once; every message sealed with XChaCha20-Poly1305 (libsodium). On the same
  network the phone finds the computer by Bonjour/mDNS and talks to it directly; from any network through the relay.
- **Test vectors** in `protocol/vectors/`: keys, nonces, sealed messages and the expected results. Every
  implementation must pass the same ones — Swift on the Mac, TypeScript on the phone, Rust in `desktop/` later — so no
  side drifts from the others.
- **The relay** — our own Cloudflare Worker with a Durable Object per pairing, next to the Telegram Worker. It forwards
  sealed messages and never reads them. It sends pushes itself, straight to APNs (Apple) and FCM (Google), both plain
  HTTP; a push's text is sealed and opened on the phone (a Notification Service Extension on iOS, the app's handler on
  Android). It also checks the paid access.

## The mobile app

- **Expo (React Native, TypeScript)** in `mobile/`: one code base for iPhone, iPad and Android. Generated `ios/` and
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
  code), made on the Mac mini once `protocol/` is agreed.
- **Windows and Linux** — the same side in Rust in `desktop/` (Tauri), when Oleh resumes Windows; then the same phone
  controls the RedmiBook. `desktop/` can also be a controller: a Windows laptop seeing the Mac's sessions through the
  relay.

## Two computers at once

- **The Mac mini** — the Mac app: the main window, the new design, stage 4, the hub's side of the protocol, releases.
- **The MacBook Air** — `protocol/`, the relay and `mobile/`. Checked 2026-11-29: macOS 27.2.1, Xcode with the iOS 27
  simulator, 109 GB free, `~/Projects/ClaudePult` on `main`; Node, Android Studio and an emulator are to be installed
  there. A session is started with `+` → the Air → ClaudePult in the panel (a Debug build from main until 0.16), Oleh
  types the Air's password once for the keychain.

So the two don't collide: the Air session works only in `protocol/`, `mobile/` and the relay's folder, never in
`AIHubBar/`; each side in its own `.claude/worktrees/<name>` and branch; the Air session writes its own journal entries
in STATUS, and the header's «Now» lines are changed by whoever merges. A change to `protocol/` after it is agreed is a
PR of its own that both sides read.

## Money

The aim (Oleh, 2026-11-29): «чтобы деньги заработанные отбивали расходы на содержание тебя и продолжение разработки».
Agreed the same day («Да, запиши»).

**What it costs a month** (estimated, not read from the bills): Claude Max ≈ $200 (20x; the week runs at 85 %),
ChatGPT for Codex ≈ $20, Cloudflare Workers Paid $5, the Apple Developer Program $99 a year ≈ $8, a domain and small
things ≈ $5 — **≈ $250**. Google Play is $25 once. The relay itself costs almost nothing and barely grows with users.

**What is paid — «AI Hub Bar Pro».** A hosted service, never the Mac app's code (it is MIT; a closed feature there
would just be built from source):

1. the phone from any network: the relay, pushes with «Разрешить / Отклонить», the Live Activity;
2. computers linked through the relay, not only over SSH on the same network — the Mac mini at home sends a task to
   the Air in a café; worth it without a phone too;
3. later: history and economics the same on every device.

Free: the whole Mac app, the phone on the same network, other computers over SSH on the same network, and a relay
of one's own if `protocol/` and the relay are open.

**The price:** $4.99 a month or $39.99 a year, 14 days free. After the store's 15 % (the App Small Business Program)
$4.24 a month or ≈ $2.83 a month for the year; half and half ≈ $3.5 per subscriber a month, before tax. So **≈ 70
paying people cover the ≈ $250** and ≈ 140 make $500 for further work. At $2.99 it would take ≈ 120 for the same
$250. People who pay $100–200 a month for AI don't notice $5.

**How it is paid, on every platform:** in-app subscriptions in the App Store and Google Play; on the site through
Paddle (it is the merchant of record and handles VAT, ≈ 5 %) for those with only a Mac or Windows; one entitlement for
all of them through RevenueCat (free under $2.5k a month), bought on the iPhone and working on Android and the Mac. The
relay checks the entitlement, not the store.

**Besides the subscription:** a founder's lifetime purchase at the launch (e.g. $69, the first 200 only — money at once,
none later, so capped); «Поддержать проект» made easier to see; after 1.0 a team plan per seat (a team sees the agents
of all its computers). Never: ads, selling data, closing parts of the Mac app.

**The hard part is people, not the price.** Such utilities usually turn 2–5 % of active users into paying ones: 70
paying people need ≈ 1.5–3.5k active users, 140 need ≈ 3–7k. Hence the promotion after 1.0 (docs/LAUNCH.md). Phone
control of Claude alone is already free in Anthropic's Remote Control, so Pro is sold on what it lacks: several agents,
several computers, tasks on another computer, limits and money in one place. The costs are likely covered a few months
after 1.0, not at once; the founder's purchase helps at the start.

**Counted without tracking anyone:** active pairings on the relay (anonymous counts), update checks of the Mac app,
the stores' and RevenueCat's own numbers.

## The order

1. `SPEC-mobile.md` (written on the Air, agreed with Oleh): the protocol's messages, pairing, the relay, push, screens,
   what is paid. At the same time on the Mac mini: the main window's mock-ups and the design tokens.
2. `protocol/` with its test vectors; the Mac's side in Swift on the Mac mini, the phone's in TypeScript on the Air.
3. The mobile app on the same network: pairing, sessions, permissions, tasks — on iPhone and Android against the
   Mac mini.
4. The relay and push: the same from any network, the computer and the phone both behind NAT.
5. Pro (see «Money»): App Store and Google Play subscriptions, Paddle on the site, one entitlement through RevenueCat
   checked by the relay, the founder's purchase; the store pages, TestFlight and internal testing.
6. SECURITY-CHECKLIST, then 1.0 together: the Mac app and the mobile app.

## To agree with Oleh

- the main window and the new design: mock-ups before code;
- whether `mobile/` and `protocol/` are open (MIT like the Mac app), with the hosted relay as the paid service and a
  self-hosted relay allowed;
- the store side only Oleh can do (both accounts are paid, 2026-11-29): Apple — the Paid Apps agreement, bank and tax
  in App Store Connect, the App Small Business Program, the App ID and the APNs key; Google — the payments profile and
  a Firebase project for FCM; Paddle and RevenueCat accounts.
