//! Where AI Hub Bar keeps its files (docs/specs/SPEC-windows.md §6, docs/specs/SPEC-linux.md §6).
//!
//! - Windows: `%LOCALAPPDATA%\ClaudePult\` — machine-local, sessions and runs don't roam with the profile.
//! - Linux: `$XDG_DATA_HOME/claudepult/` (`~/.local/share/claudepult/`).
//! - macOS, only for developing this version: `~/Library/Application Support/ClaudePult Desktop Dev/`, so it never
//!   touches the real Mac app's folder.

use std::path::{Path, PathBuf};

/// The folder for settings, sessions, runs and logs; `base` is the system's local data folder.
pub fn data_dir_in(base: &Path) -> PathBuf {
    if cfg!(target_os = "windows") {
        base.join("ClaudePult")
    } else if cfg!(target_os = "macos") {
        base.join("ClaudePult Desktop Dev")
    } else {
        base.join("claudepult")
    }
}

pub fn data_dir() -> PathBuf {
    data_dir_in(&dirs::data_local_dir().unwrap_or_else(std::env::temp_dir))
}

pub fn settings_file() -> PathBuf {
    data_dir().join("settings.json")
}

pub fn sessions_dir() -> PathBuf {
    data_dir().join("sessions")
}

/// Permission requests from the hook and the app's answers (`approvals.rs`); next to `sessions/`, as the hook expects.
pub fn approvals_dir() -> PathBuf {
    data_dir().join("approvals")
}

/// Tasks agents start on other computers through MCP, waiting for the person (`agent_tasks.rs`).
pub fn agent_tasks_dir() -> PathBuf {
    data_dir().join("agent-tasks")
}

pub fn runs_dir() -> PathBuf {
    data_dir().join("runs")
}

/// The Skills Catalog's database: every skill found, the scanner's results, where each is installed.
pub fn skills_db() -> PathBuf {
    data_dir().join("skills").join("catalog.db")
}

pub fn logs_dir() -> PathBuf {
    data_dir().join("logs")
}

/// Claude Code's own folder: `CLAUDE_CONFIG_DIR` when set, else `~/.claude` (`%USERPROFILE%\.claude` on Windows).
pub fn claude_dir_from(config_dir: Option<&str>, home: &Path) -> PathBuf {
    match config_dir.map(str::trim).filter(|value| !value.is_empty()) {
        Some(dir) => PathBuf::from(dir),
        None => home.join(".claude"),
    }
}

/// Codex's folder: `CODEX_HOME` when set, else `~/.codex`.
pub fn codex_dir() -> PathBuf {
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    std::env::var("CODEX_HOME").ok().filter(|v| !v.trim().is_empty()).map(PathBuf::from).unwrap_or_else(|| home.join(".codex"))
}

/// Copilot CLI's folder: `COPILOT_HOME` when set, else `~/.copilot`.
pub fn copilot_dir() -> PathBuf {
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    std::env::var("COPILOT_HOME").ok().filter(|v| !v.trim().is_empty()).map(PathBuf::from).unwrap_or_else(|| home.join(".copilot"))
}

/// The projects folder unless the person chose another (`Settings::projects_dir`): `~/Projects`
/// (`%USERPROFILE%\\Projects` on Windows), as on the Mac.
pub fn default_projects_dir() -> PathBuf {
    dirs::home_dir().unwrap_or_else(std::env::temp_dir).join("Projects")
}

pub fn claude_dir() -> PathBuf {
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    claude_dir_from(std::env::var("CLAUDE_CONFIG_DIR").ok().as_deref(), &home)
}

/// A file named by text in a project (a plan's «Файл», a card's main file), only as a plain relative path inside
/// `folder`: no drive, no `\\host\share`, no `..`, no `:`. Checked before the disk is touched, so a network path
/// written there never makes Windows connect to that host.
pub fn inside(folder: &Path, relative: &str) -> Option<PathBuf> {
    let relative = relative.trim();
    // `\` too on every system: a plan written on Windows is read on Linux, where it is no separator.
    if relative.is_empty() || relative.contains(':') || relative.starts_with(['/', '\\']) || relative.split(['/', '\\']).any(|part| part == "..") {
        return None;
    }
    let path = Path::new(relative);
    if !path.components().all(|c| matches!(c, std::path::Component::Normal(_) | std::path::Component::CurDir)) {
        return None;
    }
    Some(folder.join(path))
}

/// A folder a session may work in for another device (`session.continue`): not the home folder or above it — a drive's
/// root, the users' folder — where the agent's edits reach all the person's files (the Mac's
/// `SessionFolderFiles.isSessionFolder`). Links followed; Windows' names compared without case.
pub fn is_session_folder(folder: &Path, home: &Path) -> bool {
    let real = |path: &Path| {
        let path = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let text = path.to_string_lossy().into_owned();
        PathBuf::from(if cfg!(windows) { text.to_lowercase() } else { text })
    };
    let (root, home) = (real(folder), real(home));
    root.parent().is_some() && !home.starts_with(&root)
}

/// A file that the system would run, not show, when it is opened: a program, a script, a shortcut. Files of a project
/// or a session are written by agents, so «Открыть» shows such a file in its folder instead (the Mac shows an `X.app` in
/// Finder). Windows drops trailing dots and spaces from a name (`x.bat.` runs `x.bat`), so they don't hide the kind.
pub fn runs_when_opened(path: &Path) -> bool {
    const RUN: [&str; 35] = [
        "exe", "com", "bat", "cmd", "pif", "scr", "cpl", "msi", "msp", "mst", "msc", "lnk", "url", "appref-ms", "hta", "js",
        "jse", "vbs", "vbe", "wsf", "wsh", "ws", "ps1", "psm1", "reg", "inf", "jar", "settingcontent-ms", "library-ms",
        "search-ms", "application", "gadget", "desktop", "sh", "appimage",
    ];
    let Some(name) = path.file_name().map(|n| n.to_string_lossy().trim_end_matches(['.', ' ']).to_lowercase()) else { return false };
    let extension = name.rsplit_once('.').map(|(_, e)| e.to_owned()).unwrap_or_default();
    if RUN.contains(&extension.as_str()) {
        return true;
    }
    let listed = std::env::var("PATHEXT").unwrap_or_default();
    if !extension.is_empty() && listed.split(';').any(|e| e.trim_start_matches('.').eq_ignore_ascii_case(&extension)) {
        return true;
    }
    // Linux: a file with the executable bit runs under some file managers' «open».
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0) {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_session_folder_is_below_home() {
        let home = std::env::temp_dir().join(format!("home-check-{}", std::process::id()));
        let project = home.join("Projects").join("shop");
        std::fs::create_dir_all(&project).unwrap();
        assert!(super::is_session_folder(&project, &home));
        assert!(!super::is_session_folder(&home, &home), "home itself");
        assert!(!super::is_session_folder(home.parent().unwrap(), &home), "above home");
        let root = home.ancestors().last().unwrap();
        assert!(!super::is_session_folder(root, &home), "the drive's root");
        if cfg!(windows) {
            assert!(!super::is_session_folder(std::path::Path::new(&home.to_string_lossy().to_uppercase()), &home), "home in other case");
        }
        let _ = std::fs::remove_dir_all(&home);
    }

    use super::*;

    #[test]
    fn own_folder_per_system() {
        let dir = data_dir_in(Path::new("/base"));
        let name = dir.file_name().unwrap().to_str().unwrap();
        if cfg!(target_os = "windows") {
            assert_eq!(name, "ClaudePult");
        } else if cfg!(target_os = "macos") {
            assert_eq!(name, "ClaudePult Desktop Dev", "never the Mac app's own folder");
        } else {
            assert_eq!(name, "claudepult");
        }
        assert!(settings_file().ends_with("settings.json"));
    }

    #[test]
    fn claude_folder() {
        let home = Path::new("/home/me");
        assert_eq!(claude_dir_from(None, home), home.join(".claude"));
        assert_eq!(claude_dir_from(Some("  "), home), home.join(".claude"));
        assert_eq!(claude_dir_from(Some("/elsewhere"), home), PathBuf::from("/elsewhere"));
    }

    #[test]
    fn files_that_run_are_not_opened() {
        for name in ["setup.EXE", "notes.bat", "x.bat.", "x.cmd .", "README.md.lnk", "site.url", "a.ps1", "run.vbs", "x.desktop"] {
            assert!(super::runs_when_opened(Path::new(name)), "{name}");
        }
        for name in ["README.md", "plan.docx", "photo.jpg", "Makefile", "x.txt", ".gitignore"] {
            assert!(!super::runs_when_opened(Path::new(name)), "{name}");
        }
    }

    #[test]
    fn only_plain_paths_inside() {
        let folder = Path::new("proj");
        assert_eq!(super::inside(folder, "docs/plan.md"), Some(folder.join("docs/plan.md")));
        assert!(super::inside(folder, "./a.md").is_some());
        for bad in ["", r"..\x.bat", "a/../../b", r"C:\Windows\System32\cmd.exe", r"\\host\share\x","//host/share/x", "/etc/passwd", "x.txt:stream"] {
            assert_eq!(super::inside(folder, bad), None, "{bad}");
        }
    }
}
