//! «Порядок» (docs/specs/SPEC-skills.md step 8, the Mac's `SkillHousekeeping` and its log reading): which skills the
//! agents actually used, read from their session logs; different skills under one name that an agent could mix up;
//! the same skill copied into several folders; skills nobody used for a month; and what every session carries — the
//! name and description of each switched-on skill. Nothing here changes an agent's folder: switching off is
//! `manage::set_enabled`, on the person's click.

use crate::local::Roots;
use crate::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

pub(crate) const SETS_MIGRATION: &str = "
-- Named sets of skills, switched on and off together. Members by kind and name, so a set follows its skills through
-- updates.
CREATE TABLE skill_sets (
    name        TEXT PRIMARY KEY COLLATE NOCASE,
    created_at  TEXT NOT NULL
);
CREATE TABLE skill_set_members (
    set_name  TEXT NOT NULL REFERENCES skill_sets(name) ON DELETE CASCADE,
    kind      TEXT NOT NULL,
    name      TEXT NOT NULL,
    PRIMARY KEY (set_name, kind, name)
);
";

pub(crate) const MIGRATION: &str = "
-- Which skills the agents used, read from their session logs; each log is read from where it was left.
CREATE TABLE skill_uses (
    name     TEXT NOT NULL,                        -- the skill's name as the agent called it, without a plugin prefix
    agent    TEXT NOT NULL,
    at       TEXT NOT NULL,
    log      TEXT NOT NULL,
    UNIQUE (log, at, name)
);
CREATE INDEX skill_uses_name ON skill_uses(name, at);
CREATE TABLE log_offsets (
    path    TEXT PRIMARY KEY,
    size    INTEGER NOT NULL,
    offset  INTEGER NOT NULL
);
-- Skills built into Claude Code: no folder of their own, nothing to check.
CREATE TABLE skill_builtins (
    name   TEXT NOT NULL,
    agent  TEXT NOT NULL,
    PRIMARY KEY (name, agent)
);
";

// MARK: - Reading the agents' logs

const CLAUDE_MARKER: &[u8] = br#""name":"Skill","input":{"skill":""#;
const CODEX_MARKER: &[u8] = b"SKILL.md";
const BUNDLED_MARKER: &[u8] = br#""path":"bundled:"#;

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|window| window == needle)
}

/// The skill's name in a Claude Code log line, without a plugin prefix (`plugin:name` → `name`).
pub fn claude_skill(line: &str) -> Option<String> {
    let start = line.find(r#""name":"Skill","input":{"skill":""#)? + r#""name":"Skill","input":{"skill":""#.len();
    let rest = &line[start..];
    let name = &rest[..rest.find('"')?];
    name.rsplit(':').next().filter(|name| !name.is_empty()).map(str::to_owned)
}

/// The skill whose SKILL.md a Codex command or tool call read. Only a call counts, not the list of skills Codex is
/// given at the start of a session.
pub fn codex_skill(line: &str) -> Option<String> {
    if !["\"function_call\"", "\"local_shell_call\"", "\"custom_tool_call\"", "\"exec_command"].iter().any(|kind| line.contains(kind)) {
        return None;
    }
    let normalized = line.replace("\\\\", "/").replace('\\', "/");
    let at = normalized.find("skills/")?;
    let mut search = &normalized[at..];
    loop {
        let rest = &search["skills/".len()..];
        let name: String = rest.chars().take_while(|c| c.is_ascii_alphanumeric() || "._-".contains(*c)).collect();
        if !name.is_empty() && rest[name.len()..].starts_with("/SKILL.md") {
            return Some(name);
        }
        let next = rest.find("skills/")?;
        search = &rest[next..];
    }
}

/// The built-in skills a Claude Code log line names (`"path":"bundled:<name>"`).
fn claude_builtins(line: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut rest = line;
    while let Some(at) = rest.find(r#""path":"bundled:"#) {
        rest = &rest[at + r#""path":"bundled:"#.len()..];
        let name: String = rest.chars().take_while(|c| c.is_ascii_alphanumeric() || "._-".contains(*c)).collect();
        if !name.is_empty() {
            found.push(name);
        }
    }
    found
}

fn timestamp(line: &str) -> Option<String> {
    let start = line.find(r#""timestamp":""#)? + r#""timestamp":""#.len();
    let rest = &line[start..];
    Some(rest[..rest.find('"')?].to_owned())
}

/// The uses in a log from a byte offset on, the built-in skills it names, and the offset after the last whole line.
fn read_log(path: &Path, start: u64, claude: bool) -> (Vec<(String, String)>, HashSet<String>, u64) {
    let Ok(mut file) = std::fs::File::open(path) else { return (Vec::new(), HashSet::new(), start) };
    if file.seek(SeekFrom::Start(start)).is_err() {
        return (Vec::new(), HashSet::new(), start);
    }
    let (mut uses, mut builtins, mut offset) = (Vec::new(), HashSet::new(), start);
    let mut pending: Vec<u8> = Vec::new();
    let mut chunk = vec![0u8; 4 * 1024 * 1024];
    loop {
        let Ok(read) = file.read(&mut chunk) else { break };
        if read == 0 {
            break;
        }
        pending.extend_from_slice(&chunk[..read]);
        let Some(last) = pending.iter().rposition(|b| *b == b'\n') else { continue };
        let whole = &pending[..=last];
        let marker: &[u8] = if claude { CLAUDE_MARKER } else { CODEX_MARKER };
        if claude && contains(whole, BUNDLED_MARKER) {
            for line in whole.split(|b| *b == b'\n').filter(|line| contains(line, BUNDLED_MARKER)) {
                builtins.extend(claude_builtins(&String::from_utf8_lossy(line)));
            }
        }
        if contains(whole, marker) {
            for line in whole.split(|b| *b == b'\n').filter(|line| contains(line, marker)) {
                let text = String::from_utf8_lossy(line);
                let name = if claude { claude_skill(&text) } else { codex_skill(&text) };
                if let (Some(name), Some(at)) = (name, timestamp(&text)) {
                    uses.push((name, at));
                }
            }
        }
        offset += whole.len() as u64;
        pending.drain(..=last);
    }
    (uses, builtins, offset)
}

fn jsonl_files(folder: &Path, found: &mut Vec<std::path::PathBuf>, depth: usize) {
    if depth > 6 {
        return;
    }
    for entry in std::fs::read_dir(folder).into_iter().flatten().flatten() {
        let Ok(kind) = entry.file_type() else { continue };
        let path = entry.path();
        if kind.is_dir() {
            jsonl_files(&path, found, depth + 1);
        } else if kind.is_file() && path.extension().is_some_and(|e| e == "jsonl") {
            found.push(path);
        }
    }
}

/// Reads what was added to the agents' session logs since the last time: Claude Code's `Skill` tool calls
/// (`~/.claude/projects`), and Codex reading a `skills/<name>/SKILL.md` (`~/.codex/sessions`). Each file is read from
/// where it was left; a file that got shorter is read again from the start. Logs older than `since` are not opened.
pub fn read_usage(db: &mut Connection, roots: &Roots, since: std::time::SystemTime) -> Result<usize> {
    let mut added = 0;
    for (folder, agent, claude) in [(roots.claude_dir.join("projects"), "claude", true), (roots.codex_dir.join("sessions"), "codex", false)] {
        let mut files = Vec::new();
        jsonl_files(&folder, &mut files, 0);
        for path in files {
            let Ok(meta) = std::fs::metadata(&path) else { continue };
            if meta.modified().map(|modified| modified < since).unwrap_or(true) {
                continue;
            }
            let size = meta.len();
            let shown = path.to_string_lossy().into_owned();
            let known: Option<(u64, u64)> = db.query_row("SELECT size, offset FROM log_offsets WHERE path = ?1", params![shown], |row| Ok((row.get::<_, i64>(0)? as u64, row.get::<_, i64>(1)? as u64))).optional()?;
            if known.is_some_and(|(was, _)| was == size) {
                continue;
            }
            let start = known.map(|(_, offset)| offset).filter(|offset| *offset <= size).unwrap_or(0);
            let (uses, builtins, end) = read_log(&path, start, claude);
            let transaction = db.transaction()?;
            for (name, at) in uses {
                added += transaction.execute("INSERT OR IGNORE INTO skill_uses (name, agent, at, log) VALUES (?1, ?2, ?3, ?4)", params![name, agent, at, shown])?;
            }
            for name in builtins {
                transaction.execute("INSERT OR IGNORE INTO skill_builtins (name, agent) VALUES (?1, ?2)", params![name, agent])?;
            }
            transaction.execute("INSERT OR REPLACE INTO log_offsets (path, size, offset) VALUES (?1, ?2, ?3)", params![shown, size as i64, end as i64])?;
            transaction.commit()?;
        }
    }
    Ok(added)
}

/// «Не вызывались 30 дней» counts from here, as the catalog writes moments.
pub fn month_ago() -> String {
    (chrono::Utc::now() - chrono::Duration::days(30)).to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

// MARK: - Copies, conflicts, unused skills

/// One installed copy of a skill: where, for whom, which content.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Copy {
    pub skill_id: i64,
    pub install_path: String,
    pub agents: Vec<String>,
    pub scope: String,
    pub project: Option<String>,
    pub enabled: bool,
    pub content_hash: String,
    pub verdict: String,
    /// The real folder, links resolved: two places with one folder are one copy.
    pub folder: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Group {
    pub kind: String,
    pub name: String,
    pub copies: Vec<Copy>,
    /// Different contents under this name.
    pub versions: usize,
}

fn copies(db: &Connection) -> Result<Vec<(String, String, Copy)>> {
    let mut statement = db.prepare(
        "SELECT s.id, s.kind, s.name, i.install_path, i.agent, i.scope, i.project, i.enabled, s.content_hash, r.effective, s.path
         FROM installations i JOIN skills s ON s.id = i.skill_id JOIN scan_results r ON r.skill_id = s.id
         ORDER BY s.kind, s.name COLLATE NOCASE, i.install_path, i.agent",
    )?;
    let rows = statement.query_map([], |row| {
        Ok((row.get::<_, String>(1)?, row.get::<_, String>(2)?, row.get::<_, String>(4)?, Copy {
            skill_id: row.get(0)?,
            install_path: row.get(3)?,
            agents: Vec::new(),
            scope: row.get(5)?,
            project: row.get(6)?,
            enabled: row.get(7)?,
            content_hash: row.get(8)?,
            verdict: row.get(9)?,
            folder: row.get(10)?,
        }))
    })?;
    let mut order: Vec<String> = Vec::new();
    let mut by_path: HashMap<String, (String, String, Copy)> = HashMap::new();
    for row in rows {
        let (kind, name, agent, copy) = row?;
        let entry = by_path.entry(copy.install_path.clone()).or_insert_with(|| {
            order.push(copy.install_path.clone());
            (kind, name, copy)
        });
        if !entry.2.agents.contains(&agent) {
            entry.2.agents.push(agent);
        }
    }
    Ok(order.into_iter().filter_map(|path| by_path.remove(&path)).collect())
}

fn groups(db: &Connection) -> Result<Vec<Group>> {
    let mut grouped: BTreeMap<(String, String), Vec<Copy>> = BTreeMap::new();
    for (kind, name, copy) in copies(db)? {
        grouped.entry((name.to_lowercase(), kind)).or_default().push(copy);
    }
    let names: HashMap<String, String> = db.prepare("SELECT DISTINCT i.install_path, s.name FROM installations i JOIN skills s ON s.id = i.skill_id")?.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    Ok(grouped
        .into_iter()
        .map(|((_, kind), copies)| {
            let name = names.get(&copies[0].install_path).cloned().unwrap_or_default();
            let versions = copies.iter().map(|copy| &copy.content_hash).collect::<HashSet<_>>().len();
            Group { kind, name, copies, versions }
        })
        .collect())
}

/// Different skills under one name, switched on for the same agent: the agent may load either one.
pub fn conflicts(db: &Connection) -> Result<Vec<Group>> {
    Ok(groups(db)?
        .into_iter()
        .filter(|group| crate::local::AGENTS.iter().any(|agent| group.copies.iter().filter(|copy| copy.enabled && copy.agents.iter().any(|a| a == agent)).map(|copy| &copy.content_hash).collect::<HashSet<_>>().len() > 1))
        .collect())
}

/// The same content copied into several folders: each copy has to be kept up to date on its own. A link to one shared
/// folder is not a copy.
pub fn duplicates(db: &Connection) -> Result<Vec<Group>> {
    let mut found = Vec::new();
    for group in groups(db)? {
        let mut by_content: HashMap<&String, Vec<&Copy>> = HashMap::new();
        for copy in &group.copies {
            by_content.entry(&copy.content_hash).or_default().push(copy);
        }
        let best = by_content.into_values().filter(|copies| copies.iter().map(|copy| &copy.folder).collect::<HashSet<_>>().len() > 1).max_by_key(|copies| copies.len());
        if let Some(copies) = best {
            let copies: Vec<Copy> = copies.into_iter().cloned().collect();
            found.push(Group { kind: group.kind.clone(), name: group.name.clone(), versions: 1, copies });
        }
    }
    Ok(found)
}

/// Installed, switched-on skills (not plugins) nobody used since a date, with the places they could be switched off.
/// Copies synced from the Claude account are left out: the catalog can't switch them off, the next sync brings them back.
pub fn unused(db: &Connection, since: &str) -> Result<Vec<Group>> {
    let used: HashSet<String> = db.prepare("SELECT DISTINCT name FROM skill_uses WHERE at >= ?1")?.query_map(params![since], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
    Ok(groups(db)?
        .into_iter()
        .filter(|group| group.kind == "skill" && !used.contains(&group.name))
        .map(|group| Group { copies: group.copies.into_iter().filter(|copy| copy.enabled && copy.scope != "synced").collect(), ..group })
        .filter(|group| !group.copies.is_empty())
        .collect())
}

// MARK: - Context in every session

/// What one switched-on skill costs every session of an agent: Claude Code (and Codex) put the name and description
/// of each switched-on skill into the start of every session, whether it is needed or not.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ContextCost {
    pub skill_id: i64,
    pub name: String,
    pub description: String,
    /// Estimated tokens of «name: description».
    pub tokens: usize,
    pub last_used: Option<String>,
    /// The switched-on copies the agent loads; the person's own ones can be switched off.
    pub copies: Vec<Copy>,
    /// Every copy is the Claude account's.
    pub from_account: bool,
}

/// A rough count of tokens, without a tokenizer: about four letters of English to a token, two or three of Cyrillic,
/// Greek and accented Latin, one per character of Chinese, Japanese and the like.
pub fn estimated_tokens(text: &str) -> usize {
    let total: f64 = text.chars().map(|c| match c as u32 {
        0..=0x7F => 0.25,
        0x80..=0x7FF => 0.4,
        _ => 1.0,
    }).sum();
    total.ceil() as usize
}

/// Skills (not plugins) switched on for the agent everywhere — the person's own and the account's, not one project's —
/// with their cost in every session, the dearest first. One name with one content counts once.
pub fn context_costs(db: &Connection, agent: &str) -> Result<Vec<ContextCost>> {
    let described: HashMap<i64, (String, String)> = db.prepare("SELECT id, name, description FROM skills WHERE kind = 'skill'")?.query_map([], |row| Ok((row.get(0)?, (row.get(1)?, row.get(2)?))))?.collect::<rusqlite::Result<_>>()?;
    let last_uses: HashMap<String, String> = db.prepare("SELECT name, max(at) FROM skill_uses GROUP BY name")?.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    let mut by_content: BTreeMap<String, ContextCost> = BTreeMap::new();
    for (_, _, copy) in copies(db)? {
        if !copy.enabled || !copy.agents.iter().any(|a| a == agent) || copy.scope == "project" {
            continue;
        }
        let Some((name, description)) = described.get(&copy.skill_id) else { continue };
        let cost = by_content.entry(format!("{name}\n{}", copy.content_hash)).or_insert_with(|| ContextCost {
            skill_id: copy.skill_id,
            name: name.clone(),
            description: description.clone(),
            tokens: estimated_tokens(&format!("{name}: {description}")),
            last_used: last_uses.get(name).cloned(),
            copies: Vec::new(),
            from_account: true,
        });
        cost.from_account &= copy.scope == "synced";
        cost.copies.push(copy);
    }
    let mut costs: Vec<ContextCost> = by_content.into_values().collect();
    costs.sort_by(|a, b| b.tokens.cmp(&a.tokens).then(a.name.to_lowercase().cmp(&b.name.to_lowercase())));
    Ok(costs)
}

// MARK: - Sets

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillSet {
    pub name: String,
    pub members: i64,
    /// The person's own places of its skills that are switched on, and all of them.
    pub on: usize,
    pub places: usize,
}

pub fn sets(db: &Connection) -> Result<Vec<SkillSet>> {
    let rows: Vec<(String, i64)> = db.prepare("SELECT s.name, (SELECT count(*) FROM skill_set_members m WHERE m.set_name = s.name) FROM skill_sets s ORDER BY s.name COLLATE NOCASE")?.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    let mut found = Vec::new();
    for (name, members) in rows {
        let places = set_places(db, &name)?;
        found.push(SkillSet { on: places.iter().filter(|copy| copy.enabled).count(), places: places.len(), name, members });
    }
    Ok(found)
}

/// The sets a skill is in, by its kind and name.
pub fn sets_of(db: &Connection, id: i64) -> Result<Vec<String>> {
    let Some((kind, name)) = db.query_row("SELECT kind, name FROM skills WHERE id = ?1", params![id], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))).optional()? else { return Ok(Vec::new()) };
    Ok(db.prepare("SELECT set_name FROM skill_set_members WHERE kind = ?1 AND name = ?2 ORDER BY set_name COLLATE NOCASE")?.query_map(params![kind, name], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?)
}

/// Puts a skill into a set, making the set when it is new. A set's name is at most 80 characters.
pub fn add_to_set(db: &mut Connection, set: &str, id: i64, now: &str) -> Result<()> {
    let title: String = set.trim().chars().take(80).collect();
    if title.is_empty() {
        return Err("name".into());
    }
    let (kind, name): (String, String) = db.query_row("SELECT kind, name FROM skills WHERE id = ?1", params![id], |row| Ok((row.get(0)?, row.get(1)?))).optional()?.ok_or("missing")?;
    let transaction = db.transaction()?;
    transaction.execute("INSERT OR IGNORE INTO skill_sets (name, created_at) VALUES (?1, ?2)", params![title, now])?;
    let stored: String = transaction.query_row("SELECT name FROM skill_sets WHERE name = ?1", params![title], |row| row.get(0))?;
    transaction.execute("INSERT OR IGNORE INTO skill_set_members (set_name, kind, name) VALUES (?1, ?2, ?3)", params![stored, kind, name])?;
    transaction.commit()?;
    Ok(())
}

pub fn remove_from_set(db: &Connection, set: &str, id: i64) -> Result<()> {
    if let Some((kind, name)) = db.query_row("SELECT kind, name FROM skills WHERE id = ?1", params![id], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))).optional()? {
        db.execute("DELETE FROM skill_set_members WHERE set_name = ?1 AND kind = ?2 AND name = ?3", params![set, kind, name])?;
    }
    Ok(())
}

pub fn delete_set(db: &mut Connection, set: &str) -> Result<()> {
    let transaction = db.transaction()?;
    transaction.execute("DELETE FROM skill_set_members WHERE set_name = ?1", params![set])?;
    transaction.execute("DELETE FROM skill_sets WHERE name = ?1", params![set])?;
    transaction.commit()?;
    Ok(())
}

/// The person's own places of a set's skills: what «включить набор» and «выключить набор» move.
pub fn set_places(db: &Connection, set: &str) -> Result<Vec<Copy>> {
    let members: HashSet<(String, String)> = db.prepare("SELECT kind, name FROM skill_set_members WHERE set_name = ?1")?.query_map(params![set], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?.to_lowercase())))?.collect::<rusqlite::Result<_>>()?;
    Ok(groups(db)?.into_iter().filter(|group| members.contains(&(group.kind.clone(), group.name.to_lowercase()))).flat_map(|group| group.copies).filter(|copy| copy.scope == "user").collect())
}

/// Switches every skill of a set on or off in the person's own folders. Each move is a step of the journal; a place
/// already in that state is left alone. Returns how many were moved.
pub fn set_enabled(db: &mut Connection, env: crate::Env, set: &str, on: bool) -> Result<usize> {
    let mut moved = 0;
    for copy in set_places(db, set)? {
        if copy.enabled != on {
            crate::manage::set_enabled(db, env, &copy.install_path, on)?;
            moved += 1;
        }
    }
    Ok(moved)
}

// MARK: - Export with hashes

#[derive(Debug, Clone, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportFile {
    pub path: String,
    /// SHA-256 of the file's bytes; empty for a link.
    pub sha256: String,
    pub size: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub link: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportSkill {
    pub kind: String,
    pub name: String,
    pub install_path: String,
    pub agents: Vec<String>,
    pub scope: String,
    pub enabled: bool,
    pub content_hash: String,
    pub verdict: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ai_verdict: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub license: Option<String>,
    #[serde(default)]
    pub files: Vec<ExportFile>,
}

/// The Mac's export format: `aihubbar-skills`, version 1, so an export made on one computer can be compared on another.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Export {
    pub format: String,
    pub version: u32,
    pub exported_at: String,
    pub scanner_version: u32,
    pub skills: Vec<ExportSkill>,
}

/// A path under the home folder as `~` and the rest, so the file can be shared without the account name.
fn home_relative(path: &str, home: &str) -> String {
    let home = home.trim_end_matches(['/', '\\']);
    match path.strip_prefix(home) {
        Some(rest) if rest.starts_with(['/', '\\']) => format!("~{rest}"),
        _ => path.to_owned(),
    }
}

/// Every installed skill with its files' hashes.
pub fn export(db: &Connection, home: &str, now: &str) -> Result<Export> {
    let mut skills = Vec::new();
    for group in groups(db)? {
        for copy in &group.copies {
            let license: Option<String> = db.query_row("SELECT license FROM skills WHERE id = ?1", params![copy.skill_id], |row| row.get(0)).optional()?.flatten();
            let files = skill_scanner::read_folder(Path::new(&copy.install_path), skill_scanner::Limits::default()).map(|files| files.files).unwrap_or_default();
            skills.push(ExportSkill {
                kind: group.kind.clone(),
                name: group.name.clone(),
                install_path: home_relative(&copy.install_path, home),
                agents: copy.agents.clone(),
                scope: copy.scope.clone(),
                enabled: copy.enabled,
                content_hash: copy.content_hash.clone(),
                verdict: copy.verdict.clone(),
                ai_verdict: crate::review::remembered_verdict(db, &copy.content_hash)?,
                license,
                files: files
                    .iter()
                    .map(|file| ExportFile { path: file.path.clone(), sha256: if file.symlink.is_none() { file.digest.iter().map(|b| format!("{b:02x}")).collect() } else { String::new() }, size: file.size, link: file.symlink.clone() })
                    .collect(),
            });
        }
    }
    Ok(Export { format: "aihubbar-skills".into(), version: 1, exported_at: now.to_owned(), scanner_version: skill_scanner::SCANNER_VERSION, skills })
}

/// An export of even thousands of skills stays far below this; a bigger file is not one.
const EXPORT_LIMIT: usize = 20 * 1024 * 1024;

pub fn read_export(bytes: &[u8]) -> Result<Export> {
    if bytes.len() > EXPORT_LIMIT {
        return Err("format".into());
    }
    let export: Export = serde_json::from_slice(bytes).map_err(|_| "format")?;
    if export.format != "aihubbar-skills" {
        return Err("format".into());
    }
    Ok(export)
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Changed {
    pub name: String,
    pub install_path: String,
    /// The files that differ.
    pub files: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Comparison {
    /// The same place, other content.
    pub changed: Vec<Changed>,
    /// In the export, gone now.
    pub missing: Vec<(String, String)>,
    /// Installed now, not in the export.
    pub added: Vec<(String, String)>,
    pub unchanged: usize,
    pub exported_at: String,
}

/// Checks what is installed now against an earlier export: which skills changed (and which of their files), which are
/// gone, which are new.
pub fn compare(db: &Connection, old: &Export, home: &str, now: &str) -> Result<Comparison> {
    let current = export(db, home, now)?;
    let before: HashMap<&String, &ExportSkill> = old.skills.iter().map(|skill| (&skill.install_path, skill)).collect();
    let after: HashSet<&String> = current.skills.iter().map(|skill| &skill.install_path).collect();
    let mut result = Comparison { exported_at: old.exported_at.clone(), ..Comparison::default() };
    for skill in &current.skills {
        let Some(previous) = before.get(&skill.install_path) else {
            result.added.push((skill.name.clone(), skill.install_path.clone()));
            continue;
        };
        if previous.content_hash == skill.content_hash {
            result.unchanged += 1;
            continue;
        }
        let old_files: HashMap<&String, &String> = previous.files.iter().map(|file| (&file.path, &file.sha256)).collect();
        let new_files: HashMap<&String, &String> = skill.files.iter().map(|file| (&file.path, &file.sha256)).collect();
        let mut differing: Vec<String> = old_files.keys().chain(new_files.keys()).filter(|path| old_files.get(*path) != new_files.get(*path)).map(|path| (*path).clone()).collect();
        differing.sort();
        differing.dedup();
        result.changed.push(Changed { name: skill.name.clone(), install_path: skill.install_path.clone(), files: differing });
    }
    for skill in &old.skills {
        if !after.contains(&skill.install_path) {
            result.missing.push((skill.name.clone(), skill.install_path.clone()));
        }
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::local::tests::Scratch;

    #[test]
    fn skill_calls_are_found_in_the_agents_log_lines() {
        assert_eq!(claude_skill(r#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"plugin:pdf"}}]},"timestamp":"2026-11-29T10:00:00Z"}"#).as_deref(), Some("pdf"));
        assert_eq!(claude_skill(r#"{"name":"Read","input":{"file":"x"}}"#), None);
        assert_eq!(codex_skill(r#"{"type":"function_call","arguments":"cat ~/.agents/skills/deploy/SKILL.md"}"#).as_deref(), Some("deploy"));
        assert_eq!(codex_skill(r#"{"type":"function_call","arguments":"type C:\\Users\\x\\.agents\\skills\\win-skill\\SKILL.md"}"#).as_deref(), Some("win-skill"), "a Windows path counts too");
        assert_eq!(codex_skill(r#"{"type":"session_meta","skills":"skills/deploy/SKILL.md"}"#), None, "the list given at the start is not a use");
        assert_eq!(claude_builtins(r#"{"path":"bundled:dataviz"},{"path":"bundled:review"}"#), ["dataviz", "review"]);
        assert_eq!(estimated_tokens("abcd"), 1);
        assert_eq!(estimated_tokens("абв"), 2);
    }

    fn line(skill: &str, at: &str) -> String {
        format!("{{\"type\":\"assistant\",\"message\":{{\"content\":[{{\"type\":\"tool_use\",\"name\":\"Skill\",\"input\":{{\"skill\":\"{skill}\"}}}}]}},\"timestamp\":\"{at}\"}}\n")
    }

    #[test]
    fn logs_are_read_from_where_they_were_left() {
        let home = Scratch::new("usage");
        let log = ".claude/projects/C--p/session.jsonl";
        home.write(log, &(line("pdf", "2026-11-28T10:00:00Z") + &line("docx", "2026-11-28T11:00:00Z") + "{\"path\":\"bundled:dataviz\"}\n"));
        let mut db = crate::open_in_memory().unwrap();
        let roots = Roots::under(&home.0);
        let long_ago = std::time::SystemTime::UNIX_EPOCH;
        assert_eq!(read_usage(&mut db, &roots, long_ago).unwrap(), 2);
        assert_eq!(read_usage(&mut db, &roots, long_ago).unwrap(), 0, "an unchanged file is not read again");
        let path = home.0.join(log);
        let mut text = std::fs::read_to_string(&path).unwrap();
        text += &line("pdf", "2026-11-29T09:00:00Z");
        text += "{\"half a line";
        std::fs::write(&path, text).unwrap();
        assert_eq!(read_usage(&mut db, &roots, long_ago).unwrap(), 1, "only what was added, up to the last whole line");
        let builtin: i64 = db.query_row("SELECT count(*) FROM skill_builtins WHERE name = 'dataviz'", [], |row| row.get(0)).unwrap();
        assert_eq!(builtin, 1);
        assert_eq!(read_usage(&mut db, &roots, std::time::SystemTime::now() + std::time::Duration::from_secs(3600)).unwrap(), 0, "logs older than `since` are not opened");
    }

    #[test]
    fn sets_switch_their_own_places_and_follow_names() {
        let home = Scratch::new("sets");
        home.skill(".claude/skills", "pdf");
        home.skill(".claude/skills", "docx");
        home.skill(".claude/skills/synced/acct", "account-skill");
        let mut db = crate::open_in_memory().unwrap();
        let roots = Roots::under(&home.0);
        crate::refresh_installed(&mut db, &roots, "now").unwrap();
        let id = |db: &Connection, name: &str| -> i64 { db.query_row("SELECT id FROM skills WHERE name = ?1", [name], |row| row.get(0)).unwrap() };
        let (pdf, docx, account) = (id(&db, "pdf"), id(&db, "docx"), id(&db, "account-skill"));
        add_to_set(&mut db, " Documents ", pdf, "now").unwrap();
        add_to_set(&mut db, "documents", docx, "now").unwrap();
        add_to_set(&mut db, "documents", account, "now").unwrap();
        assert_eq!(add_to_set(&mut db, "  ", pdf, "now").unwrap_err().to_string(), "name");
        let listed = sets(&db).unwrap();
        assert_eq!((listed.len(), listed[0].name.as_str(), listed[0].members, listed[0].places), (1, "Documents", 3, 2), "one set whatever the case; the account's skill has no place of the person's");
        assert_eq!(sets_of(&db, pdf).unwrap(), ["Documents"]);

        let backups = home.0.join(".aihubbar-skills/backups");
        let env = crate::Env { roots: &roots, backups: &backups, now: "later" };
        assert_eq!(set_enabled(&mut db, env, "Documents", false).unwrap(), 2);
        assert!(!home.0.join(".claude/skills/pdf").exists() && home.0.join(".claude/skills.disabled/pdf").is_dir());
        assert_eq!(sets(&db).unwrap()[0].on, 0);
        assert_eq!(set_enabled(&mut db, env, "Documents", false).unwrap(), 0, "a place already off is left alone");
        assert_eq!(set_enabled(&mut db, env, "Documents", true).unwrap(), 2);
        // A skill moved off and on is a new row of the catalog; the window always passes the id it shows now.
        let docx = id(&db, "docx");
        remove_from_set(&db, "Documents", docx).unwrap();
        assert_eq!(sets(&db).unwrap()[0].members, 2);
        delete_set(&mut db, "Documents").unwrap();
        assert!(sets(&db).unwrap().is_empty());
    }

    #[test]
    fn an_export_is_compared_with_what_is_there_now() {
        let home = Scratch::new("export");
        home.skill(".claude/skills", "pdf");
        home.skill(".claude/skills", "docx");
        let mut db = crate::open_in_memory().unwrap();
        let roots = Roots::under(&home.0);
        crate::refresh_installed(&mut db, &roots, "now").unwrap();
        let home_text = home.0.to_string_lossy().into_owned();
        let exported = export(&db, &home_text, "2026-11-30T10:00:00Z").unwrap();
        assert_eq!((exported.format.as_str(), exported.version, exported.skills.len()), ("aihubbar-skills", 1, 2));
        assert!(exported.skills.iter().all(|skill| skill.install_path.starts_with('~')), "no account name in the file");
        assert_eq!(exported.skills[0].files[0].sha256.len(), 64);
        let text = serde_json::to_string(&exported).unwrap();
        assert!(text.contains("\"installPath\"") && text.contains("\"contentHash\"") && text.contains("\"exportedAt\""), "the Mac's field names");
        let read = read_export(text.as_bytes()).unwrap();
        assert_eq!(read, exported);
        assert_eq!(read_export(b"{\"format\": \"other\", \"version\": 1, \"exportedAt\": \"x\", \"scannerVersion\": 4, \"skills\": []}").unwrap_err().to_string(), "format");

        home.write(".claude/skills/pdf/extra.md", "new file");
        std::fs::remove_dir_all(home.0.join(".claude/skills/docx")).unwrap();
        home.skill(".claude/skills", "notes");
        crate::refresh_installed(&mut db, &roots, "later").unwrap();
        let result = compare(&db, &read, &home_text, "later").unwrap();
        assert_eq!(result.changed.iter().map(|c| (c.name.as_str(), c.files.clone())).collect::<Vec<_>>(), [("pdf", vec!["extra.md".to_owned()])]);
        assert_eq!(result.missing.iter().map(|(name, _)| name.as_str()).collect::<Vec<_>>(), ["docx"]);
        assert_eq!(result.added.iter().map(|(name, _)| name.as_str()).collect::<Vec<_>>(), ["notes"]);
        assert_eq!(result.unchanged, 0);
    }

    #[test]
    fn conflicts_copies_unused_and_context() {
        let home = Scratch::new("order");
        home.skill(".claude/skills", "pdf");
        home.write(".agents/skills/pdf/SKILL.md", "---\nname: pdf\ndescription: Another pdf skill.\n---\nOther.\n");
        home.skill(".cursor/skills", "notes");
        home.skill(".gemini/skills", "notes");
        home.skill(".claude/skills/synced/acct", "account-skill");
        home.write(".claude/skills/long/SKILL.md", &format!("---\nname: long\ndescription: {}\n---\nx\n", "words ".repeat(60)));
        let mut db = crate::open_in_memory().unwrap();
        let roots = Roots::under(&home.0);
        crate::refresh_installed(&mut db, &roots, "2026-11-29T12:00:00Z").unwrap();

        let conflicts = conflicts(&db).unwrap();
        assert_eq!(conflicts.iter().map(|g| (g.name.as_str(), g.versions)).collect::<Vec<_>>(), [("pdf", 2)], "two pdf skills for Cursor, which reads both folders");
        let copies = duplicates(&db).unwrap();
        assert_eq!(copies.iter().map(|g| (g.name.as_str(), g.copies.len())).collect::<Vec<_>>(), [("notes", 2)]);

        home.write(".claude/projects/p/s.jsonl", &line("pdf", "2026-11-29T10:00:00Z"));
        read_usage(&mut db, &roots, std::time::SystemTime::UNIX_EPOCH).unwrap();
        let unused: Vec<String> = unused(&db, "2026-10-30T00:00:00Z").unwrap().into_iter().map(|g| g.name).collect();
        assert_eq!(unused, ["long", "notes"], "pdf was used; the account's skill can't be switched off from here");

        let context = context_costs(&db, "claude").unwrap();
        assert_eq!(context.iter().map(|c| c.name.as_str()).collect::<Vec<_>>(), ["long", "account-skill", "pdf"], "the dearest first; Claude Code's own and the account's");
        assert!(context[1].from_account && !context[0].from_account);
        assert_eq!(context[2].last_used.as_deref(), Some("2026-11-29T10:00:00Z"));
    }
}
