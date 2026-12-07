# SPEC: an account — sign in on every device, no code to carry

Asked by Oleh on 2026-12-02, pairing his iPad: «войти в аккаунт и всё… под одним аккаунтом везде, у него все будет
синхронизировано автоматически», with Apple, Google and plain registration; pairing by QR code or pasted code stays
for people who do not sign in. **Not agreed yet**: the three decisions at the end are Oleh's.

The server's side and the wire live in the private repository `AIHubBar-mobile` (the relay, `protocol/README.md`);
this spec is what the person sees, what the Mac does and what it asks of the relay.

## The example

Oleh signs in on the Mac mini once (Settings → «Аккаунт»). On the iPad, on mobile data, he opens AI Hub Bar and signs
in with the same account. The iPad shows «Ваши компьютеры: Mac mini»; he taps it. On the Mac a window comes up by
itself: «Привязать „iPad (Oleh)“?» with six digits, the same six on the iPad. He presses «Привязать» — the iPad
shows the Mac's sessions. No QR code, no shared network. A second Mac signed in to the account links the same way.

## What the account is, and is not

- **It is a directory**: which devices are the person's, and a way for one of them to knock on another from any
  network. Nothing else.
- **It never holds keys or content.** Sessions, commands and answers stay sealed between the two devices exactly as
  today (libsodium, the relay never opens a frame). Signing in gives the server nothing it could read them with.
- **It is optional.** Without it everything works as now: «Добавить устройство» → the QR code or the pasted code.
- **Pro follows it.** The account id is the one the relay already takes for Pro (`PUT /v1/devices/me/account`); a
  purchase is restored by signing in, on any device.

## Signing in

Three ways, one account (the same e-mail from Apple, Google and a code is one account):

- **Apple** — «Войти с Apple»; required by App Store review once Google is offered.
- **Google**.
- **E-mail** — a six-digit code sent to the address, valid 10 minutes, five tries. **No password**: nothing to leak,
  no «forgot password».

After sign-in the device holds an account token (Keychain, this device only) and is listed in the account: its relay
device id, its platform and its name («Mac mini», «iPad (Oleh)») — the name is new for the relay, which so far saw
none; it is kept so the person can tell their devices apart.

«Аккаунт» in Settings (Mac, Windows, the phone app): who is signed in, the account's devices with «Убрать» for each,
«Выйти», «Удалить аккаунт…».

## Linking through the account

It is today's pairing with the QR code replaced by a knock; the protocol after that does not change.

1. The phone (or another computer) lists the account's computers and the person picks one.
2. It **knocks**: leaves in the account a request for that computer with a fresh public key of its own.
3. The computer, signed in and running, sees the knock (it keeps one connection to the account), makes an ordinary
   one-use pairing code and leaves it for the knocker **sealed to that key** — the server passes it without being
   able to read it.
4. The knocker opens the code and sends the usual `pair.request`. Both screens show the six digits; the computer
   opens its window by itself and waits for «Привязать» (decision 1).
5. From here it is an ordinary pairing: unpaired from either side, listed among phones or «Видят этот Mac».

Why the digits stay: the server passes the knock, so a broken or dishonest server — or someone who got into the
person's mailbox and signed in as them — could knock with a key of their own. The press on the computer with the
digits compared is what keeps such a visitor out. A pairing answers «Разрешить» to agents and starts tasks: it is
remote control of the computer, and an e-mail account must not be enough to take it.

A knock for a computer that is off or asleep waits 10 minutes, then the phone says «Mac mini не на связи». At most
five knocks a minute per account; a computer shows one window at a time.

## What the server keeps

Per account: a random id; for each way of signing in — the provider and its subject id, and the e-mail address;
the devices (relay device id, platform, name, when added, when last seen); open knocks (10 minutes); e-mail codes
(a hash, 10 minutes). No passwords, no keys, no project names, nothing from sessions.

**Deleting the account** («Удалить аккаунт…», in every app — App Store and GDPR ask for it): the account, its
sign-ins and device list go at once; the devices' pairings stay until unpaired (they do not depend on the account);
Pro bought in a store stays the store's and is restored on a new account by the store.

Storing it on Cloudflare does not make Cloudflare the one who answers for it: we are the operator, so the privacy
policy names what is kept and why, and how to delete it.

## Stages

1. **Relay** (AIHubBar-mobile): accounts, sign-in by e-mail code, account tokens, the device list, knocks, deletion;
   tests with a stand-in mail sender. Needs no keys of Oleh's.
2. **Mac**: Settings → «Аккаунт», this Mac in the account, the knock's window (the pairing sheet's «Привязать?»
   step, opened by itself), «Ваши компьютеры» in «Добавить устройство» → «Компьютер».
3. **Phone app**: sign-in screen, «Ваши компьютеры», the six digits.
4. **Apple and Google** on all three, when their keys are set up.
5. **Windows** (`desktop/`), the privacy policy, the account's part of SECURITY-CHECKLIST.

## Needs Oleh

- **A domain** (decision 2): codes must be sent from an address on a domain of ours, and sign-in with Apple and
  Google outside Apple's own platforms returns to a web address on it. The relay is on `workers.dev`, which cannot
  send mail.
- **Apple Developer**: the «Sign in with Apple» capability for the app ids, a Services ID and a key for the web
  return. **Google Cloud**: an OAuth client per platform. Claude sets these up in the browser with Oleh signed in;
  passwords and confirmation codes are Oleh's to type.
- **A mail sender** on that domain (Cloudflare's or Resend's), its key as a relay secret.
- **A privacy policy** page, before the first outside user signs in.

## Decisions for Oleh

1. **The press on the computer for each new device.** Recommended: yes, once per device — the window comes up by
   itself, it is one click. The alternative Oleh described («не надо привязывать») links every signed-in device with
   no click at all, and then whoever gets into the account's e-mail controls the agents on the computers.
2. **Which domain.** One Oleh has, or a new one (about 10 € a year).
3. **E-mail code, no password.** Recommended as written; a password can be added later, a leaked one cannot be undone.
