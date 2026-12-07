# AI Hub Bar — incident plan

> **DRAFT, 2026-12-08 — not agreed with Oleh.** SECURITY-AUDIT item 37 (both repositories): «who revokes, how people
> are told», needed before a store release. Places marked **[TO FILL]** are Oleh's. This file names which keys exist and
> where their kind lives, never a key itself; `docs/RELEASE.md` already says as much in public.

## Who

AI Hub Bar has one person behind it: **Oleh Demishev** decides, revokes and tells people. An agent may prepare
everything (find the cause, write the fix, draft the notice, run the release script) but publishes, revokes keys,
writes to people and contacts authorities only on Oleh's word.

Reach Oleh: [TO FILL: phone / Telegram]. A report from outside comes to [TO FILL: security e-mail, or GitHub's
private vulnerability reporting on `OlehDemishev/AIHubBar`, to be switched on].

## What counts as an incident

| Level | Examples | Act within |
|---|---|---|
| **1 — critical** | A signing key leaked (Sparkle, Developer ID, the Windows updater key); a release that harms people's Macs or sends data out; the relay's Cloudflare account or its secrets taken; the GitHub account taken | at once, the same day |
| **2 — serious** | A security bug that can be used from outside (the relay, pairing, the hub, Telegram); an OAuth client secret or a push key leaked; the shared Telegram bot's token leaked | 24 hours |
| **3 — limited** | A bug that exposes data only on the person's own Mac, or needs their own action; a third party's incident that touches us (Cloudflare, Apple, Google, an AI provider) | the next release |

When unsure, treat it as one level higher.

## The first hour (every level)

1. **Write it down** in a private note: what was seen, when, by whom, what may be affected. Keep the evidence (logs,
   the report, screenshots); do not post it.
2. **Stop the damage** — the steps for that asset below. Revoking first and asking why later is right for keys.
3. **Decide the level** and whether people's data may be affected (that decides «Telling people» below).
4. Open a **private** fix: a branch in the private repository, or a GitHub security advisory draft for the public one.
   Nothing about an unfixed hole in a public issue, commit message or release note.

## The assets and how to revoke each

| Asset | Where it lives | If it leaks |
|---|---|---|
| **Sparkle Ed25519 key** (signs Mac updates) | the release keys' folder on the Mac mini + its backup | The worst case: whoever has it can push an update to every copy. Make a new key, put its public half in `project.yml` (`SUPublicEDKey`), release at once — copies take one last update signed with the old key, so that release must be made before anyone else does. Then tell people to update now. If the old key is already used by someone else: tell people to download the app again from the site. |
| **Developer ID certificate** | the release keys' folder (`developer-id.p12`) | Ask Apple Developer support first: revoking at developer.apple.com → Certificates can make Gatekeeper refuse copies signed with it, so a new certificate and a release signed with it go out right after. If something harmful was already signed with it, revoke at once and tell people to download the app again. |
| **Notarization app password** | the Keychain profile `AIHubBar` | Revoke it at appleid.apple.com → App-Specific Passwords, make a new one, `xcrun notarytool store-credentials` again. |
| **Windows updater key** (minisign) | GitHub secret `TAURI_SIGNING_PRIVATE_KEY`, the laptop, the password manager | New key pair, the public key into `desktop/app/tauri.conf.json` (`pubkey`), a release signed with the old key that carries the new public key, then the secret replaced. |
| **GitHub account** (`OlehDemishev`) | — | Change the password, revoke sessions and tokens (Settings → Sessions, Developer settings), check MFA, check the releases and the `beta` release's appcast for files you did not upload, the tap `OlehDemishev/homebrew-tap`, and the repositories' Actions secrets. Delete any foreign release asset at once. |
| **A release that harms** | GitHub Releases, the appcast, the cask | Delete the release's assets (so the appcast and the cask point nowhere), put the previous good appcast back as `latest`, and ship a fixed version with a **higher** build number (Sparkle never goes back). Tell people. |
| **The relay** (Cloudflare account, its secrets: the Apple Services ID key, the Google client secret, push keys, RevenueCat, Resend) | Cloudflare dashboard, `wrangler secret` | Change the Cloudflare password and API tokens; replace each secret (`wrangler secret put`) at its issuer first: Apple (Keys), Google Cloud (Credentials), Firebase, RevenueCat, Resend; deploy. Messages stay sealed end to end even then — say so in the notice — but metadata and account e-mail addresses may be exposed. If the relay itself was changed: deploy the repository's code again from a clean checkout. |
| **The shared Telegram bot** (@AIHubBarBot) | the Telegram relay's secrets | @BotFather → `/revoke`, the new token into the relay, deploy. People's own bots are theirs. |
| **The Microsoft Store / App Store / Google Play accounts** (when live) | — | Change the password, check the published builds and their listings, contact the store's support. |

Pairings: if the pairing keys of devices may be exposed (a bug in pairing, not a leaked server key), release a fix
that drops the affected pairings; people link their devices again with «Add Device».

## Telling people

- **People's data was or may have been exposed** (an account's e-mail, device names, unsealed content): tell them
  within **72 hours** of knowing — the same deadline as the authority below. Say what happened, what data, what we did,
  what they should do (update, unlink devices, change a key they gave the app if it could be affected).
- **No data, but people must act** (update now, download again): the same channels, the same day.
- **Channels**: the GitHub release notes and a pinned issue on `OlehDemishev/AIHubBar`; the site's front page; the
  panel's «What's New» card in the fixed release; the phone app's store notes; e-mail to account holders when the
  e-mail sign-in exists [TO FILL: from which address]; the Telegram bot only to say «update now», never details.
- **The data protection authority** (GDPR Art. 33): within 72 hours when a breach of personal data is likely to harm
  people — [TO FILL: which authority, by Oleh's country of residence]. Keep a record of every breach even when nobody
  is told (what, when, why it needed no notice).
- **The stores**: Apple, Google and Microsoft when their accounts or builds are involved.
- **Partners**: Cloudflare, Apple, Google, RevenueCat or Resend when the incident is on their side or used their
  keys.

A notice draft (fill and shorten):

> **Security notice — [date].** On [date] we found [what]. It affected [who / which versions]. [What data, or
> «No personal data was exposed».] We have [what we did]. Please [update to X.Y.Z / unlink and link your devices
> again / nothing]. Questions: [contact].

## Afterwards

1. A short review in `docs/SECURITY-AUDIT.md` (or the private repository's, for the relay): what happened, the cause,
   what changed so it does not happen again, a test for it where one is possible.
2. A `docs/STATUS.md` entry, without details that help an attacker while copies may still be unpatched.
3. Make the advisory public once most copies have the fix.

## Before it is needed

- [ ] Back up the release keys' folder and the Windows updater key (STATUS «Needs Oleh» already asks for the second).
- [ ] MFA on GitHub, the Apple developer account, Google, Cloudflare, Microsoft Partner Center, the stores.
- [ ] Switch on private vulnerability reporting on GitHub and add a `SECURITY.md` that points to it.
- [ ] A contact e-mail (also needed by the privacy policy and the stores).
- [ ] Try one revocation dry run per year, e.g. replace a relay secret and deploy.
