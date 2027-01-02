# Specs

Every spec of the Mac app (and the Windows/Linux versions), with where it stands. Details and what is left
are in each spec and in the journal: `docs/STATUS.md`, older months in `docs/status/`.

| Spec | What | State |
|---|---|---|
| [SPEC.md](SPEC.md) | the programmer's control panel: projects, sessions, commands | done (stages 1–8) |
| [SPEC-modes.md](SPEC-modes.md) | work modes, templates, the assistant, AI services | done; modes became profiles (next row) |
| [SPEC-profiles.md](SPEC-profiles.md) | profiles made of modules, empty by default | done |
| [SPEC-hub.md](SPEC-hub.md) | limits and usage of other AIs | done 2026-10-30; its leftovers (forecast, per-service alerts, menu bar, widget) done in SPEC-ai-services |
| [SPEC-ai-services.md](SPEC-ai-services.md) | Claude as one of the AI services, one view for every service | done (stages 1–7); Copilot and Codex states via their hooks (2026-11-03); Antigravity has no reliable «waiting» signal; Cursor CLI left |
| [SPEC-notch.md](SPEC-notch.md) | the island at the notch | done (stages 1–5); a live VoiceOver walk left |
| [SPEC-layout.md](SPEC-layout.md) | «Раскладка», automatic keyboard layout switch | done; out of beta in 0.6.0 |
| [AUDIT-ui.md](AUDIT-ui.md) | UI audit of 0.7.3: 38 findings and an order of work | done |
| [SPEC-settings.md](SPEC-settings.md) | Settings around modules, places, menu bar | done (#201, #203) |
| [SPEC-content.md](SPEC-content.md) | writing texts with AI: «Тексты» profile, «Версии» module, batch tasks | stages 1–5 in the code (checked 2027-01-01) |
| [SPEC-help.md](SPEC-help.md) | help in the app and on the site | done (#206) |
| [SPEC-quick-prompt.md](SPEC-quick-prompt.md) | «Быстрый запрос»: a task to an agent from any app by a hot key | done (2026-11-03) |
| [SPEC-telegram.md](SPEC-telegram.md) | «Telegram»: one bot with its own menu — reports, sessions, tasks, limits, settings; a shared bot through a Cloudflare Worker | agreed 2026-11-03; stage 1 done (#242, #244); stages 1–4 done (#242–#255), shared bot and Mini App (§10) built; the Worker deployed 2026-11-03, the bot and the Mini App confirmed by Oleh 2026-11-08 |
| [SPEC-skills.md](SPEC-skills.md) | Skills Catalog: the common safety rules — findings, score, verdict, «why this verdict», what a skill can do, advice; the Mac app first (Swift) | rules and the Swift scanner 2026-11-26; the panel and the rest to come |
| [SPEC-refactor.md](SPEC-refactor.md) | refactoring audit and plan | done (stages 0–8) |
| [SPEC-windows.md](SPEC-windows.md) | Windows version (`desktop/`, Tauri 2) | resumed 2026-11-17 after stages 1–3 main parts; §11 maps every Mac feature; developed on a Windows PC (`desktop/WINDOWS-DEV.md`) |
| [SPEC-linux.md](SPEC-linux.md) | Linux version (same code as Windows) | resumed with Windows |
| [SPEC-remote-tasks.md](SPEC-remote-tasks.md) | Tasks on other computers: background runs over SSH, the project brought there (GitHub, else the hub), the order given in Claude through MCP, the iPhone and iPad as controllers | plan agreed 2026-11-29; stage 1 next |
| [SPEC-1.0.md](SPEC-1.0.md) | version 1.0: the main window, one new design, the mobile app for iPhone, iPad and Android on Expo with one open protocol and relay (made on the Air), everything merged finished | plan 2026-11-29; SPEC-mobile and the main window's mock-ups next |
| [SPEC-computers-relay.md](SPEC-computers-relay.md) | other computers through the relay: one AI Hub Bar sees and steers another from any network, the phone's protocol instead of SSH | agreed 2026-12-02; the wire PR in `AIHubBar-mobile`, then stage 1 |
| [SPEC-remote-sessions.md](SPEC-remote-sessions.md) | sessions on other computers: their conversation and summary from any device, and working in them — sessions in AI Hub Bar (stream-json) that any device can type into, terminal sessions read and continued | agreed 2026-12-03 (chat in the app, the whole conversation, paired devices always, files looked at and edited); the wire PR in `AIHubBar-mobile`, then stage 1 |
| [SPEC-session-window.md](SPEC-session-window.md) | the session window on the Mac: the whole conversation as the main part of the window, and working in it; writing into a session open in Terminal or the Claude app at the same time (Claude Code's inbox socket and hooks), what is not the same as typing there; going on and starting on every connected computer | all stages agreed (1 and 2 on 2026-12-25, 3–8 on 2027-01-02); 1–4 merged, 5–7 under way, 8 is Windows |
| [SPEC-companion.md](SPEC-companion.md) | «Компаньон»: a small character on the desktop whose moods show the agents, limits and computers (the tamagotchi part from real data), answers requests in its bubble, answers to its name and to any question by voice | answered 2026-12-04, part of 1.0; the name open, a mock-up of three characters (stage 0) next |
| [SPEC-companion-life.md](SPEC-companion-life.md) | The companion's life on the screen: «Ретро», «Официант», «Пиксель» from cubes; actions on the spot, walking, windows, the Dock and the desktop, the glass and the pointer; events → actions; a kept conversation, animated answers, a comic bubble; «Поведение» settings | agreed 2026-12-06; stage 1 (conversation and the bubble) next; four questions open |
| [SPEC-companion-acts.md](SPEC-companion-acts.md) | The companion acts («Джарвис»): the app's own actions by voice with a spoken «Да» (an agent's request stays by hand), the web and the app's help with a question, a memory of its own, «Пока вас не было», a remembered «no», reading aloud | agreed 2026-12-06 with Oleh's five answers (the screen when asked and the home through Shortcuts added as stages 6–7); stage 1 next |

A new spec goes here as `SPEC-<topic>.md` with a row in this table; update the row when its state changes.
