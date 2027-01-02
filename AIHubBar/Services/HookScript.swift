import Foundation

/// The Claude Code hook installed to Application Support, also used for GitHub Copilot CLI (`--agent copilot`, its
/// Claude-style PascalCase events; `CopilotHooks`) and Codex CLI (`--agent codex`, `CodexHooks`). It must never
/// affect the agent on its own:
/// no stdout (SessionStart/UserPromptSubmit stdout would enter Claude's context), no stderr, always exit 0.
/// Two exceptions: an answer the person gave in AI Hub Bar to a PermissionRequest (see `ApprovalFiles`; for a question or
/// a plan with the tool's input unchanged but for the answers, SPEC-session-window «Security»), and the name the
/// person gave a Claude Code session there, passed on as UserPromptSubmit's documented `sessionTitle` (it renames the
/// session in Claude Code, and adds nothing to its context). And «Остановить после шага» pressed there ends the answer
/// at the next finished step (`SessionStops`).
/// Events and fields follow code.claude.com/docs/en/hooks (checked 2026-10-29, see DECISIONS.md).
enum HookScript {
    static func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(source.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// Whether the file there is the script this version ships.
    static func isCurrent(at url: URL) -> Bool {
        (try? String(contentsOf: url, encoding: .utf8)) == source
    }

    static let source = #"""
    #!/usr/bin/python3
    # AI Hub Bar hook, format 11. Installed by AI Hub Bar; records Claude Code (or, with --agent copilot / codex,
    # Copilot CLI / Codex CLI) session state in
    # ~/Library/Application Support/AI Hub Bar/sessions/<session_id>.json for the menu bar app.
    # Always exits 0 and prints nothing, except on PermissionRequest when the person answered «Разрешить» or
    # «Отклонить» in AI Hub Bar, chose the answers to a question or approved a plan there: then it prints that decision,
    # with the tool's input as Claude gave it and nothing added but the chosen answers. Claude shows its own dialog meanwhile. And on a
    # person's message, once, the name they gave the session in AI Hub Bar (`sessionTitle`).
    import datetime, fcntl, json, os, re, signal, subprocess, sys, time, uuid

    WAITING_NOTIFICATIONS = {"permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"}
    PROCESS_NAMES = {"claude": {"claude", "claude.exe"}, "copilot": {"copilot"}, "codex": {"codex"}}
    PROMPT_LIMIT = 200
    # The Claude app puts this in front of the person's words: over the limit it would leave nothing of them.
    SYSTEM_TEXT = re.compile(r"<system-reminder>.*?(</system-reminder>|$)", re.S)
    # The app's other wrappers in front of the person's words: <artifact-view-context …>, <ide-selection>.
    APP_TEXT = re.compile(r"^\s*<([a-z]+(?:[-_][a-z]+)+)(?:\s[^>]*)?>.*?(?:</\1>|$)", re.S)
    APPROVAL_WAIT = 290
    # A question's or a plan's text past this is answered in Claude: a card shows it whole or not at all.
    ASK_LIMIT = 60000
    ALIVE_WITHIN = 30
    # «Остановить после шага» counts this long (`SessionStops.keeps`).
    STOP_KEEPS = 3600
    # Claude Code's task list: TodoWrite sends the whole list, TaskCreate / TaskUpdate one task at a time.
    TODO_TOOLS = {"TodoWrite", "TaskCreate", "TaskUpdate"}
    TODO_STATUSES = {"pending", "in_progress", "completed"}
    TODO_LIMIT = 20
    TODO_TEXT = 120


    def arg(name, default=None):
        argv = sys.argv[1:]
        return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default


    def now():
        return datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")


    def clip(text):
        text = " ".join((text or "").split())
        return text[:PROMPT_LIMIT]


    def project_of(cwd, projects_dir):
        if not cwd or not projects_dir:
            return None, None
        root = os.path.normpath(projects_dir)
        cwd = os.path.normpath(cwd)
        if not cwd.startswith(root + os.sep):
            return None, None
        name = cwd[len(root) + 1:].split(os.sep)[0]
        return name, os.path.join(root, name)


    def agent():
        return arg("--agent", "claude")


    def claude_process():
        """Walks up from the hook to the agent's process (Claude Code, Copilot CLI): (pid, tty or None)."""
        pid = os.getppid()
        for _ in range(5):
            try:
                out = subprocess.run(["/bin/ps", "-o", "ppid=,tty=,comm=", "-p", str(pid)],
                                     capture_output=True, text=True, timeout=2).stdout.strip()
            except Exception:
                return None, None
            parts = out.split(None, 2)
            if len(parts) < 3:
                return None, None
            ppid, tty, comm = parts
            if os.path.basename(comm) in PROCESS_NAMES.get(agent(), set()):
                return pid, (None if tty in ("??", "-") else "/dev/" + tty)
            pid = int(ppid)
            if pid <= 1:
                break
        return None, None


    def todo_item(content, status, active_form, task_id=None):
        item = {"content": " ".join(str(content or "").split())[:TODO_TEXT],
                "status": status if status in TODO_STATUSES else "pending"}
        if active_form:
            item["active_form"] = " ".join(str(active_form).split())[:TODO_TEXT]
        if task_id is not None:
            item["id"] = str(task_id)
        return item


    def apply_todos(record, data):
        """The session's task list in `todos`: replaced by TodoWrite, kept task by task for TaskCreate / TaskUpdate."""
        tool = data.get("tool_name")
        tool_input = data.get("tool_input") or {}
        if not isinstance(tool_input, dict):
            return
        todos = [t for t in record.get("todos") or [] if isinstance(t, dict)]
        if tool == "TodoWrite":
            items = tool_input.get("todos")
            if not isinstance(items, list):
                return
            todos = [todo_item(t.get("content"), t.get("status"), t.get("activeForm")) for t in items if isinstance(t, dict)]
        elif tool == "TaskCreate":
            response = data.get("tool_response")
            task = response.get("task") if isinstance(response, dict) else None
            task_id = task.get("id") if isinstance(task, dict) else None
            todos.append(todo_item(tool_input.get("subject"), "pending", tool_input.get("activeForm"),
                                   task_id if task_id is not None else "new-%d" % len(todos)))
        elif tool == "TaskUpdate":
            task_id = str(tool_input.get("taskId") or "")
            match = next((t for t in todos if t.get("id") == task_id), None)
            if match is None:
                return
            status = tool_input.get("status")
            if status == "deleted":
                todos.remove(match)
            else:
                if status in TODO_STATUSES:
                    match["status"] = status
                if tool_input.get("subject"):
                    match["content"] = " ".join(str(tool_input["subject"]).split())[:TODO_TEXT]
                if tool_input.get("activeForm"):
                    match["active_form"] = " ".join(str(tool_input["activeForm"]).split())[:TODO_TEXT]
        if todos:
            record["todos"] = todos[:TODO_LIMIT]
        else:
            record.pop("todos", None)


    def apply(record, data):
        event = data.get("hook_event_name", "")
        state = record.get("state")
        if event == "SessionStart":
            if data.get("source") != "compact" or not state:
                record["state"] = "done"
                record.pop("message", None)
            if data.get("source") in ("startup", "clear"):
                record.pop("todos", None)
        elif event == "UserPromptSubmit":
            record["state"] = "running"
            record.pop("message", None)
            record["prompt_at"] = now()
            # A new request after a finished list starts without it; an unfinished one carries on.
            todos = record.get("todos") or []
            if todos and all(isinstance(t, dict) and t.get("status") == "completed" for t in todos):
                record.pop("todos", None)
            prompt = SYSTEM_TEXT.sub(" ", data.get("prompt") or "")
            while APP_TEXT.match(prompt):
                prompt = APP_TEXT.sub("", prompt, count=1)
            prompt = clip(prompt)
            if prompt:
                record["last_prompt"] = prompt
                # A title saved by an older hook can be that text alone.
                first = str(record.get("first_prompt") or "")
                if first.startswith("<system-reminder>") or APP_TEXT.match(first):
                    record["first_prompt"] = prompt
                record.setdefault("first_prompt", prompt)
        elif event == "PermissionRequest":
            record["state"] = "waiting"
            # This wording and «Ответ прерван…» are keys: the app shows them in its language (Session.localizedMessage).
            record["message"] = clip("Нужно разрешение: " + str(data.get("tool_name") or "инструмент"))
        elif event == "Notification":
            if data.get("notification_type") in WAITING_NOTIFICATIONS:
                record["state"] = "waiting"
                record["message"] = clip(data.get("message"))
        elif event == "PostToolUse":
            record["state"] = "running"
            record.pop("message", None)
            record["last_tool"], record["last_target"] = action_of(data)
            record["last_tool_at"] = now()
            if data.get("tool_name") in TODO_TOOLS:
                apply_todos(record, data)
        elif event == "Stop":
            record["state"] = "done"
            record.pop("message", None)
            for key in ("last_tool", "last_target", "last_tool_at"):
                record.pop(key, None)
        elif event == "Interrupt":
            # Codex: Esc on a running turn — it waits for the next message, like after Stop.
            record["state"] = "done"
            record.pop("message", None)
            for key in ("last_tool", "last_target", "last_tool_at"):
                record.pop(key, None)
        elif event == "StopFailure":
            record["state"] = "done"
            record["message"] = "Ответ прерван ошибкой API"
        elif event == "SessionEnd":
            record["state"] = "ended"
            record["end_reason"] = data.get("reason")
            record.pop("todos", None)
        record["event"] = event


    def messaging_socket():
        """Where Claude Code takes messages from other processes (`SessionInbox`): only an absolute path that fits a
        Unix socket's address. The token beside it in the environment is never read."""
        path = os.environ.get("CLAUDE_CODE_MESSAGING_SOCKET") if agent() == "claude" else None
        return path if path and os.path.isabs(path) and len(os.fsencode(path)) <= 103 else None


    def action_of(data):
        """What a tool call did, for «what Claude is doing now»: (tool, target)."""
        tool = str(data.get("tool_name") or "")
        tool_input = data.get("tool_input") or {}
        target = ""
        if tool == "apply_patch" and isinstance(tool_input, dict):
            # Codex edits files by a patch in `command`: the first file it touches.
            match = re.search(r"^\*\*\* (?:Add|Update|Delete) File: (.+)$", str(tool_input.get("command") or ""), re.M)
            return tool, os.path.basename(match.group(1).strip()) if match else ""
        if isinstance(tool_input, dict):
            for key in ("file_path", "notebook_path", "command", "pattern", "url", "query", "description", "prompt"):
                value = tool_input.get(key)
                if value:
                    value = str(value)
                    target = os.path.basename(value) if key.endswith("_path") else " ".join(value.split())[:80]
                    break
        return tool, target


    def new_title(record, data, directory, session_id):
        """The person's name for the session in AI Hub Bar (session-marks.json), when Claude Code was not told it yet:
        told once, so a later name given in Claude itself stays."""
        if agent() != "claude" or data.get("hook_event_name") != "UserPromptSubmit":
            return None
        try:
            with open(os.path.join(os.path.dirname(os.path.normpath(directory)), "session-marks.json")) as f:
                title = json.load(f).get("titles", {}).get(session_id)
        except Exception:
            return None
        if not isinstance(title, str) or not title.strip() or record.get("told_title") == title:
            return None
        record["told_title"] = title
        return None if data.get("session_title") == title else title


    def stop_asked(directory, session_id, data):
        """Whether the person asked AI Hub Bar to stop this answer after the step that has just ended. Claude Code
        takes that from PostToolUse of the session itself: after a failed step, or in a subagent, it goes on, so the
        note waits for the next one. A note no step has taken is over with the answer."""
        event = data.get("hook_event_name")
        if agent() != "claude" or os.environ.get("AIHUBBAR_HOSTED"):
            return False
        if event not in ("PostToolUse", "UserPromptSubmit", "Stop", "StopFailure", "SessionStart", "SessionEnd"):
            return False
        if event == "PostToolUse" and data.get("agent_id"):
            return False
        path = os.path.join(os.path.dirname(os.path.normpath(directory)), "stops", session_id)
        try:
            age = time.time() - os.path.getmtime(path)
            os.remove(path)
        except OSError:
            return False
        return event == "PostToolUse" and age < STOP_KEEPS


    def approvals_alive(directory):
        try:
            return time.time() - os.path.getmtime(os.path.join(directory, "alive")) < ALIVE_WITHIN
        except Exception:
            return False


    def work_mode(data, directory, session_id):
        """The permission mode the session works in: in plan mode, the one it had before. None — not known."""
        mode = data.get("permission_mode")
        if mode != "plan":
            return mode if isinstance(mode, str) else None
        try:
            with open(os.path.join(os.path.dirname(directory), "sessions", session_id + ".json")) as f:
                mode = json.load(f).get("work_mode")
            return mode if isinstance(mode, str) else None
        except Exception:
            return None


    def asked(data):
        """What a question or a plan asks, for AI Hub Bar's card: `questions` or `plan` whole, else `there_only`."""
        tool, tool_input = data.get("tool_name"), data.get("tool_input")
        if agent() != "claude" or tool not in ("AskUserQuestion", "ExitPlanMode"):
            return {}
        try:
            if len(json.dumps(tool_input)) > ASK_LIMIT:
                return {"there_only": True}
            if tool == "ExitPlanMode":
                plan = tool_input.get("plan")
                return {"plan": plan} if isinstance(plan, str) and plan.strip() else {"there_only": True}
            questions = []
            for question in tool_input["questions"]:
                # A key a card doesn't draw (an option's preview) is something the person would not see.
                if set(question) - {"question", "header", "multiSelect", "options"} \
                        or any(set(option) - {"label", "description"} for option in question["options"]):
                    return {"there_only": True}
                questions.append({"question": question["question"], "header": question.get("header"),
                                  "multi": question.get("multiSelect") is True,
                                  "options": [{"label": o["label"], "description": o.get("description")} for o in question["options"]]})
            # An answer goes back under its question's own text: two alike could not be told apart.
            if len({q["question"] for q in questions}) != len(questions):
                return {"there_only": True}
            return {"questions": questions}
        except Exception:
            return {"there_only": True}


    def decision_of(answer, data):
        """What the person answered, as Claude Code takes it; None — nothing it may be told (Claude's own dialog stays)."""
        tool, tool_input = data.get("tool_name"), data.get("tool_input")
        special = agent() == "claude" and tool in ("AskUserQuestion", "ExitPlanMode")
        if answer == "deny":
            if special and tool == "AskUserQuestion":
                return {"behavior": "deny", "message": "The person chose not to answer these questions. "
                                                       "Go on without the answers, or ask in plain text."}
            if special:
                return {"behavior": "deny", "message": "The person did not approve the plan. Stay in plan mode and wait for what they say."}
            return {"behavior": "deny", "message": "Denied in AI Hub Bar"}
        if answer == "allow":
            # A plain «Разрешить» answers no question and approves no plan: the card that sent it did not show one.
            return None if special else {"behavior": "allow"}
        if not special or not isinstance(answer, dict) or not isinstance(tool_input, dict):
            return None
        if tool == "ExitPlanMode":
            if answer.get("plan") == "approve":
                return {"behavior": "allow", "updatedInput": tool_input}
            text = answer.get("return")
            if isinstance(text, str) and text.strip():
                return {"behavior": "deny", "message": "The person returned the plan with this to change:\n" + text.strip()}
            return None
        answers, questions = answer.get("answers"), tool_input.get("questions")
        if not isinstance(answers, list) or not isinstance(questions, list) or len(answers) != len(questions) \
                or not all(isinstance(a, str) and a for a in answers):
            return None
        return {"behavior": "allow", "updatedInput": dict(tool_input, answers={q["question"]: a for q, a in zip(questions, answers)})}


    def open_request(data, directory, session_id):
        """Asks AI Hub Bar (only while it runs with the option on): returns the request id or None."""
        if not approvals_alive(directory):
            return None
        tool_input = data.get("tool_input") or {}
        summary = ""
        if data.get("tool_name") == "apply_patch" and isinstance(tool_input, dict):
            # Codex edits by a patch in `command`: the files it touches say more than its first lines.
            files = re.findall(r"^\*\*\* (?:Add|Update|Delete) File: (.+)$", str(tool_input.get("command") or ""), re.M)
            summary = clip(", ".join(os.path.basename(f.strip()) for f in files))
        for key in () if summary else ("command", "file_path", "url", "pattern", "description", "prompt"):
            if isinstance(tool_input, dict) and tool_input.get(key):
                summary = clip(str(tool_input[key]))
                break
        ask = asked(data)
        if ask.get("questions"):
            summary = clip(str(ask["questions"][0]["question"]))
        elif ask.get("plan"):
            summary = clip(ask["plan"].strip().splitlines()[0].lstrip("# "))
        request_id = uuid.uuid4().hex
        project, _ = project_of(data.get("cwd"), arg("--projects-dir"))
        request = {"id": request_id, "session_id": session_id, "project": project or os.path.basename(data.get("cwd") or ""),
                   "tool": str(data.get("tool_name") or ""), "summary": summary, "created": time.time(), "pid": os.getpid(), "agent": agent()}
        request.update(ask)
        if ask and work_mode(data, directory, session_id) in (None, "bypassPermissions"):
            # The session acts without asking: no other device may steer it, as none may write into it.
            request["this_mac"] = True
        tmp = os.path.join(directory, request_id + ".tmp")
        with open(tmp, "w") as f:
            json.dump(request, f, ensure_ascii=False)
        os.replace(tmp, os.path.join(directory, request_id + ".request.json"))
        return request_id


    def wait_for_decision(directory, request_id, record_path):
        """What was answered in AI Hub Bar — allow, deny, or an object for a question or a plan — or None: answered in
        Claude, AI Hub Bar gone, or too late."""
        started = time.time()
        decision_path = os.path.join(directory, request_id + ".decision")
        try:
            while time.time() - started < APPROVAL_WAIT:
                try:
                    with open(decision_path) as f:
                        behavior = f.read().strip()
                    if behavior in ("allow", "deny"):
                        return behavior
                    if behavior.startswith("{"):
                        return json.loads(behavior)
                except FileNotFoundError:
                    pass
                try:
                    with open(record_path) as f:
                        if json.load(f).get("event") not in ("PermissionRequest", "Notification"):
                            return None
                except Exception:
                    pass
                if not approvals_alive(directory):
                    return None
                time.sleep(0.5)
            return None
        finally:
            for suffix in (".request.json", ".decision"):
                try:
                    os.remove(os.path.join(directory, request_id + suffix))
                except Exception:
                    pass


    def main():
        data = json.load(sys.stdin)
        session_id = str(data.get("session_id") or "")
        if not re.fullmatch(r"[A-Za-z0-9_.-]{1,128}", session_id):
            return
        directory = arg("--sessions-dir") or os.path.expanduser("~/Library/Application Support/AI Hub Bar/sessions")
        os.makedirs(directory, exist_ok=True)
        path = os.path.join(directory, session_id + ".json")

        # The request goes first, so AI Hub Bar sees it together with the «waiting» state.
        request_id = None
        approvals = os.path.join(os.path.dirname(directory), "approvals")
        # A session AI Hub Bar runs itself asks AI Hub Bar directly (`HostedSessions`): a request here would be a second card.
        if (data.get("hook_event_name") == "PermissionRequest" and agent() in ("claude", "codex")
                and not os.environ.get("AIHUBBAR_HOSTED")):
            try:
                request_id = open_request(data, approvals, session_id)
            except Exception:
                request_id = None

        stops = stop_asked(directory, session_id, data)

        with open(os.path.join(directory, ".lock"), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                with open(path) as f:
                    record = json.load(f)
            except Exception:
                record = {}
            before = (record.get("state"), record.get("message"))
            stamp = now()

            # PostToolUse fires on every tool call: write when the action changes, else once a minute. The task
            # list is always written: each call changes it.
            if (data.get("hook_event_name") == "PostToolUse" and record.get("state") == "running"
                    and data.get("tool_name") not in TODO_TOOLS and not stops):
                try:
                    last = datetime.datetime.fromisoformat(record.get("updated_at", ""))
                    age = (datetime.datetime.now(last.tzinfo) - last).total_seconds()
                    same = action_of(data) == (record.get("last_tool"), record.get("last_target"))
                    # The socket or the permission mode may be new (the app was updated, the mode was switched): write them.
                    mode = data.get("permission_mode")
                    same = (same and record.get("messaging_socket") == messaging_socket()
                            and (agent() != "claude" or not isinstance(mode, str) or record.get("permission_mode") == mode[:40]))
                    if same and age < 60:
                        return
                except Exception:
                    pass

            record.update({"version": 1, "session_id": session_id, "updated_at": stamp})
            record.setdefault("started_at", stamp)
            for key in ("cwd", "transcript_path"):
                if data.get(key):
                    record[key] = data[key]
            record["project"], record["project_path"] = project_of(record.get("cwd"), arg("--projects-dir"))
            # A resumed session (the Claude app restarted, `claude --resume`) runs in a new process: follow it,
            # or the panel would take the old, gone process for an ended session.
            pid, tty = claude_process()
            if "claude_pid" not in record or (pid and pid != record.get("claude_pid")):
                record["claude_pid"], record["tty"] = pid, tty
                record["term_program"] = os.environ.get("TERM_PROGRAM")
                record["entrypoint"] = os.environ.get("CLAUDE_CODE_ENTRYPOINT") if agent() == "claude" else agent()
            record["agent"] = agent()
            if agent() == "claude":
                # From this event's environment alone: a session resumed by an older Claude Code keeps no old path.
                socket = messaging_socket()
                if socket:
                    record["messaging_socket"] = socket
                else:
                    record.pop("messaging_socket", None)
                if isinstance(data.get("permission_mode"), str):
                    record["permission_mode"] = data["permission_mode"][:40]
                    if record["permission_mode"] != "plan":
                        record["work_mode"] = record["permission_mode"]
            apply(record, data)
            if stops:
                # No Stop event follows: the session waits for the next message, as after one.
                record["state"] = "done"
                for key in ("last_tool", "last_target", "last_tool_at"):
                    record.pop(key, None)
            title = new_title(record, data, directory, session_id)

            tmp = path + ".tmp"
            with open(tmp, "w") as f:
                json.dump(record, f, ensure_ascii=False, indent=1)
            os.replace(tmp, path)

        if stops:
            sys.__stdout__.write(json.dumps({"continue": False, "stopReason": "Stopped from AI Hub Bar"}))
            sys.__stdout__.flush()

        if title:
            sys.__stdout__.write(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "sessionTitle": title}}))
            sys.__stdout__.flush()

        if request_id:
            decision = decision_of(wait_for_decision(approvals, request_id, path), data)
            if decision is None:
                return
            sys.__stdout__.write(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}))
            sys.__stdout__.flush()


    if __name__ == "__main__":
        # Claude cancels a hook at its timeout: leave through `finally`, so the request files go too.
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        try:
            sys.stderr = open(os.devnull, "w")
            main()
        except Exception:
            pass
        sys.exit(0)
    """#
}
