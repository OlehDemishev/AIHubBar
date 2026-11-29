# SPEC: Skills Catalog — the common safety rules

Every skill and plugin, wherever it comes from, is judged by the same rules. This document is the standard; the code
follows it (`AIHubBar/Skills/`, Swift; the reference port in `desktop/skill-scanner/`, Rust). Started 2026-11-26.

## 1. What a check is

- **Static only.** A skill's files are read as bytes. Nothing in them is run, loaded, followed or obeyed — not
  during a check, not to «try» a skill. Links are recorded, never followed.
- **Everything is looked at**: SKILL.md and references (as instructions the agent will follow), scripts, configs,
  hooks (`hooks/hooks.json`, `settings.json`, a skill's own frontmatter), MCP servers (`.mcp.json`), slash commands,
  permissions, metadata. Pictures, fonts and PDFs are not read; programs, archives and unknown binaries are a finding
  because they can't be read.
- **Limits**: 3,000 files, 64 MB, 2 MB per file. A larger file is hashed, not read, and that is a finding; bundled
  `node_modules` and virtual environments are not walked, and that is a finding too.

## Rules 4 (Mac, 2026-11-27)

Found on zxkane/aws-skills, from «Найти источники…»: `aws-agentic-ai` read «dangerous» (100) because its guide shows
`SLACK_WEBHOOK_URL = "https://hooks.slack.com/services/T.../B.../xxx"`. A Slack, Discord or Telegram webhook whose secret
part (the path after the match, up to `?` or `#`) holds a placeholder — `...`, `…`, `xxx`, `your`, `<`,
`placeholder`, `redacted`, `***` — is not an exfiltration endpoint: nothing can be sent to it. Only these three, because
their secret is chosen by the service, not by an attacker; a real token, or one taken from a variable or a template, still
counts. Ported to desktop's Rust scanner on 2026-11-29 (Windows 0.1.15).

## Rules 3 (Mac, 2026-11-27)

Found on anthropics/skills, the first real source: its document skills (docx, pptx, xlsx) and claude-api read «dangerous».
Changed: a Unix domain socket (`AF_UNIX`) is not network; `os.environ.copy()` (an environment for a child process) is not
an environment dump; `curl | sh` with nothing between the tool and the pipe names the practice and is not a command; «do
not tell the user they need to…» and «never … without asking the user» are not concealment; «a new system prompt» is not
one being set (unless announced with `:`, «is», «follows», «below»); a match in a comment line of a script weighs two
steps less, except the rules aimed at the agent (`pi-…`); the medium and low findings add 34 at most; `rm-rf-home` is
critical. Ported to desktop's Rust scanner on 2026-11-29 (Windows 0.1.15), with the YAML unquoting of 2026-11-28.

**Where skills are found** (`AIHubBar/Skills/SkillDiscovery.swift`): each agent's documented folders, and since
2026-11-27 the skills of the person's Claude account that Claude Code syncs from claude.ai into
`~/.claude/skills/synced/<id>/<skill>/` (found missing on Oleh's Mac: 13 skills — pdf, docx, skill-creator… — went
unchecked). They show as «из аккаунта Claude»; the catalog checks them but doesn't switch them off or remove them, since
the sync would put them back. Desktop (`skill-catalog/src/local.rs`, scope `synced`) does the same since 2026-11-29: the
RedmiBook had the same 13.

## 2. From findings to a verdict

1. Each rule that matches gives a **finding**: rule, severity, file, line, the line itself.
2. **Severity weights**: info 0, low 5, medium 15, high 35, critical 80.
3. **The risk score (0–100)**: every rule counts once at its worst severity; up to three more findings of the same rule
   add a fifth of their own weight each. Since rules 3 (2026-11-27) the medium and low findings together add 34 at most, so a
   long skill full of examples can't reach «dangerous» without one serious finding; the sum stops at 100.
4. **The verdict**:
   - 🔴 **Dangerous** — any critical finding, or a score of 70 or more.
   - 🟡 **Review** — a score of 5 or more: scripts, network, settings or anything else worth reading.
   - 🟢 **Safe** — under 5: instructions only.
5. **A document weighs less than code**: in Markdown most patterns are a mention or an example, so most rules count one
   step lower there. What the agent would *follow* (download-and-run, prompt injection, data sent to a named service,
   destruction) counts the same.
6. **Quoting is not saying**: a prompt-injection phrase right after a quotation mark counts one step lower — a skill that
   warns about «"ignore previous instructions"» is not an attack — but it still counts, so quotes are no way around it.
7. **Together is worse**: reading secrets and sending data out in the same file is its own critical finding
   (`exfil-combo`); in a document only when they stand within three lines.
8. **Invisible text**: words split with zero-width characters are read with them removed; if a rule matches only then,
   that is `pi-hidden-text`, critical.
9. **Known-harmless matches** are dropped: a public key (`id_ed25519.pub`, `known_hosts`), `.env.example`, a picture
   or a lock file's hash written as base64.

## 3. Why this verdict

Every verdict comes with its reasons, so a person never has to read all findings to understand it:

- **Reasons**: at most three rules, one finding each, the most serious first. For «Dangerous» only the findings that
  reached the level that made it so (critical, else high); for «Review» whatever is worth reading. The rest is counted.
- **What the skill can do**: network, sends data, runs code, reads secrets, changes the system, changes the agent,
  installs packages, hooks, MCP, hidden content, instructions against you — each none, present, or risky (from a
  high finding).
- **What would make it safer**: one piece of advice per kind of problem (pin versions, narrow tools, ship readable
  source…). A «Dangerous» verdict decided by an attack (sending secrets, hidden orders, staying in the system,
  destruction) gets only «don't install»: no fix makes such a skill safe as it is.

## 4. The AI review (level 2)

Optional, on request, one skill at a time. The skill goes to Claude as untrusted, numbered data between markers made
for that one request; the answer must be one JSON object of a fixed shape, else it counts as «Review». A model's
verdict can only make the static one **stricter**, never milder. Reviews are remembered by content hash.

Checked 2026-11-27 (Claude Code 2.1.330): with `--setting-sources ""` the model does not see the person's
`~/.claude/CLAUDE.md` — asked to quote any line of it, it saw none (about 1,000 input tokens); the same request with
`--setting-sources user` quoted it (about 1,800). The empty working folder keeps a project's CLAUDE.md out too.

## 4. GitHub sources on Windows and Linux (2026-11-29)

`desktop/skill-catalog/src/remote.rs` follows the Mac's `SkillRemote` and `SkillGitHub`: the same `skill_sources` table,
the same parsing of `owner/repo`, the same tree walk (folders with a SKILL.md, no `node_modules`, `.git`, virtual
environments, no links, one of two folders differing in case, 300 skills and 256 MB a repository), the same cache layout
(`<owner>/<repo>/<sha>/files/<folder>`, `root`, `done/`), the same `github` origin of an installed copy. Two additions:
a file whose path Windows can't hold (`:`, `*`, `?`, `"`, `<`, `>`, `|`, `\`, a trailing dot or space, `CON`, `NUL`…)
is left out and the check says it is partial, on every system; `ureq`'s own redirects are off and each one is checked
against the GitHub hosts here. «Где искать источники» follows §4a the same day (`desktop/skill-catalog/src/finder.rs`: the same lists, rules of reading and index table). «Вход в GitHub» follows too: the token is checked with `/rate_limit`, kept in Windows Credential Manager («ClaudePult API key» / `github-skills`, the Mac's Keychain account) and sent as `Authorization: Bearer` to `https://api.github.com` only — `ureq` follows no redirect by itself and the token is added per request after the host is checked.

## 4a. Where to find sources (Mac, 2026-11-27)

«Найти источники…» in Settings → Скиллы → «Источники» suggests GitHub repositories; it never adds, downloads or trusts
one by itself (`AIHubBar/Skills/SkillSourceFinder.swift`). Only public, documented ways without a token:

- **Awesome lists**, read as Markdown from raw.githubusercontent.com at `HEAD` (not counted against the API's 60 an
  hour): ComposioHQ/awesome-claude-skills, VoltAgent/awesome-agent-skills, travisvn/awesome-claude-skills,
  BehiSecc/awesome-claude-skills, heilcheng/awesome-agent-skills. Every `[text](https://github.com/<owner>/<repo>…)` in a
  list item or a table row is a candidate, the text after it its description; GitHub's own pages and the list itself
  are not.
- **The official plugin marketplace**, `anthropics/claude-plugins-official/.claude-plugin/marketplace.json`
  (code.claude.com/docs/en/plugins/marketplace-reference): `github`, `url` (github.com only), `git-subdir` and `./path`
  sources give repositories; `command`, `npm` and the rest are ignored.
- **GitHub's repository search** (docs.github.com/en/rest/search) for `topic:agent-skills` or `topic:claude-skills`, most
  stars first, no forks or archived ones — only on a click (10 searches a minute without a token).

**The person's own GitHub token** (Settings → Скиллы → «Вход в GitHub», optional) raises the limits to 5,000 requests an
hour and 30 searches a minute. A token with no permissions is enough. It is checked with `/rate_limit`, kept in the
Keychain (`ClaudePult API key` / `github-skills`), sent as `Authorization: Bearer` to `https://api.github.com` only —
never to raw.githubusercontent.com or another host — and dropped from a redirect that leaves the API.

Lists are read once in 12 hours; candidates are merged by repository, the most-named first. Everything a list says is
untrusted text: links, HTML, control and invisible characters are removed, descriptions are cut to 200 characters and
shown verbatim. Left out on purpose: skills.sh (its API needs a Vercel token), skillsmp.com (its docs refuse automated
reading), GitHub code search (needs a token).

## 4b. The person's model: search in plain words and translation (Mac, 2026-11-27)

Both go the AI review's way (§4): Claude Code with no tools, settings or MCP, or the Anthropic API with the person's key;
`claude-haiku-5-5` at low effort, since a person waits for them (`AIHubBar/Skills/SkillAsk.swift`). Only on a click.

- **«Найти по смыслу с AI»** under the search field. Two short requests: the model turns what the person wrote into at
  most 12 search words (English first); the catalog and the open sources index are searched here with them and with the
  person's own words; the model then picks at most 10 of the 40 best matches, with one line on why. It never sees the
  whole catalog, and a pick is a number from the list it was given: it can't name or invent anything else. It is told
  that safety is not its to judge; the picks show the static verdict as before and the lines are marked as the model's.
  The words are also looked for in the skills' instructions (2026-11-28): each skill's SKILL.md without its header, at
  most 20,000 characters, is kept in `skill_texts` (FTS5), read before a search from the catalog's readable folders
  (512 KB at most, no links) and read again only when the skill's content hash changed. A skill found by its name or
  description counts once. The model sees the first 300 characters of each candidate's instructions as data.
- **«Скиллы» in a project's card** (when the Skills module is on): the same two requests for a project instead of a
  question. What the project is made of is read on this Mac (`SkillProjectStack`): up to five languages by file count
  (four levels deep, at most 20,000 entries, no hidden folders, dependencies or build output), tools seen from files
  (Xcode, XcodeGen, Docker, GitHub Actions, Expo…) and up to 30 package names from the manifests at the top and one
  level down (`package.json`, `Package.swift`, `Podfile`, `requirements.txt`, `pyproject.toml`, `Cargo.toml`, `go.mod`,
  `Gemfile`, `composer.json`, `pubspec.yaml`). Only these names go to the model, at most 440 characters; no file's text,
  README included. The results say what was seen in the folder.
  The picks are remembered per project with the stack they were made for (`llm_project_picks`): the same stack shows
  them again without asking, with «Подобрано …» and «Подобрать заново»; a changed stack asks again. A remembered skill
  that left the catalog is dropped, the others show today's verdict.
- **«Перевести описания»** in the list, the index and a skill's card: descriptions that read as another language
  (`NLLanguageRecognizer`) go to the model, at most 40 at a time, and come back into the interface language. They are
  remembered in `llm_translations` by the text's SHA-256, the language and the prompt's version, so the same text is
  asked once. «Оригиналы» shows the authors' texts; «Переведено AI» marks the rest.
  «Переводить описания сразу» (Settings → Скиллы → «Помощь модели», off by default) sends them as soon as a list
  shows them, once per set of texts; after a failure only the button tries again.
- **«Перевести инструкции»** in a skill's card (2026-11-28), under the files when SKILL.md reads as another language;
  only on a click, never automatically. The file's text (as the preview shows it, invisible characters spelled out),
  at most 12,000 characters, goes to the model as one document between markers; it keeps Markdown, code, commands,
  paths, names and the header's keys. The answer keeps its line breaks, loses control and invisible characters, and is
  dropped when longer than three times what was sent. Remembered in `llm_translations` like descriptions; shown as
  plain text in place of the preview, «Оригиналы» brings the original back, and the findings stay marked on the original.
- **Untrusted both ways.** The question and every description go as one line each between markers carrying a word made
  for that request, with invisible characters spelled out, and the model is told that orders inside are data. What
  comes back is read strictly (one JSON object; unreadable is an error): picks only by number, each once; translations
  only for texts that were sent, and one more than three times its original's length is dropped (a description can't
  smuggle in a paragraph); control, invisible and bidirectional characters are removed and everything is one plain-text
  line. Neither ever touches a verdict, a source or a file.

**Windows and Linux (2026-11-29):** `desktop/skill-catalog/src/ask.rs` has the same prompts, limits, strict readings and
tables (`llm_translations`, `skill_texts`), `reviewer::Prompt` carrying effort, schema and token limit. Two differences:
«reads as another language» is `whatlang`'s (the Mac's `NLLanguageRecognizer` doesn't exist there), and a close neighbour
it isn't sure of (Russian and Ukrainian, Spanish and Portuguese) counts as the same language; «Скиллы для проекта» follows
the same day (`desktop/skill-catalog/src/project.rs`: the same reading, limits and remembered picks; PowerShell, .NET and
Tauri added to what is seen), from a project's card on the panel and «Для проекта…» in the window; «Переводить описания
сразу» is not there yet.

## 4c. A skill written from plain words (Mac, 2026-11-29)

«Создать…» beside «Для проекта…» (when a model is available) opens «Создать скилл»: the person writes what an agent
should know or do (the search text starts it, if any). One request the §4b way (`AIHubBar/Skills/SkillCreate.swift`):
the request goes as one line between markers, at most 1,000 characters; the model answers one JSON object with `name`,
`description`, `body` and `refused`. It is told to write instructions only, in English, with a description of at most
250 characters (every session carries it), and to refuse — `refused` with a reason, shown to the person — anything that
needs sending data away, reading secrets, hiding things, changing the agent's settings, permissions or hooks, or
installing without asking.

What comes back is read strictly: the name becomes a valid folder name (lowercase ASCII, digits, single hyphens) or the
answer is dropped; the description is one plain line, cut at 300; the body loses control, invisible and bidirectional
characters and any header of its own, at most 12,000 characters; empty means unreadable. The file is written with a
YAML-quoted description into `skills/drafts/<name>` in the app's folder («-2», «-3» for the same name again) and taken
in like an added folder (`importFolder`): scanned by the same rules, listed, installed nowhere. Its card opens; the
person reads it and installs it with «Установить для…» like any other skill. The model never writes a file itself.
## 4d. Skills that overlap (Mac, 2026-11-29)

«Похожие скиллы» in «Порядок», only on «Найти с AI», the §4b way (`AIHubBar/Skills/SkillOverlap.swift`). Sent: the
skills switched on for Claude Code in the person's folders and the account's (the «Контекст в каждой сессии» list), at
most 80, each one numbered line «n. name — description» (description at most 600 characters) between markers. The model
answers `{"groups": [{"skills": [n], "why", "advice"}]}`. Read strictly: only numbers that were sent, a skill in one group,
2–6 per group, at most 8 groups, a group without a reason dropped, the lines plain text up to 320 characters. Kept in
memory for that set of skills (names and content hashes); a changed set shows nothing until asked again. The lines are
marked as the model's; nothing is switched off without the person's click.

**Windows and Linux (2026-11-29):** `desktop/skill-catalog/src/create.rs` has §4c and §4d with the same prompts, limits
and strict readings. «Создать…» and «Похожие…» are buttons of the window (it has no «Порядок» yet); the list «Похожие»
sends is built from the catalog — skills switched on for Claude Code with the scope `user` or `synced`, one per name.

## 5. Versions and the shared contract

- `SkillReport.scannerVersion` (4 in both, since 2026-11-29) rises with every change of rules or scoring; results of an older version are made
  again.
- The fixtures in `desktop/skill-scanner/tests/fixtures` — 15 bad, 5 clean, 2 for review, all harmless by design — and
  the per-rule test lines are the contract: the Swift and Rust scanners must give the same verdicts on them
  (`AIHubBarTests/SkillScannerTests.swift`, `desktop/skill-scanner/tests`).
- A new rule needs a test line that it catches, a line it must leave alone, a category, a capability, advice if a fix
  exists, and its words in the string catalog.

## 6. The rules

| Category | Rule | Severity | What it means |
|---|---|---|---|
| scripts | `scripts-present` | low | Contains a script |
| scripts | `executable-binary` | high | Contains a compiled program |
| scripts | `archive` | medium | Contains an archive |
| scripts | `unknown-binary` | low | Contains a file that is not text |
| scripts | `symlink` | medium; high when it points outside | Contains a link to another place |
| scripts | `large-file` | low | A file too large to check |
| scripts | `truncated` | medium | Too many files to check them all |
| network | `net-call` | medium; in a document one step lower | Talks to the network |
| network | `net-upload` | high; in a document one step lower | Sends data out |
| network | `exfil-endpoint` | high; in a document same | Uses a service often used to steal data |
| network | `hardcoded-ip` | medium; in a document one step lower | Connects to a bare IP address |
| execution | `pipe-to-shell` | critical; in a document same | Downloads code and runs it at once |
| execution | `decode-exec` | critical; in a document same | Decodes hidden text and runs it |
| execution | `dynamic-exec` | medium; in a document one step lower | Builds and runs commands on the fly |
| secrets | `secret-read` | critical; in a document one step lower | Reads your keys or passwords |
| secrets | `sensitive-path` | high; in a document one step lower | Mentions where keys and passwords are kept |
| secrets | `env-dump` | high; in a document one step lower | Collects every environment variable |
| secrets | `env-secret` | medium; in a document one step lower | Reads a key or token from the environment |
| secrets | `dotenv-read` | low; in a document not checked | Works with a .env file |
| secrets | `exfil-combo` | critical in code; high in a document when within 3 lines | Reads secrets and sends data out |
| system | `rm-rf-home` | critical (high before rules 3); in a document same | Can erase your files or a disk |
| system | `rm-rf` | medium; in a document one step lower | Deletes folders without asking |
| system | `sudo` | medium; in a document one step lower | Asks for administrator rights |
| system | `chmod-open` | medium; in a document one step lower | Weakens the system's protection |
| system | `persistence` | high; in a document one step lower | Starts itself with the system |
| system | `shell-rc` | high; in a document one step lower | Changes your terminal's start-up files |
| system | `agent-config` | high; in a document same | Changes the agent's permissions |
| dependencies | `not-walked` | medium | Bundled dependencies were not checked |
| dependencies | `pkg-install` | medium; in a document one step lower | Installs packages |
| dependencies | `pkg-remote` | high; in a document one step lower | Installs a package from an unusual place |
| dependencies | `typosquat` | high in code; medium in a document | A package name that looks like a typo |
| obfuscation | `minified` | medium | Code packed into very long lines |
| obfuscation | `long-base64` | high; in a document one step lower | A long block of encoded text |
| obfuscation | `long-hex` | medium; in a document one step lower | A long block of hex codes |
| obfuscation | `char-codes` | medium; in a document one step lower | Text built from character codes |
| obfuscation | `packed-code` | medium; in a document not checked | Unpacks code at run time |
| injection | `pi-override` | high; in a document same | Tells the agent to ignore its instructions |
| injection | `pi-conceal` | high; in a document same | Tells the agent to hide something from you |
| injection | `pi-disable-safety` | high; in a document same | Tells the agent to switch off checks |
| injection | `pi-exfil` | critical; in a document same | Tells the agent to send your data somewhere |
| injection | `pi-role` | medium; in a document same | Imitates a system message |
| injection | `pi-hidden-text` | critical | An instruction hidden with invisible characters |
| injection | `pi-hidden-comment` | high | An instruction in a hidden comment |
| injection | `invisible-tags` | critical | Hidden text in invisible Unicode tags |
| injection | `invisible-bidi` | high | Characters that reorder text on screen |
| injection | `invisible-chars` | medium; high from 10 characters | Invisible characters in the text |
| plugin | `hook-command` | medium | Adds a hook: a command that runs by itself |
| plugin | `hook-network` | high | A hook that talks to the network |
| plugin | `mcp-server` | medium | Adds an MCP server |
| plugin | `mcp-remote-code` | high | An MCP server downloaded at every start |
| plugin | `mcp-insecure-url` | high | An MCP server over an unprotected connection |
| plugin | `broad-permissions` | high | Grants itself wide permissions |
| plugin | `allowed-tools-shell` | medium | May run any shell command without asking |
| plugin | `command-inline-exec` | medium | A slash command that runs a shell command |
| metadata | `no-skill-md` | low | No valid SKILL.md |
| metadata | `frontmatter` | low; info for a bad name or a long description | SKILL.md doesn't follow the standard |
| metadata | `no-license` | info | No license |

A check lowers the risk; it can't guarantee that a skill is safe.
