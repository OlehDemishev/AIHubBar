//! Whether one of this computer's sessions is open anywhere (docs/specs/SPEC-session-window.md, stage 2 and «Security»;
//! the Mac's `OpenSessions`). Claude Code does not stop a second process from opening an open session, and two processes
//! then write one file: AI Hub Bar has to ask before it goes on with one. Two things are asked, since neither is enough
//! alone: Claude Code's registry of its live processes (`<config>/sessions/<pid>.json`, one file each) and the hook's
//! record of the session — when one of two processes ends, its `SessionEnd` writes `ended` over a session still open in
//! the other. For Codex: the lock it keeps on a thread while it holds it.

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use chrono::{DateTime, Utc};
use serde::Deserialize;

use crate::process;
use crate::sessions::{Session, State, STALE_AFTER_HOURS};

/// What a registry file says of its process; the rest of it is not read.
#[derive(Deserialize)]
struct Holder {
    pid: Option<u32>,
    #[serde(rename = "sessionId")]
    session_id: Option<String>,
}

/// Whether the process that was alive at `seen` still runs. Windows gives a gone process's id to another soon, so one
/// that started after `seen` is someone else.
pub fn is_alive(pid: u32, seen: SystemTime) -> bool {
    process::is_alive(pid) == Some(true) && process::started_at(pid).is_none_or(|at| at <= seen + Duration::from_secs(5))
}

/// The live processes whose registry file names session `id`. A file that can't be read or isn't what is expected is
/// skipped; the `*.key` files beside them are never opened.
pub fn holders(id: &str, directories: &[PathBuf], alive: &dyn Fn(u32, SystemTime) -> bool) -> Vec<u32> {
    let mut found = Vec::new();
    for entry in directories.iter().filter_map(|dir| std::fs::read_dir(dir).ok()).flatten().flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let Some(holder) = std::fs::read(&path).ok().and_then(|bytes| serde_json::from_slice::<Holder>(&bytes).ok()) else { continue };
        let (Some(pid), Some(session)) = (holder.pid.filter(|pid| *pid > 0), holder.session_id) else { continue };
        let written = entry.metadata().and_then(|m| m.modified()).unwrap_or_else(|_| SystemTime::now());
        if session == id && !found.contains(&pid) && alive(pid, written) {
            found.push(pid);
        }
    }
    found
}

/// The config folder of another account the session belongs to (`<config>/projects/<slug>/<file>.jsonl`, as under
/// another `CLAUDE_CONFIG_DIR`); None for this app's own. `claude --resume` finds the session only with it.
pub fn other_config(session: &Session, own: &Path) -> Option<PathBuf> {
    if !matches!(session.agent.as_deref(), None | Some("claude")) {
        return None;
    }
    let transcript = Path::new(session.transcript_path.as_deref()?);
    if !transcript.is_absolute() || transcript.extension().and_then(|e| e.to_str()) != Some("jsonl") {
        return None;
    }
    let projects = transcript.parent()?.parent()?;
    if projects.file_name().and_then(|n| n.to_str()) != Some("projects") {
        return None;
    }
    let config = projects.parent()?;
    (!same_path(config, own)).then(|| config.to_owned())
}

/// Windows' paths differ in case and slashes and are the same folder.
fn same_path(a: &Path, b: &Path) -> bool {
    let plain = |path: &Path| {
        let text = path.to_string_lossy().replace('\\', "/");
        let text = text.trim_end_matches('/');
        if cfg!(windows) { text.to_lowercase() } else { text.to_owned() }
    };
    plain(a) == plain(b)
}

/// Where the processes of this session register: this app's config folder, and the one its transcript is in.
pub fn registries(session: Option<&Session>, own: &Path) -> Vec<PathBuf> {
    std::iter::once(own.to_owned()).chain(session.and_then(|s| other_config(s, own))).map(|config| config.join("sessions")).collect()
}

/// The hook's record of session `id` as it is on disk now.
pub fn record(id: &str, records: &Path) -> Option<Session> {
    if !crate::approvals::is_valid_id(id) {
        return None;
    }
    Session::parse(&std::fs::read_to_string(records.join(format!("{id}.json"))).ok()?)
}

/// Whether session `id` is open somewhere; None when nothing is known of it (no record) — never taken for closed.
pub fn is_open(id: &str, records: &Path, own: &Path, codex: &Path, now: DateTime<Utc>, alive: &dyn Fn(u32, SystemTime) -> bool) -> Option<bool> {
    let session = record(id, records)?;
    match session.agent.as_deref() {
        None | Some("claude") if !holders(id, &registries(Some(&session), own), alive).is_empty() => return Some(true),
        // Codex's own lock says more than the hook: a background service may hold the thread after its window closed.
        Some("codex") if codex_holds(id, codex) => return Some(true),
        _ => {}
    }
    if session.state == State::Ended {
        return Some(false);
    }
    match session.claude_pid {
        Some(pid) => Some(alive(pid, session.updated_at.into())),
        None => Some(now - session.updated_at < chrono::Duration::hours(STALE_AFTER_HOURS)),
    }
}

/// Whether the session this app runs as process `ours` is open in another one too: then it is let go here, so two never
/// write its file for long. Besides the registry, the hook's record is asked: a second process that opened the session
/// wrote itself there. `descends(a, b)` — `a` is `b` or was started by it.
pub fn is_taken(id: &str, ours: u32, records: &Path, own: &Path, alive: &dyn Fn(u32, SystemTime) -> bool, descends: &dyn Fn(u32, u32) -> bool) -> bool {
    let session = record(id, records);
    let mut pids = holders(id, &registries(session.as_ref(), own), alive);
    if let Some((pid, seen)) = session.and_then(|s| Some((s.claude_pid?, s.updated_at))) {
        if !pids.contains(&pid) && alive(pid, seen.into()) {
            pids.push(pid);
        }
    }
    // One this app itself was started from isn't another holder.
    pids.into_iter().any(|pid| !descends(pid, ours) && !descends(ours, pid))
}

/// Whether some process keeps the lock Codex takes on a thread it holds (`thread-writer-locks/<thread>.lock`). A file a
/// killed process left behind is no lock.
fn codex_holds(thread: &str, codex: &Path) -> bool {
    let file = codex.join("thread-writer-locks").join(format!("{thread}.lock"));
    file.is_file() && is_locked(&file)
}

/// Asked by opening it alone: refused while any process has it open. The handle goes at once.
#[cfg(windows)]
fn is_locked(file: &Path) -> bool {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Foundation::{ERROR_LOCK_VIOLATION, ERROR_SHARING_VIOLATION};
    match std::fs::OpenOptions::new().read(true).share_mode(0).open(file) {
        Ok(_) => false,
        Err(error) => error.raw_os_error().is_some_and(|code| code == ERROR_SHARING_VIOLATION as i32 || code == ERROR_LOCK_VIOLATION as i32),
    }
}

#[cfg(unix)]
fn is_locked(file: &Path) -> bool {
    use std::os::fd::AsRawFd;
    let Ok(handle) = std::fs::File::open(file) else { return false };
    // Shared and not waiting: refused only while someone has it for themselves; let go with the handle.
    unsafe { libc::flock(handle.as_raw_fd(), libc::LOCK_SH | libc::LOCK_NB) != 0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("open-sessions-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn session(dir: &Path, id: &str, extra: serde_json::Value) {
        let mut value = serde_json::json!({"session_id": id, "cwd": "C:\\p", "updated_at": Utc::now().to_rfc3339()});
        for (key, field) in extra.as_object().unwrap() {
            value[key] = field.clone();
        }
        std::fs::write(dir.join(format!("{id}.json")), value.to_string()).unwrap();
    }

    #[test]
    fn a_session_is_closed_only_when_both_say_so() {
        let dir = folder("both");
        let (records, own) = (dir.join("records"), dir.join("config"));
        std::fs::create_dir_all(&records).unwrap();
        std::fs::create_dir_all(own.join("sessions")).unwrap();
        let open = |id: &str, live: &'static [u32]| is_open(id, &records, &own, &dir.join("codex"), Utc::now(), &|pid, _| live.contains(&pid));
        assert_eq!(open("gone", &[]), None, "nothing known is not closed");
        session(&records, "a", serde_json::json!({"state": "ended", "claude_pid": 7}));
        assert_eq!(open("a", &[7]), Some(false), "the process went on with another session");
        // Another process has it open, whatever the first one's end wrote.
        std::fs::write(own.join("sessions").join("9.json"), r#"{"pid":9,"sessionId":"a","cwd":"C:\\p"}"#).unwrap();
        std::fs::write(own.join("sessions").join("9.abc.key"), "secret").unwrap();
        std::fs::write(own.join("sessions").join("broken.json"), "{").unwrap();
        assert_eq!(open("a", &[9]), Some(true));
        assert_eq!(open("a", &[]), Some(false), "a file left behind by a gone process");
        session(&records, "b", serde_json::json!({"state": "running", "claude_pid": 7}));
        assert_eq!((open("b", &[7]), open("b", &[])), (Some(true), Some(false)));
        session(&records, "c", serde_json::json!({"state": "done"}));
        assert_eq!(open("c", &[]), Some(true), "no process known and lately active: taken for open");
        assert_eq!(open("../a", &[]), None);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_session_opened_by_someone_else_is_told_from_our_own() {
        let dir = folder("taken");
        let (records, own) = (dir.join("records"), dir.join("config"));
        std::fs::create_dir_all(&records).unwrap();
        std::fs::create_dir_all(own.join("sessions")).unwrap();
        // 5 runs here as 6 (npm's wrapper started it); 1 started this app.
        let descends = |pid: u32, of: u32| pid == of || (pid == 6 && of == 5) || (pid == 5 && of == 1);
        let taken = |live: &'static [u32]| is_taken("a", 5, &records, &own, &|pid, _| live.contains(&pid), &descends);
        assert!(!taken(&[5]));
        session(&records, "a", serde_json::json!({"state": "running", "claude_pid": 6}));
        std::fs::write(own.join("sessions").join("6.json"), r#"{"pid":6,"sessionId":"a"}"#).unwrap();
        assert!(!taken(&[5, 6]));
        std::fs::write(own.join("sessions").join("9.json"), r#"{"pid":9,"sessionId":"a"}"#).unwrap();
        assert!(taken(&[5, 6, 9]) && !taken(&[5, 6]));
        std::fs::remove_file(own.join("sessions").join("9.json")).unwrap();
        session(&records, "a", serde_json::json!({"state": "running", "claude_pid": 9}));
        assert!(taken(&[5, 6, 9]), "the hook saw it even without the registry");
        session(&records, "a", serde_json::json!({"state": "running", "claude_pid": 1}));
        assert!(!taken(&[1, 5, 6]));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn another_accounts_session_is_looked_for_in_its_folder() {
        let dir = folder("accounts");
        let own = dir.join("config");
        let transcript = |config: &str| dir.join(config).join("projects").join("p").join("s.jsonl").to_string_lossy().into_owned();
        let made = |agent: &str, path: String| Session::parse(&serde_json::json!({"session_id": "s", "agent": agent, "transcript_path": path}).to_string()).unwrap();
        assert_eq!(other_config(&made("claude", transcript("config")), &own), None);
        assert_eq!(other_config(&made("claude", transcript("work")), &own), Some(dir.join("work")));
        assert_eq!(other_config(&made("codex", transcript("work")), &own), None);
        assert_eq!(registries(Some(&made("claude", transcript("work"))), &own), [own.join("sessions"), dir.join("work").join("sessions")]);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_pid_taken_by_another_process_is_not_the_session() {
        assert!(is_alive(std::process::id(), SystemTime::now()));
        if cfg!(any(windows, target_os = "linux")) {
            assert!(!is_alive(std::process::id(), SystemTime::now() - Duration::from_secs(86_400 * 30)));
        }
    }

    #[test]
    fn a_codex_lock_counts_only_while_it_is_held() {
        let dir = folder("codex");
        let locks = dir.join("thread-writer-locks");
        std::fs::create_dir_all(&locks).unwrap();
        let file = locks.join("t1.lock");
        std::fs::write(&file, "").unwrap();
        assert!(!codex_holds("t1", &dir), "left behind");
        assert!(!codex_holds("t2", &dir));
        let held = std::fs::OpenOptions::new().read(true).write(true).open(&file).unwrap();
        #[cfg(unix)]
        unsafe {
            use std::os::fd::AsRawFd;
            libc::flock(held.as_raw_fd(), libc::LOCK_EX);
        }
        assert!(codex_holds("t1", &dir));
        drop(held);
        assert!(!codex_holds("t1", &dir));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
