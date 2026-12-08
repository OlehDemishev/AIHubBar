//! A task an agent starts on another computer through MCP (`run_task`) is shown to the person first (the Mac's
//! `AgentTaskGate`, Oleh's choice of 2026-12-02): the agent may have read its order in a web page or a repository, not
//! heard it from the person.
//!
//! `claudepult --mcp` runs without the app, started by the agent's client. It writes `<id>.request.json` into
//! `agent-tasks/` and waits for `<id>.decision` beside it, the way the hook's approvals go (`approvals.rs`); the app
//! keeps `alive` fresh, shows each request and writes the answer. The same files, names and words as on the Mac.

use serde::{Deserialize, Serialize};
use std::io;
use std::path::Path;
use std::time::{Duration, Instant};

/// How a task from an agent is checked with the person; Settings → «Задачи от агентов (MCP)».
/// The same values as the Mac's `agentTaskCheck`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Check {
    /// The task waits 15 seconds under a notification with «Отменить задачу», then starts.
    CancelWindow,
    /// The task starts only on «Запустить».
    Ask,
    /// As before: only the agent's own question stands between.
    None,
}

impl Check {
    pub const ALL: [Check; 3] = [Check::CancelWindow, Check::Ask, Check::None];

    pub fn id(self) -> &'static str {
        match self {
            Check::CancelWindow => "cancelWindow",
            Check::Ask => "ask",
            Check::None => "none",
        }
    }

    /// An unknown or missing value is the default, the cancel window.
    pub fn parse(id: &str) -> Check {
        Check::ALL.into_iter().find(|check| check.id() == id).unwrap_or(Check::CancelWindow)
    }

    pub fn title(self, s: &crate::i18n::Strings) -> String {
        match self {
            Check::CancelWindow => s.t("Старт через 15 секунд, можно отменить").to_owned(),
            Check::Ask => s.t("Спрашивать перед запуском").to_owned(),
            Check::None => s.t("Без подтверждения").to_owned(),
        }
    }
}

/// The cancel window: the task starts by itself unless «Отменить задачу» comes within it.
pub const CANCEL_SECONDS: u64 = 15;
/// «Спрашивать»: no answer in this time is a refusal.
pub const ASK_SECONDS: u64 = 120;
/// The task's text shown to the person, in characters (« […]» when cut).
pub const SHOWN_TASK: usize = 300;
/// The app touches `alive` every second; older than this, nobody is there to show a request.
pub const ALIVE_SECONDS: f64 = 5.0;

/// One task an agent wants started, as the MCP server writes it for the app to show (the Mac's `AgentTaskRequest`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Request {
    pub id: String,
    pub computer: String,
    pub project: String,
    /// One line, cut to `SHOWN_TASK` characters; invisible characters dropped on reading, whoever wrote the file.
    #[serde(deserialize_with = "shown_task")]
    pub task: String,
    /// Seconds since 1970.
    pub created: f64,
    /// The MCP server that waits: once it is gone, nobody would read an answer.
    pub pid: u32,
    /// «Запустить» is needed; false — it starts by itself unless «Отменить задачу» comes.
    pub asks: bool,
}

fn shown_task<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    String::deserialize(deserializer).map(|text| crate::approvals::shown(&text, SHOWN_TASK))
}

impl Request {
    /// «Агент просит запустить задачу на «Air»» / «Агент запускает задачу на «Air» через 15 с».
    pub fn title(&self, s: &crate::i18n::Strings) -> String {
        if self.asks {
            s.format("Агент просит запустить задачу на «%@»", &[&self.computer])
        } else {
            s.format("Агент запускает задачу на «%@» через %lld с", &[&self.computer, &CANCEL_SECONDS.to_string()])
        }
    }

    /// «Project: the task».
    pub fn body(&self) -> String {
        format!("{}: {}", self.project, self.task)
    }

    /// Seconds until the MCP server stops waiting: the task starts (the cancel window) or is refused (asked).
    pub fn seconds_left(&self, now_secs: f64) -> u64 {
        let wait = if self.asks { ASK_SECONDS } else { CANCEL_SECONDS } as f64;
        (self.created + wait - now_secs).ceil().max(0.0) as u64
    }
}

/// Shows a hidden window where it stands, above the others, without taking the focus from the program in front: a key
/// pressed for that program answers nothing here.
#[cfg(windows)]
pub fn show_without_focus(window: *mut std::ffi::c_void) -> bool {
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetWindowLongPtrW, SetWindowLongPtrW, ShowWindow, GWL_EXSTYLE, SW_SHOWNOACTIVATE, WS_EX_NOACTIVATE};
    if window.is_null() {
        return false;
    }
    // Never activated, also not by a click or by WebView2 taking the keyboard: the buttons still take clicks.
    unsafe {
        let style = GetWindowLongPtrW(window, GWL_EXSTYLE);
        SetWindowLongPtrW(window, GWL_EXSTYLE, style | WS_EX_NOACTIVATE as isize);
        ShowWindow(window, SW_SHOWNOACTIVATE);
    }
    true
}

/// What the MCP server does with the task.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Go,
    Cancelled,
    /// In words an agent can act on.
    Refused(String),
}

fn now_secs() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

fn create_dir(dir: &Path) -> io::Result<()> {
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700));
    }
    Ok(())
}

/// Written beside and renamed: the other side never reads half a file.
fn write_atomically(dir: &Path, name: &str, text: &str) -> io::Result<()> {
    create_dir(dir)?;
    let tmp = dir.join(format!("{name}.tmp"));
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, dir.join(name))
}

/// The app's side: it is there and shows requests (touched every second).
pub fn touch_alive(dir: &Path) {
    touch_alive_at(dir, now_secs());
}

pub fn touch_alive_at(dir: &Path, secs: f64) {
    let _ = write_atomically(dir, "alive", &secs.to_string());
}

/// On quit: a waiting task is not shown to anyone any more.
pub fn stop_alive(dir: &Path) {
    let _ = std::fs::remove_file(dir.join("alive"));
}

pub fn is_app_alive(dir: &Path, now_secs: f64) -> bool {
    std::fs::read_to_string(dir.join("alive")).ok().and_then(|text| text.trim().parse::<f64>().ok()).is_some_and(|at| (now_secs - at).abs() < ALIVE_SECONDS)
}

/// The waiting requests, oldest first: young enough, valid, with their MCP server still running.
pub fn requests(dir: &Path, now_secs: f64, alive: impl Fn(u32) -> Option<bool>) -> Vec<Request> {
    let Ok(entries) = std::fs::read_dir(dir) else { return Vec::new() };
    let mut found: Vec<Request> = entries
        .filter_map(Result::ok)
        .filter(|e| e.file_name().to_string_lossy().ends_with(".request.json"))
        .filter(|e| e.metadata().is_ok_and(|m| m.len() <= 64 * 1024))
        .filter_map(|e| serde_json::from_str::<Request>(&std::fs::read_to_string(e.path()).ok()?).ok())
        .filter(|r| crate::approvals::is_valid_id(&r.id))
        .filter(|r| now_secs - r.created < (ASK_SECONDS + 10) as f64)
        .filter(|r| alive(r.pid) != Some(false))
        .collect();
    found.sort_by(|a, b| a.created.total_cmp(&b.created));
    found
}

/// The person's answer: true — «Запустить» / «Пусть идёт», false — «Отклонить» / «Отменить задачу».
pub fn decide(dir: &Path, id: &str, allow: bool) -> io::Result<()> {
    if !crate::approvals::is_valid_id(id) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "not a request id"));
    }
    write_atomically(dir, &format!("{id}.decision"), if allow { "allow" } else { "deny" })
}

pub fn decision(dir: &Path, id: &str) -> Option<bool> {
    match std::fs::read_to_string(dir.join(format!("{id}.decision"))).ok()?.trim() {
        "allow" => Some(true),
        "deny" => Some(false),
        _ => None,
    }
}

fn remove(dir: &Path, id: &str) {
    for name in [format!("{id}.request.json"), format!("{id}.decision")] {
        let _ = std::fs::remove_file(dir.join(name));
    }
}

/// How long the MCP server waits; the tests shorten them.
#[derive(Debug, Clone, Copy)]
pub struct Waits {
    pub cancel: Duration,
    pub ask: Duration,
    pub poll: Duration,
}

impl Default for Waits {
    fn default() -> Self {
        Waits { cancel: Duration::from_secs(CANCEL_SECONDS), ask: Duration::from_secs(ASK_SECONDS), poll: Duration::from_millis(200) }
    }
}

/// With the check the person chose in Settings (the same file the app writes).
pub fn pass_saved(computer: &str, project: &str, task: &str) -> Outcome {
    pass(computer, project, task, saved_check(), &crate::paths::agent_tasks_dir(), Waits::default())
}

/// The check chosen in Settings.
pub fn saved_check() -> Check {
    Check::parse(&crate::settings::Settings::load(&crate::paths::settings_file()).agent_task_check)
}

/// The MCP server's side: shows the task to the person through the app and waits as the chosen check says. With the
/// app closed nobody can be shown anything: «Спрашивать» refuses, the cancel window has nobody to cancel.
pub fn pass(computer: &str, project: &str, task: &str, check: Check, dir: &Path, waits: Waits) -> Outcome {
    if check == Check::None {
        return Outcome::Go;
    }
    let asks = check == Check::Ask;
    if !is_app_alive(dir, now_secs()) {
        return if asks {
            Outcome::Refused("AI Hub Bar isn't open on this computer, and the person confirms an agent's tasks there. Ask them to open it and try again.".into())
        } else {
            Outcome::Go
        };
    }
    let request = Request {
        id: crate::runs::new_id(),
        computer: computer.to_owned(),
        project: project.to_owned(),
        task: crate::approvals::shown(task, SHOWN_TASK),
        created: now_secs(),
        pid: std::process::id(),
        asks,
    };
    let written = serde_json::to_string(&request).map_err(io::Error::other).and_then(|text| write_atomically(dir, &format!("{}.request.json", request.id), &text));
    if let Err(error) = written {
        return if asks { Outcome::Refused(format!("AI Hub Bar could not show the task to the person: {error}")) } else { Outcome::Go };
    }
    let deadline = Instant::now() + if asks { waits.ask } else { waits.cancel };
    let outcome = loop {
        if let Some(allow) = decision(dir, &request.id) {
            break if allow { Outcome::Go } else { Outcome::Cancelled };
        }
        if Instant::now() >= deadline {
            break if asks {
                Outcome::Refused(format!("The person didn't confirm the task in AI Hub Bar within {} minutes. Tell them and don't start it another way.", waits.ask.as_secs() / 60))
            } else {
                Outcome::Go
            };
        }
        std::thread::sleep(waits.poll);
    };
    remove(dir, &request.id);
    outcome
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("agent-tasks-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn quick() -> Waits {
        Waits { cancel: Duration::from_millis(600), ask: Duration::from_millis(600), poll: Duration::from_millis(20) }
    }

    fn pass_in(check: Check, dir: &Path, task: &str) -> Outcome {
        pass("Air", "ClaudePult", task, check, dir, quick())
    }

    /// Answers the first request that appears, as the app does on a button.
    fn answer(allow: bool, dir: &Path) -> std::thread::JoinHandle<Option<Request>> {
        let dir = dir.to_owned();
        std::thread::spawn(move || {
            for _ in 0..200 {
                if let Some(request) = requests(&dir, now_secs(), |_| Some(true)).into_iter().next() {
                    decide(&dir, &request.id, allow).unwrap();
                    return Some(request);
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            None
        })
    }

    #[test]
    fn without_a_check_or_with_the_app_closed() {
        let dir = folder("closed");
        touch_alive(&dir);
        assert_eq!(pass_in(Check::None, &dir, "Run the tests"), Outcome::Go);
        // The app closed: an old `alive`, or none at all.
        touch_alive_at(&dir, now_secs() - 60.0);
        assert!(!is_app_alive(&dir, now_secs()));
        assert_eq!(pass_in(Check::CancelWindow, &dir, "Run the tests"), Outcome::Go, "nobody to cancel it");
        assert!(matches!(pass_in(Check::Ask, &dir, "Run the tests"), Outcome::Refused(reason) if reason.contains("isn't open")), "«Спрашивать» with nobody to ask refuses");
        stop_alive(&dir);
        assert!(matches!(pass_in(Check::Ask, &dir, "Run the tests"), Outcome::Refused(_)));
        assert!(requests(&dir, now_secs(), |_| Some(true)).is_empty(), "nothing written for nobody");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn the_cancel_window_starts_by_itself_unless_cancelled() {
        let dir = folder("window");
        touch_alive(&dir);
        assert_eq!(pass_in(Check::CancelWindow, &dir, "Run the tests"), Outcome::Go, "nobody answered: it starts");

        let cancel = answer(false, &dir);
        let long = format!("line one\nline two \u{202E}{}", "x".repeat(400));
        assert_eq!(pass_in(Check::CancelWindow, &dir, &long), Outcome::Cancelled);
        let request = cancel.join().unwrap().expect("the request was written");
        assert_eq!((request.computer.as_str(), request.project.as_str(), request.asks), ("Air", "ClaudePult", false));
        assert!(request.task.starts_with("line one line two x") && request.task.ends_with(" […]"), "one line, nothing invisible, the cut marked");
        assert_eq!(request.body(), format!("ClaudePult: {}", request.task));
        assert!(requests(&dir, now_secs(), |_| Some(true)).is_empty(), "nothing left behind");
        assert_eq!(decision(&dir, &request.id), None);

        // «Пусть идёт» starts it before the 15 seconds are up.
        let go = answer(true, &dir);
        assert_eq!(pass_in(Check::CancelWindow, &dir, "Run the tests"), Outcome::Go);
        assert!(go.join().unwrap().is_some());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn asked_tasks_start_only_on_yes() {
        let dir = folder("ask");
        touch_alive(&dir);
        assert!(matches!(pass_in(Check::Ask, &dir, "Run the tests"), Outcome::Refused(reason) if reason.contains("didn't confirm")), "no answer is a refusal");
        let yes = answer(true, &dir);
        assert_eq!(pass_in(Check::Ask, &dir, "Run the tests"), Outcome::Go);
        assert!(yes.join().unwrap().is_some_and(|r| r.asks));
        let no = answer(false, &dir);
        assert_eq!(pass_in(Check::Ask, &dir, "Run the tests"), Outcome::Cancelled);
        assert!(no.join().unwrap().is_some());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn the_files_are_read_with_care() {
        let dir = folder("files");
        let now = 10_000.0;
        let write = |id: &str, created: f64, pid: u32| {
            let request = serde_json::json!({"id": id, "computer": "Air", "project": "Shop", "task": "fix\u{200B} it", "created": created, "pid": pid, "asks": true});
            std::fs::write(dir.join(format!("{id}.request.json")), request.to_string()).unwrap();
        };
        write("b2", now - 5.0, 1);
        write("a1", now - 20.0, 1);
        write("old", now - 400.0, 1);
        write("gone", now - 5.0, 2);
        write("..", now - 5.0, 1);
        std::fs::write(dir.join("broken.request.json"), "{").unwrap();
        let open = requests(&dir, now, |pid| Some(pid == 1));
        assert_eq!(open.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), ["a1", "b2"], "too old, a gone server, a bad id and a broken file are skipped; oldest first");
        assert_eq!(open[0].task, "fix it", "an invisible character is dropped whoever wrote the file");
        assert_eq!(open[0].seconds_left(now), 100);
        assert!(decide(&dir, "../escape", true).is_err());
        decide(&dir, "a1", true).unwrap();
        assert_eq!(decision(&dir, "a1"), Some(true));
        assert!(!dir.join("a1.decision.tmp").exists());
        assert_eq!((Check::parse("ask"), Check::parse("none"), Check::parse(""), Check::parse("whatever")), (Check::Ask, Check::None, Check::CancelWindow, Check::CancelWindow));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
