# Releasing AI Hub Bar

AI Hub Bar is shared as a `.dmg` on GitHub Releases. It updates itself through [Sparkle](https://sparkle-project.org). Builds are signed with a Developer ID (team 365835Q3S6, Apple Developer Program paid 2026-11-06) and notarized by Apple.

- **What works:** a first launch without Gatekeeper's block, and updates that install themselves. Permissions given to AI Hub Bar (Terminal automation, notifications) survive updates, because every release carries the same signature.
- **Changing from the self-signed certificate:** the first Developer ID build has a new signature, so macOS asks for permissions once more. Sparkle takes it: the update's Ed25519 key is the same.

## One-time setup (done on Oleh's Mac 2026-10-30)

```bash
scripts/release-tools/make-signing-cert.sh
swift scripts/release-tools/sparkle-key.swift keygen
```

Both commands write to `~/Library/Application Support/ClaudePult-release/`. Neither writes to the login keychain, and both refuse to overwrite existing files. The folder ends up with:

| File | What it is |
|---|---|
| `developer-id.p12` + `developer-id.pass` | The Developer ID Application certificate with its private key (`developer-id.key`, `developer-id.cer`), valid until December 2027. During a release it goes into a temporary keychain that is deleted at the end. |
| `codesign.p12` + `codesign.pass` | The old self-signed “ClaudePult Release” certificate, no longer used. |
| `codesign.crt` | The certificate alone, public. |
| `sparkle-ed25519.key` | The private Ed25519 key that signs updates. Its public half is `SUPublicEDKey` in `project.yml`. |

**Back this folder up**, for example to an encrypted disk or a password manager:
- Without `sparkle-ed25519.key`, installed copies can no longer take updates.
- With a different certificate, macOS asks for permissions again.

The folder is never committed.

Developer ID setup (done 2026-11-07): the certificate was requested with `openssl` because Keychain Access opens Passwords on this macOS. Apple's intermediate `DeveloperIDG2CA.cer` has to be in the login keychain, or `codesign` fails with `errSecInternalComponent`. Notarization uses the keychain profile from `xcrun notarytool store-credentials "AIHubBar" --team-id 365835Q3S6` with an app-specific password.

## A release

```bash
scripts/release.sh 0.2.0            # build, sign, .dmg, appcast.xml into build/release/0.2.0/
scripts/release.sh 0.2.0 --publish  # the same, then the GitHub release v0.2.0 with the .dmg, appcast.xml and the overview PDFs
```

- **Before running:** the tree must be clean.
- **Build number:** it is the number of commits, so every release counts up.
- **How copies find updates:** they read `https://github.com/OlehDemishev/AIHubBar/releases/latest/download/appcast.xml`, which is the newest release's appcast. Nothing else has to be uploaded or committed.
- **Public repository needed:** people can only download the files once the repository is public.

## Homebrew

People install from the tap `OlehDemishev/homebrew-tap` (a repository of its own since 2026-11-26, so the name is the
short `olehdemishev/tap`): `brew tap olehdemishev/tap`, `brew trust olehdemishev/tap`, `brew install --cask ai-hub-bar`.
Homebrew 7 refuses a cask from a tap it was not told to trust («Refusing to load cask … from untrusted tap», seen
2026-11-10 and again 2026-11-26), so the `brew trust` line stays until the cask is in Homebrew's own repository.

`Casks/ai-hub-bar.rb` here is the source: it names one version and the checksum of its disk image. After every release
(not a beta) run `scripts/release-tools/update-cask.sh <version>`, commit the cask together with the STATUS entry that
records the release, and once that is in `main` run `scripts/release-tools/publish-cask.sh`, which copies the file into
the tap. The app updates itself through Sparkle (`auto_updates true`), so a cask that lags a release behind still
installs a working copy. This repository still works as a tap too
(`brew tap olehdemishev/aihubbar https://github.com/OlehDemishev/AIHubBar`), for those who set it up before.

## Release notes

Every release that changes what people see has `docs/release-notes/<version>.md` (English, a few `- ` lines under
`## ` headings, written for the person who uses the app, not for the journal). `scripts/release.sh` puts it on the
release page and, as HTML, into the appcast's `<description>`, so Sparkle's update window shows it; without the file
the script says so and the window shows the release page as before.

What moved or looks different also goes into the panel's «Что нового» card (`WhatsNew` in
`AIHubBar/Views/Panel/WhatsNewView.swift`): set `WhatsNew.version` to the new version and rewrite its lines. The card
is shown once to whoever had a profile before; a release with nothing to say leaves `WhatsNew.version` alone.
The demo copy follows the card: the same change brings `DemoData` up to date (see «Demo» below).

## Demo

For the news about a release (docs/SOCIAL.md) the app is recorded as a demo copy: filled with sample data, with
nothing of Oleh's own on screen.

```bash
scripts/demo.sh                      # build the current checkout, start the copy with the scene «default»
scripts/demo.sh codex-main --lang en # another scene, the interface in English
scripts/demo.sh --open limits        # also open one window: limits, usage-history, settings, help…
scripts/demo.sh --solo               # quit the installed app first, so one item is in the menu bar
scripts/demo.sh stop                 # quit the copy, delete its home folder, bring the installed app back
```

- **Only this script switches it on.** The app has no setting, key or argument for it. The script copies the build
  to `build/demo/`, gives the copy the bundle id `com.demishev.aihubbar.demo` and a home folder of its own
  (`build/demo/home`), and takes the widget, the `aihubbar://` links and `*.aihubbar` files out of it. `DemoMode`
  (AIHubBar/App/DemoMode.swift) is on only with that id and that home; the copy started any other way quits.
- **Nothing real in it, nothing leaves it:** no limits requests and no Keychain, no Telegram, no updates, no global
  keys, no clipboard or keyboard watching, no project scan. «Mac Resources», when added to the profile, shows this
  Mac's real figures.
- **The data** is `DemoData` (AIHubBar/App/DemoData.swift): limits of Claude, Codex, Copilot and Antigravity, four
  sessions (one waits for «Allow»; the answer works), two background tasks, four projects, a month of usage. It is
  counted from the moment of the start; the session's pace line needs a restart after half an hour.
- **Scenes** (`DemoMode.Scene`) are the same data set up for one piece of news: `default`, `codex-main` (no Claude,
  Codex leads — 0.11), `content` (a profile of folder projects — two campaigns with a content plan, versions of
  a draft and a comparison of two services — for «Календарь», «Версии» and «Сравнение»; `DemoContent`), `companion`
  (Lumen on the desktop in a sample conversation; `--moment chat|thinking|break` picks the chat, the dots while it
  thinks, or the break reminder; a new question gets a canned answer; `DemoCompanion`).

**With every release that has news** — the same moment `WhatsNew.version` changes — bring the demo up to date, in
the pull request that prepares the release:

1. Make `DemoData` show what is new: add the data the new feature needs, and a scene when the feature only shows in
   a setup of its own.
2. Set `DemoData.version` to the new `WhatsNew.version`. `DemoTests` fails while the two differ, so a release cannot
   go out with last week's demo.
3. Start `scripts/demo.sh` and look at the new feature in the copy before the recording.

A release without news leaves both versions alone.

## Focus

Lumen's «Спокойно при фокусировании» (`CompanionFocusReader`) asks macOS whether a Focus is on. macOS answers only an
app signed with the «Communication Notifications» capability, and that capability counts only with a provisioning
profile inside the app. Until the profile is in the keys folder the app is signed as before and the setting is not
shown. To switch it on, once:

1. developer.apple.com → Certificates, IDs & Profiles → Identifiers → `com.demishev.aihubbar` → Capabilities →
   «Communication Notifications» on → Save.
2. Profiles → «AI Hub Bar Developer ID» → Edit → Save (it is made again with the capability) → Download.
3. Put the file into `~/Library/Application Support/ClaudePult-release/` as `developer-id.provisionprofile`.
4. `scripts/build-and-install.sh` first: `sign-app.sh` says «with the provisioning profile (Focus)», the app starts,
   Settings → «Компаньон» → «Поведение» has «Спокойно при фокусировании», and switching it on makes macOS ask. A profile
   that does not match keeps the app from starting — so never a release before this local build has started.
5. Then a beta, as for anything that touches the signature.

The script leaves the profile out, and says so, when it lacks the capability or is for another bundle id (the Debug
and demo copies).

## What goes to beta first

Since 2026-11-10 the app is on other people's Macs, and 0.10.0 — new Settings and a new panel — went to everyone
unchecked by anyone but Oleh; the same day his own Settings opened without a sidebar. So:

- **A beta first** (`scripts/release.sh <version>-beta.1 --publish`) for anything that changes the layout of the panel
  or of Settings, moves or removes a setting, changes how profiles or settings are stored, or touches the updater,
  the hooks or the Keychain. Oleh updates his own copy through Sparkle, uses it for a day, then the release.
- **Straight to everyone** for a fix of something broken, texts and translations.
- When unsure, a beta: it costs one more run of the script.

## A new version of Sparkle

The copies on people's Macs run the old Sparkle's installer, and a broken update can't be fixed by another update. So a new Sparkle goes out as a beta first (below): update a real copy of the latest release through it and see the app restart with its permissions. After changing the version remove `build/DerivedData`, or the old module cache fails the build.

## Beta builds

Beta (canary) builds go to beta testers first: people who switched on Settings → General → **Beta builds** («Бета-версии»).

```bash
scripts/release.sh 0.4.0-beta.1 --publish   # a beta: GitHub pre-release v0.4.0-beta.1
scripts/release.sh 0.4.0 --publish          # the release, later
```

- **Who gets a beta:** only copies with “Beta builds” on. A pre-release is never GitHub's “latest”, so the normal appcast (`releases/latest/download/appcast.xml`) doesn't change.
- **The beta channel:** beta testers' copies read `https://github.com/OlehDemishev/AIHubBar/releases/download/beta/appcast.xml` instead (`Updates.betaFeedURL`). It is an asset of the release tagged `beta`, which holds no build. Every `--publish`, beta or not, replaces it with the newest release and the newest beta (`scripts/release-tools/beta-feed.py`). The first beta creates that release. Beta items carry `<sparkle:channel>beta</sparkle:channel>`; Sparkle takes them only in a beta tester's copy.
- **After the release:** a release with a higher build number than the beta reaches beta testers too, so nobody stays on an old beta.
- **Switched off:** Sparkle doesn't go back to an older version. The copy stays on the beta until the next release, which is newer.
- **Features in beta testing:** a module with `ModuleKind.isBeta` is in the Modules catalog and works only with “Beta builds” on. Today: none («Раскладка» left beta in 0.6.0). To release a module to everyone, drop its `isBeta`.
- **Version names:** `0.4.0-beta.1`, `-beta.2` …. The build number (commit count) decides what is newer, as for releases. `scripts/build-and-install.sh` skips beta tags when it names a local build.

## First launch for people

1. Download `AIHubBar-<version>.dmg` from Releases, open it and drag AI Hub Bar to Applications.
2. Open AI Hub Bar. Later updates come through Sparkle (“Updates” in Settings → General).

## Developer builds

`scripts/build-and-install.sh` installs to `~/Applications` and signs with the same Developer ID certificate, without notarization, when this Mac has the keys (`scripts/release-tools/sign-app.sh`), otherwise ad hoc. With the certificate macOS keeps the app's permissions across builds; an ad-hoc signature changes with every build, and permissions such as Accessibility (needed by «Раскладка») stop working while the switch in System Settings still shows on. Coming from an ad-hoc build: `tccutil reset Accessibility com.demishev.aihubbar` once, then allow again. A release installs to `/Applications`. Don't run both at once: they share the bundle id, so there would be two ✦ in the menu bar.

Debug builds (`xcodebuild test`, `scripts/check.sh`, `scripts/export-help.sh`) have their own bundle id, `com.demishev.aihubbar.debug`, and widget id `com.demishev.aihubbar.debug.widget`. With the real id, reading `SMAppService.mainApp.status` in such a build moved the installed app's login item record to the build's folder, and when that folder was deleted the app didn't start at login. The Debug build also gives up `aihubbar://` (it has `aihubbar-debug://`) and doesn't open `*.aihubbar` files, so macOS keeps sending them to the installed app. Its settings live in their own domain: `defaults write com.demishev.aihubbar.debug …` for a Debug build, the real id for installed builds. `sfltool dumpbtm` shows the record but asks for an admin password on every call.
