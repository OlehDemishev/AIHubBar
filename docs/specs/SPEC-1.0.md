# SPEC: version 1.0 — the main window, a new design and the iPhone and iPad app

Oleh, 2026-11-29: «Давай перенесем план. и выпустим версию 1.0 с полностью обновленным и дизайном и приложением
мобильным и всеми доработанными функциями, а учитывая что сейчас мы можем паралельно делать на более чем одном
компьютере - можно делать мобильное на Эир».

So the iPhone and iPad app moves from 1.1 into 1.0, and 1.0 waits for it. Promotion (docs/LAUNCH.md) starts with 1.0.

## What 1.0 is

1. **The main window («пульт»)** — an app of its own (Dock, ⌘Tab) with sections: computers, sessions and tasks, skills,
   economics, limits. The menu bar panel stays the quick look. Stage 4's «Компьютеры» window becomes one of its
   sections.
2. **The new design** — one design for the main window, the panel and the mobile app: the same names, colours (a
   colour per computer), states and icons, so a session looks the same on the Mac and on the phone. It is drawn and
   agreed with Oleh before the code (mock-ups first), then the panel and Settings follow it.
3. **The iPhone and iPad app** — a controller for the hub (stage 5 of SPEC-remote-tasks): sessions and background tasks
   of every computer, «Разрешить / Отклонить» on a permission request, a task sent to any computer, limits and
   economics, push notifications. It never holds a project or a worker's key. On the same network it finds the Mac by
   Bonjour; from any network it goes through the relay, end-to-end encrypted.
4. **Everything merged so far finished** — the rest of stage 4 (SPEC-remote-tasks), the open live checks in STATUS,
   translations read by people.
5. **SECURITY-CHECKLIST** over the relay, the pairing and the mobile app, `docs/SECURITY-AUDIT.md` updated.

0.x releases go on as before — on Tuesday, on Oleh's word — so what is done reaches people before 1.0. The mobile app
goes to TestFlight first.

## Two computers at once

- **The Mac mini** — the Mac app: the main window, the new design, stage 4, releases.
- **The MacBook Air** — the mobile app. Checked 2026-11-29: macOS 27.2.1, Xcode with the iOS 27 simulator, 109 GB free,
  `~/Projects/ClaudePult` on `main`. A session is started there with `+` → the Air → ClaudePult in the panel (a Debug
  build from main until 0.16), Oleh types the Air's password once for the keychain.

So the two don't collide:

- The mobile app lives in `iOS/` (its own Xcode target and scheme). Models and the wire format both sides need go into a
  Swift package `Shared/` (sessions, tasks, limits, the messages, the crypto). The Mac app starts using `Shared/` only
  in a PR of its own, agreed between the two sessions; until then the Air session does not touch `AIHubBar/`.
- Each side works in its own `.claude/worktrees/<name>` and branch. The Air session writes its own journal entries in
  STATUS; the header's «Now» lines are changed by whoever merges.
- The hub's side of the wire (a local server in the Mac app, the relay client) is Mac work, done on the Mac mini after
  the protocol is agreed in `SPEC-mobile.md`.

## The order

1. `SPEC-mobile.md` (written on the Air, agreed with Oleh): screens, the pairing (a QR code on the Mac, keys exchanged
   once), the protocol, the relay and push, what is paid. At the same time on the Mac mini: the main window's mock-ups.
2. The mobile app on the same network: pairing, sessions, permissions, tasks — tried on the simulator and Oleh's iPhone
   17 Pro Max against the Mac mini.
3. The relay and push: the same from any network, the Mac and the phone both behind NAT; a push for a permission
   request, its text decrypted on the phone.
4. Paid access from any network, the App Store page, TestFlight.
5. SECURITY-CHECKLIST, then 1.0 together: the Mac app and the mobile app.

## To agree with Oleh

- the main window and the new design: mock-ups before code;
- the relay: our own (a Cloudflare Worker with a Durable Object per pairing, next to the Telegram Worker) or CloudKit;
  APNs needs a server either way;
- the price of access from any network and whether there is a lifetime purchase;
- whether the mobile app's code is open (MIT like the Mac app) with the relay as the paid service;
- the Apple side only Oleh can do: the Paid Apps agreement, bank and tax in App Store Connect, the App Small Business
  Program, the App ID, the APNs key.
