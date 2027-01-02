//! Claude Code sessions as the hook writes them (`<data dir>/sessions/<id>.json`), with the Mac's rules
//! (`Session.swift`, `SessionRules`): which ones the panel shows, in what order, and what each is doing.

use crate::i18n::Strings;
use chrono::{DateTime, Duration, Utc};
use serde_json::Value;
use std::collections::BTreeSet;
use std::path::Path;

/// No events for this long and no live process: stale, hidden.
pub const STALE_AFTER_HOURS: i64 = 2;
/// Ended sessions stay a while, so a finished task can still be seen.
pub const KEEP_ENDED_MINUTES: i64 = 15;
/// Files older than this are deleted.
pub const DELETE_AFTER_DAYS: i64 = 7;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum State {
    Waiting,
    Running,
    Error,
    Done,
    Unknown,
    Ended,
}

impl State {
    fn parse(text: Option<&str>) -> State {
        match text {
            Some("waiting") => State::Waiting,
            Some("running") => State::Running,
            Some("error") => State::Error,
            Some("done") => State::Done,
            Some("ended") => State::Ended,
            _ => State::Unknown,
        }
    }

    /// The word for it, from the Mac catalog.
    pub fn title(self, s: &Strings) -> String {
        let key = match self {
            State::Running => "работает",
            State::Waiting => "ждёт ответа",
            State::Done => "готово",
            State::Ended => "завершена",
            State::Error => "ошибка",
            State::Unknown => return "—".into(),
        };
        s.t(key).to_owned()
    }
}

/// One step of the agent's own plan; `status` is `pending`, `in_progress` or `completed`.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct Todo {
    pub content: String,
    pub status: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Session {
    pub id: String,
    pub cwd: String,
    pub project: Option<String>,
    pub state: State,
    pub updated_at: DateTime<Utc>,
    pub message: Option<String>,
    pub last_tool: Option<String>,
    pub last_target: Option<String>,
    pub claude_pid: Option<u32>,
    /// Claude Code's permission mode at the hook's last event (`default`, `bypassPermissions`…).
    pub permission_mode: Option<String>,
    pub wt_session: Option<String>,
    /// (done, total) of the task list.
    pub progress: Option<(usize, usize)>,
    /// The task list itself, for the main window's «План сессии».
    pub todos: Vec<Todo>,
    /// The hook's `agent`: `claude` (also when missing), `codex`, `copilot`.
    pub agent: Option<String>,
    /// What the session was asked: its first prompt, else the latest one.
    pub task: Option<String>,
    /// Claude Code's journal of the session.
    pub transcript_path: Option<String>,
    /// When the hook first heard of the session.
    pub started_at: Option<DateTime<Utc>>,
    /// The last tool call and the last request (the hook's `last_tool_at`, `prompt_at`).
    pub last_tool_at: Option<DateTime<Utc>>,
    pub prompt_at: Option<DateTime<Utc>>,
    /// The person's own name for it (`session_marks`), shown in place of the task; not in the hook's file.
    pub title: Option<String>,
    /// Pinned by the person (`session_marks`). Not in the hook's file.
    pub pinned: bool,
}

fn text(value: &Value, key: &str) -> Option<String> {
    value.get(key).and_then(Value::as_str).filter(|s| !s.is_empty()).map(str::to_owned)
}

impl Session {
    pub fn parse(json: &str) -> Option<Session> {
        Session::from_value(&serde_json::from_str(json).ok()?)
    }

    /// A record already read: another computer's, from its helper's line (`remote::Snapshot`).
    pub fn from_value(value: &Value) -> Option<Session> {
        let value = value.as_object().map(|_| value)?;
        let id = text(value, "session_id")?;
        let updated_at = text(&value, "updated_at")
            .and_then(|u| DateTime::parse_from_rfc3339(&u).ok())
            .map(|d| d.with_timezone(&Utc))
            .unwrap_or(DateTime::<Utc>::MIN_UTC);
        let progress = value.get("todos").and_then(Value::as_array).filter(|t| !t.is_empty()).map(|todos| {
            (todos.iter().filter(|t| t.get("status").and_then(Value::as_str) == Some("completed")).count(), todos.len())
        });
        let todos = value
            .get("todos")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|todo| Some(Todo { content: text(todo, "content")?, status: text(todo, "status").unwrap_or_else(|| "pending".into()) }))
            .collect();
        Some(Session {
            id,
            cwd: text(&value, "cwd").unwrap_or_default(),
            project: text(&value, "project"),
            state: State::parse(value.get("state").and_then(Value::as_str)),
            updated_at,
            message: text(&value, "message"),
            last_tool: text(&value, "last_tool"),
            last_target: text(&value, "last_target"),
            claude_pid: value.get("claude_pid").and_then(Value::as_u64).map(|p| p as u32),
            permission_mode: text(&value, "permission_mode"),
            wt_session: text(&value, "wt_session"),
            progress,
            todos,
            agent: text(&value, "agent"),
            task: text(&value, "first_prompt").or_else(|| text(&value, "last_prompt")),
            transcript_path: text(&value, "transcript_path"),
            started_at: text(&value, "started_at").and_then(|at| DateTime::parse_from_rfc3339(&at).ok()).map(|at| at.with_timezone(&Utc)),
            last_tool_at: text(&value, "last_tool_at").and_then(|at| DateTime::parse_from_rfc3339(&at).ok()).map(|at| at.with_timezone(&Utc)),
            prompt_at: text(&value, "prompt_at").and_then(|at| DateTime::parse_from_rfc3339(&at).ok()).map(|at| at.with_timezone(&Utc)),
            title: None,
            pinned: false,
        })
    }

    /// The worktree's name when the session works in `<project>/.claude/worktrees/<name>`, as on the Mac.
    pub fn worktree_name(&self) -> Option<String> {
        worktree_name(&self.cwd)
    }

    /// «Claude», «Codex», «Copilot» — who works in the session.
    pub fn agent_name(&self) -> &'static str {
        match self.agent.as_deref() {
            Some("codex") => "Codex",
            Some("copilot") => "Copilot",
            Some("antigravity") => "Antigravity",
            _ => "Claude",
        }
    }

    /// The project's name, or the last folder of `cwd` for a session outside the projects folder.
    pub fn display_project(&self) -> String {
        self.project.clone().unwrap_or_else(|| {
            self.cwd.trim_end_matches(['/', '\\']).rsplit(['/', '\\']).next().unwrap_or(&self.cwd).to_owned()
        })
    }

    /// «правит LimitsView.swift», «запускает npm test»: the last tool call in words, as on the Mac.
    pub fn action_text(&self, s: &Strings) -> Option<String> {
        let tool = self.last_tool.as_deref()?;
        let verb = match tool {
            "Edit" | "MultiEdit" | "Write" | "NotebookEdit" => s.t("правит").to_owned(),
            "Read" => s.t("читает").to_owned(),
            "Bash" | "BashOutput" | "PowerShell" => s.t("запускает").to_owned(),
            "Grep" | "Glob" | "ToolSearch" => s.t("ищет").to_owned(),
            "WebFetch" | "WebSearch" => s.t("смотрит в сети").to_owned(),
            "Agent" | "Task" => s.t("работает с агентом").to_owned(),
            "TodoWrite" | "TaskCreate" | "TaskUpdate" => s.t("обновляет план").to_owned(),
            other if other.starts_with("mcp__") => {
                format!("{} {}", s.t("инструмент"), other.rsplit('_').next().unwrap_or(other))
            }
            other => other.to_owned(),
        };
        Some(match self.last_target.as_deref() {
            Some(target) => format!("{verb} {target}"),
            None => verb,
        })
    }
}

/// The state to show: a session whose process is gone counts as ended.
pub fn effective_state(session: &Session, alive: Option<bool>) -> State {
    if session.state != State::Ended && alive == Some(false) { State::Ended } else { session.state }
}

pub fn is_visible(session: &Session, alive: Option<bool>, now: DateTime<Utc>) -> bool {
    let age = now - session.updated_at;
    match effective_state(session, alive) {
        State::Ended => age < Duration::minutes(KEEP_ENDED_MINUTES),
        _ => alive == Some(true) || age < Duration::hours(STALE_AFTER_HOURS),
    }
}

/// The Mac's order since 2026-11-29 (Oleh: «последние сессии сверху»): requests waiting for an answer first — the oldest
/// first, a new one joins below — then everything else by its last turn, newest on top. A turn is the person's last
/// prompt (or the start): the agent's own steps don't move a row, so a button isn't swapped under the pointer.
pub fn sort(sessions: &mut [(Session, State)]) {
    sessions.sort_by(|a, b| {
        let (a_waits, b_waits) = (a.1 == State::Waiting, b.1 == State::Waiting);
        if a_waits != b_waits {
            return b_waits.cmp(&a_waits);
        }
        if a_waits && a.0.updated_at != b.0.updated_at {
            return a.0.updated_at.cmp(&b.0.updated_at);
        }
        last_turn(&b.0).cmp(&last_turn(&a.0)).then_with(|| a.0.id.cmp(&b.0.id))
    });
}

/// When the person last gave the session work: their last prompt, else its start, else its last update.
pub fn last_turn(session: &Session) -> DateTime<Utc> {
    session.prompt_at.or(session.started_at).unwrap_or(session.updated_at)
}

/// The sessions to show, read from the folder. `alive` tells whether a process still runs (None: unknown).
pub fn load(dir: &Path, now: DateTime<Utc>, alive: impl Fn(u32) -> Option<bool>) -> Vec<(Session, State)> {
    let mut shown = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let Some(session) = std::fs::read_to_string(&path).ok().and_then(|t| Session::parse(&t)) else { continue };
        let is_alive = session.claude_pid.and_then(&alive);
        if is_visible(&session, is_alive, now) {
            let state = effective_state(&session, is_alive);
            shown.push((session, state));
        }
    }
    sort(&mut shown);
    shown
}

/// Session files older than a week go, but for the pinned ones.
pub fn delete_old(dir: &Path, now: DateTime<Utc>, pinned: &BTreeSet<String>) {
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let Some(session) = std::fs::read_to_string(&path).ok().and_then(|t| Session::parse(&t)) else { continue };
        if now - session.updated_at > Duration::days(DELETE_AFTER_DAYS) && !pinned.contains(&session.id) {
            let _ = std::fs::remove_file(&path);
        }
    }
}

/// The ids of every session recorded, shown or not.
pub fn recorded(dir: &Path) -> std::collections::HashSet<String> {
    std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.path().extension().and_then(|e| e.to_str()) == Some("json"))
        .filter_map(|entry| Session::parse(&std::fs::read_to_string(entry.path()).ok()?))
        .map(|session| session.id)
        .collect()
}

/// How many finished sessions the panel offers to continue.
pub const RESUMABLE_COUNT: usize = 5;
/// How many of each agent the other devices get.
pub const CLOSED_COUNT: usize = 10;

/// Finished Claude Code and Codex sessions that have left the list and can still be continued — the
/// folder is there and nothing runs them. Newest first.
pub fn load_closed(dir: &Path, now: DateTime<Utc>, alive: impl Fn(u32) -> Option<bool>) -> Vec<Session> {
    let mut found: Vec<Session> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.path().extension().and_then(|e| e.to_str()) == Some("json"))
        .filter_map(|entry| std::fs::read_to_string(entry.path()).ok().and_then(|text| Session::parse(&text)))
        .filter(|session| {
            let is_alive = session.claude_pid.and_then(&alive);
            is_resumable(session, is_alive, now, Path::new(&session.cwd).is_dir())
        })
        .collect();
    found.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
    found
}

pub fn is_resumable(session: &Session, alive: Option<bool>, now: DateTime<Utc>, folder_exists: bool) -> bool {
    let known = matches!(session.agent.as_deref(), None | Some("claude" | "codex" | "antigravity"));
    folder_exists && alive != Some(true) && known && !session.cwd.is_empty() && !is_visible(session, alive, now)
}

/// `cb-fix` of `…/.claude/worktrees/cb-fix/src`, with either slash.
pub fn worktree_name(folder: &str) -> Option<String> {
    let folder = folder.replace('\\', "/");
    let rest = folder.split_once("/.claude/worktrees/")?.1;
    rest.split('/').next().filter(|name| !name.is_empty()).map(str::to_owned)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn session(state: &str, minutes_ago: i64, now: DateTime<Utc>) -> String {
        serde_json::json!({
            "session_id": format!("{state}-{minutes_ago}"), "cwd": r"C:\Users\me\Projects\Ambo", "state": state,
            "updated_at": (now - Duration::minutes(minutes_ago)).to_rfc3339(), "claude_pid": 42,
        })
        .to_string()
    }

    #[test]
    fn rules() {
        let now = Utc::now();
        let parse = |state, ago| Session::parse(&session(state, ago, now)).unwrap();
        assert!(is_visible(&parse("running", 30), None, now));
        assert!(!is_visible(&parse("running", 180), None, now), "stale after two hours");
        assert!(is_visible(&parse("running", 180), Some(true), now), "unless its process still runs");
        assert!(is_visible(&parse("ended", 10), None, now));
        assert!(!is_visible(&parse("ended", 20), None, now));
        assert_eq!(effective_state(&parse("running", 1), Some(false)), State::Ended, "process gone: ended");
        assert_eq!(parse("done", 1).display_project(), "Ambo", "Windows paths too");
    }

    #[test]
    fn loading_and_order() {
        let now = Utc::now();
        let dir = std::env::temp_dir().join(format!("claudepult-sessions-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (name, state, ago) in [("a", "done", 5), ("b", "waiting", 30), ("c", "running", 2), ("d", "running", 1), ("e", "done", 60 * 24 * 8)] {
            std::fs::write(dir.join(format!("{name}.json")), session(state, ago, now)).unwrap();
        }
        std::fs::write(dir.join(".lock"), "").unwrap();
        std::fs::write(dir.join("broken.json"), "{").unwrap();
        let shown = load(&dir, now, |_| None);
        let order: Vec<String> = shown.iter().map(|(s, _)| s.id.clone()).collect();
        assert_eq!(order, ["waiting-30", "running-1", "running-2", "done-5"]);
        // The person's last prompt orders the rest, whatever their state; the agent's own steps don't.
        let mut sessions: Vec<(Session, State)> = ["done-1", "running-2", "waiting-3", "waiting-9"]
            .iter()
            .map(|id| {
                let (state, ago) = id.split_once('-').unwrap();
                let mut session = Session::parse(&session(state, ago.parse().unwrap(), now)).unwrap();
                session.prompt_at = Some(now - Duration::minutes(if state == "done" { 40 } else { 10 }));
                (session, State::parse(Some(state)))
            })
            .collect();
        sort(&mut sessions);
        let order: Vec<&str> = sessions.iter().map(|(s, _)| s.id.as_str()).collect();
        assert_eq!(order, ["waiting-9", "waiting-3", "running-2", "done-1"]);
        assert!(dir.join("e.json").exists());
        delete_old(&dir, now, &BTreeSet::from(["done-11520".to_owned()]));
        assert!(dir.join("e.json").exists(), "older than a week, but pinned");
        delete_old(&dir, now, &BTreeSet::new());
        assert!(!dir.join("e.json").exists() && dir.join("a.json").exists(), "older than a week: deleted");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn words() {
        let s = Strings::default();
        let mut parsed = Session::parse(r#"{"session_id": "x", "last_tool": "Edit", "last_target": "main.rs",
            "todos": [{"content": "Read", "status": "completed"}, {"content": "Write", "status": "in_progress"}, {"content": "Test"}]}"#)
        .unwrap();
        let steps: Vec<_> = parsed.todos.iter().map(|todo| (todo.content.as_str(), todo.status.as_str())).collect();
        assert_eq!(steps, [("Read", "completed"), ("Write", "in_progress"), ("Test", "pending")]);
        assert_eq!(parsed.action_text(&s).as_deref(), Some("правит main.rs"));
        assert_eq!(parsed.progress, Some((1, 3)));
        parsed.last_tool = Some("mcp__github__create_pull_request".into());
        parsed.last_target = None;
        assert_eq!(parsed.action_text(&s).as_deref(), Some("инструмент request"));
        assert_eq!(State::Waiting.title(&s), "ждёт ответа");
        assert!(Session::parse(r#"{"state": "running"}"#).is_none(), "no id, no session");
    }

    #[test]
    fn finished_sessions_to_continue() {
        let now = Utc::now();
        let session = |state: &str, minutes: i64, agent: Option<&str>| {
            let mut session = Session::parse(&format!(r#"{{"session_id": "s", "cwd": "/p/shop", "state": "{state}", "updated_at": "{}"}}"#, (now - Duration::minutes(minutes)).to_rfc3339())).unwrap();
            session.agent = agent.map(str::to_owned);
            session
        };
        assert!(is_resumable(&session("ended", 20, None), None, now, true), "left the list a while ago");
        assert!(!is_resumable(&session("ended", 5, None), None, now, true), "still in the list");
        assert!(!is_resumable(&session("ended", 20, None), None, now, false), "its folder is gone");
        assert!(!is_resumable(&session("running", 60 * 30, None), Some(true), now, true), "something runs it");
        assert!(is_resumable(&session("ended", 20, Some("codex")), None, now, true));
        assert!(!is_resumable(&session("ended", 20, Some("copilot")), None, now, true), "other agents have their own way");
        assert!(is_resumable(&session("ended", 20, Some("claude")), Some(false), now, true));
    }

    #[test]
    fn worktree_names() {
        assert_eq!(worktree_name(r"C:\Users\Олег\Projects\shop\.claude\worktrees\cb-fix").as_deref(), Some("cb-fix"));
        assert_eq!(worktree_name("/home/o/Projects/shop/.claude/worktrees/cb-fix/src").as_deref(), Some("cb-fix"));
        assert_eq!(worktree_name(r"C:\Users\Олег\Projects\shop"), None);
        assert_eq!(worktree_name("/p/shop/.claude/worktrees/"), None);
    }
}
