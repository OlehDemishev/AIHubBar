# AI Hub Bar — Privacy Policy

> **DRAFT, 2026-12-08 — not published, not legal advice.** Written by the agent from the code of both repositories
> (the data inventory is at the end). Before it goes on the site and into the App Store, Google Play and Microsoft
> Store listings, Oleh fills the places marked **[TO FILL]**, decides the points in «Open questions», and ideally has
> a lawyer read it. SECURITY-AUDIT item 38 (both repositories) waits for it.

**Effective date:** [TO FILL]

AI Hub Bar is a menu bar app for macOS and Windows that shows your AI coding agents, their limits and costs, and lets
you work with them from your other computers and from the AI Hub Bar app on your phone or tablet. It is made by
**Oleh Demishev** («we», «us»), an independent developer, [TO FILL: country of residence]. AI Hub Bar is not
affiliated with Anthropic, OpenAI, Google or any other AI provider.

The short version:

- **Most of what AI Hub Bar knows stays on your own devices.** There is no analytics, no tracking and no crash
  reporting service in the apps.
- **An account is optional.** You need one only to link devices through our relay from any network.
- **What goes through our relay is sealed end to end.** The relay passes messages between your devices but cannot
  read them; it sees only who is linked to whom, when, and how much.
- **AI questions go to the AI service you chose**, under your own key or sign-in, and under that service's terms.

## 1. What stays on your devices

These are kept only on the device itself. We never receive them.

- **Settings, profiles and history** on the Mac (`~/Library/Application Support/AI Hub Bar`) and on Windows
  (`%LOCALAPPDATA%`): your projects, sessions, limits, costs, background tasks and the clipboard history (items from
  password managers are skipped).
- **Keys and tokens**: AI provider keys, Telegram bot tokens, the SSH key's passphrase, the GitHub token and the keys
  that seal your device links. They are kept in the macOS Keychain or Windows Credential Manager, and on the phone in
  its secure storage («after first unlock, this device only»). AI Hub Bar reads Claude Code's own sign-in when it
  checks your limits and does not store it.
- **«Log» («Журнал»)**: a record of what was done through the app (tasks, sessions, permission requests and who
  answered them). Your linked phones and your Telegram bot can show it to you (see section 3).
- **Lumen, the companion** (an optional module on the Mac):
  - What you ask it to remember is kept as plain files on the Mac (at most 200 facts). You can see, edit and delete
    them in Settings → «Companion» → «Memory».
  - **Kept conversations** («Keep conversations», off by default): when you turn it on, each question and answer is
    written to «Log», with keys removed, so the companion can answer «what did we talk about this morning?».
  - **Voice**: the wake word and speech recognition run on the device (Apple's on-device recognition). The microphone
    is used only while the companion listens.
  - **The screen**: only when you ask it to look, it takes one picture of the front window (or the whole screen, if
    you say so). The picture is sent to the AI service with your question and is not kept.
- **Logs**: a technical log on the Mac (`~/Library/Logs/AI Hub Bar`, up to 1 MB, without keys or tokens).

You can delete all of this by removing the app's folders, or the app itself, from your device.

## 2. What goes to the services you choose

AI Hub Bar works with third-party services that **you** choose and sign in to. What you send them is governed by
their own privacy policies, not this one.

- **AI providers** (for example Anthropic, OpenAI, Google Gemini, xAI, DeepSeek, Mistral, Alibaba Qwen, Moonshot Kimi,
  Z.ai, MiniMax, OpenRouter, Cursor, or any compatible server you set up), with your own key or sign-in:
  - to read your limits and costs (usage and cost reports);
  - when you run a task or ask a question: the prompt, and the context you allowed — for the companion, a summary of
    your sessions and of the last days of «Log», the facts it remembers, kept conversations if you turned them on,
    the notes Claude Code keeps on this Mac (by default only to Claude), and a picture of the screen only when you asked;
  - web search, when on: the search goes through that AI service's own search tool;
  - a skill's files to Anthropic, only when you ask for an AI review of that skill («Check») and confirm.
  Keys and tokens are removed from what the companion sends.
- **Paid voices** (OpenAI, Google Gemini), if you choose them: the text to be read aloud. Google may use text sent to
  the free tier of the Gemini API to improve its products. The free voices (Piper, Supertonic) are downloaded from
  GitHub once, when you press «Download», and then run on your Mac.
- **Telegram**, if you connect a bot: your own bot talks to Telegram directly. The shared bot @AIHubBarBot goes
  through our Telegram relay (section 3).
- **GitHub**: the apps check GitHub Releases for updates, and the «Skills» section reads public GitHub repositories.
  GitHub sees your device's IP address and what is downloaded. Feedback and crash reports open a pre-filled GitHub
  issue page in your browser; nothing is sent unless you submit that page yourself.
- **Public price and status data**: the list of model prices (models.dev) and Claude's status page. Nothing about you
  is sent.

## 3. Our relays

We run two relays on Cloudflare (Workers and Durable Objects). Cloudflare processes this data for us as a hosting
provider.

### The device relay (phone app, linked computers, accounts)

Messages between your devices — sessions, conversations, files, permission requests, pushes — are **sealed end to
end** with keys that only your devices hold. The relay cannot read them. It stores:

| What | Why | How long |
|---|---|---|
| A device record: a hash of its token, the platform (iOS, Android, macOS, Windows), when it was first and last seen, its pairings, its push token (if you allowed notifications) | to deliver messages and notifications | until the device has no pairing and was not seen for 30 days |
| A pairing: the ids of the two linked devices | to know who may talk to whom | until you unlink, or 30 days unused |
| Sealed messages waiting for a device that is offline | to deliver them later | up to 24 hours (at most 2 MiB per pairing) |
| Pairing requests, sealed | linking a new device | 5 minutes |

The relay sees metadata it cannot avoid: which devices are linked, when they are online, how much they send, and
which kind of notification goes out and when (not its text). It keeps no logs of its own. Your IP address is used
for rate limiting and is not stored.

**Notifications** go through Apple Push Notification service (iPhone, iPad) or Firebase Cloud Messaging (Android).
They carry a neutral title and a sealed part; the text is opened on your phone. A Live Activity on iPhone shows plain
counts and two labels, which go through Apple.

### Accounts (optional)

An account links your devices without scanning a code each time. You sign in with Apple, Google or [TO FILL when
built: an e-mail code]. We keep:

- the sign-in provider and **your e-mail address as the provider gave it** (shown to you in Settings), and a hash of
  that address or of the provider's id, to find your account;
- your devices' names (as you named them), platforms, and when they were added and last seen (at most 32 devices);
- for an e-mail sign-in: the code as a salted hash, for 10 minutes. [TO FILL when built: the e-mail with the code is
  sent through Resend, which receives your address and the code.]

**Deleting your account**: Settings → «Account» → «Delete Account…» on the Mac or in the phone app deletes the
account, its sign-ins and its device list at once. Device links you made stay until you unlink them or they are
unused for 30 days. Without a signed-in device, write to us (section 7) and we delete it by hand.

### The Telegram relay (the shared bot @AIHubBarBot)

If you use the shared bot instead of your own, the relay keeps which Telegram chat belongs to which of your devices,
the device's name and a hash of its key, and queues Telegram's updates (your message text and Telegram's sender
fields) for a Mac that is offline, for up to 24 hours. Pairing codes last 10 minutes. It logs only HTTP status codes.
Your own bot does not go through it.

## 4. Payments (AI Hub Bar Pro)

[TO FILL when Pro is live.] Draft: Pro for the phone app is bought through the App Store or Google Play. We never see
your payment details. RevenueCat, our subscription service, receives your account's id and your store purchase, and
tells the relay whether Pro is active; the relay keeps that answer for an hour (three days if RevenueCat cannot be
reached). A purchase stays with the store after you delete your account; cancel it in your store settings.

## 5. What we do not do

- No analytics, advertising or tracking in the apps, and no crash reporting service.
- We do not sell or share your data, and we do not use it to train AI models.
- We never hold your projects or your AI keys on a server.

## 6. Legal basis, your rights, children

- **Legal basis (EU/UK GDPR)**: the relay and accounts process data to provide the service you asked for
  (Art. 6(1)(b)); a minimum of metadata and rate limiting are kept for security (Art. 6(1)(f)). [TO FILL: confirm.]
- **Your rights**: access, correction, deletion, restriction, portability and objection. Most of your data is on your
  own devices, under your control. For the relay, delete your account in the app or write to us. You may complain to
  your data protection authority.
- **Transfers**: Cloudflare, Apple, Google and the AI services you choose may process data outside your country,
  under their own safeguards.
- **Children**: AI Hub Bar is a tool for developers and is not directed at children under [TO FILL: 13 / 16 in the
  EEA]. We do not knowingly keep data of children.

## 7. Changes and contact

We will publish changes here with a new effective date, and mention significant ones in the release notes.

Contact: [TO FILL: an e-mail address — the stores require one; today `site/support.html` has only GitHub issues].
Security issues: [TO FILL: the same address, or GitHub's private vulnerability reporting] — see docs/drafts/INCIDENT-PLAN.md.

---

## For Oleh: open questions

1. **A contact e-mail** — needed by the App Store, Google Play and GDPR. None exists in the repositories today.
2. **Your country of residence** — the operator's location and which data protection authority applies.
3. **Minimum age** — 13 everywhere, or 16 in the EEA (the GDPR's default for consent).
4. **Where it lives** — proposed: `site/privacy.html` (the site's address goes to the stores), with this Markdown as
   the source; a Russian version beside it if you want one.
5. **README and the site are now out of date**: `README.md` (lines 23, 90) and `site/index.html` (line 283) say there is
   no account and nothing goes through a server of ours. Since 0.17 there are optional accounts and the relay. To fix
   together with publishing the policy.
6. **Gemini's free tier** — the voice and the web search through Gemini: Google may use that text. Keep the warning in
   the policy only, or also in the app next to the choice?
7. **A deletion route without a device** (e-mail) — the draft promises it; needs the contact address.

## Sources (the inventory, 2026-12-08)

The relay: AIHubBar-mobile `relay/src/core.ts` (devices, 30 days), `relay/src/accounts.ts` (identities, accounts,
e-mail codes, 32 devices), `relay/src/push.ts`, `relay/src/activity.ts`, `relay/src/pro.ts`, `relay/README.md`,
`relay/wrangler.toml`; deletion `relay/src/index.ts` and `relay/test/accounts.test.ts`. The Mac: `AIHubBar/Models/AIService.swift`,
`Services/UsageService.swift`, `Services/HubLimits.swift`, `Services/AIServiceStore.swift`, `Services/AppLog.swift`,
`Models/ActionJournal.swift`, `Models/CompanionMemory.swift`, `Services/CompanionEye.swift`,
`Services/CompanionVoice.swift`, `Services/CompanionWebSearch.swift`, `Models/CompanionCloudSpeech.swift`,
`Skills/SkillReviewer.swift`, `Services/SkillGitHub.swift`; the Telegram relay `relay/telegram/src/hub.js`;
docs/SECURITY-AUDIT.md in both repositories. No analytics or crash SDK in either repository.
