# SPEC: other computers through the relay

Asked by Oleh on 2026-12-02 («надо доработать вопрос с облачным SSH» → «Через наш relay»); **agreed the same day** with
the three decisions at the end («Да, все три»). Today another computer is seen only over SSH, which works only where that computer can be reached directly —
in practice the same network. This spec lets one AI Hub Bar see and steer another from any network, through the
phone's protocol and relay (SPEC-1.0.md «One protocol, one relay»), instead of SSH.

The wire and the relay live in the private repository `AIHubBar-mobile` and are described only there
(`protocol/README.md`, `docs/SPEC-mobile.md`); this spec is the Mac's side and what it asks of the wire. What the
relay carries for free and what needs a plan is decided there too, not here.

## The example

The Mac mini is at home, the Air is in a café. On the Air's panel the section «Mac mini» shows the Mac mini's sessions
as the SSH section does today: which wait for an answer, how full their context is, the background tasks. A request
«Разрешить?» from a session on the Mac mini is answered from the Air. Later (stage 2) «run task B on the Mac mini» from
the Air's Claude goes there the same way.

## Why the phone's protocol, not a tunnel for SSH

- **Through NAT on both sides**, nothing to open on a router, no third-party app (Tailscale and the like stay a hint
  in help for people who want SSH from anywhere).
- **Sealed end to end** (libsodium, the relay never reads a frame), paired by a code and six digits, unpaired from
  either side — already built, tested against the shared vectors and checked by the security pass (#838).
- **The data is already there.** The hub sends the phone `computers`, `sessions`, `requests`, `runs` (with its
  workers) and takes `approval.answer`, `task.start`, `run.stop`, `run.log`, `run.fetch_branch`. A Mac reading
  another Mac is that phone, written in Swift.
- **Windows the same way**: `desktop/` has the hub's side too (#804–#831), so a Windows laptop and a Mac see each other
  without SSH on Windows.

What it costs: the other computer must run AI Hub Bar (an SSH worker needs only the helper), and a computer that is
asleep or off is not seen — as with SSH.

## Roles

Each AI Hub Bar is already a **hub** (it answers phones). It gets a second role, a **controller** of another hub,
playing the phone's side of a pairing: a fresh key pair per pairing, `pair.request`, the six digits, sending
direction 1. Roles are per pairing: the Mac mini can be the hub of the Air's pairing and the controller in another.
The relay already counts a device's role per pairing, so a Mac keeps its one device id there.

**Both ways**: seeing each other is two pairings, one each way. Linking offers the other way in the same step
(decision 2), so the person links once.

## Linking

In the «Компьютеры» window and in Settings → «Сессии на других компьютерах», next to «Добавить компьютер…» (SSH):
**«Связать через интернет…»**.

1. **A computer already added over SSH**: one button on its card, «Связать через интернет». The controller asks the
   helper there over SSH for a fresh pairing code from that computer's AI Hub Bar and pairs with it — no code to carry
   and no six digits to compare (decision 1): the SSH key already proves both computers are the person's.
2. **Any other computer**: on that computer «Привязать компьютер» shows the code as the phone's QR code plus
   «Скопировать ссылку» (`aihubbar://pair?…`; between one person's Macs Universal Clipboard carries it). On this one
   «Связать через интернет…» takes the link (read from the clipboard when it holds one, else pasted), both show the
   six digits, the person presses «Привязать» on the computer being linked — as with a phone, nothing is paired
   without that press.
3. **The same network**: the controller finds hubs over Bonjour (`_aihubbar._tcp`, already announced) and lists them
   in «Связать через интернет» («В этой сети: MacBook Air»); «Попросить код» **knocks** — the first text message on
   that hub's LAN socket is `{"knock": {"name", "computer"}}`, answered `{"knock": "shown"}` or `"busy"` and closed.
   The hub opens its «Привязать устройство» window with a fresh code and «"MacBook Air" в этой сети просит код…»; the
   person presses «Скопировать код» there, and the controller takes the code from the clipboard by itself (Universal
   Clipboard between one person's Macs), then it is way 2: the six digits and the press. Changed on 2026-12-03 (Oleh:
   «Плюс стук по сети»): the code is **not** fetched over the LAN, because a code that travels unauthenticated lets
   anyone on the network stand in the middle — answer the controller with its own code, pair with the real hub
   itself, and try keys until both screens show the same six digits (a million tries take seconds). The digits
   protect only a code that came by a trusted path (the QR code, the clipboard). The knock carries no secret, one is
   acted on in 30 seconds whoever sends it, a knock from the hub's own computer id is refused, and nothing opens while
   a code is already on screen there. A hub is announced only while its server runs (a phone or computer paired, or a
   code open), so a computer with nothing linked is not listed: «Из любой сети: показать этот Mac» there makes it so.

Unlinking from either side, as a phone: «Отвязать» on the card; the other side drops the pairing on `unpair`.

## Seeing — stage 1

- **The connection**: the hub's LAN address first, the relay at the same time, the first socket that opens is kept
  (the phone's rule). `hello`, `sync`, then `state` and `patch`; the controller keeps the last state and shows its
  time while the hub is away. The relay's presence notice gives «на связи» / «не на связи, 12 мин».
- **The panel**: a linked computer's section is the SSH section (SPEC-remote-tasks stage 4: its colour, «ждут ответа»
  on top, folding) with a small route mark — «напрямую» or «через интернет». A computer both linked and added over
  SSH is listed once, matched by the computer id; its data come from the link, SSH stays for running tasks
  until stage 2.
- **The hub's workers** come with its state (`via: "worker"`) and are shown under it, never twice (matched by the
  computer id as well).
- **Answers**: «Разрешить» / «Отклонить» on a request send `approval.answer`; the hub's own rules apply as for the
  phone (`at` checked, request ids never reused).
- **Notifications** on the controller for the hub's «ждёт ответа» and finished runs, from `patch` — no push: a Mac
  keeps its socket open, and a sleeping Mac would not show a push anyway.
- **MCP and Telegram**: `sessions` and `list_computers` include linked computers (with `route`), so Claude on the Air
  sees the Mac mini's sessions.
- **The main window**: «Компьютеры» shows the link on the card (route, last contact, «Отвязать»), «Сессии и задачи»
  lists the linked computer's rows with the others.

## Tasks — stage 2

- `task.start`, `run.stop`, `run.stop_all`, `run.log`, `run.fetch_branch` from the controller, as the phone sends them.
  Quick Prompt, MCP `run_task` and Telegram `/run` pick the route by themselves: SSH when that computer answers over
  SSH (the project can be brought and configuration files sent, stages 2–3 of SPEC-remote-tasks), else the link.
- **Through the link a project is not brought**: frames are at most 64 KB and a queue 2 MiB, too small for a git
  bundle. The project must already be on that computer or on GitHub (the hub clones it, as today); configuration
  files are sent only over SSH. «Забрать ветку» through the link fetches the branch from GitHub after the hub pushed
  it; a project without a remote shows «забрать можно, когда компьютер в одной сети».
- Who may start a task there with no click on that computer follows decision 3.

## Later — stage 3

- `desktop/` (Windows, Linux) gets the controller's side — the same steps, after the Mac's.
- History and economics of linked computers in «Экономика AI» (`economics.get` exists).
  Economics part 1 (2026-12-04, `feat/linked-economics`): «Экономика» in the main window asks each linked computer
  on line for `economics` and shows its own 30 days under the month here — Claude Code's tokens there and their cost at
  the Anthropic API price set on that computer («цена API там не задана» without one).
  Part 2 (2026-12-04, `feat/linked-month-by-model`): `economics` carries `month_tokens` — the same 30 days by kind
  (`input`, `output`, `cache_read`, `cache_write`, whole numbers), sent with or without a price. The controller prices
  a linked computer's month at the model chosen in the table, as its own card; a computer on an older version sends
  none and keeps part 1's line. An added body field, which every reader ignores until it needs it (the protocol
  README: unknown body fields are allowed); the README's `economics` to describe it — the mobile session.

## What it asks of the wire (`AIHubBar-mobile`, a PR there that both sides read)

- `pair.request` from a computer: `platform` `macos` / `windows` / `linux` (the schema has them; the Mac's hub accepts
  only `ios` / `android` today), a computer id in it so the hub can match the controller to an SSH entry.
- The hub's side knows a controller from a phone: no push, no Live Activity, its own name in «Привязанные устройства».
- The relay's plan rules for a pairing whose controller is a computer (decided in the private repository).
- Way 1 (decision 1): a helper command over SSH that asks that computer's AI Hub Bar for a code and its consent to
  pair without the press.

## Order and checks

The wire PR first (`AIHubBar-mobile`), then stage 1 on the Mac: linking ways 2 and 3, the controller's frames and
replay window against the shared vectors (`MobileProtocolTests`), the section in the panel; then way 1.
Each stage checked live with the Mac mini and the Air: on the same network, then the Air on the iPhone's hotspot (a
real other network through the relay). Stage 2 after stage 1 is merged; stage 3 after both.

## Decisions (Oleh, 2026-12-02: «Да, все три»)

1. **An SSH-added computer is linked in one click**, without the six digits and the press there: SSH with AI Hub
   Bar's key already runs tasks there, the link gives no more.
2. **Both ways in one step**: linking the Air from the Mac mini also lets the Air see the Mac mini — a
   tick «и наоборот», on by default.
3. **A task from a linked computer** with no click on the computer that runs it follows the same rule as a task from
   the phone and from MCP `run_task`. That rule itself is still open (docs/SECURITY-AUDIT.md «Left», (1) and (2)):
   whatever is decided there applies here too.
