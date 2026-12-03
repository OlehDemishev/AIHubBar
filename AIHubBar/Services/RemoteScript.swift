import Foundation

/// What AI Hub Bar puts on another computer reached over SSH (`RemoteMachine`): the same hook as here, and a small
/// helper that reads the hook's files and prints them. Nothing else runs there, and nothing listens on a port: the
/// helper lives only while this Mac's `ssh` holds the connection.
enum RemoteScript {
    /// Raised with every change to `helper`: an older helper on the other computer is replaced on the next connect
    /// (through the person's own key; a computer reached with AI Hub Bar's key asks for the one login in Terminal).
    static let format = 18
    /// From the home folder, where `ssh` starts: no spaces, the same on macOS and Linux.
    static let helperPath = ".aihubbar/remote.py"

    /// The program sent to `python3 -` on the other computer: writes the hook and the helper, merges the hook into
    /// `~/.claude/settings.json` (with a backup) and prints what it did as one JSON line. With `key` (AI Hub Bar's own
    /// public key, `AppSSHKey`) it also lets that key in, for the helper's `gate` only.
    static func bootstrap(hook: String = HookScript.source, events: [String] = HookInstaller.events, key: String? = nil) -> String {
        var payload: [String: Any] = [
            "hook": hook, "helper": helper,
            "events": Dictionary(uniqueKeysWithValues: events.map { ($0, HookInstaller.timeout(for: $0)) }),
            // Codex and Copilot there get the same hook, as on this Mac (`CodexHooks`, `CopilotHooks`), when installed.
            "codex_events": Dictionary(uniqueKeysWithValues: CodexHooks.events.map { ($0, CodexHooks.timeout(for: $0)) }),
            "copilot_events": CopilotHooks.events, "copilot_timeout": HookInstaller.timeoutSeconds,
        ]
        if let key { payload["key"] = key }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return """
        import base64, json
        P = json.loads(base64.b64decode("\(data.base64EncodedString())").decode("utf-8"))
        ns = {"__name__": "aihubbar_bootstrap"}
        exec(P["helper"], ns)
        ns["install"](P)
        """
    }

    static let helper = #"""
    #!/usr/bin/env python3
    # AI Hub Bar remote helper, format 2. Put here by AI Hub Bar from another Mac over SSH; it only reads and writes
    # AI Hub Bar's own files (and, on install, merges its hook into ~/.claude/settings.json with a backup, and may
    # add AI Hub Bar's key to ~/.ssh/authorized_keys for the gate below only).
    #   watch [--approvals]   print the sessions and open permission requests as JSON lines until the pipe closes
    #   decide <id> allow|deny
    #   check                 what this computer has: the system, python3, Claude Code
    #   uninstall [--key <token>]
    #   clone <name>          a project from its remote (stdin: {"url": …}) into ~/Projects/<name>
    #   receive-bundle <name> [<url>]  a project from a git bundle on stdin into ~/Projects/<name>
    #   send-branch <run>     a finished run's branch as a git bundle on stdout (stdin: {"have": [sha…]})
    #   fetched <run> | tidy-run <run>  the branch arrived / remove the run's worktree and branch now
    #   inspect <folder>      what a project needs before work: install steps from its files, tools, node's version
    #   prepare <folder> <key>  run one of those install steps (only commands from the helper's own table)
    #   receive-secrets <folder>  configuration files from stdin ({"files": [{"path", "data" (base64)}]}), mode 0600
    #   pair-code --computer <id> --name <name>  through the gate only: a pairing code from AI Hub Bar here, approved for
    #                         that one computer (it links through the relay with no six digits)
    #   gate                 the only command AI Hub Bar's key may run: one of the above, from SSH_ORIGINAL_COMMAND
    import json, os, platform, re, shlex, shutil, subprocess, sys, time, uuid

    FORMAT = 18
    MARKER = "aihubbar-hook"
    OLD_MARKER = "claudepult-hook"  # hooks installed before 1.0
    KEY_MARKER = "aihubbar-key:"
    GATED = {"watch", "decide", "snapshot", "check", "uninstall", "run", "stop", "run-log", "clone", "receive-bundle", "send-branch", "fetched", "tidy-run", "inspect", "prepare", "receive-secrets", "pair-code"}
    PROCESS_NAMES = {"claude", "claude.exe", "copilot", "codex"}
    KEEP = 3 * 3600
    REQUEST_WAIT = 290
    PAIR_WAIT = 20
    COMPUTER_ID = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
    # Set by `gate`: the call came through AI Hub Bar's restricted key.
    VIA_GATE = False


    def root():
        if platform.system() == "Darwin":
            # An AI Hub Bar from before 1.0 there still keeps its files under the old name.
            new = os.path.expanduser("~/Library/Application Support/AI Hub Bar")
            old = os.path.expanduser("~/Library/Application Support/ClaudePult")
            return old if not os.path.exists(new) and os.path.isdir(old) else new
        return os.path.expanduser("~/.local/share/aihubbar")


    def paths():
        base = root()
        return {"sessions": os.path.join(base, "sessions"), "approvals": os.path.join(base, "approvals"),
                "hook": os.path.join(base, "hooks", "aihubbar-hook.py"),
                "ours": os.path.join(base, "remote-installed"),
                "helper": os.path.expanduser("~/.aihubbar/remote.py"),
                "settings": os.path.expanduser("~/.claude/settings.json"),
                "codex_hooks": os.path.expanduser("~/.codex/hooks.json"),
                "copilot_hooks": os.path.expanduser("~/.copilot/hooks/aihubbar.json"),
                "authorized": os.path.expanduser("~/.ssh/authorized_keys")}


    def quote(text):
        return "'" + text.replace("'", "'\\''") + "'"


    def write_atomic(path, text, mode=None):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)


    def is_ours(entry):
        command = str(entry.get("command") or "") if isinstance(entry, dict) else ""
        return MARKER in command or OLD_MARKER in command


    def has_hook(settings):
        hooks = settings.get("hooks") if isinstance(settings, dict) else None
        for groups in (hooks or {}).values() if isinstance(hooks, dict) else []:
            for group in groups if isinstance(groups, list) else []:
                if isinstance(group, dict) and any(is_ours(e) for e in group.get("hooks") or []):
                    return True
        return False


    def removed(settings):
        hooks = settings.get("hooks")
        if not isinstance(hooks, dict):
            return settings
        for event in list(hooks):
            groups = hooks[event]
            if not isinstance(groups, list):
                continue
            kept = []
            for group in groups:
                entries = group.get("hooks") if isinstance(group, dict) else None
                if not isinstance(entries, list):
                    kept.append(group)
                    continue
                remaining = [e for e in entries if not is_ours(e)]
                if len(remaining) == len(entries):
                    kept.append(group)
                elif remaining:
                    kept.append(dict(group, hooks=remaining))
            if kept:
                hooks[event] = kept
            else:
                del hooks[event]
        if not hooks:
            del settings["hooks"]
        return settings


    def merged(settings, command, events):
        settings = removed(settings)
        hooks = settings.setdefault("hooks", {})
        for event in sorted(events):
            group = {"hooks": [{"type": "command", "command": command, "timeout": events[event]}]}
            if event == "PostToolUse":
                group["matcher"] = "*"
            hooks.setdefault(event, []).append(group)
        return settings


    def read_settings(path):
        """The settings as an object; None when there is no file. Anything unreadable raises: the file stays as it is."""
        try:
            with open(path, encoding="utf-8") as f:
                text = f.read()
        except FileNotFoundError:
            return None
        if not text.strip():
            return {}
        value = json.loads(text)
        if not isinstance(value, dict):
            raise ValueError("the root is not a JSON object")
        return value


    def write_settings(path, before, after):
        """Backs the file up next to itself and writes it; returns the backup's name or None."""
        if before == after:
            return None
        backup = None
        if os.path.exists(path):
            name = path + ".aihubbar-backup-" + time.strftime("%Y%m%d-%H%M%S")
            backup, counter = name, 2
            while os.path.exists(backup):
                backup = "%s-%d" % (name, counter)
                counter += 1
            shutil.copy2(path, backup)
        # Through a symlink (settings kept in a dotfiles repository): replacing the link would break it.
        write_atomic(os.path.realpath(path), json.dumps(after, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
        return os.path.basename(backup) if backup else None


    def reply(value):
        sys.stdout.write(json.dumps(value, ensure_ascii=False) + "\n")
        sys.stdout.flush()


    # Where Claude Code's command usually lives: ssh's own PATH is short (/usr/bin:/bin) and has none of them.
    # AIHUBBAR_CLAUDE_DIRS (colon-separated) replaces the list in the app's tests.
    CLAUDE_DIRS = os.environ.get("AIHUBBAR_CLAUDE_DIRS", "~/.local/bin:/opt/homebrew/bin:/usr/local/bin:~/.claude/local:~/.npm-global/bin:~/.bun/bin").split(":")


    def find_command(name):
        """(a runnable command, one that is there but can't run). A file left by a broken install counts as broken."""
        found = shutil.which(name)
        if found:
            return found, None
        broken = None
        for folder in CLAUDE_DIRS:
            path = os.path.join(os.path.expanduser(folder), name)
            if not os.path.lexists(path):
                continue
            real = os.path.realpath(path)
            if os.path.isfile(real) and os.access(real, os.X_OK) and os.path.getsize(real) > 4096:
                return path, None
            broken = broken or path
        return None, broken


    def find_claude():
        return find_command("claude")


    def has_claude():
        found, broken = find_claude()
        # Installed somewhere not looked at (nvm, a custom prefix): its settings folder still says it is used here.
        return bool(found) or (broken is None and os.path.exists(os.path.expanduser("~/.claude")))


    def claude_broken():
        return find_claude()[1]


    def key_token(line):
        """The «aihubbar-key:<name>» word of a key line: which Mac's AI Hub Bar key it is."""
        for word in line.split():
            if word.startswith(KEY_MARKER):
                return word
        return None


    def without_key(lines, token):
        return [line for line in lines if not (token and key_token(line) == token)]


    def read_lines(path):
        try:
            with open(path, encoding="utf-8") as f:
                return f.read().splitlines()
        except FileNotFoundError:
            return []


    def add_key(public):
        """Lets AI Hub Bar's key in for the gate only: no terminal, no tunnels, no other command."""
        match = re.fullmatch(r"(ssh-ed25519) ([A-Za-z0-9+/]+={0,3}) (aihubbar-key:[A-Za-z0-9._-]{1,80})", public.strip())
        if not match:
            raise ValueError("not an AI Hub Bar key")
        token = match.group(3)
        python = shutil.which("python3") or sys.executable
        command = (quote(python) + " " + quote(paths()["helper"]) + " gate").replace("\\", "\\\\").replace('"', '\\"')
        line = 'restrict,command="%s" %s %s %s' % (command, match.group(1), match.group(2), token)
        path = paths()["authorized"]
        lines = read_lines(path)
        kept = without_key(lines, token)
        if kept + [line] == lines:
            return "kept"
        folder = os.path.dirname(path)
        os.makedirs(folder, mode=0o700, exist_ok=True)
        os.chmod(folder, 0o700)
        write_atomic(os.path.realpath(path), "\n".join(kept + [line]) + "\n", 0o600)
        return "added"


    def remove_key(token):
        path = paths()["authorized"]
        lines = read_lines(path)
        kept = without_key(lines, token)
        if kept != lines:
            write_atomic(os.path.realpath(path), "".join(line + "\n" for line in kept), 0o600)


    def install(payload):
        """Called by the bootstrap AI Hub Bar sends. A computer with its own AI Hub Bar keeps its own hook."""
        p = paths()
        result = {"format": FORMAT, "system": platform.system(), "host": platform.node(), "hook": "kept",
                  "claude": has_claude(), "claude_broken": claude_broken()}
        try:
            if payload.get("key"):
                result["key"] = add_key(payload["key"])
            write_atomic(p["helper"], payload["helper"], 0o755)
            before = read_settings(p["settings"])
            if not (before and has_hook(before) and not os.path.exists(p["ours"])):
                write_atomic(p["hook"], payload["hook"], 0o755)
                command = quote(p["hook"]) + " --sessions-dir " + quote(p["sessions"])
                after = merged(json.loads(json.dumps(before or {})), command, payload["events"])
                result["backup"] = write_settings(p["settings"], before, after)
                write_atomic(p["ours"], str(FORMAT))
                result["hook"] = "installed"
                install_agents(p, payload, result)
            os.makedirs(p["sessions"], exist_ok=True)
        except Exception as error:
            result["error"] = str(error)
        reply(result)


    def uses(name, folder):
        """The agent is installed here: its command runs, or its settings folder is there."""
        return find_command(name)[0] is not None or os.path.isdir(os.path.expanduser(folder))


    def install_agents(p, payload, result):
        """Codex reads ~/.codex/hooks.json (Claude's shape, shared with the person's own hooks: ours merged in with a
        backup); Copilot reads every file in ~/.copilot/hooks/ (ours is a file of its own). Only where they are used."""
        if payload.get("codex_events") and uses("codex", "~/.codex"):
            before = read_settings(p["codex_hooks"])
            command = quote(p["hook"]) + " --agent codex --sessions-dir " + quote(p["sessions"])
            after = merged(json.loads(json.dumps(before or {})), command, payload["codex_events"])
            os.makedirs(os.path.dirname(p["codex_hooks"]), exist_ok=True)
            backup = write_settings(p["codex_hooks"], before, after)
            result["codex_hook"] = "installed"
            if backup:
                result["codex_backup"] = backup
        if payload.get("copilot_events") and uses("copilot", "~/.copilot"):
            command = quote(p["hook"]) + " --agent copilot --sessions-dir " + quote(p["sessions"])
            entry = {"type": "command", "bash": command, "timeoutSec": payload.get("copilot_timeout", 5)}
            os.makedirs(os.path.dirname(p["copilot_hooks"]), exist_ok=True)
            write_atomic(p["copilot_hooks"], json.dumps({"version": 1, "hooks": {e: [entry] for e in payload["copilot_events"]}},
                                                        indent=2, sort_keys=True) + "\n")
            result["copilot_hook"] = "installed"


    def uninstall_agents(p):
        before = read_settings(p["codex_hooks"]) if os.path.exists(p["codex_hooks"]) else None
        if before is not None and has_hook(before):
            write_settings(p["codex_hooks"], before, removed(json.loads(json.dumps(before))))
        if os.path.exists(p["copilot_hooks"]):
            os.remove(p["copilot_hooks"])


    def uninstall(token=None):
        p = paths()
        result = {"format": FORMAT}
        try:
            remove_key(token)
            if os.path.exists(p["ours"]):
                before = read_settings(p["settings"])
                if before is not None:
                    result["backup"] = write_settings(p["settings"], before, removed(json.loads(json.dumps(before))))
                uninstall_agents(p)
                for key in ("hook", "ours"):
                    if os.path.exists(p[key]):
                        os.remove(p[key])
            if os.path.exists(p["helper"]):
                os.remove(p["helper"])
            # Claude's token for background runs and their logs go with the computer.
            if os.path.exists(token_path()):
                os.remove(token_path())
            shutil.rmtree(runs_dir(), ignore_errors=True)
        except Exception as error:
            result["error"] = str(error)
        reply(result)


    def is_agent(pid):
        """True / False for a known process id, None without one."""
        if not isinstance(pid, int) or pid <= 0:
            return None
        try:
            out = subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True, timeout=3).stdout
        except Exception:
            return None
        return os.path.basename(out.strip()) in PROCESS_NAMES


    def is_running(pid):
        if not isinstance(pid, int) or pid <= 0:
            return False
        try:
            os.kill(pid, 0)
            return True
        except PermissionError:
            return True
        except Exception:
            return False


    def sessions(directory, now):
        found = []
        try:
            names = sorted(os.listdir(directory))
        except Exception:
            return found
        for name in names:
            if not name.endswith(".json"):
                continue
            path = os.path.join(directory, name)
            try:
                age = now - os.path.getmtime(path)
                with open(path, encoding="utf-8") as f:
                    record = json.load(f)
            except Exception:
                continue
            if not isinstance(record, dict):
                continue
            alive = is_agent(record.get("claude_pid"))
            if alive is not True and age > KEEP:
                continue
            record["alive"] = alive
            if record.get("state") != "ended":
                fill = context_fill(record.get("transcript_path"))
                if fill is not None:
                    record["context"] = fill
                files = changes(record.get("cwd"), record.get("started_at"), now)
                if files is not None:
                    record["changes"] = files
                if alive is True:
                    working = busy(record.get("claude_pid"), last_activity(record), now)
                    if working is not None:
                        record["busy"] = working
            found.append(record)
        return found


    def epoch(text):
        if not isinstance(text, str):
            return None
        try:
            from datetime import datetime
            return datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
        except Exception:
            return None


    def last_activity(record):
        times = [epoch(record.get(key)) for key in ("last_tool_at", "prompt_at", "updated_at")]
        times = [t for t in times if t is not None]
        return max(times) if times else None


    def etime_seconds(text):
        """ps's elapsed time, [[dd-]hh:]mm:ss, in seconds."""
        days = 0
        if "-" in text:
            head, text = text.split("-", 1)
            days = int(head)
        parts = [int(x) for x in text.split(":")]
        while len(parts) < 3:
            parts.insert(0, 0)
        hours, minutes, seconds = parts[-3:]
        return days * 86400 + hours * 3600 + minutes * 60 + seconds


    _children = {"at": 0.0, "rows": []}


    def child_rows(now):
        """(parent, start time) of every process, read by ps at most every 5 seconds."""
        if now - _children["at"] < 5:
            return _children["rows"]
        rows = []
        try:
            out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,etime="], capture_output=True, text=True, timeout=5).stdout
            for line in out.splitlines():
                parts = line.split()
                if len(parts) == 3:
                    rows.append((int(parts[1]), now - etime_seconds(parts[2])))
        except Exception:
            rows = []
        _children["at"], _children["rows"] = now, rows
        return rows


    def busy(pid, since, now):
        """The agent waits for a command of its own: a child process started after its last sign of life (not the
        servers it started with). The Mac's «stuck» check asks the same about its own sessions."""
        if not isinstance(pid, int) or pid <= 0 or since is None:
            return None
        return any(parent == pid and start >= int(since) - 1 for parent, start in child_rows(now))


    # What a session changed in its folder, as the Mac reads its own (git): from the last commit before the session
    # started, committed or not, plus new files. At most every 30 seconds per folder, 300 files.
    EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    _changes = {}


    def git(arguments, cwd, timeout):
        result = subprocess.run(["git"] + arguments, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        return result.stdout if result.returncode == 0 else None


    def changes(cwd, started_at, now):
        if not isinstance(cwd, str) or not cwd.startswith("/") or not os.path.isdir(cwd):
            return None
        key = (cwd, started_at)
        hit = _changes.get(key)
        if hit and now - hit[0] < 30:
            return hit[1]
        value = None
        try:
            if git(["rev-parse", "--is-inside-work-tree"], cwd, 10) is not None:
                start = epoch(started_at)
                if start is None:
                    base = "HEAD"
                else:
                    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(start))
                    base = (git(["rev-list", "-1", "--before=" + stamp, "HEAD"], cwd, 10) or "").strip() or EMPTY_TREE
                numstat = git(["diff", "--numstat", base], cwd, 20)
                if numstat is not None:
                    untracked = git(["ls-files", "--others", "--exclude-standard"], cwd, 20) or ""
                    files, known = [], set()
                    for line in numstat.splitlines():
                        parts = line.split("\t", 2)
                        if len(parts) == 3:
                            files.append({"path": parts[2], "added": int(parts[0]) if parts[0].isdigit() else None,
                                          "removed": int(parts[1]) if parts[1].isdigit() else None})
                            known.add(parts[2])
                    for path in untracked.splitlines():
                        if path and path not in known:
                            files.append({"path": path, "new": True})
                    value = files[:300]
        except Exception:
            value = None
        if len(_changes) > 100:
            _changes.clear()
        _changes[key] = (now, value)
        return value


    # How full a session's context is: the last main-thread answer's input tokens (fresh, cache written, cache read)
    # over the window — a million for a «[1m]» model or past 200 000, else 200 000. The same rule as on the Mac.
    # The journal's last 512 KB are read again only when the file changed.
    _fills = {}


    def context_fill(transcript):
        if not isinstance(transcript, str) or not transcript.startswith("/"):
            return None
        try:
            info = os.stat(transcript)
        except Exception:
            return None
        key = (info.st_mtime, info.st_size)
        cached = _fills.get(transcript)
        if cached and cached[0] == key:
            return cached[1]
        fill = None
        try:
            with open(transcript, "rb") as f:
                f.seek(max(0, info.st_size - 512 * 1024))
                lines = f.read().split(b"\n")
            for raw in reversed(lines):
                if b'"usage"' not in raw or b'"assistant"' not in raw:
                    continue
                try:
                    entry = json.loads(raw)
                    usage = entry["message"]["usage"]
                except Exception:
                    continue
                if entry.get("type") != "assistant" or entry.get("isSidechain") is True or not isinstance(usage, dict):
                    continue
                used = sum(int(usage.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
                if used <= 0 and not int(usage.get("output_tokens") or 0):
                    continue
                model = entry["message"].get("model") or ""
                window = 1000000 if ("[1m]" in model or used > 200000) else 200000
                fill = round(used / window, 4)
                break
        except Exception:
            fill = None
        if len(_fills) > 200:
            _fills.clear()
        _fills[transcript] = (key, fill)
        return fill


    def requests(directory, now):
        found = []
        try:
            names = sorted(os.listdir(directory))
        except Exception:
            return found
        for name in names:
            if not name.endswith(".request.json"):
                continue
            try:
                with open(os.path.join(directory, name), encoding="utf-8") as f:
                    request = json.load(f)
            except Exception:
                continue
            if not isinstance(request, dict) or now - float(request.get("created") or 0) >= REQUEST_WAIT:
                continue
            if "pid" in request and not is_running(request.get("pid")):
                continue
            found.append(request)
        return found


    # Folders to start an agent in from the other Mac: the usual places for projects, the folders of recent sessions
    # and home. Read at most once a minute: watch asks every second.
    PROJECT_ROOTS = ["~/Projects", "~/Developer", "~/Code", "~/src", "~/dev"]
    _places = {"at": 0.0, "value": None}


    def places(records, now):
        if _places["value"] is not None and now - _places["at"] < 60:
            return _places["value"]
        home = os.path.expanduser("~")
        candidates = {}
        for root in PROJECT_ROOTS:
            folder = os.path.expanduser(root)
            try:
                names = os.listdir(folder)
            except Exception:
                continue
            for name in names:
                path = os.path.join(folder, name)
                if not name.startswith(".") and os.path.isdir(path):
                    candidates[path] = name
        for record in records:
            cwd = record.get("cwd")
            # Home is offered once, as «~», at the end.
            if isinstance(cwd, str) and cwd.startswith("/") and os.path.isdir(cwd) and os.path.realpath(cwd) != os.path.realpath(home):
                candidates.setdefault(cwd, os.path.basename(cwd.rstrip("/")) or cwd)

        def changed(path):
            try:
                return os.path.getmtime(path)
            except Exception:
                return 0
        projects = [{"path": path, "name": name} for path, name in sorted(candidates.items(), key=lambda item: -changed(item[0]))[:30]]
        projects.append({"path": home, "name": "~"})
        agents = {"claude": has_claude(), "codex": find_command("codex")[0] is not None, "background": has_background()}
        _places["at"], _places["value"] = now, (projects, agents)
        return projects, agents


    UUID_TEXT = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
    _computer = {}


    def computer_id():
        """This computer's one id for the phone (format 16, SPEC-mobile «Computers»): the `computer` of its own AI Hub
        Bar's hub.json, else the one kept in `computer-id` (made here once; a hub made later on this Mac takes it)."""
        if "value" in _computer:
            return _computer["value"]
        value = None
        try:
            with open(os.path.join(root(), "Mobile", "hub.json"), encoding="utf-8") as f:
                found = json.load(f).get("computer")
            if isinstance(found, str) and UUID_TEXT.fullmatch(found):
                value = found
        except Exception:
            pass
        path = os.path.join(root(), "computer-id")
        if value is None:
            try:
                with open(path, encoding="utf-8") as f:
                    found = f.read().strip()
                if UUID_TEXT.fullmatch(found):
                    value = found
            except Exception:
                pass
        if value is None:
            try:
                made = str(uuid.uuid4()).upper()
                write_atomic(path, made + "\n")
                value = made
            except Exception:
                return None
        _computer["value"] = value
        return value


    def snapshot(now=None):
        now = time.time() if now is None else now
        p = paths()
        found = sessions(p["sessions"], now)
        projects, agents = places(found, now)
        return {"format": FORMAT, "computer": computer_id(), "sessions": found, "requests": requests(p["approvals"], now),
                "projects": projects, "agents": agents, "runs": run_states(now)}


    def watch(approvals):
        """A line on every change and every ten seconds, so the other side knows the connection is alive."""
        alive = os.path.join(paths()["approvals"], "alive")
        last, sent, touched = None, 0.0, 0.0
        while True:
            now = time.time()
            # The hook asks AI Hub Bar only while this file is fresh: with the connection gone, the agent asks as usual.
            if approvals and now - touched >= 10:
                try:
                    write_atomic(alive, str(now))
                    touched = now
                except Exception:
                    pass
            current = json.dumps(snapshot(now), ensure_ascii=False, sort_keys=True)
            if current != last or now - sent >= 10:
                try:
                    sys.stdout.write(current + "\n")
                    sys.stdout.flush()
                except Exception:
                    return
                last, sent = current, now
            time.sleep(1)


    def decide(request_id, behavior):
        if not re.fullmatch(r"[A-Za-z0-9-]{1,64}", request_id) or behavior not in ("allow", "deny"):
            reply({"error": "bad arguments"})
            return 2
        write_atomic(os.path.join(paths()["approvals"], request_id + ".decision"), behavior)
        reply({"ok": True})
        return 0


    def check():
        reply({"format": FORMAT, "system": platform.system(), "host": platform.node(), "claude": has_claude(), "claude_broken": claude_broken(),
               "python": platform.python_version()})
        return 0


    # Background tasks sent by the other Mac (docs/specs/SPEC-remote-tasks.md, stage 1): `claude -p` in a process of its
    # own that outlives the ssh connection, its stream-json in a log, its state in a record next to it.
    RUN_ID = re.compile(r"[A-Za-z0-9-]{1,64}")
    # The flags a background run uses and how many values each takes: nothing that skips permissions.
    CLAUDE_FLAGS = {"-p": 1, "--session-id": 1, "--output-format": 1, "--verbose": 0, "--permission-mode": 1,
                    "--permission-prompts": 1, "--settings": 1, "--model": 1}


    def runs_dir():
        return os.path.join(root(), "remote-runs")


    def token_path():
        return os.path.expanduser("~/.aihubbar/claude-token")


    def has_background():
        """Claude Code can run here unattended: Linux keeps its sign-in in a file; a Mac needs the setup-token token."""
        return platform.system() != "Darwin" or os.path.exists(token_path())


    def save_token():
        """The long-lived token of `claude setup-token`, pasted by the person in Terminal here. Kept on this computer
        only (0600), given to background runs as CLAUDE_CODE_OAUTH_TOKEN; never sent anywhere."""
        token = sys.stdin.readline().strip()
        if not re.fullmatch(r"[A-Za-z0-9_\-]{20,400}", token):
            reply({"error": "not a token"})
            return 2
        os.makedirs(os.path.dirname(token_path()), exist_ok=True)
        write_atomic(token_path(), token + "\n", 0o600)
        reply({"ok": True})
        return 0


    def checked_args(args):
        if not isinstance(args, list) or not all(isinstance(a, str) for a in args) or "-p" not in args:
            return None
        i = 0
        while i < len(args):
            flag = args[i]
            if flag not in CLAUDE_FLAGS:
                return None
            if flag == "--permission-mode" and (i + 1 >= len(args) or args[i + 1] != "dontAsk"):
                return None
            i += 1 + CLAUDE_FLAGS[flag]
        return args if i == len(args) else None


    def run(run_id, folder, agent):
        if not RUN_ID.fullmatch(run_id or "") or agent != "claude":
            reply({"error": "bad arguments"})
            return 2
        try:
            payload = json.loads(sys.stdin.read() or "{}")
        except Exception:
            reply({"error": "bad payload"})
            return 2
        args = checked_args(payload.get("args"))
        folder = os.path.expanduser(folder or "")
        if args is None or not folder.startswith("/") or not os.path.isdir(folder):
            reply({"error": "bad arguments"})
            return 2
        command, broken = find_command("claude")
        if not command:
            reply({"error": ("claude broken: " + broken) if broken else "claude not found"})
            return 2
        os.makedirs(runs_dir(), exist_ok=True)
        prompt = args[args.index("-p") + 1] if args.index("-p") + 1 < len(args) else ""
        record = {"id": run_id, "folder": folder, "started": time.time(), "agent": agent, "state": "running",
                  "task": " ".join(prompt.split())[:200]}
        workdir = folder
        # In a repository the run works in a worktree and a branch of its own; the other Mac fetches the branch.
        if git(["rev-parse", "--is-inside-work-tree"], folder, 10) is not None:
            top = (git(["rev-parse", "--show-toplevel"], folder, 10) or folder).strip()
            branch = "aihubbar/" + run_id[:8]
            path = os.path.join(top, ".claude", "worktrees", "aihubbar-" + run_id[:8])
            record["base"] = (git(["rev-parse", "HEAD"], top, 10) or "").strip() or None
            if git(["worktree", "add", "-q", "-b", branch, path], top, 60) is not None:
                workdir, record["branch"], record["worktree"] = path, branch, path
        record["workdir"] = workdir
        env = dict(os.environ)
        env["PATH"] = os.pathsep.join([os.path.expanduser(d) for d in CLAUDE_DIRS] + [env.get("PATH") or "/usr/bin:/bin"])
        try:
            with open(token_path(), encoding="utf-8") as f:
                env["CLAUDE_CODE_OAUTH_TOKEN"] = f.read().strip()
        except Exception:
            pass
        with open(os.path.join(runs_dir(), run_id + ".log"), "ab") as out:
            process = subprocess.Popen([command] + args, cwd=workdir, env=env, stdin=subprocess.DEVNULL, stdout=out,
                                       stderr=subprocess.STDOUT, start_new_session=True)
        record["pid"] = process.pid
        write_atomic(os.path.join(runs_dir(), run_id + ".json"), json.dumps(record))
        reply({"ok": True, "pid": process.pid, "branch": record.get("branch"), "workdir": workdir})
        return 0


    def run_outcome(log):
        """The run's last `result` event: whether it failed, its answer, what it cost."""
        try:
            size = os.path.getsize(log)
            with open(log, "rb") as f:
                f.seek(max(0, size - 256 * 1024))
                lines = f.read().split(b"\n")
        except Exception:
            return None
        for raw in reversed(lines):
            if b'"result"' not in raw:
                continue
            try:
                event = json.loads(raw)
            except Exception:
                continue
            if isinstance(event, dict) and event.get("type") == "result":
                text = event.get("result") if isinstance(event.get("result"), str) else ""
                return {"is_error": bool(event.get("is_error", True)), "summary": text[:400], "cost": event.get("total_cost_usd")}
        return None


    # A finished run's worktree is tidied away (Oleh, 2026-11-29): once the other Mac says its branch arrived, after ten
    # minutes when the run changed nothing, after seven days when its changes were never taken. Until then the run stays
    # in the snapshot with «pending» and «expires», so the other Mac shows it and warns a day before.
    KEEP_UNTAKEN = 7 * 86400
    TIDY_IDLE_AFTER = 600


    def run_changed(record, now):
        """Whether the run left anything — uncommitted files or commits beyond where it started. Asked at most every
        ten minutes per run; unknown (no starting point kept) counts as changed."""
        if now - float(record.get("checked_at") or 0) < 600 and "changed" in record:
            return record["changed"]
        worktree, branch, base = record.get("worktree"), record.get("branch"), record.get("base")
        dirty = (git(["status", "--porcelain"], worktree, 30) or "").strip() != ""
        ahead = True
        if base and branch:
            count = git(["rev-list", "--count", base + ".." + branch], worktree, 30)
            ahead = count is None or count.strip() != "0"
        record["changed"], record["checked_at"] = dirty or ahead, now
        return record["changed"]


    def remove_worktree(record, now):
        folder, worktree, branch = record.get("folder"), record.get("worktree"), record.get("branch")
        if worktree and os.path.isdir(worktree):
            git_step(["worktree", "remove", "--force", worktree], cwd=folder, timeout=120)
        if branch and folder and os.path.isdir(folder):
            git_step(["branch", "-D", branch], cwd=folder, timeout=60)
        record["tidied"] = now


    def tidy_run_record(record, now):
        """True when the record changed. Only finished runs with a worktree of their own."""
        if record.get("state") == "running" or record.get("tidied") or not record.get("worktree"):
            return False
        if not os.path.isdir(record["worktree"]):
            record["tidied"] = now
            return True
        finished = float(record.get("finished") or now)
        changed = run_changed(record, now)
        if record.get("fetched") or (not changed and now - finished > TIDY_IDLE_AFTER) or now - finished > KEEP_UNTAKEN:
            remove_worktree(record, now)
        return True


    def mark_run(run_id, how):
        """`fetched <id>` (the other Mac has the branch) and `tidy-run <id>` (removed now, on the person's word)."""
        if not RUN_ID.fullmatch(run_id or ""):
            reply({"error": "bad arguments"})
            return 2
        path = os.path.join(runs_dir(), run_id + ".json")
        try:
            with open(path, encoding="utf-8") as f:
                record = json.load(f)
        except Exception:
            reply({"error": "no run"})
            return 2
        if record.get("state") == "running":
            reply({"error": "running"})
            return 5
        now = time.time()
        if how == "fetched":
            record["fetched"] = now
        if record.get("worktree") and not record.get("tidied"):
            remove_worktree(record, now)
        write_atomic(path, json.dumps(record))
        reply({"ok": True})
        return 0


    def run_states(now):
        found = []
        try:
            names = sorted(os.listdir(runs_dir()))
        except Exception:
            return found
        for name in names:
            if not name.endswith(".json"):
                continue
            path = os.path.join(runs_dir(), name)
            try:
                with open(path, encoding="utf-8") as f:
                    record = json.load(f)
            except Exception:
                continue
            if not isinstance(record, dict) or not RUN_ID.fullmatch(str(record.get("id", ""))):
                continue
            log = os.path.join(runs_dir(), record["id"] + ".log")
            if record.get("state") == "running" and not is_running(record.get("pid")):
                outcome = run_outcome(log) or {}
                record["state"] = "stopped" if record.get("stopped") else ("succeeded" if outcome and not outcome.get("is_error") else "failed")
                record["finished"] = now
                record["summary"], record["cost"] = outcome.get("summary"), outcome.get("cost")
                try:
                    write_atomic(path, json.dumps(record))
                except Exception:
                    pass
            try:
                if tidy_run_record(record, now):
                    write_atomic(path, json.dumps(record))
            except Exception:
                pass
            pending = bool(record.get("worktree")) and not record.get("tidied") and not record.get("fetched") and bool(record.get("changed", True))
            if record.get("state") != "running" and now - float(record.get("finished") or now) > 86400 and not pending:
                continue
            entry = {key: record.get(key) for key in ("id", "folder", "branch", "started", "finished", "state", "summary", "cost", "agent", "task")}
            entry["tidied"] = bool(record.get("tidied"))
            # Where its session lives, for «Продолжить в Терминале» (claude --resume there).
            if not record.get("tidied") and record.get("workdir") and os.path.isdir(record["workdir"]):
                entry["workdir"] = record["workdir"]
            entry["pending"] = pending and record.get("state") != "running"
            if entry["pending"]:
                entry["expires"] = float(record.get("finished") or now) + KEEP_UNTAKEN
            try:
                entry["log_size"] = os.path.getsize(log)
            except Exception:
                entry["log_size"] = 0
            found.append(entry)
        return found


    def run_log(run_id, offset):
        if not RUN_ID.fullmatch(run_id or ""):
            reply({"error": "bad arguments"})
            return 2
        try:
            start = max(0, int(offset))
            with open(os.path.join(runs_dir(), run_id + ".log"), "rb") as f:
                f.seek(start)
                data = f.read(256 * 1024)
        except Exception:
            reply({"error": "no log"})
            return 2
        # Whole lines only, so a character is never cut in two.
        if len(data) == 256 * 1024 and b"\n" in data:
            data = data[:data.rfind(b"\n") + 1]
        reply({"offset": start + len(data), "text": data.decode("utf-8", "replace")})
        return 0


    def stop(run_id):
        if not RUN_ID.fullmatch(run_id or ""):
            reply({"error": "bad arguments"})
            return 2
        path = os.path.join(runs_dir(), run_id + ".json")
        try:
            with open(path, encoding="utf-8") as f:
                record = json.load(f)
        except Exception:
            reply({"error": "no such run"})
            return 2
        pid = record.get("pid")
        if record.get("state") == "running" and is_running(pid):
            record["stopped"] = True
            write_atomic(path, json.dumps(record))
            try:
                os.killpg(os.getpgid(pid), 15)
            except Exception:
                pass
        reply({"ok": True})
        return 0


    # Stage 2 (docs/specs/SPEC-remote-tasks.md): a project of the other Mac brought here, into ~/Projects/<name> and
    # never over a folder that is there. Cloned from its remote when this computer can read it, else from a git bundle
    # of its commits that the other Mac streams over ssh.
    PROJECT_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._ -]{0,99}")
    REMOTE_URL = re.compile(r"(https://|ssh://|git@)[A-Za-z0-9._~:/@%+-]+")
    BUNDLE_LIMIT = 4 * 1024 ** 3


    def project_target(name):
        if not PROJECT_NAME.fullmatch(name or "") or name.endswith((" ", ".")) or ".." in name:
            return None
        return os.path.join(os.path.expanduser("~/Projects"), name)


    def quiet_git():
        """git that never waits for a password or a host key: it fails instead, and the other Mac sends a bundle."""
        env = dict(os.environ)
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=15"
        return env


    def git_step(arguments, cwd=None, timeout=1800):
        try:
            result = subprocess.run(["git"] + arguments, cwd=cwd, capture_output=True, text=True, timeout=timeout, env=quiet_git())
        except Exception as error:
            return False, str(error)
        return result.returncode == 0, (result.stderr or "").strip()[-300:]


    def clone(name):
        target = project_target(name)
        try:
            payload = json.loads(sys.stdin.read() or "{}")
        except Exception:
            payload = {}
        url = payload.get("url") if isinstance(payload, dict) else None
        if target is None or not isinstance(url, str) or not REMOTE_URL.fullmatch(url):
            reply({"error": "bad arguments"})
            return 2
        if os.path.exists(target):
            reply({"error": "exists", "folder": target})
            return 5
        readable, detail = git_step(["ls-remote", "--", url, "HEAD"], timeout=45)
        if not readable:
            reply({"error": "no access", "detail": detail})
            return 4
        os.makedirs(os.path.dirname(target), exist_ok=True)
        done, detail = git_step(["clone", "-q", "--", url, target])
        if not done:
            shutil.rmtree(target, ignore_errors=True)
            reply({"error": "clone failed", "detail": detail})
            return 6
        reply({"ok": True, "folder": target, "via": "remote"})
        return 0


    def receive_bundle(name, url):
        target = project_target(name)
        if target is None or (url is not None and not REMOTE_URL.fullmatch(url)):
            reply({"error": "bad arguments"})
            return 2
        if os.path.exists(target):
            reply({"error": "exists", "folder": target})
            return 5
        folder = os.path.join(root(), "bundles")
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, "%d-%d.bundle" % (os.getpid(), int(time.time())))
        try:
            size = 0
            with open(path, "wb") as out:
                while True:
                    chunk = sys.stdin.buffer.read(1 << 20)
                    if not chunk:
                        break
                    size += len(chunk)
                    if size > BUNDLE_LIMIT:
                        reply({"error": "too big"})
                        return 7
                    out.write(chunk)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            done, detail = git_step(["clone", "-q", path, target])
            if not done:
                shutil.rmtree(target, ignore_errors=True)
                reply({"error": "clone failed", "detail": detail})
                return 6
            # The bundle was only the way here: origin is the project's own remote again, or none.
            git_step(["remote", "set-url", "origin", url] if url else ["remote", "remove", "origin"], cwd=target, timeout=30)
        finally:
            try:
                os.remove(path)
            except Exception:
                pass
        reply({"ok": True, "folder": target, "via": "bundle"})
        return 0


    # «Забрать ветку»: a finished run's branch goes back to the other Mac as a git bundle on stdout — what the run left
    # uncommitted is committed first, and only the commits the other Mac lacks are packed (stdin: {"have": [sha…]}).
    # On success stdout is the bundle alone; a refusal is the usual JSON line with a non-zero exit code.
    SHA = re.compile(r"[0-9a-f]{40}")


    def send_branch(run_id):
        if not RUN_ID.fullmatch(run_id or ""):
            reply({"error": "bad arguments"})
            return 2
        try:
            payload = json.loads(sys.stdin.read() or "{}")
        except Exception:
            payload = {}
        have = [sha for sha in (payload.get("have") or [] if isinstance(payload, dict) else []) if isinstance(sha, str) and SHA.fullmatch(sha)][:200]
        run_states(time.time())
        try:
            with open(os.path.join(runs_dir(), run_id + ".json"), encoding="utf-8") as f:
                record = json.load(f)
        except Exception:
            reply({"error": "no run"})
            return 2
        branch, worktree = record.get("branch"), record.get("worktree")
        if not branch or not worktree or not os.path.isdir(worktree):
            reply({"error": "no branch"})
            return 5
        if record.get("state") == "running":
            reply({"error": "running"})
            return 5
        if (git(["status", "--porcelain"], worktree, 60) or "").strip():
            task = " ".join(str(record.get("task") or "").split())
            message = "AI Hub Bar: " + (task[:60] + "…" if len(task) > 60 else task or run_id[:8])
            identity = [] if (git(["config", "user.email"], worktree, 10) or "").strip() else ["-c", "user.name=AI Hub Bar", "-c", "user.email=aihubbar@localhost"]
            added, detail = git_step(["add", "-A"], cwd=worktree, timeout=120)
            committed, detail = git_step(identity + ["commit", "-q", "-m", message], cwd=worktree, timeout=120) if added else (False, detail)
            if not committed:
                reply({"error": "commit failed", "detail": detail})
                return 6
        known = [sha for sha in have if git(["cat-file", "-e", sha + "^{commit}"], worktree, 10) is not None]
        folder = os.path.join(root(), "bundles")
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, "out-%d-%d.bundle" % (os.getpid(), int(time.time())))
        try:
            done, detail = git_step(["bundle", "create", "-q", path, branch] + ["^" + sha for sha in known], cwd=worktree, timeout=600)
            if not done:
                reply({"error": "nothing new" if "empty bundle" in detail else "bundle failed", "detail": detail})
                return 7 if "empty bundle" in detail else 6
            with open(path, "rb") as f:
                while True:
                    chunk = f.read(1 << 20)
                    if not chunk:
                        break
                    sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()
        finally:
            try:
                os.remove(path)
            except Exception:
                pass
        return 0


    # Stage 2 part 3b: what a project here needs before work (Oleh, 2026-11-29: shown, then installed on his word). Only
    # the commands of this table run, chosen by the project's own files and asked for by their key; nothing the other
    # Mac sends is run as a command. Tools are only looked for — never installed.
    # (kind, manifest, command, tool, a folder that says it is done, how to get the tool)
    STEPS = [
        ("npm", "package-lock.json", ["npm", "ci"], "npm", "node_modules", "brew install node"),
        ("pnpm", "pnpm-lock.yaml", ["pnpm", "install", "--frozen-lockfile"], "pnpm", "node_modules", "brew install pnpm"),
        ("yarn", "yarn.lock", ["yarn", "install", "--frozen-lockfile"], "yarn", "node_modules", "brew install yarn"),
        ("bun", "bun.lock", ["bun", "install"], "bun", "node_modules", "brew install oven-sh/bun/bun"),
        ("bun", "bun.lockb", ["bun", "install"], "bun", "node_modules", "brew install oven-sh/bun/bun"),
        ("pod", "Podfile", ["pod", "install"], "pod", "Pods", "brew install cocoapods"),
        ("swiftpm", "Package.swift", ["swift", "package", "resolve"], "swift", ".build", "xcode-select --install"),
        ("pip", "requirements.txt", ["sh", "-c", "python3 -m venv .venv && .venv/bin/python -m pip install -q -r requirements.txt"],
         "python3", ".venv", "brew install python"),
        ("bundle", "Gemfile", ["bundle", "install"], "bundle", None, "gem install bundler"),
        ("go", "go.mod", ["go", "mod", "download"], "go", None, "brew install go"),
        ("cargo", "Cargo.toml", ["cargo", "fetch"], "cargo", None, "brew install rust"),
    ]
    JS_KINDS = {"npm", "pnpm", "yarn", "bun"}
    TOOL_DIRS = os.environ.get("AIHUBBAR_TOOL_DIRS", "/opt/homebrew/bin:/usr/local/bin:~/.local/bin:~/.bun/bin:~/.npm-global/bin:"
                               "~/.cargo/bin:~/go/bin:~/.volta/bin").split(":")
    NEEDS_SKIP = {"node_modules", "Pods", "build", "Build", "DerivedData", "dist", "target", "vendor", ".venv", "venv"}


    def tool_path():
        dirs = [os.path.expanduser(d) for d in TOOL_DIRS]
        # nvm's newest node, when node comes from there.
        try:
            base = os.path.expanduser("~/.nvm/versions/node")
            newest = sorted(os.listdir(base), key=lambda v: [int(x) if x.isdigit() else 0 for x in v.lstrip("v").split(".")])[-1]
            dirs.append(os.path.join(base, newest, "bin"))
        except Exception:
            pass
        return os.pathsep.join(dirs + [os.environ.get("PATH") or "/usr/bin:/bin"])


    def has_tool(name, path):
        return shutil.which(name, path=path) is not None


    def project_folder(folder):
        """A project folder inside this user's home, or None."""
        folder = os.path.realpath(os.path.expanduser(folder or ""))
        home = os.path.realpath(os.path.expanduser("~"))
        return folder if folder.startswith(home + os.sep) and os.path.isdir(folder) else None


    def needs(folder):
        path = tool_path()
        dirs = [""]
        try:
            dirs += sorted(name for name in os.listdir(folder)
                           if not name.startswith(".") and name not in NEEDS_SKIP and os.path.isdir(os.path.join(folder, name)))[:40]
        except Exception:
            pass
        steps, tools, seen = [], [], set()
        for rel in dirs:
            here = os.path.join(folder, rel) if rel else folder
            js = False
            for kind, manifest, command, tool, marker, install in STEPS:
                if not os.path.isfile(os.path.join(here, manifest)) or (kind in JS_KINDS and js) or (kind, rel) in seen:
                    continue
                js = js or kind in JS_KINDS
                seen.add((kind, rel))
                steps.append({"key": kind + ":" + rel, "kind": kind, "dir": rel, "why": manifest,
                              "command": " ".join(command) if command[0] != "sh" else command[2], "tool": tool,
                              "tool_found": has_tool(tool, path), "install": install,
                              "done": bool(marker) and os.path.isdir(os.path.join(here, marker))})
            names = os.listdir(here) if os.path.isdir(here) else []
            if "project.yml" in names and not any(t["name"] == "xcodegen" for t in tools):
                tools.append({"name": "xcodegen", "why": os.path.join(rel, "project.yml"), "found": has_tool("xcodegen", path),
                              "install": "brew install xcodegen"})
            if any(n.endswith((".xcodeproj", ".xcworkspace")) for n in names) or "project.yml" in names:
                if not any(t["name"] == "Xcode" for t in tools):
                    try:
                        xcode = subprocess.run(["xcodebuild", "-version"], capture_output=True, text=True, timeout=30).returncode == 0
                    except Exception:
                        xcode = False
                    tools.append({"name": "Xcode", "why": rel or ".", "found": xcode, "install": "App Store"})
        node = None
        for name in (".nvmrc", ".node-version"):
            try:
                with open(os.path.join(folder, name), encoding="utf-8") as f:
                    want = f.read().strip().lstrip("v").split(".")[0]
            except Exception:
                continue
            have = None
            try:
                out = subprocess.run(["node", "--version"], capture_output=True, text=True, timeout=15, env=dict(os.environ, PATH=path))
                have = out.stdout.strip().lstrip("v").split(".")[0] if out.returncode == 0 else None
            except Exception:
                pass
            if want.isdigit():
                node = {"want": want, "have": have}
            break
        return {"steps": steps, "tools": tools, "node": node}


    def inspect(folder):
        here = project_folder(folder)
        if here is None:
            reply({"error": "bad arguments"})
            return 2
        result = needs(here)
        result["ok"] = True
        reply(result)
        return 0


    def prepare(folder, key):
        here = project_folder(folder)
        if here is None or not isinstance(key, str):
            reply({"error": "bad arguments"})
            return 2
        step = next((s for s in needs(here)["steps"] if s["key"] == key), None)
        if step is None:
            reply({"error": "no such step"})
            return 2
        if not step["tool_found"]:
            reply({"error": "no tool", "tool": step["tool"], "install": step["install"]})
            return 4
        command = next(c for k, m, c, t, mk, i in STEPS if k == step["kind"] and m == step["why"])
        env = dict(os.environ, PATH=tool_path(), CI="1", GIT_TERMINAL_PROMPT="0")
        try:
            done = subprocess.run(command, cwd=os.path.join(here, step["dir"]) if step["dir"] else here, env=env,
                                  stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=1800)
        except subprocess.TimeoutExpired:
            reply({"error": "timed out"})
            return 6
        except Exception as error:
            reply({"error": "failed", "tail": str(error)})
            return 6
        tail = ((done.stdout or "") + (done.stderr or "")).strip()[-1500:]
        if done.returncode != 0:
            reply({"error": "failed", "tail": tail})
            return 6
        reply({"ok": True, "tail": tail})
        return 0


    # Stage 2 part 3c: configuration files the other Mac sends with a task (Oleh, 2026-11-29: ticked per file, remembered
    # there). Written inside the project folder only, never through a link, readable by this user alone (0600).
    SECRETS_LIMIT = 5 * 1024 * 1024


    def receive_secrets(folder):
        here = project_folder(folder)
        try:
            payload = json.loads(sys.stdin.read() or "{}")
        except Exception:
            payload = {}
        files = payload.get("files") if isinstance(payload, dict) else None
        if here is None or not isinstance(files, list) or not 0 < len(files) <= 50:
            reply({"error": "bad arguments"})
            return 2
        import base64
        planned, total = [], 0
        for item in files:
            rel = item.get("path") if isinstance(item, dict) else None
            try:
                data = base64.b64decode(item.get("data") or "", validate=True)
            except Exception:
                data = None
            parts = rel.split("/") if isinstance(rel, str) else []
            if not parts or data is None or rel.startswith("/") or "\0" in rel or any(p in ("", ".", "..") for p in parts):
                reply({"error": "bad path", "path": rel if isinstance(rel, str) else None})
                return 2
            target = os.path.join(here, *parts)
            if not os.path.realpath(target).startswith(here + os.sep) or os.path.islink(target):
                reply({"error": "bad path", "path": rel})
                return 2
            total += len(data)
            planned.append((target, data))
        if total > SECRETS_LIMIT:
            reply({"error": "too big"})
            return 7
        for target, data in planned:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0), 0o600)
            try:
                os.fchmod(fd, 0o600)
                os.write(fd, data)
            finally:
                os.close(fd)
        reply({"ok": True, "written": len(planned)})
        return 0


    def pair_code(computer, name):
        """One click for a computer added over SSH (protocol README «Without the six digits», `ssh`): AI Hub Bar here
        makes a code approved for that computer alone; only through the gate, so only AI Hub Bar's own key asks."""
        if not VIA_GATE:
            reply({"error": "gate only"})
            return 3
        if not COMPUTER_ID.match(computer) or not name.strip() or len(name.encode("utf-8")) > 128 \
                or any(ord(c) < 32 or ord(c) == 127 for c in name):
            reply({"error": "bad arguments"})
            return 2
        if platform.system() != "Darwin":
            reply({"error": "no app"})
            return 4
        folder = os.path.join(root(), "pair-codes")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        request_id = uuid.uuid4().hex
        request = os.path.join(folder, request_id + ".request.json")
        answer = os.path.join(folder, request_id + ".answer.json")
        write_atomic(request, json.dumps({"id": request_id, "computer": computer, "name": name, "gate": True,
                                          "ssh": os.environ.get("SSH_CONNECTION", ""), "created": time.time()}), 0o600)
        try:
            deadline = time.time() + PAIR_WAIT
            while time.time() < deadline:
                try:
                    with open(answer, encoding="utf-8") as f:
                        value = json.load(f)
                except (OSError, ValueError):
                    time.sleep(0.25)
                    continue
                code = value.get("code") if isinstance(value, dict) else None
                if isinstance(code, str) and code.startswith("aihubbar://pair?"):
                    reply({"code": code})
                    return 0
                reply({"error": str(value.get("error") or "refused") if isinstance(value, dict) else "refused"})
                return 5
            reply({"error": "no answer"})
            return 4
        finally:
            for path in (request, answer):
                try:
                    os.remove(path)
                except OSError:
                    pass


    def gate():
        """sshd runs this instead of what AI Hub Bar's key asked for; only the helper's own commands go through."""
        global VIA_GATE
        try:
            words = shlex.split(os.environ.get("SSH_ORIGINAL_COMMAND", ""))
        except ValueError:
            words = []
        if words and os.path.basename(words[0]).startswith("python"):
            words = words[1:]
        if words and words[0].endswith("remote.py"):
            words = words[1:]
        if not words or words[0] not in GATED:
            sys.stderr.write("AI Hub Bar's key only runs AI Hub Bar's helper here.\n")
            reply({"error": "not allowed", "format": FORMAT})
            return 3
        VIA_GATE = True
        return main(words)


    def main(argv):
        command = argv[0] if argv else ""
        if command == "watch":
            watch("--approvals" in argv)
        elif command == "decide" and len(argv) == 3:
            return decide(argv[1], argv[2])
        elif command == "check":
            return check()
        elif command == "gate":
            return gate()
        elif command == "uninstall":
            token = argv[argv.index("--key") + 1] if "--key" in argv[:-1] else None
            uninstall(token if token and token.startswith(KEY_MARKER) else None)
        elif command == "snapshot":
            reply(snapshot())
        elif command == "run" and len(argv) == 4:
            return run(argv[1], argv[2], argv[3])
        elif command == "stop" and len(argv) == 2:
            return stop(argv[1])
        elif command == "run-log" and len(argv) == 3:
            return run_log(argv[1], argv[2])
        elif command == "clone" and len(argv) == 2:
            return clone(argv[1])
        elif command == "receive-bundle" and len(argv) in (2, 3):
            return receive_bundle(argv[1], argv[2] if len(argv) == 3 else None)
        elif command == "send-branch" and len(argv) == 2:
            return send_branch(argv[1])
        elif command in ("fetched", "tidy-run") and len(argv) == 2:
            return mark_run(argv[1], command)
        elif command == "inspect" and len(argv) == 2:
            return inspect(argv[1])
        elif command == "prepare" and len(argv) == 3:
            return prepare(argv[1], argv[2])
        elif command == "receive-secrets" and len(argv) == 2:
            return receive_secrets(argv[1])
        elif command == "pair-code" and len(argv) == 5 and argv[1] == "--computer" and argv[3] == "--name":
            return pair_code(argv[2], argv[4])
        elif command == "save-token":
            return save_token()
        else:
            reply({"error": "unknown command", "format": FORMAT})
            return 2
        return 0


    if __name__ == "__main__":
        try:
            sys.exit(main(sys.argv[1:]))
        except (BrokenPipeError, KeyboardInterrupt):
            sys.exit(0)
    """#
}
