//! What `agy` keeps on disk about its conversations, read and never written: the Mac's `AntigravityHome` and
//! `AntigravityAccess` (checked there on agy 1.6.4; that Windows has the same folders is not seen yet, and where a file is
//! missing the answer is «can't be told», which touches nothing).

use serde_json::Value;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

/// `agy`'s conversation ids are uuids; anything else never becomes a path.
pub fn is_conversation_id(id: &str) -> bool {
    id.len() == 36 && id.char_indices().all(|(n, c)| if [8, 13, 18, 23].contains(&n) { c == '-' } else { c.is_ascii_hexdigit() })
}

#[derive(Debug, Clone)]
pub struct AgyHome {
    /// Gemini's folder, `~/.gemini`.
    pub folder: PathBuf,
}

/// Whether agy may act without asking in a conversation, from its own settings and saved rules
/// (docs/specs/SPEC-session-window.md, «Security»): a paired device writes only into one that is `Limited`; this
/// computer may write into any. Whatever is not known is `Unknown`, never `Limited`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Access {
    Limited,
    /// A file that doesn't read, a value not known, a hook, or a conversation a terminal has had.
    Unknown,
    /// A setting or a saved rule lets something run unasked.
    Free,
}

enum File {
    None,
    Unreadable,
    Object(Value),
}

fn object(path: &Path) -> File {
    match std::fs::read(path) {
        Ok(bytes) if bytes.is_empty() => File::None,
        Ok(bytes) => serde_json::from_slice::<Value>(&bytes).ok().filter(Value::is_object).map_or(File::Unreadable, File::Object),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => File::None,
        Err(_) => File::Unreadable,
    }
}

impl AgyHome {
    pub fn live() -> AgyHome {
        AgyHome { folder: dirs::home_dir().unwrap_or_default().join(".gemini") }
    }

    pub fn cli(&self) -> PathBuf {
        self.folder.join("antigravity-cli")
    }

    /// The whole conversation, one JSON record per line.
    pub fn transcript(&self, id: &str) -> PathBuf {
        self.cli().join("brain").join(id).join(".system_generated").join("logs").join("transcript_full.jsonl")
    }

    pub fn database(&self, id: &str) -> PathBuf {
        self.cli().join("conversations").join(format!("{id}.db"))
    }

    /// Made by a terminal window, which holds it while it has the conversation; an ACP conversation makes none.
    pub fn presence_lock(&self, id: &str) -> PathBuf {
        self.cli().join("presence").join(format!("{id}.lock"))
    }

    /// The model the conversation was last answered by, read from its transcript's end.
    pub fn last_model(&self, id: &str) -> Option<String> {
        const TAIL: u64 = 1 << 20;
        if !is_conversation_id(id) {
            return None;
        }
        let mut file = std::fs::File::open(self.transcript(id)).ok()?;
        let size = file.metadata().ok()?.len();
        file.seek(SeekFrom::Start(size.saturating_sub(TAIL))).ok()?;
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes).ok()?;
        bytes.split(|b| *b == b'\n').rev().find_map(|line| {
            let record: Value = serde_json::from_slice(line).ok()?;
            record["model"].as_str().filter(|m| !m.is_empty()).map(str::to_owned)
        })
    }

    /// Whether another `agy` has the conversation open: a terminal window holds its lock and its database, another
    /// `agy acp` only the database. agy refuses neither, so AI Hub Bar looks before it goes on and before each message.
    /// This app's own processes are left out. None — it can't be told: no such conversation, or Windows didn't say.
    pub fn is_open(&self, id: &str) -> Option<bool> {
        let own = std::process::id();
        self.held_by(id, |pid| is_agy(pid) && !crate::process::is_descendant(pid, own))
    }

    fn held_by(&self, id: &str, counts: impl Fn(u32) -> bool) -> Option<bool> {
        if !is_conversation_id(id) || !self.database(id).is_file() {
            return None;
        }
        let files: Vec<PathBuf> = [self.database(id), self.presence_lock(id)].into_iter().filter(|f| f.is_file()).collect();
        Some(holders(&files)?.into_iter().any(counts))
    }

    /// `conversation` — one gone on with; a new one has no past. `folder` — where it works.
    pub fn access(&self, conversation: Option<&str>, folder: &Path) -> Access {
        let had_a_terminal = conversation.is_some_and(|id| self.presence_lock(id).exists());
        [self.settings(), self.shared(), self.projects(), self.hooks(folder), if had_a_terminal { Access::Unknown } else { Access::Limited }].into_iter().max().unwrap_or(Access::Unknown)
    }

    fn settings(&self) -> Access {
        let settings = match object(&self.cli().join("settings.json")) {
            File::None => return Access::Limited,
            File::Unreadable => return Access::Unknown,
            File::Object(settings) => settings,
        };
        let permission = match settings.get("toolPermission") {
            None => Access::Limited,
            Some(value) => match value.as_str() {
                Some("request-review" | "strict") => Access::Limited,
                Some("always-proceed" | "proceed-in-sandbox") => Access::Free,
                _ => Access::Unknown,
            },
        };
        // Not seen to do anything here, and not tried with values of their own.
        let presets = if ["permissionPreset", "autoExecutionPolicy"].iter().any(|key| settings.get(*key).is_some()) { Access::Unknown } else { Access::Limited };
        permission.max(presets).max(settings.get("permissions").map_or(Access::Limited, rules))
    }

    /// `config/config.json`: the rules shared with the Antigravity app.
    fn shared(&self) -> Access {
        match object(&self.folder.join("config").join("config.json")) {
            File::None => Access::Limited,
            File::Unreadable => Access::Unknown,
            File::Object(config) => match config.get("userSettings") {
                None => Access::Limited,
                Some(user) if !user.is_object() => Access::Unknown,
                Some(user) => user.get("globalPermissionGrants").map_or(Access::Limited, rules),
            },
        }
    }

    /// `config/projects/*.json`: what was allowed for a project, and its own settings.
    fn projects(&self) -> Access {
        let directory = self.folder.join("config").join("projects");
        if !directory.exists() {
            return Access::Limited;
        }
        let Ok(files) = std::fs::read_dir(directory) else { return Access::Unknown };
        files
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.extension().is_some_and(|e| e == "json"))
            .map(|path| match object(&path) {
                File::None => Access::Limited,
                File::Unreadable => Access::Unknown,
                File::Object(project) => {
                    let own = match project.get("settings") {
                        None => Access::Limited,
                        Some(settings) if settings.as_object().is_some_and(|s| s.is_empty()) => Access::Limited,
                        Some(_) => Access::Unknown,
                    };
                    own.max(project.get("permissionGrants").map_or(Access::Limited, rules))
                }
            })
            .max()
            .unwrap_or(Access::Limited)
    }

    /// A `PreToolUse` hook is a program that may answer «allow without asking»: what it will say can't be read, so any of
    /// them, the person's, a plugin's or the folder's own, leaves it unknown.
    fn hooks(&self, folder: &Path) -> Access {
        let config = self.folder.join("config");
        let mut files = vec![config.join("hooks.json"), self.cli().join("hooks.json")];
        let mut plugins = vec![config.join("plugins"), self.cli().join("plugins"), self.cli().join("builtin").join("plugins")];
        // The folder and those above it: a workspace's own customisations.
        for place in folder.ancestors() {
            for name in [".agents", "_agents"] {
                files.push(place.join(name).join("hooks.json"));
                plugins.push(place.join(name).join("plugins"));
            }
        }
        for directory in plugins {
            files.extend(std::fs::read_dir(directory).into_iter().flatten().flatten().map(|entry| entry.path().join("hooks.json")));
        }
        let unknown = files.iter().any(|file| match object(file) {
            File::None => false,
            File::Unreadable => true,
            File::Object(hooks) => names_tool_hook(&hooks),
        });
        if unknown { Access::Unknown } else { Access::Limited }
    }
}

/// `{allow, deny, ask}`, at times one level down under `permissionGrants`. Only a rule that allows more than reading
/// matters; a key that isn't known makes it unknown.
fn rules(value: &Value) -> Access {
    let Some(rules) = value.as_object() else { return Access::Unknown };
    rules
        .iter()
        .map(|(key, value)| match key.as_str() {
            "allow" => match value.as_array().map(|list| list.iter().map(Value::as_str).collect::<Option<Vec<_>>>()) {
                Some(Some(list)) if list.iter().any(|rule| !rule.starts_with("read_file(") && !rule.starts_with("read_url(")) => Access::Free,
                Some(Some(_)) => Access::Limited,
                _ => Access::Unknown,
            },
            "deny" | "ask" | "v2Migrated" => Access::Limited,
            "permissionGrants" => self::rules(value),
            _ => Access::Unknown,
        })
        .max()
        .unwrap_or(Access::Limited)
}

fn names_tool_hook(value: &Value) -> bool {
    match value {
        Value::Object(object) => object.iter().any(|(key, value)| key == "PreToolUse" || names_tool_hook(value)),
        Value::Array(list) => list.iter().any(names_tool_hook),
        _ => false,
    }
}

/// The processes that have any of the files open, asked of Windows' Restart Manager (what installers use to say «close
/// these programs»); nothing is registered to be closed, and no rights are needed. None when it can't say.
#[cfg(windows)]
fn holders(files: &[PathBuf]) -> Option<Vec<u32>> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{ERROR_MORE_DATA, ERROR_SUCCESS};
    use windows_sys::Win32::System::RestartManager::{RmEndSession, RmGetList, RmRegisterResources, RmStartSession, CCH_RM_SESSION_KEY, RM_PROCESS_INFO};
    let wide: Vec<Vec<u16>> = files.iter().map(|f| f.as_os_str().encode_wide().chain([0]).collect()).collect();
    let pointers: Vec<*const u16> = wide.iter().map(|w| w.as_ptr()).collect();
    let mut session = 0u32;
    let mut key = [0u16; CCH_RM_SESSION_KEY as usize + 1];
    // SAFETY: every pointer is to a live buffer of the length given; the session is ended on every way out.
    unsafe {
        if RmStartSession(&mut session, 0, key.as_mut_ptr()) != ERROR_SUCCESS {
            return None;
        }
        let found = (|| {
            if RmRegisterResources(session, pointers.len() as u32, pointers.as_ptr(), 0, std::ptr::null(), 0, std::ptr::null()) != ERROR_SUCCESS {
                return None;
            }
            let mut list: Vec<RM_PROCESS_INFO> = Vec::new();
            // The list may grow between the two calls.
            for _ in 0..5 {
                let (mut needed, mut count, mut reasons) = (0u32, list.len() as u32, 0u32);
                let buffer = if list.is_empty() { std::ptr::null_mut() } else { list.as_mut_ptr() };
                match RmGetList(session, &mut needed, &mut count, buffer, &mut reasons) {
                    ERROR_SUCCESS => return Some(list.iter().take(count as usize).map(|p| p.Process.dwProcessId).collect()),
                    ERROR_MORE_DATA => list.resize_with(needed as usize + 4, || std::mem::zeroed()),
                    _ => return None,
                }
            }
            None
        })();
        RmEndSession(session);
        found
    }
}

/// Linux: this user's processes by their open files.
#[cfg(target_os = "linux")]
fn holders(files: &[PathBuf]) -> Option<Vec<u32>> {
    let files: Vec<PathBuf> = files.iter().filter_map(|f| f.canonicalize().ok()).collect();
    let holds = |pid: u32| std::fs::read_dir(format!("/proc/{pid}/fd")).into_iter().flatten().flatten().any(|fd| std::fs::read_link(fd.path()).is_ok_and(|to| files.contains(&to)));
    Some(std::fs::read_dir("/proc").ok()?.flatten().filter_map(|entry| entry.file_name().to_str()?.parse().ok()).filter(|pid| holds(*pid)).collect())
}

#[cfg(not(any(windows, target_os = "linux")))]
fn holders(_files: &[PathBuf]) -> Option<Vec<u32>> {
    None
}

/// Nothing else writes a conversation: an indexer or a backup reading the file is not a second writer. A process whose
/// program can't be read is taken for one.
fn is_agy(pid: u32) -> bool {
    use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System, UpdateKind};
    // Not told — taken for one.
    let Ok(mut system) = System::new() else { return true };
    let pid = Pid::from_u32(pid);
    system.refresh_processes_specifics(ProcessesToUpdate::Some(&[pid]), true, ProcessRefreshKind::nothing().with_exe(UpdateKind::Always));
    let Some(process) = system.process(pid) else { return false };
    let name = process.exe().and_then(Path::file_stem).unwrap_or_else(|| Path::new(process.name()).file_stem().unwrap_or_default());
    name.is_empty() || name.eq_ignore_ascii_case("agy")
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "0f6f3b1a-8f0e-4f4e-9d55-1d2c6a7b8c9d";

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("agy-home-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn write(path: PathBuf, text: &str) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    #[test]
    fn what_lets_it_run_unasked_is_never_limited() {
        let root = scratch("access");
        let work = root.join("work");
        let mut n = 0;
        let mut access = |path: &str, json: &str| {
            n += 1;
            let home = AgyHome { folder: root.join(n.to_string()) };
            write(home.folder.join(path), json);
            home.access(Some(ID), &work)
        };
        let settings = "antigravity-cli/settings.json";
        assert_eq!(access(settings, r#"{"trustedWorkspaces":["/p"]}"#), Access::Limited);
        assert_eq!(access(settings, r#"{"toolPermission":"request-review"}"#), Access::Limited);
        assert_eq!(access(settings, r#"{"toolPermission":"always-proceed"}"#), Access::Free);
        assert_eq!(access(settings, r#"{"toolPermission":"proceed-in-sandbox"}"#), Access::Free);
        assert_eq!(access(settings, r#"{"toolPermission":"something-new"}"#), Access::Unknown);
        assert_eq!(access(settings, r#"{"permissions":{"allow":["command(touch)"]}}"#), Access::Free);
        assert_eq!(access(settings, r#"{"permissions":{"allow":["read_file(/p)"],"deny":["command(rm)"]}}"#), Access::Limited);
        assert_eq!(access(settings, "not json"), Access::Unknown);
        assert_eq!(access("config/config.json", r#"{"userSettings":{"globalPermissionGrants":{"allow":["command(ls)"]}}}"#), Access::Free);
        assert_eq!(access("config/projects/p.json", r#"{"permissionGrants":{"permissionGrants":{"allow":["command(ls)"]}}}"#), Access::Free);
        assert_eq!(access("config/plugins/x/hooks.json", r#"{"hooks":{"PreToolUse":[]}}"#), Access::Unknown);
        assert_eq!(access(&format!("antigravity-cli/presence/{ID}.lock"), ""), Access::Unknown);
        assert_eq!(AgyHome { folder: root.join("none") }.access(None, &work), Access::Limited);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn open_is_another_process_holding_its_files() {
        let root = scratch("open");
        let home = AgyHome { folder: root.clone() };
        assert_eq!((home.is_open(ID), home.is_open("../x")), (None, None), "no such conversation");
        write(home.database(ID), "db");
        if cfg!(any(windows, target_os = "linux")) {
            assert_eq!(home.held_by(ID, |_| true), Some(false), "nobody has it");
            let file = std::fs::File::open(home.database(ID)).unwrap();
            let own = std::process::id();
            assert_eq!(home.held_by(ID, |pid| pid == own), Some(true));
            assert_eq!(home.is_open(ID), Some(false), "this app's own do not count, nor does one that is not agy");
            drop(file);
            write(home.presence_lock(ID), "");
            let _lock = std::fs::File::open(home.presence_lock(ID)).unwrap();
            assert_eq!(home.held_by(ID, |pid| pid == own), Some(true), "its lock alone is enough");
        }
        drop(std::fs::remove_dir_all(root));
    }

    #[test]
    fn the_last_model_is_read_from_the_end() {
        let root = scratch("model");
        let home = AgyHome { folder: root.clone() };
        write(home.transcript(ID), "{\"model\":\"m-high\"}\n{\"model\":\"m-low\",\"content\":\"да\"}\n{\"type\":\"GENERIC\"}\n");
        assert_eq!(home.last_model(ID).as_deref(), Some("m-low"));
        assert_eq!(home.last_model("../x"), None);
        std::fs::remove_dir_all(root).unwrap();
    }
}
