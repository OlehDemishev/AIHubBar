//! The files of a session's folder for another device (SPEC-remote-sessions stage 4, protocol README «Files of a
//! session»; the Mac's `SessionFolderFiles`): its entries, a file a page at a time with its version, edits against that
//! version, what the session changed and a file's diff. Every path is relative to the session's own folder and resolved
//! here: nothing outside it, nothing through a link out of it, nothing in `.git/`, no secret names. On Windows also no
//! name the file system would read as another (`.git.`, `.env `, `file:stream`, `CON`).

use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

use chrono::{DateTime, Utc};
use sha2::{Digest, Sha256};

use crate::mobile::encoding::Out;
use crate::mobile::messages::{is_path, FILE_PAGE_TEXT};
use crate::session_changes;

/// Why the hub refuses, as the wire's `reply.error.code`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    NotFound,
    NotAllowed,
    Invalid,
    Changed,
    Failed,
}

impl Refusal {
    pub fn code(self) -> &'static str {
        match self {
            Refusal::NotFound => "not_found",
            Refusal::NotAllowed => "not_allowed",
            Refusal::Invalid => "invalid",
            Refusal::Changed => "changed",
            Refusal::Failed => "failed",
        }
    }
}

/// Text files up to this many bytes are edited; larger ones and other files are shown, not edited.
pub const EDIT_LIMIT: usize = 1_048_576;
/// A page's text once encoded stays under this, so the frame passes a link's 64 KB.
const PAGE_ENCODED: usize = 56_000;
const LIST_PAGE: usize = 1000;
/// Files past this are shown as binary: not decoded as text.
const TEXT_LIMIT: usize = 20 * 1_048_576;
pub const DIFF_FILES: usize = 500;

// Paths

/// Names never listed, read or written: keys, the files that usually hold them and the folders of keys. Compared
/// without case.
pub fn is_secret(name: &str) -> bool {
    let lower = name.to_lowercase();
    if lower == ".env" || lower.starts_with(".env.") {
        return true;
    }
    if [".netrc", ".npmrc", ".pypirc", ".dev.vars", ".git-credentials", ".ssh", ".gnupg", ".aws"].contains(&lower.as_str()) {
        return true;
    }
    if ["id_rsa", "id_ecdsa", "id_ed25519"].iter().any(|key| lower.starts_with(key)) {
        return true;
    }
    let extension = Path::new(&lower).extension().and_then(|e| e.to_str()).unwrap_or("");
    ["pem", "key", "p8", "p12", "pfx", "keystore", "jks", "mobileprovision"].contains(&extension)
}

/// `.git` in any case.
fn is_git(name: &str) -> bool {
    name.eq_ignore_ascii_case(".git")
}

/// A name Windows reads as another file or as a device: a trailing dot or space is dropped (`.git.` is `.git`), a
/// colon names a stream of a file, and `CON`, `NUL`, `COM1`… are devices whatever their extension.
#[cfg(windows)]
fn is_misread(name: &str) -> bool {
    if name.ends_with('.') || name.ends_with(' ') || name.chars().any(|c| matches!(c, ':' | '<' | '>' | '"' | '|' | '?' | '*') || (c as u32) < 32) {
        return true;
    }
    let stem = name.split('.').next().unwrap_or("").trim_end().to_ascii_uppercase();
    ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(&stem.as_str())
        || ((stem.starts_with("COM") || stem.starts_with("LPT")) && stem.len() == 4 && stem[3..].chars().all(|c| c.is_ascii_digit()))
}

#[cfg(not(windows))]
fn is_misread(_name: &str) -> bool {
    false
}

fn is_refused_name(name: &str) -> bool {
    is_git(name) || is_secret(name) || is_misread(name)
}

pub fn is_refused(relative: &str) -> bool {
    relative.split('/').any(is_refused_name)
}

fn real(path: &Path) -> Option<PathBuf> {
    std::fs::canonicalize(path).ok()
}

/// The real place of `path` inside `folder`: its links followed, and refused when that lands outside the folder, in
/// `.git/` or on a secret name. A path that doesn't exist yet is resolved through its folder.
pub fn resolve(path: &str, folder: &Path, home: &Path) -> Result<PathBuf, Refusal> {
    if !is_path(path) || is_refused(path) || !crate::paths::is_session_folder(folder, home) {
        return Err(Refusal::NotAllowed);
    }
    if !folder.is_dir() {
        return Err(Refusal::NotFound);
    }
    let root = real(folder).ok_or(Refusal::NotFound)?;
    if path.is_empty() {
        return Ok(root);
    }
    let target = path.split('/').fold(root.clone(), |at, part| at.join(part));
    let resolved = match real(&target) {
        Some(found) => found,
        None => {
            let parent = target.parent().and_then(real).ok_or(Refusal::NotFound)?;
            parent.join(target.file_name().ok_or(Refusal::Invalid)?)
        }
    };
    let inside = resolved.strip_prefix(&root).map_err(|_| Refusal::NotAllowed)?;
    if inside.as_os_str().is_empty() {
        return Ok(resolved);
    }
    let parts: Vec<String> = inside.components().map(|c| match c {
        Component::Normal(name) => Some(name.to_string_lossy().into_owned()),
        _ => None,
    }).collect::<Option<_>>().ok_or(Refusal::NotAllowed)?;
    if parts.iter().any(|name| is_refused_name(name)) {
        return Err(Refusal::NotAllowed);
    }
    Ok(resolved)
}

// files.list

#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub name: String,
    /// `file`, `dir` or `link`.
    pub kind: &'static str,
    pub size: Option<u64>,
    /// Seconds since 1970.
    pub modified: Option<i64>,
}

/// A folder's entries, folders first, then by name; `.git` and secret names left out.
pub fn list(path: &str, folder: &Path, home: &Path, after: Option<&str>) -> Result<(Vec<Entry>, bool), Refusal> {
    let at = resolve(path, folder, home)?;
    let meta = std::fs::metadata(&at).map_err(|_| Refusal::NotFound)?;
    if !meta.is_dir() {
        return Err(Refusal::Invalid);
    }
    let mut entries: Vec<Entry> = std::fs::read_dir(&at)
        .map_err(|_| Refusal::Failed)?
        .flatten()
        .filter_map(|item| {
            let name = item.file_name().to_str()?.to_owned();
            if is_refused_name(&name) || !(1..=255).contains(&name.chars().count()) {
                return None;
            }
            let own = item.metadata().ok()?;
            let link = item.file_type().ok()?.is_symlink();
            let kind = if link { "link" } else if own.is_dir() { "dir" } else { "file" };
            let modified = own.modified().ok().and_then(|at| at.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_secs() as i64);
            Some(Entry { name, kind, size: (kind == "file").then(|| own.len()), modified })
        })
        .collect();
    entries.sort_by(|a, b| ((a.kind != "dir"), &a.name).cmp(&((b.kind != "dir"), &b.name)));
    let rest: Vec<Entry> = match after.and_then(|after| entries.iter().position(|e| e.name == after)) {
        Some(index) => entries.split_off(index + 1),
        None => entries,
    };
    let more = rest.len() > LIST_PAGE;
    Ok((rest.into_iter().take(LIST_PAGE).collect(), more))
}

// files.read

#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub size: usize,
    pub version: String,
    pub offset: usize,
    pub text: Option<String>,
    pub more: bool,
    pub editable: bool,
}

pub fn version(data: &[u8]) -> String {
    crate::mobile::encoding::hex(&Sha256::digest(data))
}

/// UTF-8 text with no NUL byte; anything else is shown as binary.
pub fn is_text(data: &[u8]) -> bool {
    data.len() <= TEXT_LIMIT && !data.contains(&0) && std::str::from_utf8(data).is_ok()
}

/// Whether `index` starts a character (or is the end).
fn is_boundary(data: &[u8], index: usize) -> bool {
    index == data.len() || (index < data.len() && data[index] & 0xC0 != 0x80)
}

fn encoded_len(text: &str) -> usize {
    Out::str(text).text().len()
}

pub fn read(path: &str, folder: &Path, home: &Path, offset: usize) -> Result<Page, Refusal> {
    let at = resolve(path, folder, home)?;
    let meta = std::fs::metadata(&at).map_err(|_| Refusal::NotFound)?;
    if meta.is_dir() {
        return Err(Refusal::Invalid);
    }
    let data = std::fs::read(&at).map_err(|_| Refusal::Failed)?;
    page(&data, offset)
}

/// One page from byte `offset`: at most `FILE_PAGE_TEXT` bytes, cut on a character, smaller when its encoded text
/// would be too long for a frame (escapes).
pub fn page(data: &[u8], offset: usize) -> Result<Page, Refusal> {
    let version = version(data);
    if !is_text(data) {
        if offset != 0 {
            return Err(Refusal::Invalid);
        }
        return Ok(Page { size: data.len(), version, offset: 0, text: None, more: false, editable: false });
    }
    if offset > data.len() || !is_boundary(data, offset) {
        return Err(Refusal::Invalid);
    }
    let mut length = FILE_PAGE_TEXT.min(data.len() - offset);
    loop {
        let mut end = offset + length;
        while end > offset && !is_boundary(data, end) {
            end -= 1;
        }
        let text = String::from_utf8_lossy(&data[offset..end]).into_owned();
        if encoded_len(&text) <= PAGE_ENCODED || end - offset <= 4 {
            return Ok(Page { size: data.len(), version, offset, text: Some(text), more: end < data.len(), editable: data.len() <= EDIT_LIMIT });
        }
        length = (end - offset) / 2;
    }
}

// files.write

/// Applies the edits to the version they were made from and writes the file whole (aside, then over it), keeping its
/// permissions. Returns the new version.
pub fn write(path: &str, folder: &Path, home: &Path, from_version: Option<&str>, edits: &[(i64, i64, String)]) -> Result<String, Refusal> {
    if edits.is_empty() {
        return Err(Refusal::Invalid);
    }
    let at = resolve(path, folder, home)?;
    let meta = std::fs::metadata(&at).ok();
    if meta.as_ref().is_some_and(|m| m.is_dir()) {
        return Err(Refusal::Invalid);
    }
    let old = match from_version {
        Some(expected) => {
            if meta.is_none() {
                return Err(Refusal::Changed);
            }
            let old = std::fs::read(&at).map_err(|_| Refusal::Failed)?;
            if version(&old) != expected {
                return Err(Refusal::Changed);
            }
            if !is_text(&old) || old.len() > EDIT_LIMIT {
                return Err(Refusal::NotAllowed);
            }
            old
        }
        None => {
            if meta.is_some() {
                return Err(Refusal::Changed);
            }
            if !at.parent().is_some_and(Path::is_dir) {
                return Err(Refusal::NotFound);
            }
            Vec::new()
        }
    };
    let new = applied(edits, &old)?;
    if new.len() > EDIT_LIMIT {
        return Err(Refusal::NotAllowed);
    }
    let aside = at.with_file_name(format!(".{}.aihubbar-write", at.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()));
    let written = (|| -> std::io::Result<()> {
        std::fs::write(&aside, &new)?;
        if let Some(meta) = &meta {
            std::fs::set_permissions(&aside, meta.permissions())?;
        }
        std::fs::rename(&aside, &at)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&aside);
        return Err(Refusal::Failed);
    }
    Ok(version(&new))
}

/// The bytes with each range replaced: ascending, not overlapping, inside the data and on character boundaries.
pub fn applied(edits: &[(i64, i64, String)], data: &[u8]) -> Result<Vec<u8>, Refusal> {
    let mut result = Vec::with_capacity(data.len());
    let mut end = 0usize;
    for (from, to, text) in edits {
        let (from, to) = (usize::try_from(*from).map_err(|_| Refusal::Invalid)?, usize::try_from(*to).map_err(|_| Refusal::Invalid)?);
        if from < end || to < from || to > data.len() || !is_boundary(data, from) || !is_boundary(data, to) {
            return Err(Refusal::Invalid);
        }
        result.extend_from_slice(&data[end..from]);
        result.extend_from_slice(text.as_bytes());
        end = to;
    }
    result.extend_from_slice(&data[end..]);
    Ok(result)
}

// session.diff

#[derive(Debug, Clone, PartialEq)]
pub struct Change {
    pub path: String,
    /// `added`, `modified`, `deleted` or `renamed`.
    pub status: &'static str,
    pub from: Option<String>,
    pub added: Option<u64>,
    pub removed: Option<u64>,
}

/// `git diff -z --name-status -M` and `git diff -z --numstat -M` from the same base, joined by path.
pub fn changes_of(name_status: &str, numstat: &str) -> Vec<Change> {
    let mut counts = std::collections::HashMap::new();
    let mut fields = numstat.split('\0');
    while let Some(head) = fields.next().filter(|h| !h.is_empty()) {
        let parts: Vec<&str> = head.splitn(3, '\t').collect();
        if parts.len() != 3 {
            break;
        }
        let path = if parts[2].is_empty() {
            // A rename: the old and the new path follow.
            fields.next();
            fields.next().unwrap_or("").to_owned()
        } else {
            parts[2].to_owned()
        };
        counts.insert(path, (parts[0].parse::<u64>().ok(), parts[1].parse::<u64>().ok()));
    }
    let mut result = Vec::new();
    let mut items = name_status.split('\0');
    while let Some(letter) = items.next().filter(|l| !l.is_empty()) {
        let first = letter.chars().next().unwrap_or('M');
        let (status, mut from) = match first {
            'A' => ("added", None),
            'D' => ("deleted", None),
            'R' => ("renamed", items.next().map(str::to_owned)),
            'C' => ("added", items.next().map(str::to_owned)),
            _ => ("modified", None),
        };
        let Some(path) = items.next().filter(|p| !p.is_empty()) else { break };
        if first == 'C' {
            from = None;
        }
        let (added, removed) = counts.get(path).copied().unwrap_or((None, None));
        result.push(Change { path: path.to_owned(), status, from, added, removed });
    }
    result
}

fn git_program() -> Option<PathBuf> {
    crate::command::find("git")
}

fn line_count(data: &[u8]) -> Option<u64> {
    (is_text(data) && data.len() <= EDIT_LIMIT).then(|| {
        let lines = data.split(|b| *b == b'\n').count() as u64;
        lines - u64::from(data.last() == Some(&b'\n'))
    })
}

/// What the session changed since it started, committed or not, new files included; None outside a git work tree.
pub fn changes(folder: &Path, since: Option<DateTime<Utc>>) -> Option<Vec<Change>> {
    let program = git_program()?;
    session_changes::git(&program, folder, &["rev-parse", "--is-inside-work-tree"], 10)?;
    let base = session_changes::base_commit(&program, folder, since);
    let names = session_changes::git(&program, folder, &["diff", "-z", "--name-status", "-M", &base], 20)?;
    let numstat = session_changes::git(&program, folder, &["diff", "-z", "--numstat", "-M", &base], 20)?;
    let mut result = changes_of(&names, &numstat);
    let untracked = session_changes::git(&program, folder, &["ls-files", "-z", "--others", "--exclude-standard"], 20).unwrap_or_default();
    for path in untracked.split('\0').filter(|p| !p.is_empty()) {
        if result.iter().any(|c| c.path == path) {
            continue;
        }
        let lines = std::fs::read(path.split('/').fold(folder.to_path_buf(), |at, part| at.join(part))).ok().and_then(|data| line_count(&data));
        result.push(Change { path: path.to_owned(), status: "added", from: None, added: lines, removed: lines.map(|_| 0) });
    }
    Some(result.into_iter().filter(|c| !is_refused(&c.path) && is_path(&c.path)).collect())
}

/// One file's unified diff from the `@@` lines on, cut to a page.
pub fn diff(path: &str, folder: &Path, home: &Path, since: Option<DateTime<Utc>>) -> Result<(String, bool), Refusal> {
    let at = resolve(path, folder, home)?;
    let change = changes(folder, since).and_then(|all| all.into_iter().find(|c| c.path == path)).ok_or(Refusal::NotFound)?;
    let program = git_program().ok_or(Refusal::Failed)?;
    let base = session_changes::base_commit(&program, folder, since);
    let tracked = session_changes::git(&program, folder, &["ls-files", "--error-unmatch", "--", path], 10).is_some();
    let raw = if change.status == "added" && change.from.is_none() && !tracked {
        // A new file git doesn't track yet: every line added.
        let Some(data) = std::fs::read(&at).ok().filter(|d| is_text(d)) else { return Ok((String::new(), false)) };
        let text = String::from_utf8_lossy(&data);
        let mut lines: Vec<&str> = text.split('\n').collect();
        if data.last() == Some(&b'\n') {
            lines.pop();
        }
        format!("@@ -0,0 +1,{} @@\n{}", lines.len(), lines.iter().map(|l| format!("+{l}\n")).collect::<String>())
    } else {
        let mut arguments = vec!["diff", "-M", base.as_str(), "--"];
        if let Some(from) = &change.from {
            arguments.push(from);
        }
        arguments.push(path);
        let text = session_changes::git(&program, folder, &arguments, 20).ok_or(Refusal::Failed)?;
        match text.find("\n@@") {
            Some(index) => text[index + 1..].to_owned(),
            None if text.starts_with("@@") => text,
            None => String::new(),
        }
    };
    Ok(cut(&raw))
}

/// At most `FILE_PAGE_TEXT` characters and a frame's worth once encoded.
pub fn cut(text: &str) -> (String, bool) {
    let count = text.chars().count();
    if count <= FILE_PAGE_TEXT && encoded_len(text) <= PAGE_ENCODED {
        return (text.to_owned(), false);
    }
    let mut keep = count.min(FILE_PAGE_TEXT);
    let mut result: String = text.chars().take(keep).collect();
    while encoded_len(&result) > PAGE_ENCODED && keep > 0 {
        keep /= 2;
        result = text.chars().take(keep).collect();
    }
    (result, true)
}

// The answers (the Mac's MobileFiles.swift)

pub fn diff_list_out(session: &str, changes: &[Change]) -> Out {
    let files = changes
        .iter()
        .take(DIFF_FILES)
        .map(|change| {
            let mut fields = vec![("path", Out::str(&change.path)), ("status", Out::str(change.status))];
            if let Some(from) = &change.from {
                fields.push(("from", Out::str(from)));
            }
            match (change.added, change.removed) {
                (Some(added), Some(removed)) => {
                    fields.push(("added", Out::Integer(added as i64)));
                    fields.push(("removed", Out::Integer(removed as i64)));
                }
                _ => fields.push(("binary", Out::Bool(true))),
            }
            Out::object(fields)
        })
        .collect();
    Out::object(vec![("session", Out::str(session)), ("files", Out::Array(files)), ("more", Out::Bool(changes.len() > DIFF_FILES))])
}

pub fn diff_out(session: &str, path: &str, diff: &str, cut: bool) -> Out {
    Out::object(vec![("session", Out::str(session)), ("path", Out::str(path)), ("diff", Out::str(diff)), ("cut", Out::Bool(cut))])
}

pub fn list_out(session: &str, path: &str, entries: &[Entry], more: bool) -> Out {
    let items = entries
        .iter()
        .map(|entry| {
            let mut fields = vec![("name", Out::str(&entry.name)), ("kind", Out::str(entry.kind))];
            if let Some(size) = entry.size {
                fields.push(("size", Out::Integer(size as i64)));
            }
            if let Some(modified) = entry.modified {
                fields.push(("modified", Out::Integer(modified)));
            }
            Out::object(fields)
        })
        .collect();
    Out::object(vec![("session", Out::str(session)), ("path", Out::str(path)), ("entries", Out::Array(items)), ("more", Out::Bool(more))])
}

pub fn read_out(session: &str, path: &str, page: &Page) -> Out {
    let mut fields = vec![
        ("session", Out::str(session)),
        ("path", Out::str(path)),
        ("size", Out::Integer(page.size as i64)),
        ("version", Out::str(&page.version)),
        ("offset", Out::Integer(page.offset as i64)),
    ];
    match &page.text {
        Some(text) => fields.push(("text", Out::str(text))),
        None => fields.push(("binary", Out::Bool(true))),
    }
    fields.push(("more", Out::Bool(page.more)));
    fields.push(("editable", Out::Bool(page.editable)));
    Out::object(fields)
}

pub fn written_out(session: &str, path: &str, version: &str) -> Out {
    Out::object(vec![("session", Out::str(session)), ("path", Out::str(path)), ("version", Out::str(version))])
}

#[cfg(test)]
mod tests;
