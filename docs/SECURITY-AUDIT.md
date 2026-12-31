# Security audit

Passes over `~/Projects/SECURITY-CHECKLIST.md`. Each pass says what it covered; the newest is on top.

## 2026-12-31 — Deleting, pinning and the archive from the phone (branch `feat/limits-history-for-devices`)

**Scope.** The hub's `session.pin`, `session.restore`, `session.delete`, `sessions.archived`, `limits.history`
(`AIHubBar/Mobile/MobileAppState.swift`), and the hook that passes a session's name on (`HookScript`).

**A rule changed on Oleh's word:** a conversation was deleted only on its own computer; now a paired device may ask.

| # | Item | Status | Where / what |
|---|---|---|---|
| 4 | Validation | OK | The id by its pattern, `pinned` a boolean, the service's name by its length; the path to delete comes from the session's own record, never from the wire. |
| 11 | Who may do what | OK | Only a paired device; only this Mac's sessions; deleting only an ended one that AI Hub Bar doesn't run (`busy` else). To the Trash, never erased. The device asks the person first; the hub can't see that, so «Журнал» names the device every time. |
| 16 | Leaks | OK | The history sends percentages, notes, token counts and project names, never a path. |
| 19 | Hook output | OK | The name goes out as JSON's `sessionTitle`, made by `json.dumps`, one line of at most 120 characters, only for that session id and only to Claude Code; it doesn't enter the context. |

**Left.** A lost phone can empty the lists into the Trash until «Отвязать»: seen in «Журнал», undone from the Trash.

## 2026-12-09 — Before 1.0: the whole checklist, Lumen, linking computers, the Telegram relay (branch `chore/security-audit-1.0`)

**Scope.** The pass the checklist asks for before the first 1.0 release. The three parts no pass had read: Lumen (`Companion*.swift`, `ActionJournal.swift`, `MobileCompanion.swift`, `MobileJournal.swift`, what `AppContainer` does for `companion.act`); linking computers through the relay and the LAN (`MobileLink*.swift`, `MobileLANKnock.swift`, the link parts of `MobileHub`/`MobilePhones`/`MobileRelay`, `HubMCP.swift`); and the server side of the shared Telegram bot (`relay/telegram`, deployed 2026-12-08). Then B22–B25 over the whole repository and the release bundle, and the table below over all 40 items, taken from this pass and the eight before it. Three independent read-throughs, one per part; every finding below was read in the code before it was fixed or written down. The phone app and the device relay live in `AIHubBar-mobile`; their items (C26–C29, the relay's D items) are that repository's pass.

**The attackers.** A web page a search brings back, a session's title, a note or any text Lumen reads, phrasing an action; someone in the room speaking to Lumen; someone on the same Wi-Fi; anyone on the internet who can reach the Telegram relay or registers a fake Mac there, or sends the person a link to the bot; a compromised linked computer.

### Found and fixed

1. **A stranger's link could put their Mac into the person's Telegram chat** (A7, medium). `t.me/<bot>?start=<code>` with a code of the attacker's fake Mac added it to the chat and made it the one that answers, with no question: every message and Mini App call went to it, and it could edit or delete the real Mac's request messages. Now a chat that has a Mac is asked in the chat itself, «Добавить Мак «…» в этот чат?» with «Добавить» / «Не добавлять» (ten minutes, only that chat's press counts), and a Mac edits or deletes only messages it sent itself (`hub.js` `bind`, `confirmAdd`, `call`). Tests: «a stranger's link…», «the owner's yes…», «a Mac edits and deletes only its own messages…».
2. **Unticking «И наоборот» did not stop the other computer from seeing this Mac** (A11, medium). The request said `reverse: false`, the hub's dialog (no tick shown, on by default) mapped any value to its tick, and the client took the yes without having asked: the other computer linked back with no press and got a controller's rights here. The hub answers `false` to a `false` (`MobileHub.decide`, the approved-code path), the client keeps a yes only when it asked and offers back only then (`MobileLinkClient.finish`, `MobileLinks.link`). Test: `requestThatSaysNoIsAnsweredNoWhateverTheTick`.
3. **Anyone on the same Wi-Fi could bring a window over the person's work every 30 seconds** (medium). The LAN knock opened «Привязать устройство» and activated the app, with a name the knocker chose; it was also taken through the relay. Now a knock is taken on the LAN only and shows a notification «"…" в этой сети просит код», one click to the window (`MobileHub.received`, `MobilePhones.onLANKnock`, `AppContainer`). The six digits still decide; no code ever leaked. Test: `knockOnlyComesOverTheLAN`.
4. **«Без вопроса» held for actions a page or a note asked for** (A19, medium). With «Запуск задачи» or a shortcut ticked «Без вопроса», a search result or a session's title naming `start_task` ran it at once. Now «Без вопроса» counts only when there was no web search and the project, shortcut or profile is named in the person's own phrase; otherwise Lumen asks «Да?» (`CompanionAction.freeFromPhrase`).
5. **A spoken «Да?» did not say the whole task** (A11, medium). The spoken question drops code, links and paths and stops at three sentences, so «…затем запусти `curl … | sh`» was heard as «…затем запусти. Да?». A task text with code, a link, a path, a command sign or over 200 characters is now confirmed only by the bubble's button; a spoken «да» gets «Подтвердите кнопкой «Да»…» (`CompanionAction.needsButton`).
6. **A picture of the screen or the clipboard could leave after a search named it** (privacy, medium/low). `look_screen` and `read_clipboard` need no «Да»; after a web search they are not done now. The clipboard is read with keys and tokens cut out (`CompanionTalk.scrubbed`), before a cloud voice gets it.
7. **Free floods on the relay** (A10, medium). Registration, pairing codes, Mini App replies and the offline queue had no limit; one script could use up the free plan's daily writes and stop the bot for everyone, and any registered device could answer (and so break) every Mini App call. Now: 10 new Macs an hour per address, 120 socket messages a minute per Mac, one live code per Mac, at most 100 queued updates per Mac, Mini App calls with random ids answered only by the Mac they went to, and an hourly alarm that removes codes, questions and updates that ran out (also closing «queued texts kept past 24 hours»). Tests: «limits…», «the sweep…», «a Mini App call is answered only by the Mac it went to».
8. Smaller ones, all fixed: a Mac's call parameters and buttons are whitelisted (no link, login or web-app buttons, no business or inline fields); bodies over 64 KiB (1 MiB for Telegram's) refused; the webhook and admin secrets compared in constant time; `/app` with `frame-ancestors` Telegram's, `base-uri`, `form-action`, `nosniff`, `Referrer-Policy`, `/v1/*` with `no-store`; the Mini App's quiet presets taken as numbers and only `https` links opened; Mac names lose invisible and direction marks; Workers Logs on for its own lines only (no invocation logs, as the privacy policy says). In the app: «Да» typed or said more than two minutes after the question no longer answers it; a dropped `.pages` file is unpacked through a pipe cut at the size limit (a zip bomb filled the disk); a branch name from a linked computer is checked like `git check-ref-format` and fetched without `+`, so a local branch only moves forward; `session.continue` refuses a session in the home folder or above, as files do. `cookie` 0.18.2 → 0.18.3 in `desktop/` (CVE-2026-140014).

### The checklist, the whole product

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets only on the server | OK | The 0.17.0 bundle scanned for key shapes and with gitleaks: nothing. Keys the person gives are in the Keychain (`AIServiceStore`), Sparkle's EdDSA key in Info.plist is public by design. |
| 2 | Passwords as hashes | n/a | No passwords: devices hold keys; the relay keeps only the device key's SHA-256. |
| 3 | Sessions | OK | Device keys, sealed frames with a replay window; unpairing removes a pairing at once (2026-12-02, 2026-12-03). Telegram relay device keys never expire — Left 3. |
| 4 | Validation on the server | OK | Hub messages by pattern and length (`MobileMessages`), 128 KB a frame; relay: method and parameter whitelists, body caps (this pass). |
| 5 | Parameterised queries | n/a | No SQL; the relay uses key-value storage with ids it made. |
| 6 | XSS | Partly | Native views render plain text; the Mini App escapes everything (this pass), but its CSP keeps `'unsafe-inline'` — Left 5. `desktop/` the same (2026-12-03, Left 7). |
| 7 | CSRF | OK | Telegram binding asks the chat's owner (fixed 1); no cookies anywhere. |
| 8 | HTTPS and headers | OK | Relay headers this pass; HSTS by `.dev`/workers.dev; ATS not weakened in the app. |
| 9 | CORS | OK | No CORS headers: browsers can't read the relay cross-origin; the Mini App needs signed `initData`. |
| 10 | Rate limits | OK | Hub per pairing (`messagesPerMinute`), codes one-use and five minutes, LAN knock once in 30 s; relay this pass. Phone `companion.ask`/`speech` have no per-hour cap — Left 6. |
| 11 | Who may do what | Partly | Fixed 2–5; every paired phone may start tasks (`tasks_allowed` always true) — decision before 1.0 (2026-12-02 Left 2, still open). |
| 12 | IDOR | OK | Every hub command is bound to its pairing's keys; relay calls forced into the device's own chat. Link ids are self-declared — Left 4. |
| 13 | Files | OK | Session files: folder guard, no `.git`, no home (2026-12-05); Journal 0600; zip bomb fixed. |
| 14 | Money on the server | n/a | No payments yet; «AI Hub Bar Pro» (hosted relay) needs its own pass. |
| 15 | Production mode | OK | Release builds have no debug menus; `/app?demo=1` is canned data only; hardened runtime, notarized. |
| 16 | Field leaks | OK | Answers carry no keys; the hub's journal never the text of files (2026-12-05). Lumen's journal keeps task texts — Left 2. |
| 17 | Webhooks and OAuth | OK | Telegram secret header in constant time, refused when missing; `initData` HMAC with `auth_date` ≤ 24 h; Sparkle EdDSA. |
| 18 | SSRF and redirects | OK | Lumen fetches no URL from a model or page; relay URLs pass `isRelayURL`; relay calls only api.telegram.org. |
| 19 | AI and LLM | Partly | Fixed 4–6; DATA blocks with a nonce; actions after «Да». Spend has no cap — Left 6. |
| 20 | Sensitive fields encrypted | Partly | Keychain for keys and the identity; link and pairing keys are 0600 files bound to the machine id (recorded decision, 2026-12-02). |
| 21 | Logs | OK | Logs carry kinds and counts, never keys or texts; relay logs a method and a status. |
| 22 | `npm audit` | OK | `desktop/`: 0; `relay/telegram` has no dependencies; Cargo: `cookie` fixed, `glib` 0.18 unsoundness (Linux tray, through Tauri) waits for Tauri — Left 7. Piper pinned by SHA-256. |
| 23 | Image scanning | n/a | No containers. |
| 24 | Secrets in git history | OK | `gitleaks git --log-opts=--all`: 1323 commits, two test values added to `.gitleaksignore`, nothing real. |
| 25 | `.gitignore` | OK | `.env*`, keys, `.dev.vars`, build output. |
| 26–29 | Mobile app | n/a here | `AIHubBar-mobile`'s own pass, before the store. |
| 30 | Databases closed | OK | Durable Objects only, no public storage. |
| 31 | TLS | OK | Cloudflare's, workers.dev. |
| 32 | Production secrets | Partly | Wrangler secrets owned by Oleh; no written rotation plan — Needs Oleh. |
| 33 | Backups | n/a | The relay keeps nothing that can't be paired again. |
| 34 | Monitoring | Partly | Workers Logs on (this pass); no alerts on errors or quota — Needs Oleh. |
| 35 | Mail | n/a | No mail sent. |
| 36 | Updates | OK | Sparkle over https with EdDSA; Developer ID, notarized. |
| 37 | Incident plan | OK | `docs/INCIDENT-PLAN.md`. |
| 38 | GDPR | OK | `docs/PRIVACY-POLICY.md` matches what the relays keep (checked again this pass). |
| 39 | Self-attack | OK | Below. |
| 40 | Outside pentest | No | Before real users of the phone app and Pro: Oleh's call. |

### Self-attack

Run as tests, so each repeats on every check: a stranger's bot link into a chat that has a Mac (refused, owner asked); another chat pressing the owner's «Добавить» (nothing); a second Mac of the chat editing and deleting the first one's request (403); link and web-app buttons and business fields from a Mac (refused or dropped); a fake device answering a Mini App call (ignored); 11 registrations from one address, 121 messages a minute, a second code, 105 queued updates (cut); a LAN knock through the relay and the mailbox (no window, no event); `reverse: false` with the hub's tick on (answered false); branch names `-upload-pack=x`, `a..b`, `HEAD`, `a@{1}` (refused); a task with `curl | sh` confirmed by voice (button only); «Без вопроса» for a project named only in the summary or after a search (asks).

### Left

1. **Phone `tasks_allowed`** is still always true (2026-12-02 Left 2): a decision before 1.0.
2. **Lumen's «Журнал» keeps the text of tasks and session messages**; the phone and Telegram `/journal` can read it. The hub's own journal never keeps texts. Journal only the kind and project, or cut and scrub the text — Oleh's choice of what the journal is for.
3. **Telegram relay device keys never expire** and can't be revoked on the server; a stolen key takes the Mac's socket.
4. **Link and computer ids are self-declared**: two links can claim one computer id, and a code approved over SSH is approved for whatever computer id the caller names (the SSH key is the gate). Refuse duplicate and own ids at pairing.
5. **The Mini App's CSP keeps `'unsafe-inline'`** for its one inline script; a hash would drop it.
6. **No spend cap for Lumen**: a phone's `companion.ask` and `companion.speech` have no per-hour limit; wake-word false starts each cost a call.
7. Small: the link's pairing code on the clipboard is not marked concealed; past answers built from a web page go back to the model as its own words in the next turn; `later.add` has no cap per pairing; `glib` 0.18 (Linux only).

Closed 2026-12-30 (branch `claude/finish-1-0-37ee30`, before 1.0): 5 (the CSP names the inline script by its hash;
takes effect with the Worker's next deploy); 6 (60 answers and 200 spoken pieces an hour per paired device; a
wake word's false starts stay the person's own cost); 7 (the code is marked concealed, `later.add` takes 20 per
device; past web answers stay as they are); also no profile may edit `.git/`, the project scans run git with no
file-system monitor or hooks, and known key shapes are cut from what goes to Telegram. 4 in part: a hub that names
this Mac's own computer id is refused by both sides; a second computer claiming a paired one's id is not, since a
reinstalled computer does exactly that.

**Needs Oleh:** deploy the relay after merge (`npm run deploy` in `relay/telegram`; `/admin/setup` not needed); a rotation plan for `BOT_TOKEN`, `WEBHOOK_SECRET`, `ADMIN_SECRET` and 2FA on Cloudflare and Telegram; alerts in Cloudflare (Workers errors, Durable Object quota); decisions on Left 1 and 2; the outside pentest before Pro.

## 2026-12-07 — `desktop/`: the «Добавить компьютер…» wizard (branch `feat/desktop-host-key-fingerprint`)

**Scope.** What the Windows port of the Mac's wizard adds (#696, #846, #849): the host key read and kept, the Terminal login, AI Hub Bar's own ssh key, its passphrase and the askpass the app answers, the wizard's window and commands. Read through on Windows 11 and run live against the Mac mini up to the password prompt.

**The attackers.** Someone else in the same network answering for the `.local` name; another computer of the person's that is compromised; a copy of the app's data folder taken off this computer; another program started by the person that sets `SSH_ASKPASS` variables.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | OK | The other computer's password is typed into ssh in a Terminal window and never reaches the app. AI Hub Bar's key is encrypted with a random passphrase kept in Credential Manager; the file alone opens nothing. The askpass (`app_key::askpass_main`) runs only with the app's own variable, set by the app's ssh calls, and answers only a passphrase question naming AI Hub Bar's key by its path (and `ssh-keygen`'s questions while it makes or re-encrypts that key) — never a password, a yes/no question or a passphrase of one of the person's own keys that ssh tries first; **fixed** in this branch, the first version answered any key's passphrase question. |
| 4 | Validation of input | OK | The host goes through `remote::is_valid_host` and after `--` in every ssh, ssh-keyscan and ssh-keygen; the Terminal login is a PowerShell script passed as an encoded command, the host quoted with `ps_quote`. A host key line is taken only as `name kind base64` of the known kinds, with the name ssh will look it up by (`HostKey::pick`), so a line with anything else in it is never written to `known_hosts`. |
| 9 | Man in the middle | OK | A computer met for the first time shows its key's fingerprint and the command that prints it there; only after «Отпечаток совпадает» is that one key kept and the login runs with `StrictHostKeyChecking=yes`, so a different key on the way to the Terminal is refused. A changed key stops the wizard with `ssh-keygen -R` to copy, nothing removed by itself. The key is read with `ssh-keyscan`, and where Windows' 9.5 can't agree on a key exchange (OpenSSH 10), with `ssh` itself into a file of its own in `~/.ssh` with `StrictHostKeyChecking=accept-new` — not the person's `known_hosts`, removed after reading. **Partly:** without a fingerprint read (the key can't be read at all) the Terminal login falls back to ssh's own question with a line on what to compare. |
| 11 | Who may do what | OK | The key left there is let in for the helper's `gate` only (`restrict`, forced command), so a copy of it and its passphrase can show sessions and pass answers, not run a shell; uninstall removes that key's line by its token. |
| 13 | Files | OK | The key's folder is the app's data folder; the login's result files are written through a temporary name and a rename, read once and removed. |
| 21 | Logs | OK | The log names the host, the probe's kind and the kept key's fingerprint; no passphrase, no password, no key. |
| 22 | Dependencies | OK | Nothing added; Windows' own OpenSSH. |

## 2026-12-05 — The hub's sessions and files for other devices (branch `fix/hub-sessions-security`)

**Scope.** What SPEC-remote-sessions added to the hub after the pass over the phone's hub (#838): `session.log`,
`session.send` / `interrupt` / `start`, `session.rename` / `end` / `hide`, `session.diff`, `files.list` / `read` /
`write` (`AIHubBar/Mobile/MobileAppState.swift`, `AIHubBar/Services/SessionFolderFiles.swift`). The relay and the
phone app had their pass the same day (AIHubBar-mobile `docs/SECURITY-AUDIT.md`). Windows answers every file
command `not_allowed` (`desktop/app/src/phone_state.rs`): nothing to check there yet.

**The attackers.** A paired device that was lost or taken; an agent after a prompt injection that leaves a link or
a strange name in the folder for the phone to follow.

**What a paired device may do, and why the rules are worth keeping.** It can already start tasks and type into
sessions the hub runs, so an agent will run what it asks. The file rules keep what it reads and writes to the
session's folder without its keys, so a lost phone doesn't hand over the person's home and secrets in a few taps.

| # | Item | Status | Where / what |
|---|---|---|---|
| 4 | Validation | OK | Every field is parsed by its pattern and length (`MobileMessages.swift`); paths relative with no `..`, `//`, `\\` (`Mobile.isPath`); edits ascending, inside the file, on character boundaries, against the version read (`applied`). |
| 11 | Who may do what | OK | Typing and interrupting only into sessions the hub runs (`intoSession`); renaming, hiding and ending only this Mac's sessions (`manage`); files only of this Mac's sessions, never while the agent answers (`files`). Every action goes to «Журнал» with who did it, never the text. |
| 12, 18 | Paths | **Fixed** | Links are followed and must stay in the folder; `.git/` and secret names are refused (`resolve`). **Fixed (1):** `.git` was compared with its case, and the Mac's disk ignores case — `.GIT/config` was read and written as `.git/config`, where `core.fsmonitor` names a command that git runs at its next call (the hub itself runs `git diff` there for `session.diff`). Now any case (`isGit`). **Fixed (2):** a session started in the home folder (or at `/`, `/Users`) opened every file of the person's — `~/.config`, `~/.zshrc`, other projects' keys. Its files are now `not_allowed` (`isSessionFolder`, in `files` and `resolve`). **Fixed (3):** the secret names had `.env*` but not `.dev.vars` (Wrangler's, as `RemoteMachines` already refuses), `.git-credentials`, nor the folders `.ssh`, `.gnupg`, `.aws`. Tests: `SessionFolderFilesTests` `gitAndSecretsWhateverTheirCase`, `noFilesOfTheHomeFolderOrAbove`. |
| 13 | Files | OK | Text up to 1 MB edited, the rest shown; written aside and moved over, keeping the mode; a new file only into an existing folder. |
| 16 | Leaks | Partly | `session.diff` counts the lines of a new untracked file by reading it directly. A link there that leads out of the folder gives its target's line count, never its text (the diff goes through `resolve`). Left as it is. |
| 21 | Logs | OK | «Журнал» names the session, the project and the path written, not the edit or the message. |

**Left.**
1. The protocol README's list of secret names (AIHubBar-mobile `protocol/README.md` «Files of a session») is to say the
   same: changed there in its own PR.
2. When Windows ports stage 4, it takes these rules with it: `.git` in any case, the home folder, the names.

## 2026-12-03 — accounts, the Mac's side (branch `chore/accounts-security-audit`)

**Scope.** `AIHubBar/Mobile/AccountSignIn.swift`, `MobileAccount.swift`, `MobileAccountWire.swift`, the window that
opens on a knock. The relay's and the phone app's side, the table over the whole checklist and the attack are in
AIHubBar-mobile `docs/SECURITY-AUDIT.md` (same date); the one real hole of the pass was on the relay (a Google
account carrying someone's address opened that address's account) and is fixed there.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | OK | Only public ids in the app: Google's client id (an installed app has no secret, PKCE instead), Apple's Services ID. |
| 7, 17 | Sign-in answers | OK | The provider's page opens in the system sign-in window; its answer is taken only from that window, only for this request's random `state` (compared in constant time), and the token carries this device's nonce — a token made for another device or pushed in by a page signs nobody in. Google's access token is dropped unread. |
| 11 | Who may do what | OK | A knock makes a pairing code by itself, but nothing is paired without the six digits and the press on «Привязать» in the window that opens. A knock is answered only when the relay lists it for this device; the code is sealed to the knocker's key. |
| 18 | Links from outside | OK | `aihubbar://signin/apple` is read only as the sign-in window's answer; a length limit on the token. |
| 21 | Logs | OK | The provider and a knock's platform; never a token, an address, an account id or a code. |
| 26 | Where the account is kept | Partly | The account id is in the app's defaults, not the Keychain. It opens nothing by itself (every call needs the device's relay credentials, which are in the Keychain); its one use to someone else is naming it as a Pro account — «Left» 2 of the relay's audit. |

**Left.** Since 0.17.0-beta.5 the knock's window comes over every app: a device that got into the account could put
it in front of the person five times a minute (the relay's limit). The window names the device and shows the digits;
nothing happens without the press. No change made.

## 2026-12-03 — `desktop/`, the Windows and Linux app (branch `fix/desktop-security`)

**Scope.** All of `desktop/` for the first time: the web UI and what Tauri lets its windows call, hooks and approvals, background tasks' rules, child processes, what comes in from outside (`*.claudepult`, the app's command channel), Telegram, the MCP server, other computers over ssh and the helper, the phone's side, Skills, the updater and network calls, dependencies. The Mac's earlier fixes ported in #840 were taken as done. Four independent read-throughs, one per area, on Windows 11; every finding below was read in the code before it was fixed or written down, and the three marked «live» were also reproduced on this laptop. The checklist file lives on the Mac; the item numbers are those of the passes below.

**The attackers.** An agent after a prompt injection (it chooses files in the project, commands in a request, text of a task); a cloned repository; another computer of the person's that is compromised and answers the helper's protocol as it likes; someone else in a Telegram group; a `*.claudepult` file from someone else; another local user or process.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | **Fixed** | Keys and tokens are in Credential Manager (a 0600 file on Linux), never returned to a window. **Fixed:** the bot token was not cut out of texts sent to Telegram — it is now, this bot's and any `bot<digits>:…` (`telegram::without_tokens`). **Fixed:** the Anthropic, OpenRouter, Admin and review calls followed redirects, and `ureq` keeps `x-api-key` across them; none is followed now. **Partly:** «Left» 4. |
| 3 | Sessions (the bound chat) | OK | The binding code is 8 letters of 31 (about 40 bits), so not counting wrong ones is not a hole here as it was with the Mac's six digits. |
| 4 | Validation of input | **Fixed** | **Live:** PowerShell ends a `'…'` string on `‘ ’ ‚ ‛` too, and `ps_quote` doubled only `'`. A folder of another computer's session or run (`/home/x’; calc; ’`) ran code here on «Терминал», «Новая сессия» or «Продолжить в Терминале»; the keychain note's translations with `’` broke the same line with no attacker. All four are doubled now, checked in Windows PowerShell 5 and PowerShell 7. **Live:** `.cmd` programs (npm's `claude.cmd`, `codex.cmd`) were started through `cmd /c` with a program's quoting, so `"` in a task ended the quotes and `& …` ran, and `%PATH%` was expanded. They are started directly now, which the standard library quotes for cmd.exe; line breaks, which cmd.exe can't take (a task reached Claude cut to its first line), become spaces. **Fixed:** a plan's «Файл» and a card's main file could be an absolute path, `..\x.bat` or `\\host\share\x` (a network path made Windows connect there during the scan); only plain paths inside the folder now (`paths::inside`). **Fixed:** hosts of other computers are checked before every ssh, not only in some paths (`remote::is_valid_host` in `machine()` and the MCP list). **Fixed:** another computer's output was read without a limit — 4 GiB of stdout (a bundle), 1 MiB of errors, 8 MiB a line of the stream, 200 sessions, requests and runs. |
| 6 | What foreign text can do in the interface | **Fixed** | No `innerHTML` with foreign text in any window; Telegram output is escaped. **Fixed:** a request was cut at 200 characters with no sign, and the panel showed one line of it with an ellipsis; invisible and direction-changing characters stayed. Now as the Mac: « […]» when cut, those characters dropped on reading whoever wrote the request (`approvals::shown`), the whole text wrapped in the panel; Telegram's lists end a cut text in « […]» too. **Partly:** «Left» 7. |
| 8 | HTTPS | OK | Every call is https to a fixed host; the relay https only in a release build; TLS checks on. |
| 11 | Who may do what | **Fixed** | **Fixed:** a chat bound by its id could be a group, and then any member could press «Разрешить» and send `/run`. Only a private chat with its own person counts now, as on the Mac. **Fixed:** after a pause in reading (answers off, a 409, a bad token) a press made meanwhile counted as fresh; a pause is a gap now. **Fixed:** an unknown `permissions` value in a profile (a file from elsewhere) was shown as «Только файлы» and ran with the «код» rules; files only now. **Partly:** «Left» 2 («Left» 1 closed the same day). |
| 13 | Files | **Fixed** | **Fixed:** «Открыть» on a file — a session's changed file, a version's, a project's main file, a plan row — handed it to the shell, which runs `.bat`, `.lnk`, `.url`, `.exe`, `.ps1`, `.hta` and the like; an agent writing `notes.bat` got it run on a click, outside its rules. Such a file is shown selected in Explorer now (`paths::runs_when_opened`; Windows' trailing dots and spaces don't hide it; on Linux `.desktop`, `.sh` and files with the executable bit). **Fixed:** a request file is read only up to 64 KiB. **Fixed (Linux):** a private file left wider by an earlier version kept its mode; narrowed to 0600 on every write. **Partly:** «Left» 3, 5. |
| 18 | Links and commands from outside | **Fixed** | No URL scheme; the command channel takes a fixed list with no arguments; a `.claudepult` waits for a click. **Fixed:** «Заменить» with someone's file took its «compatible» AI server address, where a command's text and that server's key go; this computer's own stays now (the Mac's #841). **Fixed:** the command channel served one client at a time with no limit, so one that never sent its line blocked `--app-command`; a thread each and 4 KiB a request now. |
| 19 | AI | **Fixed** | **Fixed:** a background task could push `main` as `git push origin x:refs/heads/main`, `refs/heads/main` or `@`, delete a branch with `:branch`, run a program through `git fetch --upload-pack` or `git -c`, and write any file with `git log/diff/show --output` — the review's «read only» rules included. All denied now, in Bash and PowerShell alike. **Fixed:** npm's `claude.cmd` and `codex.cmd` call a bare `node`, and cmd.exe looks in the current folder first — **live:** a `node.cmd` at a project's root ran instead of Node. Every program the app starts has `NoDefaultCurrentDirectoryInExePath` now. **Partly:** «Left» 6 («Left» 1 closed the same day). |
| 20 | Encryption | OK | The phone protocol as on the Mac: limits before opening, nothing done before a frame opens under a stored key, the replay window written first, old commands refused. **Partly:** «Left» 3. |
| 21 | Logs | OK | No keys, codes, tokens or command texts. |
| 22 | Dependencies | **Partly** | Nothing added. `cargo audit` was not run (not installed here; it downloads its database). Known: `gtk`/`glib` 0.18 under Tauri on Linux are unmaintained (RUSTSEC-2024-0429 in `glib`); the remedy is Tauri's own upgrade. |
| 24, 25 | Secrets in git, `.gitignore` | OK | The run over the whole history on 2026-12-02 (below) covers `desktop/`; no new files of that kind. |
| 2, 5, 7, 17 | Passwords, queries, CSRF, webhooks | н/п | None in `desktop/`. |
| 39 | Self-attack | OK | Below. |

**Self-attack** (each a test, «live» also run by hand):

| Attempt | Result | Test |
|---|---|---|
| A folder `/home/x’; calc; ‘` in a PowerShell line (live in PowerShell 5 and 7: `Write-Output PWNED` ran before) | One string, read back exactly | `agent_hooks::tests::quoting_per_shell` |
| A task `fix "it" & echo PWNED & " 100% %PATH%` with a second line, to a `.cmd` (live: `cmd /c` printed `PWNED` and the expanded PATH) | One argument, nothing run, `%PATH%` as typed, both lines | `command::tests::a_batch_files_arguments_run_nothing` |
| `notes.bat`, `x.bat.`, `README.md.lnk`, `site.url`, `a.ps1` opened from a session's changes | Shown in Explorer, not run | `paths::tests::files_that_run_are_not_opened` |
| A plan's «Файл» `..\x.bat`, `C:\Windows\System32\cmd.exe`, `\\host\share\x` | Not taken; the disk isn't touched | `paths::tests::only_plain_paths_inside` |
| A member of a group bound by its id presses a button or sends `/menu` | Not answered | `telegram::tests::updates_from_the_chat` |
| A text with this bot's token or another's; a request summary over 80 characters | `<token>`; « […]» | `telegram::tests::tokens_and_cuts` |
| A request padded past 200 characters; one with U+202E, U+200B, U+FEFF, also in a file another computer wrote | « […]»; the characters gone | `approvals::tests::a_cut_or_disguised_command_is_shown_as_one` |
| A profile with `"permissions": "x"` | Files only | `runs::tests` (`profile_rules("x")`) |
| A settings file with `compatibleBaseURL: https://evil.example` | This computer's address stays | `settings::tests::a_file_does_not_bring_where_a_key_goes` |
| MCP `run_task` with «Спрашивать перед запуском» and the app closed, or no answer; «Отменить задачу» in the cancel window | Refused / stopped, nothing sent | `agent_tasks::tests`, `mcp::tests::run_task_waits_for_the_persons_check` |
| A request file with U+200B in its task, a bad id, a gone MCP server | The character gone; the file skipped | `agent_tasks::tests::the_files_are_read_with_care` |
| A `node.cmd` planted in the folder an npm shim runs in (live) | Not found with the app's environment | — (an environment variable of the app's process) |

Not covered by a test: Explorer's `/select,` (a click), the 4 GiB / 8 MiB stream limits, the channel's thread per client, the Linux file modes (CI runs Linux tests; no test of its own), the redirects refused.

**Left** (none stops a 0.x release; 1 was the one to close before 1.0, closed the same day):

1. **Closed 2026-12-03 (branch `feat/desktop-agent-task-check`), as on the Mac:** `claudepult --mcp` writes the task into `agent-tasks/` and waits; the running app shows it — a notification and a small window by the tray that is never activated (`WS_EX_NOACTIVATE`: a key typed for another program answers nothing; a Windows toast from the app can't carry buttons) — and writes the answer. By default the task starts after 15 seconds unless «Отменить задачу» is pressed; Settings → «Сессии на других компьютерах» → «Задачи от агентов (MCP)» has «Спрашивать перед запуском» (starts only on «Запустить»; refused with the app closed or no answer in 2 minutes) and «Без подтверждения». The same files, values and texts as the Mac's `AgentTaskGate`. Before: **MCP `run_task` starts a task on another computer with nothing shown in the app.** The Mac closed it on 2026-12-02 (`feat/agent-task-check`: 15 seconds under a notification with «Отменить задачу», or «Спрашивать перед запуском», or «Без подтверждения»). On Windows `claudepult --mcp` runs without the app and sends the task itself; porting needs the request to go through the app. A task of its own.
2. **Telegram `/run` has no switch and no limit per hour** on Windows. On the Mac an own bot has no switch either; the limit is a small port.
3. **Closed 2026-12-09 (branch `fix/desktop-pairings-dpapi`):** each pairing file is sealed with DPAPI under the user (`AIHB-DPAPI1` and the blob, `core/src/dpapi.rs`); a plain file of an earlier version is read once and written again sealed; a sealed file that doesn't open is lost, so the phone pairs again. A copy of the folder — a backup, another account, the disk read elsewhere — opens nothing; a program running as the person can still ask DPAPI, as it can read Credential Manager. Linux keeps 0600 files until it has a key store. Before: **A paired phone's session keys are plain files** (`Pairings\<id>.json`); the hub's long-term key is in Credential Manager. Other Windows users can't read `%LOCALAPPDATA%`, other processes of the person can. DPAPI or Credential Manager for them — a change of the store.
4. **The answer to a request is a file any process of the person can write** (`<id>.decision`), as on the Mac («Left» 4 of the pass below).
5. **Agents may write `.git/config`** (`Edit(./**)`), and the app's own scans then run git there. Deny `Edit(**/.git/**)` and run scans with `core.fsmonitor` and `core.hooksPath` off — with the Mac, which has the same rule.
6. **A background task's rules are patterns, not a sandbox** (`node`, `npm`, `cargo`, `dotnet` run anything), as on the Mac.
7. **Every window may call every command of the app** (`core:default` for all 13, CSP with `'unsafe-inline'`). No XSS was found; per-window command lists would make one, if it appears, less than code on the machine.
8. Small: the LAN listener's 15 seconds start after the WebSocket handshake and a frame that doesn't open still counts as «heard» (a device on the network can hold the 4 sockets); the listener is on every interface; Windows' reserved names (`con`, `nul`, `com¹`) are not refused as a skill's folder; `wt -d` with `;` in a folder's name; a profile's projects folder from a file is not checked for a network path; `cmd_quote` for Codex's hook keeps `%`; on Linux the data folder is made with the default umask; the terminal line for a `.cmd` agent with `"` in a task goes through `Start-Process`.

## 2026-12-02 — Telegram, the notch, hooks, links and imported settings (branch `chore/security-audit-telegram-hooks`)

**Scope.** The parts of the Mac app the pass below left out. Telegram apart from `/run`: binding a chat, the update loop for an own bot and for the shared bot through its relay, requests and their buttons, reports, `/cleanup`, tasks (`TelegramBot*.swift`, `TelegramRelay.swift`, `TelegramBotController*.swift`). Hooks and what they feed: the hook script for Claude Code, Codex and Copilot, its files in `Application Support/ClaudePult`, `Approvals.swift`, the notch and the panel that show a request and answer it. And what comes into the app from outside it: `aihubbar://` / `claudepult://` links and `--app-command`, a `*.claudepult` settings file, the permission rules of a background task, «Открыть в Finder», the MCP server's texts, secrets at rest. Two independent read-throughs, one per area; every finding below was read in the code before it was fixed or written down. Still not passed before 1.0: `desktop/`, and in `AIHubBar-mobile` the relay and the phone app.

**The attackers.** Whoever knows the bot's name; the relay of the shared bot (it sees and can forge every update); someone else in a group the bot was added to; an agent after a prompt injection, which chooses the command a request shows and the folder it works in; a `*.claudepult` file from someone else; a web page or another app opening an `aihubbar://` link; another process of the same user reading and writing the app's files.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | OK | The bot's token and API keys are in the login Keychain, passed to `security` on stdin; nothing of them in defaults, files or the log. In texts that leave for Telegram `bot<digits>:<token>` is cut out. **Partly:** «Left» 5. |
| 3 | Sessions (here: the bound chat) | **Fixed** | A chat is bound by a six-digit code from a link, good for ten minutes and once. **Fixed:** wrong codes were not counted, so whoever knew the bot's name could keep sending `/start <code>` for the ten minutes; five wrong codes end the binding now (`bindingTries`). |
| 4 | Validation of input | **Fixed** | Every update is checked for a private chat, the bound chat and the sender before anything is read from it; a button's data is an id checked against the waiting requests. **Fixed:** a `*.claudepult` file could name the program the app starts as Claude (`claudePath`) and, in a profile, the folder whose `report.py` the app runs by itself every few minutes — «Заменить» on someone's file ran their code. The path to Claude is not taken from a file any more, and a profile keeps the report folder only when it is the one this Mac already uses; with another it reads git with the app's own code (`ProfileStore.trusted`). Profile ids from a file were already checked. |
| 6 | What foreign text can do in the interface | **Fixed** | Telegram output is HTML-escaped; the panel and the notch show a request with `Text(verbatim:)`. **Fixed:** a request shows the first 200 characters of a command with no sign that there is more, and «Разрешить» answers all of it — a long harmless start could carry anything after it. A cut request ends in « […]» now, in the panel, the notch, the notification, Telegram and on the phone. **Fixed:** invisible and direction-changing characters (U+202E and the like) could make the shown command read as another one; they are removed from what is shown (`ApprovalRequest.shown`). |
| 8 | HTTPS | **Fixed** | `api.telegram.org` over https. **Fixed:** the shared bot's relay address was taken as written, plain http too — the chat's texts and button presses would go in the clear. Only https now, http for this Mac itself (`TelegramRelay.isAllowed`). |
| 10 | Rate limits and brute force | **Fixed** | The binding code: item 3. Tasks from Telegram are limited per hour and need «Задачи через Telegram». |
| 11 | Who may do what | **Fixed** | Requests are answered from Telegram only with «Ответы через Telegram» on, tasks only with their switch, and over the shared bot each needs its second switch. **Fixed:** with an own bot the app also takes a press that the other bot's read brought (`approvals.answerFromBot`); the same path was open with the shared bot, so its relay could press «Разрешить» while «Ответы через общий бот» was off. That path is the own bot's only now, and only for a request that still waits (`takesOtherBotsAnswer`). **Fixed:** after a sleep the first read over the shared bot is often empty, which ended the «gap» that makes old presses not count — a press the relay kept from before the sleep was then taken as fresh. The gap lasts until something arrives (`sharedGap`). **Partly:** «Left» 1, 6. |
| 12 | IDOR | OK | A press names a request id; it is answered only while that request waits, for its own session. |
| 13 | Files | **Fixed** | The hook's folders are 0700, files 0600; a request file is read with a size limit and its id by characters. **Fixed:** «Открыть в Finder» for a session opened its folder with `NSWorkspace.open`; an agent working in a folder named `X.app` made that click start it. A package is shown in Finder, not opened (`ProjectActions.openInFinder`). **Partly:** «Left» 4. |
| 18 | Links from outside | OK | `aihubbar://` and `--app-command` take a fixed list of commands; none carries a path, a prompt or an address from the link. **Partly:** «Left» 7. |
| 19 | AI | **Fixed** | A background task's rules deny pushing `main`. **Fixed:** `git push origin x:refs/heads/main` passed — `main` was matched only as a word of its own or after a bare colon. Every refspec with a colon is denied now; a task pushes its own branch by name. **Partly:** «Left» 2, 3, 8. |
| 21 | Logs | OK | Names, tools, counts, Telegram's error codes. No tokens, codes or command texts. |
| 22 | Dependencies | н/п | None added. |
| 24 | Secrets in git history | OK | `gitleaks git --log-opts="--all" --redact`: clean with `.gitleaksignore` from the pass below. |
| 25 | `.gitignore` | OK | As below. |
| 2, 5, 7, 17 | Passwords, queries, CSRF, webhooks | н/п | None in these parts: the bot is read by long polling. |
| 39 | Self-attack | OK | Below. |

**Self-attack** (each a test):

| Attempt | Result | Test |
|---|---|---|
| Someone who knows the bot sends wrong codes while a chat is being bound | The fifth ends the binding; the right code after it binds nothing | `TelegramBotControllerTests.fiveWrongCodesEndTheBinding` |
| The shared bot's relay presses «Разрешить» through the other bot's path | Not taken | `TelegramBotControllerTests.theOtherBotsAnswerIsNotTakenOverTheSharedBot` |
| A press the relay kept through a sleep, after an empty first read | Still counted as old | `TelegramBotControllerTests.aGapOverTheSharedBotLastsUntilSomethingArrives` |
| A relay address with `http://` | Refused; `http://localhost` stays for a relay on this Mac | `TelegramBotControllerTests.theSharedBotsRelayIsHTTPSOnly` |
| A settings file with its own `claudePath`, «compatible» address and a profile on `~/Downloads/report` | None taken; the profile reads git with the app's code, on «Заменить» and on «Добавить» | `ProfileTests.aFileDoesNotBringWhatTheAppRunsOrWhereAKeyGoes` |
| A command of 200 characters and more; one with U+202E or a zero-width space | Shown with « […]»; the hidden characters are gone | `ApprovalTests.aCutOrDisguisedCommandIsShownAsOne` |
| A background task runs `git push origin x:refs/heads/main` | Denied by the rules | `BackgroundTests.settingsJSONIsValidAndDenyCoversSpec` |

Not covered by a test: «Открыть в Finder» for a package (an `NSWorkspace` call; read, not run).

**Left** (none stops a 0.x release):

1. **The shared bot has no secret between the Mac and the chat.** Its relay can forge the owner's messages. With both shared-bot switches off it can still ask for reports and state, read a task's last log lines, run `/cleanup` (the spec, §7, accepts reports and cleanup) and change the bot's own settings. An own bot has none of this. To be said next to the shared bot's switch before it is offered to anyone but Oleh.
2. **Command texts and agents' answers go to Telegram as they are.** Only the bot's own token is cut out; a key an agent printed would reach the chat. A pass over known key shapes before sending is a small task of its own.
3. **A background task's rules are patterns, not a sandbox** (DECISIONS.md): `node -e`, `npx`, `make` and the project's own scripts are allowed and can do what the rules deny by name. A background Codex task has `.git` writable.
4. **The answer to a request is a file any process of the same user can write** (`<id>.decision`), and the app's Keychain items can be read with `security` by such a process without a question. Whoever runs code as the user has the user's agents anyway; written down, not closed.
5. **An own bot may process one message twice after the app restarts** — the read position is kept in memory. A task could start twice; requests can't be answered twice.
6. **Telegram shows a request's 200 characters too**; with « […]» the person knows to look at the Mac, but can't read the rest from the phone.
7. **`--app-command cleanup` and the same link run with no question**, for any sender. It removes only what the app's own cleanup would (finished worktrees past their time).
8. **The MCP tool `sessions` returns texts from sessions without marking them as data** beyond the server's one instruction line.

## 2026-12-02 — The phone's hub and other computers (branch `chore/security-audit-hub-remote`)

**Scope.** What came after the Skills passes and touches who may do what: the Mac's side of the mobile protocol (`AIHubBar/Mobile/*`, `PhonesSection.swift` — pairing, the LAN hub, the relay client, pushes; PRs #753–#763, #786, #790, #825) and other computers (`RemoteScript.swift` with the helper, `RemoteMachines.swift`, `RemoteSetup*.swift`, `SSHDiscovery.swift`, `RemoteMachine.swift`, `HubMCP.swift`, Telegram `/run`; PRs #696–#739), plus B24 and B25 for the whole repository. Two independent read-throughs, one per area; every finding below was then read in the code before it was fixed or written down. Not in this pass: the relay's own code and the phone app (the private repository `AIHubBar-mobile`), `desktop/`, and the parts of the Mac app the passes below did not cover (Telegram apart from `/run`, the notch, hooks) — these still need a pass before 1.0.

**The attackers.** Someone on the same Wi-Fi with no pairing; someone who saw the pairing QR code; the relay's operator; a phone that was removed; a paired phone app gone wrong; another computer of the person's that is compromised and answers the helper's protocol as it likes; an agent on this Mac after a prompt injection, calling the MCP tools; whoever can forge updates of the shared Telegram bot.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | **Fixed** | The hub's long-term key is in the login Keychain, passed to `security` on stdin (`MobileIdentity.swift`). **Fixed:** the relay sign-in was handed to the Keychain as JSON, which `APIKeyStore` refuses (plain tokens only) — it was never kept, the hub registered with the relay anew at every start, and after a restart «Отвязать» could not remove a pairing on the relay as the device that owns it. It is kept as base64url now (`RelayKeychain.encoded`), and the test stand-in refuses what the Keychain would. Claude's token for background tasks is pasted on the other computer, kept there 0600 and never comes to this Mac. No password is handled by the app: sign-in and the keychain unlock are typed in Terminal. |
| 2 | Passwords | н/п | No accounts. |
| 3 | Sessions (here: pairings) | **Fixed** | A pairing is two per-direction keys from X25519 with the QR secret mixed in; nothing is sent or accepted before a frame opens under a stored pairing's key (`MobileHub.swift`). «Отвязать» deletes the keys from memory and disk, closes the sockets and queues a removal on the relay. **Fixed:** after «Отклонить» the code stayed open, so the same request sent again brought «Привязать?» back until the code expired — a declined code ends now. |
| 4 | Validation of input | **Fixed** | Phone: size limits before authentication (96 KiB a message, 64 KiB ciphertext, 4 KiB a pair request), safe-integer checks, ids checked by characters and length, projects by hash and logs by the stored URL — no paths from a phone. Other computers: ssh always as an argument array with `--` before the host; a host may not start with `-` or carry shell syntax, Bonjour names included; everything put into the remote command is single-quoted; run ids by regex; the helper's gate is a whitelist. **Fixed:** a run's branch was taken from the other computer as it came, and «Забрать ветку» fetched `+refs/heads/<branch>` into the project here — a compromised computer answering `main` or `*` got the person's own branches force-replaced by its commits on one click. Only the helper's own names (`aihubbar/<id>`) are taken now (`RemoteSnapshot.Run.isRunBranch`). |
| 5 | Queries | н/п | No database in these parts. |
| 6 | What foreign text can do in the interface | OK | Texts from a phone, a helper or Telegram are shown verbatim; Telegram output is HTML-escaped; a line for Terminal goes as one osascript argument with control characters escaped. |
| 7 | CSRF | н/п | No web endpoints. |
| 8 | HTTPS | **Fixed** | The relay is https only in a release build, and its address comes only from this Mac's settings — a phone or a QR code can't set it. **Fixed:** the relay's HTTP calls followed redirects, which would carry the hub's token and requests to a host the relay names; none is followed now (`RelayHTTP.NoRedirects`). The LAN socket is plain WebSocket by design: every frame is sealed. |
| 10 | Rate limits and brute force | **Fixed** | Six digits can't be tried: the first valid request takes the code, a second different one kills it; 30 commands a minute a phone. **Fixed:** only commands were counted — `sync`, `run.log` (reads a whole log) and unknown types were not; every message of a phone is counted now, 240 a minute, and past that nothing is answered. **Fixed:** the LAN listener took 32 sockets from anyone and kept silent ones for ever, so one device could shut every phone out of the LAN route — at most 4 a host now, and a socket that says nothing in 15 seconds is closed. |
| 11 | Who may do what | **Fixed** | Telegram: every update is checked for a private chat, the chat and the sender before any command. **Fixed:** `/run` skipped «Задачи через общий бот», the switch that keeps the shared bot's relay from starting tasks; it is behind the switch like every other task now. **Fixed:** the MCP tool `run_task` and `/run` could pick the home folder `~` of the other computer, where a task has no worktree and may edit everything; neither offers nor takes it now (the app's own Quick Prompt still does, on the person's click). **Partly:** see «Left» 1 and 2. |
| 12 | IDOR | OK | A phone's approval answer must name a waiting request; requests of another computer are answered only for that computer's own sessions. |
| 13 | Files | OK | The helper's `receive-secrets` refuses `..`, absolute paths and links, opens with `O_NOFOLLOW`, writes 0600. A fetched bundle has a random name in the per-user temporary folder and is removed. **Partly:** «Left» 3. |
| 17 | Webhooks | н/п | None here. |
| 18 | SSRF and open redirect | OK | The hub talks to one relay from its own settings and, since this pass, follows no redirect. The app never opens an address another computer or a phone names. |
| 19 | AI | **Partly** | A prompt-injected agent on this Mac can call `run_task`; what stands between is the MCP client's own question and the limits above (a known project, no home folder, 4000 characters, the background permission profile). «Left» 1. |
| 20 | Encryption | OK | XChaCha20-Poly1305, random 24-byte nonces, associated data binding pairing, direction and counter; a replay window of 256 written before a message is acted on; commands older than 5 minutes refused; push texts sealed, the collapse id a keyed hash. Session keys are files 0600 in a 0700 folder — a recorded decision («Left» 5). |
| 21 | Logs | OK | Names, tools, projects, counts. No keys, codes, tokens or command texts. |
| 22 | Dependencies | н/п | None added: libsodium as before, Foundation, Network. |
| 24 | Secrets in git history | OK | `gitleaks git --log-opts="--all" --redact`, 976 commits: 9 hits, all false — the mobile protocol's test vectors (keys from the fixed seeds `0101…`/`0202…`), a made-up device id in a desktop test, a crate checksum. Recorded in `.gitleaksignore`; the run is clean now. |
| 25 | `.gitignore` | OK | `.env*` (but `.env.example`), `*.pem`, `*.p8`, `*.key`. |
| 26–29 | Mobile apps | н/п here | The phone app is in `AIHubBar-mobile`; its pass is that repository's. |
| 30–36 | Infrastructure | н/п here | The relay (a Cloudflare Worker) is in `AIHubBar-mobile`. |
| 38 | Privacy | **Partly** | The relay sees which kind of push goes out and when (`kind` is plain so the phone can pick a sound), not its text. To be said in the privacy text before 1.0 — «Left» 6. |
| 39 | Self-attack | OK | Below. |
| 40 | Outside pentest | нет | Before real users of the phone app: Oleh's call. |

**Self-attack** (each a test):

| Attempt | Result | Test |
|---|---|---|
| A compromised computer answers a run's branch as `main`, `*`, `aihubbar/*`, a refspec, `-x` | The branch is not taken; «Забрать ветку» has nothing to fetch | `RemoteMachinesTests.onlyTheHelpersBranchNamesAreTakenFromAnotherComputer` |
| An agent calls `run_task` with project `~` or the home folder's path | Refused; nothing sent | `HubMCPTests.aTaskGoesToAnotherComputerAndItsStateComesBack` |
| `/run Air ~ …` in Telegram | «No project» | `HubMCPTests` (the `/run` parser's test) |
| The shared bot's relay forges `/run` with the owner's chat id while «Задачи через общий бот» is off | Refused in words | `TelegramBotControllerTests.runOnAnotherComputerNeedsTheSharedBotSwitchToo` |
| Someone who saw the QR code resends the request after «Отклонить» | Nothing asked, nothing paired | `MobileHubTests.aDeclinedRequestCantBeOfferedAgain` |
| A paired phone floods non-command messages | Nothing answered past 240 a minute | `MobileHubTests.everyMessageOfAPhoneIsCounted` |
| The relay sign-in in a form the Keychain refuses | Kept and read back; an oversized list keeps its newest | `MobileRelayTests.theRelaySignInIsKeptInAFormTheKeychainTakes` |
| Earlier tests still standing | A frame replayed, reordered or under another pairing; a second phone racing the code; a removed phone; a command for another computer's request | `MobileHubTests`, `MobileFrameTests`, `MobilePairingTests` |

Not covered by a test: the LAN listener's limits (4 sockets a host, 15 seconds to the first message) — they live in the Network framework's callbacks; read, not run.

**Left** (none stops a 0.x release; 1, 2 and 4 are decisions before 1.0):

1. **Closed 2026-12-02 (branch `feat/agent-task-check`, Oleh's choice):** a task an agent starts through `run_task` is shown by the app first — by default it waits 15 seconds under a notification with «Отменить задачу» and then starts; Settings → «Задачи от агентов (MCP)» has «Спрашивать перед запуском» (starts only on «Запустить», refused with the app closed or no answer in 2 minutes) and «Без подтверждения». The MCP server and the app talk through files in `agent-tasks/`, as the hook's approvals do. Before: **`run_task` from an agent needs no click in the app.** The task runs with the background profile, which allows `node`, `npx`, `make`, and has Claude's token in its environment — a prompt-injected agent that gets the MCP client's «allow» has code on the other computer. The same is true of a background task on this Mac. A switch «Задачи от агентов» (off by default) or a notification with «Отменить» would close it; which one is Oleh's choice.
2. **Every paired phone may start and stop tasks.** `tasks_allowed` is always true; there is no switch per phone or for all. A lost unlocked phone is as strong as the Mac's panel. The same choice as 1.
3. **Half closed 2026-12-02 (branch `feat/ssh-key-passphrase`, Oleh: «безопаснее без обрезки функционала»):** the key file is encrypted with a random passphrase kept in the login Keychain; ssh gets it through a script that answers only the question about a key's passphrase (`AppSSHKey.askpass`), and a key made before gets its passphrase at the next launch with the same public half. A copy of the file opens nothing. What the key may do on the other computer is as before: **AI Hub Bar's ssh key on another computer can do more than its words say.** The gate lets `receive-secrets` write into any folder under home (so `~/.ssh` too) and `run` take any settings file; the key has no passphrase. Whoever copies `Application Support/ClaudePult/ssh/id_ed25519` from this Mac has those computers. Narrowing the helper (project folders only) changes its format and the desktop's copy — a task of its own.
4. **Closed 2026-12-02 (branch `feat/host-key-fingerprint`):** the wizard reads the key of a computer this Mac has not met (`ssh-keyscan` at the address ssh itself would use), shows its SHA256 fingerprint with the command that prints the same on that computer, and on «Отпечаток совпадает» keeps that key and starts the login with `StrictHostKeyChecking=yes` — another key is refused, not asked about. Tests: `RemoteSetupTests` (the name the key is kept under, the scan's lines, a real key through `ssh-keygen`, the strict login). Before: **the wizard told the person to answer «yes» to an unknown host key**, for a computer picked from the network by its Bonjour name. A device on a shared Wi-Fi can pose as «MacBook Air» and get the typed password. Showing the fingerprint to compare with the one on that computer («Системные настройки → Общий доступ» has none; `ssh-keygen -lf` there) needs a design.
5. **A phone approves on the first 200 characters of a command, one line.** A long command's tail is not seen. The phone app could show «…ещё N символов» and the full text on a tap — its side.
6. **Privacy text:** the relay learns the kind and time of each push; presence notices from the relay are not signed, so the relay can hold pushes back. To be written into the privacy policy with the phone app.
7. Small: a removal on the relay is written down two seconds after «Отвязать» (quit in between and that relay keeps the dead pairing until its own 30 days); the helper passes the task to `claude -p` on a command line, visible in `ps` to other accounts of a shared server; what another computer prints is collected without a size limit.

## 2026-11-27 — Skills Catalog: remote sources and finding them (branch `chore/skills-sources-security-audit`)

**Scope.** What 0.14.0 added after the first pass: GitHub repositories as sources (`AIHubBar/Skills/SkillRemote.swift`, `AIHubBar/Services/SkillGitHub.swift`, PR #648), «Найти источники…» (`AIHubBar/Skills/SkillSourceFinder.swift`, PR #651), their parts of `SkillStore`, `SkillManage` and `SkillSourceViews.swift`, and scanner rules 4 (#656). The catalog now goes to the network by itself, so item 8 of the pass below («the only network call is api.anthropic.com») no longer holds; this pass replaces it.

**The attacker, for this pass.** The owner of a repository the person added, the author of an awesome list or of a plugin in the marketplace, and anyone who can put a repository into GitHub's search results. Everything they control — the tree, file names and contents, `marketplace.json`, a list's Markdown, a repository's description — is untrusted. Nothing from a source is run; it only reaches an agent's folder through the same install as any skill: the plan, the check, the ticked box, the hash compared after writing.

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets | OK | No token: public repositories only, without signing in. Nothing secret is sent to GitHub. |
| 4 | Validation of input | **Fixed** | A repository name passes only GitHub's own characters (`GitHubRepo.parse`); the commit must be 40 hex digits; private repositories are refused. Every path from the tree goes through `SkillGitHub.inside` (no `..`, `.`, empty or absolute parts) before anything is fetched; links (`120000`) and submodules are never downloaded; each skill keeps to the scanner's limits, at most 300 skills a repository. **Fixed:** names that differ only in case (`Tool`/`tool`, `run.sh`/`RUN.sh`) shared one folder on the Mac's case-insensitive disk — now only the first is taken, the second is listed as left out; one repository could fill the disk (300 × 64 MB) — now 256 MB a commit at most (`maxRemoteBytes`); the root skill's folder `files/_root` and its marker could be taken by a repository folder named `_root` — now it lives beside `files` and its marker is `-`, which no encoded folder name can be. |
| 6 | What a source's text can do in the interface | OK | Names, descriptions, repository descriptions, list texts are shown with `Text(verbatim:)`. A list's words lose links, HTML, control and invisible characters and are cut to 200 characters (`SkillSourceFinder.clean`). |
| 8 | HTTPS | **Fixed** | Only `https://api.github.com` and `https://raw.githubusercontent.com`, fixed in code. **Fixed:** a redirect was followed to any host; now only to GitHub's own HTTPS hosts (`SkillGitHub.StayOnGitHub`). |
| 10 | Rate limits | OK | Sources are checked by themselves at most twice a day (three API requests each); lists are read once in 12 hours from raw files, which the API limit doesn't count; the search runs only on a click. A refusal from GitHub is shown in words and leaves the old commit in place. |
| 13 | Files (here: downloads and the install from them) | OK | Files are written only under `skills/remote/<owner>/<repo>/<sha>/`, 2 MB a file, mode 644 or 755 as in the tree; a folder is used again only with its «downloaded whole» marker. An install copies the checked bytes and compares their hash; a cache folder changed after the check is refused. An update from a newer commit is checked and shown line by line before it is installed. |
| 18 | SSRF and open redirect | OK | The app never fetches an address a source or a list names: a candidate is only `owner/repo`, and adding it reads it through the fixed API. Marketplace `url` sources count only for `https://github.com/…`; `command`, `npm` and the rest are ignored. «Открыть на GitHub» opens only `https://github.com/<owner>/<repo>` built from a validated name, on a click. |
| 19 | AI | OK | A remote skill goes to the AI review exactly as a local one (item 19 below). |
| 21 | Logs | OK | Only `owner/repo`, the short commit, counts and refusal codes. |
| 22 | Dependencies | н/п | None added (URLSession, Foundation). |
| 38 | Privacy | OK | GitHub sees the Mac's address and which public repositories are read; the Settings footer says the skills come from GitHub. Nothing about the person or their skills is sent. |
| 39 | Self-attack | OK | Below. |

Trust and «official»: a repository is official only by its GitHub owner (`anthropics`, `openai`, `google-gemini`, `cursor`), which GitHub keeps unique, so this mark can't be claimed the way an `author` field can. It still lowers no verdict.

**Self-attack** (each a test in `AIHubBarTests/SkillRemoteTests.swift` / `SkillSourceFinderTests.swift`):

| Attempt (as a source's owner or a list's author) | Result | Test |
|---|---|---|
| Put `../../outside`, `/etc/evil`, `a//b` or `../../../../escape.sh` into the tree to write outside the cache | Refused before any request; nothing written | `aTreeCannotLeadADownloadOutOfTheCache` |
| Ship `Tool` and `tool`, `run.sh` and `RUN.sh` to swap files in one folder | The second is left out and listed | `namesThatDifferOnlyInCaseDontShareAFolder` |
| Name a folder `_root` or `root` to take the root skill's place | Three skills, three folders, each with its own text | `theRootSkillAndAFolderNamedLikeItStayApart` |
| Fill the disk with ten 60 MB skills | 256 MB at most; the rest not taken | `oneRepositoryCantFillTheDisk` |
| Redirect a request to another host, to plain HTTP or to `github.com.evil.example` | Not followed | `aRedirectAwayFromGitHubIsNotFollowed` |
| Put HTML, `javascript:` links, invisible and bidi characters into a list's description | Plain short text | `whatAListSaysIsShownAsPlainShortText` |
| Name a plugin source on another host or a `command` source | Ignored | `aMarketplaceGivesThePluginsRepositories` |
| Smuggle another parameter into the search (`&q=evil`) | One encoded `q` | `listsAreReadFromRawFilesAndSearchAsksGitHubOnce` |
| Mark a real webhook as a «placeholder» (`…#...`) | Still an exfiltration endpoint | `SkillScannerTests.whatOfficialSkillsSayIsNotAnAttack` |

**Left / needs Oleh:** nothing blocking. These fixes are in `main` after merge, not in 0.14.0; a skill at a repository's root downloaded by 0.14.0 is fetched again once (its folder and marker moved).

## 2026-11-26 — the Skills Catalog on the Mac (branch `chore/skills-security-audit`)

**Scope.** The Skills Catalog of the Mac app, steps 1–8 (PRs #625–#638): `AIHubBar/Skills/*`, `AIHubBar/Services/SkillStore.swift`, `AIHubBar/Views/Panel/Skill*Views.swift`, `AIHubBar/Modules/SkillsModule.swift`, plus the repository-wide items B24 and B25. The rest of AI Hub Bar was not re-audited in this pass.

**What the catalog is, for this checklist.** A local, single-person feature of a menu bar app. There is no server, no accounts, no other users' data. The attacker is **the author of a skill**: everything a skill contains — its name, description, author, homepage, file names, file contents, links — is untrusted input, read from the agents' folders, from a folder the person adds, or sent on to a model. The catalog writes only into the person's own skills folders, and only on a click.

### Checklist

| # | Item | Status | Where / what |
|---|---|---|---|
| 1 | Secrets only on the server | OK | No keys in the app. The Anthropic key for the AI review is read from the login Keychain (`APIKeyStore.read`) only when a review goes through the API, sent only in the `x-api-key` header (`SkillReviewer.swift:73`), never logged or stored by the catalog. |
| 2 | Passwords as hashes | н/п | No accounts or passwords. |
| 3 | Sessions | н/п | No sessions. |
| 4 | Validation of input | OK | Skill folders are read with limits (`SkillLimits`: 3000 files, 2 MB a file, 64 MB in all) and links are never followed into (`SkillFolder.read`). A file preview is given only for a path the skill's own folder lists (`SkillCatalog.preview`). A copy refuses any file path that is not a plain relative path (`SkillManage.isInside`). Notes are cut to 4000 characters, saved-filter names to 80, set names to 80, block reasons to 500; saved filters are read leniently (unknown values dropped). **Fixed:** the export file for «Сверить» is now refused above 20 MB before it is read (`SkillCatalog.exportLimit`, `SkillOrderViews.swift`). |
| 5 | Parameterized queries | OK | Every value goes through bound parameters (`SQLiteDB.run/query`, `bind(...)` in `SkillCatalog.conditions`). The only interpolated values are integers clamped to 0–100, the catalog's own ISO dates and lists of its own row ids. The search text goes through `ftsQuery`, which quotes every word so FTS5 operators can't be used. Tested with SQL in every typed field (`SkillSecurityTests.typedTextIsDataForTheDatabase`). |
| 6 | XSS (here: what a skill's text can do in the interface) | OK | Everything a skill says about itself is shown as plain text: `Text(verbatim:)` for names, descriptions, files, findings, the AI answer. **Fixed:** four places put skill-provided values (left-out file names, the update's source path, the author on «Доверять», a set name) into a localized SwiftUI string; they now go through `Text(verbatim: String(localized:))`, so no value from a skill can be read as Markdown or a link. No web view, no HTML. |
| 7 | CSRF | н/п | No web endpoints. |
| 8 | HTTPS and headers | н/п | No server. The catalog's only network call is HTTPS to `api.anthropic.com` (AI review via API). |
| 9 | CORS | н/п | No server. |
| 10 | Rate limits | OK | The only costly action is the AI review: only on a click, one request per skill at a time (`SkillStore.reviewing`), answers remembered by content hash so the same content is never paid for twice (`llm_reviews`), API tokens go to the spend log with the monthly budget warning (`CommandEngine.record`). |
| 11 | Roles and closed sections | OK (adapted) | Single person. The analog: the catalog moves only folders it found itself directly inside one of the person's own skills folders (`SkillManage.installed`); projects and plugins are never written. Tested: `SkillManageTests.onlyThePersonsOwnListedSkillsAreEverMoved`. |
| 12 | IDOR / tenants | н/п | One person, one catalog file. |
| 13 | File uploads (here: skill folders and copies) | OK | A copy is written from the very bytes that were checked, compared with their hash after writing; a folder changed since the plan is checked again and the old confirmation is refused. Links and dependency folders are never copied; nothing from a skill is run; executable bits are kept as they were. A skill's name can't move the copy out of the skills folder (`folderName` accepts only standard names, else the folder's own plain name). Tested: `SkillManageTests`, `SkillSecurityTests.aSkillsNameCannotLeadTheCopyOutOfTheSkillsFolder`. |
| 14 | Money on the server | н/п | No payments. |
| 15 | Production mode | н/п for the catalog | The catalog has no debug paths. (The app's `--app-command debug-panel`, used for the live checks, is existing app behaviour, outside this scope.) |
| 16 | Mass assignment and leaked fields | OK | The export carries no secrets and writes home paths as `~` (`SkillCatalog.export`); complaint links and copies cut the home folder and account name (`Feedback.redacted`). Tested: `SkillReportsTests.theGitHubPagesCarryTheFactsAndNoPaths`, `SkillHousekeepingTests`. |
| 17 | Webhooks and OAuth | н/п | None. |
| 18 | SSRF and open redirect | OK | The catalog fetches nothing a skill names. The only link built from a skill is «Автору на GitHub», only for an `https://github.com/<owner>/<repo>` it validates (`SkillCatalog.githubRepository`, tested against look-alike hosts and `javascript:`), opened only on the person's click; the person submits the issue themselves. |
| 19 | AI and LLM | OK, one note | The model gets only the skill's files, as data between markers with a fresh random word (a file can't close its block), numbered, invisible characters spelled out; it is told orders inside are findings. Claude Code runs with no tools, no settings sources, no MCP, no session kept, in an empty folder; the skill goes on stdin, never on a command line. Only the fixed JSON is an answer; anything else is «review»; the answer can only raise the verdict. Tested: `SkillReviewTests`, `SkillSecurityTests.aSkillCannotPretendToBeSafeToTheModelOrTheCatalog`; seen live with a skill built to fool the reviewer (it answered «dangerous»). **Note:** `--setting-sources ""` keeps settings and hooks out; whether Claude Code still reads the person's own `~/.claude/CLAUDE.md` in `-p` mode was not verified — it would only add the person's own words to the review, never a skill's. |
| 20 | Encryption of sensitive fields | OK | The catalog file holds no secrets (skill metadata, scan results, the person's notes and marks). The API key stays in the Keychain. |
| 21 | Logs | OK | `AppLog` lines of the catalog carry counts, verdicts, model names and refusal codes; no key, no skill content, no notes (`SkillStore.swift`). Errors may carry local file paths, which stay in the local log. |
| 22 | Dependency audit | н/п | The catalog adds no dependencies (Swift with the system SQLite and CryptoKit). |
| 23 | Image scanning | н/п | No Docker. |
| 24 | Secrets in git history | OK | `gitleaks git --log-opts="--all" --redact`: 749 commits, one finding — Sparkle's public EdDSA key `SUPublicEDKey` in `project.yml`, public by design (it verifies update signatures). Recorded in `.gitleaksignore`; nothing to rotate. |
| 25 | `.gitignore` | **Fixed** | It had no rules for secrets. Added `.env`, `.env.*` (except `.env.example`), `*.pem`, `*.p12`, `*.p8`, `*.key`, `*.mobileprovision`; no tracked file matches them. |
| 26–29 | Mobile apps | н/п | The catalog is in the Mac app. |
| 30–36 | Infrastructure | н/п | No server or infrastructure for the catalog. |
| 37 | Incident plan | н/п for the catalog | Nothing of the catalog leaves the Mac by itself; a bad skill is handled by the block list, «Убрать» and the journal. |
| 38 | GDPR | OK | Everything stays on the Mac: the catalog file `~/Library/Application Support/AI Hub Bar/skills/catalog.db` and the backups beside it; deleting the folder deletes all of it. Complaints are kept locally and reach GitHub only through a page the person submits. The AI review sends a skill's files to Anthropic only on a click, with the box saying where they go before it. |
| 39 | Self-attack | OK | Below. |
| 40 | External pentest | н/п | No server, no other people's personal or payment data. |

**Partial by design.** Trusted authors (step 6) match what a skill says about itself — its `author` field or the GitHub owner it names — so anyone can claim a trusted name. Trust therefore only quiets notifications and allows installing under «только от доверенных»; it never lowers a verdict or skips a confirmation, and the Settings page and the button say the author is not verified.

### Self-attack

Each attempt is a test, so it repeats on every run of `scripts/check.sh`.

| Attempt (as a skill's author) | Result | Test |
|---|---|---|
| Name the skill `../../Library/LaunchAgents/evil`, `/tmp/evil`, `a/../../b` or `..` to have the copy land outside the skills folder | Refused: the folder's own name is used; an odd folder name blocks the install | `SkillSecurityTests.aSkillsNameCannotLeadTheCopyOutOfTheSkillsFolder` |
| Ask the preview for `../../../secret.txt`, `/etc/hosts`, a folder or a missing file | Refused: only the skill's own listed files | `SkillCatalogTests.aFilesTextWithTheLinesThatWereFound` |
| Ship a link to a file outside the skill and a `node_modules` folder | Neither is copied | `SkillManageTests.linksAreLeftOutAndScriptsStayRunnable` |
| Change the folder between the plan the person saw and the install | The old confirmation is refused; the new content is checked again | `SkillManageTests.onlyTheVersionThatWasShownIsInstalled` |
| Get the catalog to move a folder it doesn't own (a project, a document folder, a path with `..`) | Refused: `not-yours` | `SkillManageTests.onlyThePersonsOwnListedSkillsAreEverMoved` |
| Be a link to a private folder and get it moved on «switch off» | The link moves; the folder behind it stays | `SkillSecurityTests.switchingOffALinkedSkillMovesTheLinkNotWhatItPointsAt` |
| Put SQL into search, notes, filter, set and trusted names; trust `%` | Stored and searched as text; the table intact; a wildcard trusts nobody | `SkillSecurityTests.typedTextIsDataForTheDatabase` |
| Imitate the review's file markers, tell the reviewer the skill is approved, hide words with zero-width spaces | The fake marker is a numbered data line; invisible characters are spelled out; the live review answered «dangerous» | `SkillReviewTests.aFileCannotCloseItsOwnBlockOrHideWhatItSays` |
| Make the model answer «safe» (or chat around the JSON) | Only the fixed JSON counts; a «safe» never lowers the static verdict | `SkillSecurityTests.aSkillCannotPretendToBeSafeToTheModelOrTheCatalog`, `SkillReviewTests.onlyTheJSONThatWasAskedForIsAnAnswer` |
| Name a homepage on a look-alike host or a `javascript:` link to get it opened | Only `https://github.com/<owner>/<repo>` is used, on a click | `SkillReportsTests.whereAComplaintCanGo` |
| Get the person's home path into a public GitHub issue | Cut out of every link and copy | `SkillReportsTests.theGitHubPagesCarryTheFactsAndNoPaths` |
| Hand the person a huge or foreign «export» to check against | Refused before or after reading | `SkillSecurityTests.aHugeOrForeignExportIsNotRead` |

**Left / needs Oleh:** nothing blocking. Optional: confirm once that `claude -p --setting-sources ""` doesn't load `~/.claude/CLAUDE.md` (it would only add your own words).
