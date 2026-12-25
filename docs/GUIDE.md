# AI Hub Bar — guide

AI Hub Bar is a small Mac app that lives in the menu bar (✦). One click opens a panel with your projects, the limits of your AI services, the agent sessions running on this Mac and ready-made AI commands for each project. It does not replace Claude Code, Codex or any other AI tool. It keeps an eye on them and starts them for you.

It works in **profiles**. Each profile is a set of modules — limits, sessions, projects with their commands, the calendar — in the order you choose, so AI Hub Bar fits different kinds of work:

| Profile template | Projects are | Commands, for example |
|---|---|---|
| Developer (GitHub) | git repositories | Next step, Custom task, Finish — following each project's own CLAUDE.md / AGENTS.md, or one shared rules file for all projects |
| Video (YouTube, Shorts, Reels) | one folder per video | hooks, a Shorts version, description with timestamps, titles, fact check, translation |
| Writing (articles, blog, newsletter) | one folder per text | edit, proofread, another tone, shorten, SEO, split into posts |
| Research and study | one folder per topic | source summary, quotes with references, overview table, gaps, outline |
| Social media and marketing | a campaign or a platform | posts per platform, ad variants, A/B titles, replies, a week's content plan |
| Custom | any folder | your own |

You can enable several profiles and switch between them at the top of the panel. Each profile has its own panel (which blocks, in what order: **Settings… → Profiles → Panel**) and its own menu bar.

A profile with git projects can also give Claude **shared rules** (**Settings… → Profiles → Rules for Claude**): one rules file for all your projects, such as `~/Projects/CLAUDE.md`, and a journal in each project's `docs/STATUS.md` with Next and Needs in its header. “Next step” then takes the first item of Next, and “Finish” writes the journal entry. Off by default: Claude follows each project's own CLAUDE.md or AGENTS.md.

## What you need

- A Mac with macOS 14 or later.
- At least one AI service:
  - **An agent:** Claude Code, OpenAI Codex CLI, Gemini CLI, Antigravity, Copilot CLI or Cursor CLI. Each one's limits appear once it is found; live session rows need Claude Code, Codex or Copilot CLI.
  - **A model by API**, with your own key: Anthropic, OpenAI, Google, xAI, DeepSeek, Mistral, Alibaba Qwen, Moonshot Kimi, Z.ai GLM, MiniMax, or any OpenAI-compatible server (Ollama, LM Studio, OpenRouter).

## Install

1. Download `AIHubBar-<version>.dmg` from [Releases](https://github.com/OlehDemishev/AIHubBar/releases).
2. Open it and drag AI Hub Bar to Applications.
3. Open AI Hub Bar. It is signed with a Developer ID and notarized by Apple, so macOS only asks whether to open an app from the internet.

AI Hub Bar then updates itself: **Settings… → General → Updates** checks daily or on demand.

To build from source instead, install Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), then run `scripts/build-and-install.sh` in the repository folder.

## First start

AI Hub Bar starts empty: until you create a profile, the panel only offers **Assistant…** and **Import a file…**, and nothing runs in the background. It also opens the assistant by itself. The first screen, **Welcome to AI Hub Bar**, checks what this Mac still needs. Each row has a button when something is left to do:

| Row | Why it matters | Needed? |
|---|---|---|
| AI service | Commands need someone to run them. **Install Claude Code** opens its page; **Sign In to Claude Code** runs the sign-in in Terminal, and the limits appear by themselves after it. | Yes: Claude Code, another agent or an API key. |
| Claude Code sessions | The session list and the "Claude is waiting" alerts come from a small hook. **Turn On Tracking** adds it to `~/.claude/settings.json` and saves a backup next to it. | With Claude Code |
| Notifications | Limit alerts, Claude waiting for you, finished commands and deadlines. | Recommended |
| Open at Login | Keeps ✦ in the menu bar after a restart. | Optional |

If you have a `.aihubbar` file from another Mac or a colleague, **Bring Settings from a File…** on that screen imports it and you are done. Otherwise the assistant asks a few more things:

1. Pick a template or **From scratch**.
2. **What the panel shows**: tick the modules this profile has — AI limits, agent sessions, projects, upcoming dates, Mac tools. Without projects the assistant skips the folder question.
3. If the profile has projects, the folder where they live. AI Hub Bar looks inside and suggests a source: git repositories, or one folder per project.

The last screen says where everything is. **Set Up in More Detail…** there goes through the stages, what each project row shows, the calendar, the AI service, the commands, where Claude runs and what it may do, the menu bar, and the profile's name and icon. The right side shows a live preview.

Everything can be changed later in **Settings… → Profiles**. To run the assistant again, go to **Settings… → Profiles → + → Assistant…**. The same readiness checks are at the top of the **Help** window.

## Everyday use

- **Panel blocks:**
  - **Limits:** the 5-hour session and the week, with a reset countdown and a forecast.
    Under Claude's rings, other AI services show up by themselves once they're found on the Mac or their key is saved: Codex, GitHub Copilot, Gemini CLI, OpenRouter, Cursor, and API spend of OpenAI and Anthropic. **Settings… → AI Services** has a tab per service with what it needs, its keys and consents; **Modules → Limits → Other AI** shows a summary.
  - **Sessions:** every Claude Code session on this Mac. **Show** brings its Terminal tab forward.
    A row also says what the session changed since it started (files, +/− lines, from git); click it for the file list.
    Near the limit (95 % by default, **Settings… → Modules → Limits**) background runs pause and carry on after the reset.
  - **Later:** in a project, **Later → After the limit resets** queues the next step for the session reset; **At night** queues it for the night.
  - **Projects:** expand a project to run its commands.
  - **Upcoming:** deadlines and publications for the next 7 days.
- **Commands:**
  - A command's result is always a **new file** in the project folder. Nothing is overwritten.
  - Models by API get the text of the project's main file.
  - Claude Code works in the background with the profile's permissions: **Project files only**, **Files + web search**, or full code access for developer projects.
  - Other agents open in Terminal with the task on the clipboard.
- **Compare:** runs one command with two or three services. The answers open side by side.
- **Project cards:** a project folder can hold a small text card, `project.md` (named in your language), with lines like `Stage:`, `Deadline:` and `Main file:`. AI Hub Bar reads it and updates it when you change the stage. You can edit it by hand.
- **Mac Resources** (optional module: Settings… → Modules → Install): processor, memory, graphics, disk, network, battery and the busiest apps, with alerts when the Mac is struggling. Processor and memory can also go into the menu bar.
- **Keep Awake** (optional module): the Mac doesn't fall asleep while Claude is working, for a set time, on power, with a display connected or while chosen apps are open. Nothing changes in System Settings — once no rule applies, the Mac sleeps as usual. The sun button beside the switch in the panel keeps the display on too (the same setting as «Не гасить и экран» in Settings).
- **Quick Commands** and **Quick Toggles** (optional modules): your own buttons for scripts, Shortcuts, links and folders, and one-click dark mode, desktop icons, lock screen, display off, eject disks and empty Trash. The **Mac Utilities** template sets up a profile with just the Mac tools.
- **Calendar:** a month or week view of deadlines, publications and content-plan rows. Drag an entry to another day and the date is rewritten in its file.
- **Menu bar** (**Settings… → Menu Bar**): choose what sits next to ✦, such as limits as a number, ring or bar, the reset countdown, sessions waiting for you, or the next deadline.

- **Claude Code window** (the document icon at the bottom of the panel): every CLAUDE.md and AGENTS.md with search and editing, and the MCP servers with an on/off switch.
- **Saved prompts** (**Settings… → AI Services → Claude Code**): type a prompt's title in the ⌃⌥C search, pick a project, and Claude starts with it. `{project}`, `{branch}` and `{file}` (the Finder selection) are filled in.
- **Weekly summary:** on Sundays at 19:00 (adjustable) a Telegram message with the week's use by project, the heaviest sessions, limit hits and background runs.

## Privacy and safety

- **Subscription token:** to show the limits, AI Hub Bar reads Claude Code's sign-in from the macOS Keychain on each refresh. It never stores or logs it.
- **API keys:** kept only in the macOS Keychain. They never go into logs or exported settings.
- **Other AI services:** Codex and Copilot are asked through their own tools (`codex`, `gh`). Gemini CLI's requests of the day are counted from its local logs; its sign-in is never read. The exact Gemini quota comes from Antigravity (`agy usage`, agy 1.5.28 or newer; it doesn't have to be open) once you turn it on in **Settings… → AI Services → Gemini**. The Cursor sign-in is read only after you turn on consent in **Settings… → AI Services** (the Cursor tab); without it Cursor stays off.
- **What gets sent:** your files go only to the AI service you run a command with. AI Hub Bar has no server of its own, except the relay of the optional shared Telegram bot: it logs no message text, and a bot of your own skips it.
- **Feedback and crash reports:** **Settings… → General → Feedback** (also at the bottom of the Help window) opens a GitHub issue form with the version and macOS filled in. After a crash AI Hub Bar offers to report it: the form gets the crash's short description and the last lines of the app log, and the full report (home folder removed) is shown in Finder to drag into the form. Nothing is sent by the app itself — you see the whole form on GitHub before you submit it. **Don't offer again** in that dialog, or the switch in Settings, turns the offer off.
- **Session hook:** it only writes small status files on this Mac and never changes what Claude does. **Settings… → Agent sessions → Turn Off Tracking** takes it out again.
- **Background runs:** each runs under an explicit permission list. With **Project files only**, Claude can read and write inside the project folder, with no shell and no internet.

## Languages

The interface and everything AI Hub Bar writes are available in 13 languages: Russian, English, Spanish, Portuguese (Brazil), French, German, Japanese, Indonesian, Korean, Italian, Arabic (right-to-left), Polish and Ukrainian. This includes templates, prompts, project cards and content plans.

AI Hub Bar follows the system language. To pick another one, go to **Settings… → General → Interface language**, then press **Relaunch**.

## If something doesn't work

| Symptom | Fix |
|---|---|
| No limits | When macOS asks whether `security` may read "Claude Code-credentials", choose **Always Allow**. |
| No notifications | Allow them in System Settings → Notifications → AI Hub Bar. Then **Settings… → General → Check** sends a test one. |
| Sessions list is empty | Install the hooks: Help window → Readiness, or **Settings… → AI Services → Claude Code**. |
| AI Hub Bar crashed or something else is wrong | **Settings… → General → Report a Problem…** opens the bug form on GitHub with the version and macOS filled in. |
| "Terminal" does nothing | macOS asks once whether AI Hub Bar may control Terminal. Allow it in System Settings → Privacy & Security → Automation. |

## Uninstall

1. Choose **Settings… → Agent sessions → Turn Off Tracking**.
2. Quit AI Hub Bar.
3. Delete AI Hub Bar from Applications, then `~/Library/Application Support/AI Hub Bar` and `~/Library/Logs/AI Hub Bar`.
4. API keys are stored in Keychain Access under "AI Hub Bar API key". Delete those entries too if you want them gone.
