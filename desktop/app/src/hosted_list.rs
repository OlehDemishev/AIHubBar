//! The sessions AI Hub Bar runs itself, kept so a quit or a crash of the app doesn't lose them (the Mac's
//! `HostedSessions` list, `hosted/sessions.json`): resumed at the next launch, each in place under its own id. Also how
//! often a crashed process was resumed, so one that keeps dying is let go.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use claudepult_core::paths;
use serde::{Deserialize, Serialize};

/// A crashed process is resumed in place, at most this many times in `RESTART_WINDOW`.
const RESTART_LIMIT: usize = 3;
const RESTART_WINDOW: Duration = Duration::from_secs(600);
/// How long after a crash it is resumed.
pub const RESTART_DELAY: Duration = Duration::from_secs(2);

/// What the list keeps of a session; the Mac's `Kept`, field for field.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub struct Kept {
    pub id: String,
    pub folder: String,
    pub project: String,
    /// `codex`; none — Claude Code.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

impl Kept {
    pub fn is_codex(&self) -> bool {
        self.agent.as_deref() == Some("codex")
    }
}

struct Inner {
    file: PathBuf,
    sessions: Mutex<BTreeMap<String, Kept>>,
    restarts: Mutex<HashMap<String, Vec<Instant>>>,
    /// The app is quitting: the list stays as `quit` left it.
    quitting: AtomicBool,
}

#[derive(Clone)]
pub struct HostedList(Arc<Inner>);

impl Default for HostedList {
    fn default() -> Self {
        Self::at(paths::data_dir().join("hosted").join("sessions.json"))
    }
}

impl HostedList {
    pub fn at(file: PathBuf) -> Self {
        Self(Arc::new(Inner { file, sessions: Mutex::default(), restarts: Mutex::default(), quitting: AtomicBool::new(false) }))
    }

    /// A session started or resumed here.
    pub fn add(&self, id: &str, folder: &Path, project: &str, codex: bool) {
        let kept = Kept { id: id.to_owned(), folder: folder.to_string_lossy().into_owned(), project: project.to_owned(), agent: codex.then(|| "codex".to_owned()) };
        self.0.sessions.lock().unwrap().insert(id.to_owned(), kept);
        self.save();
    }

    /// A session ended for good: on purpose, by itself without a crash, or after its resumes ran out.
    pub fn remove(&self, id: &str) {
        self.0.sessions.lock().unwrap().remove(id);
        self.save();
    }

    /// At launch: the sessions the app left running whose folders are still there. They stay in the list while they
    /// are resumed; one that can't be is `remove`d.
    pub fn take_kept(&self) -> Vec<Kept> {
        let kept: Vec<Kept> = std::fs::read(&self.0.file)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        let kept: Vec<Kept> = kept.into_iter().filter(|k| Path::new(&k.folder).is_dir()).collect();
        *self.0.sessions.lock().unwrap() = kept.iter().map(|k| (k.id.clone(), k.clone())).collect();
        self.save();
        kept
    }

    /// The app quits: `keep` leaves its sessions in the list for the next launch, otherwise the list is emptied. Later
    /// changes (the processes ending) don't touch it.
    pub fn quit(&self, keep: bool) {
        if self.0.quitting.load(Ordering::SeqCst) {
            return;
        }
        if !keep {
            self.0.sessions.lock().unwrap().clear();
            self.save();
        }
        self.0.quitting.store(true, Ordering::SeqCst);
    }

    pub fn quitting(&self) -> bool {
        self.0.quitting.load(Ordering::SeqCst)
    }

    /// Whether a crashed session may be resumed once more; counts the resume.
    pub fn restart_allowed(&self, id: &str) -> bool {
        let now = Instant::now();
        let mut restarts = self.0.restarts.lock().unwrap();
        let recent: Vec<Instant> = restarts.get(id).into_iter().flatten().copied().filter(|at| now.duration_since(*at) < RESTART_WINDOW).collect();
        if recent.len() >= RESTART_LIMIT {
            return false;
        }
        restarts.insert(id.to_owned(), recent.into_iter().chain([now]).collect());
        true
    }

    fn save(&self) {
        if self.quitting() {
            return;
        }
        let sessions = self.0.sessions.lock().unwrap();
        let kept: Vec<&Kept> = sessions.values().collect();
        let written = (|| -> std::io::Result<()> {
            if let Some(dir) = self.0.file.parent() {
                std::fs::create_dir_all(dir)?;
            }
            let temporary = self.0.file.with_extension("json.tmp");
            std::fs::write(&temporary, serde_json::to_vec(&kept)?)?;
            std::fs::rename(&temporary, &self.0.file)
        })();
        if let Err(error) = written {
            eprintln!("Hosted sessions list not written: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(name: &str) -> (HostedList, PathBuf) {
        let dir = std::env::temp_dir().join(format!("hosted-list-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        (HostedList::at(dir.join("sessions.json")), dir)
    }

    #[test]
    fn the_list_is_the_macs_and_survives_the_app() {
        let (hosted, dir) = list("survives");
        let folder = std::env::temp_dir();
        hosted.add("a", &folder, "Alpha", false);
        hosted.add("t", &folder, "Tango", true);
        let text = std::fs::read_to_string(dir.join("sessions.json")).unwrap();
        assert!(text.contains(r#""agent":"codex""#), "{text}");
        assert_eq!(text.matches("agent").count(), 1, "Claude's has no agent, as the Mac writes it: {text}");
        hosted.quit(true);
        hosted.remove("a");
        let again = HostedList::at(dir.join("sessions.json"));
        let kept = again.take_kept();
        assert_eq!(kept.iter().map(|k| (k.id.as_str(), k.is_codex())).collect::<Vec<_>>(), [("a", false), ("t", true)]);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_quit_that_ends_them_empties_it_and_a_gone_folder_is_dropped() {
        let (hosted, dir) = list("ends");
        hosted.add("a", &std::env::temp_dir(), "Alpha", false);
        hosted.add("gone", &dir.join("no-such-folder"), "Gone", false);
        let kept = HostedList::at(dir.join("sessions.json")).take_kept();
        assert_eq!(kept.iter().map(|k| k.id.as_str()).collect::<Vec<_>>(), ["a"]);
        hosted.quit(false);
        assert!(HostedList::at(dir.join("sessions.json")).take_kept().is_empty());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_session_that_keeps_crashing_is_let_go() {
        let (hosted, dir) = list("crashing");
        assert!((0..RESTART_LIMIT).all(|_| hosted.restart_allowed("a")));
        assert!(!hosted.restart_allowed("a"));
        assert!(hosted.restart_allowed("b"));
        let _ = std::fs::remove_dir_all(dir);
    }
}
