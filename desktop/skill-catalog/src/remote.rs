//! Skills from GitHub repositories (docs/specs/SPEC-skills.md, the Mac's `SkillRemote` / `SkillGitHub`, stage 3 of the
//! catalog). A source is a public repository: the catalog finds every folder with a SKILL.md in its tree at one commit,
//! downloads those folders' files into its own cache, and checks them with the same scanner as installed skills. A
//! remote skill's row has `source = 'github'`, `repo_url`, the folder inside the repository (`repo_path`), the commit
//! and its cache folder as `path`, so a card, a preview, a review and an install read it like any folder. Nothing is
//! run.
//!
//! GitHub is read through `Fetch`: without a token the REST API allows 60 requests an hour and a check costs three
//! (`/repos`, `/commits`, `/git/trees`); the files come from raw.githubusercontent.com, which is not counted. Only
//! https GitHub hosts are read, a redirect elsewhere is not followed, and a token goes to api.github.com only.

use crate::{describe, save_report, shown, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use skill_scanner::{Limits, SCANNER_VERSION};
use std::path::{Path, PathBuf};

pub(crate) const MIGRATION: &str = "
-- Stage 3: GitHub repositories as sources.
CREATE TABLE skill_sources (
    id          INTEGER PRIMARY KEY,
    kind        TEXT NOT NULL DEFAULT 'github',
    owner       TEXT NOT NULL,
    repo        TEXT NOT NULL,
    branch      TEXT,                              -- the default branch, as GitHub said last time
    commit_sha  TEXT,                              -- the commit the catalog holds
    stars       INTEGER,
    license     TEXT,
    official    INTEGER NOT NULL DEFAULT 0,
    added_at    TEXT NOT NULL,
    checked_at  TEXT,
    error       TEXT,                              -- why the last check failed
    UNIQUE (kind, owner, repo)
);
ALTER TABLE skills ADD COLUMN repo_path TEXT;
";

/// Owners whose repositories are marked official: the makers of the agents.
pub const OFFICIAL_OWNERS: [&str; 4] = ["anthropics", "openai", "google-gemini", "cursor"];

/// Suggested when the catalog has no source yet: Anthropic's own skills.
pub const SUGGESTED: [&str; 1] = ["anthropics/skills"];

/// At most this many skills are taken from one repository.
pub const MAX_SKILLS: usize = 300;
/// At most this much is downloaded from one repository at one commit; the skills after it are not taken.
pub const MAX_REPO_BYTES: u64 = 256 * 1024 * 1024;

/// Folders a skill's files are never taken from.
const NOT_WALKED: [&str; 7] = ["node_modules", ".git", "__pycache__", ".venv", "venv", ".tox", "site-packages"];
/// Of those, the ones named in what was left out (bundled dependencies).
const NAMED_SKIPS: [&str; 4] = ["node_modules", ".venv", "venv", "site-packages"];

pub(crate) fn is_official(owner: &str) -> bool {
    OFFICIAL_OWNERS.contains(&owner.to_ascii_lowercase().as_str())
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
pub struct GitHubRepo {
    pub owner: String,
    pub repo: String,
}

impl GitHubRepo {
    pub fn slug(&self) -> String {
        format!("{}/{}", self.owner, self.repo)
    }

    pub fn url(&self) -> String {
        format!("https://github.com/{}/{}", self.owner, self.repo)
    }

    /// `owner/repo`, `github.com/owner/repo`, `https://github.com/owner/repo(.git)(/tree/…)`. Only GitHub's own
    /// characters are let through, so nothing in a typed name can reach the API or the cache path as something else.
    pub fn parse(text: &str) -> Option<GitHubRepo> {
        let mut value = text.trim();
        for prefix in ["https://", "http://", "www."] {
            if value.len() >= prefix.len() && value[..prefix.len()].eq_ignore_ascii_case(prefix) {
                value = &value[prefix.len()..];
            }
        }
        if value.len() >= 11 && value[..11].eq_ignore_ascii_case("github.com/") {
            value = &value[11..];
        } else if value.contains("://") || value.to_ascii_lowercase().contains("github.") {
            return None;
        }
        let parts: Vec<&str> = value.split('/').filter(|part| !part.is_empty()).collect();
        if parts.len() < 2 {
            return None;
        }
        let owner = parts[0];
        let repo = parts[1].strip_suffix(".git").unwrap_or(parts[1]);
        let valid = |name: &str, extra: &str| !name.is_empty() && name.len() <= 100 && !name.starts_with('.') && name.chars().all(|c| c.is_ascii_alphanumeric() || extra.contains(c));
        (valid(owner, "-") && valid(repo, "-_.")).then(|| GitHubRepo { owner: owner.to_owned(), repo: repo.to_owned() })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteSource {
    pub id: i64,
    pub owner: String,
    pub repo: String,
    pub url: String,
    pub branch: Option<String>,
    pub commit_sha: Option<String>,
    pub stars: Option<i64>,
    pub license: Option<String>,
    pub official: bool,
    pub checked_at: Option<String>,
    pub error: Option<String>,
    /// Skills the catalog holds from it now.
    pub skills: i64,
}

impl RemoteSource {
    pub fn repo(&self) -> GitHubRepo {
        GitHubRepo { owner: self.owner.clone(), repo: self.repo.clone() }
    }
}

// MARK: - Sources

pub fn sources(db: &Connection) -> Result<Vec<RemoteSource>> {
    let mut statement = db.prepare(
        "SELECT o.id, o.owner, o.repo, o.branch, o.commit_sha, o.stars, o.license, o.official, o.checked_at, o.error,
                (SELECT count(*) FROM skills s WHERE s.source = 'github' AND s.repo_url = 'https://github.com/' || o.owner || '/' || o.repo)
         FROM skill_sources o ORDER BY o.official DESC, o.owner COLLATE NOCASE, o.repo COLLATE NOCASE",
    )?;
    let rows = statement.query_map([], |row| {
        let (owner, repo): (String, String) = (row.get(1)?, row.get(2)?);
        Ok(RemoteSource {
            id: row.get(0)?,
            url: format!("https://github.com/{owner}/{repo}"),
            owner,
            repo,
            branch: row.get(3)?,
            commit_sha: row.get(4)?,
            stars: row.get(5)?,
            license: row.get(6)?,
            official: row.get(7)?,
            checked_at: row.get(8)?,
            error: row.get(9)?,
            skills: row.get(10)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn add_source(db: &Connection, repo: &GitHubRepo, now: &str) -> Result<i64> {
    db.execute("INSERT OR IGNORE INTO skill_sources (kind, owner, repo, official, added_at) VALUES ('github', ?1, ?2, ?3, ?4)", params![repo.owner, repo.repo, is_official(&repo.owner), now])?;
    Ok(db.query_row("SELECT id FROM skill_sources WHERE kind = 'github' AND owner = ?1 AND repo = ?2", params![repo.owner, repo.repo], |row| row.get(0))?)
}

/// Takes a source out with its skills. Installed copies stay where they are; their updates stop.
pub fn remove_source(db: &mut Connection, id: i64) -> Result<()> {
    let Some(repo) = db.query_row("SELECT owner, repo FROM skill_sources WHERE id = ?1", params![id], |row| Ok(GitHubRepo { owner: row.get(0)?, repo: row.get(1)? })).optional()? else { return Ok(()) };
    let transaction = db.transaction()?;
    transaction.execute("DELETE FROM skills WHERE source = 'github' AND repo_url = ?1", params![repo.url()])?;
    transaction.execute("DELETE FROM skill_sources WHERE id = ?1", params![id])?;
    transaction.commit()?;
    Ok(())
}

pub fn note_failed(db: &Connection, id: i64, error: &str, now: &str) -> Result<()> {
    let error: String = error.chars().take(300).collect();
    db.execute("UPDATE skill_sources SET error = ?2, checked_at = ?3 WHERE id = ?1", params![id, error, now])?;
    Ok(())
}

// MARK: - A repository's tree

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TreeEntry {
    pub path: String,
    /// `blob`, `tree` or `commit` (a submodule).
    pub kind: String,
    /// `100644`, `100755` (executable), `120000` (a link).
    pub mode: String,
    pub size: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteSkill {
    /// The folder inside the repository; empty for a skill at the root.
    pub folder: String,
    /// The files to download: plain files only, relative to `folder`.
    pub files: Vec<TreeEntry>,
    /// Links and anything else left out, relative to `folder`.
    pub left_out: Vec<String>,
    /// Too many files or bytes, or a file that can't be written here: only part is downloaded, and the check says so.
    pub truncated: bool,
}

/// Whether a path from a repository can be a file on this computer as it is: no part Windows refuses (`:`, `*`,
/// `?`, `"`, `<`, `>`, `|`, `\`, control characters, a trailing dot or space, `CON`, `NUL`, `COM1`…). Checked on
/// every system, so the same repository gives the same skills everywhere.
pub(crate) fn portable(path: &str) -> bool {
    const RESERVED: [&str; 22] = ["con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"];
    !path.is_empty()
        && path.split('/').all(|part| {
            let stem = part.split('.').next().unwrap_or_default().to_ascii_lowercase();
            !part.is_empty() && part != "." && part != ".." && !part.ends_with(['.', ' ']) && !RESERVED.contains(&stem.as_str()) && !part.chars().any(|c| c.is_control() || "\\:*?\"<>|".contains(c))
        })
}

/// The skills in a tree: every folder with a SKILL.md, with the files under it. Folders the scanner doesn't walk
/// (`node_modules`, `.git`) are left out, links are never downloaded, and each skill keeps to the scanner's limits.
pub fn remote_skills(tree: &[TreeEntry], limits: Limits) -> Vec<RemoteSkill> {
    let mut folders: Vec<String> = tree
        .iter()
        .filter(|entry| entry.kind == "blob" && (entry.path == "SKILL.md" || entry.path.ends_with("/SKILL.md")))
        .map(|entry| entry.path.strip_suffix("SKILL.md").unwrap_or_default().trim_end_matches('/').to_owned())
        .filter(|folder| !folder.split('/').any(|part| NOT_WALKED[..5].contains(&part)) && (folder.is_empty() || portable(folder)))
        .collect();
    folders.sort();
    // Windows' and the Mac's disks ignore case: `Skill` and `skill` would land in one folder, so only the first is taken.
    let mut seen = std::collections::HashSet::new();
    folders.retain(|folder| seen.insert(folder.to_lowercase()));
    folders.truncate(MAX_SKILLS);

    let mut repo_total: u64 = 0;
    let mut found = Vec::new();
    for folder in folders {
        let prefix = if folder.is_empty() { String::new() } else { format!("{folder}/") };
        let (mut files, mut left_out, mut truncated, mut total) = (Vec::new(), Vec::<String>::new(), false, 0u64);
        let mut names = std::collections::HashSet::new();
        for entry in tree.iter().filter(|entry| entry.path.starts_with(&prefix) && entry.path != folder) {
            let relative = &entry.path[prefix.len()..];
            let parts: Vec<&str> = relative.split('/').collect();
            if parts.iter().any(|part| NOT_WALKED.contains(part)) {
                if let Some(at) = parts.iter().position(|part| NAMED_SKIPS.contains(part)) {
                    let name = format!("{}/", parts[..=at].join("/"));
                    if !left_out.contains(&name) {
                        left_out.push(name);
                    }
                }
                continue;
            }
            if entry.kind != "blob" {
                continue;
            }
            // A link is never downloaded; a second file differing only in case would overwrite the first.
            if entry.mode == "120000" || !names.insert(relative.to_lowercase()) {
                left_out.push(relative.to_owned());
                continue;
            }
            if !portable(relative) {
                left_out.push(relative.to_owned());
                truncated = true;
                continue;
            }
            if files.len() >= limits.max_files || entry.size > limits.max_file_bytes || total + entry.size > limits.max_total_bytes {
                truncated = true;
                continue;
            }
            total += entry.size;
            files.push(TreeEntry { path: relative.to_owned(), ..entry.clone() });
        }
        if repo_total + total > MAX_REPO_BYTES {
            continue;
        }
        repo_total += total;
        found.push(RemoteSkill { folder, files, left_out, truncated });
    }
    found
}

// MARK: - Reading GitHub

/// How GitHub is read: the app goes to the network, the tests read a table. Returns the body and the HTTP status.
pub trait Fetch {
    fn get(&self, url: &str) -> Result<(Vec<u8>, u16)>;
}

pub const API: &str = "https://api.github.com";
pub const RAW: &str = "https://raw.githubusercontent.com";

/// Hosts the app reads from. A redirect anywhere else is not followed.
const HOSTS: [&str; 5] = ["api.github.com", "raw.githubusercontent.com", "github.com", "codeload.github.com", "objects.githubusercontent.com"];

fn host_of(url: &str) -> Option<String> {
    let rest = url.strip_prefix("https://")?;
    let host = rest.split(['/', '?', '#']).next()?;
    (!host.contains('@') && !host.contains(':')).then(|| host.to_ascii_lowercase())
}

/// Whether a request may go to this address: https and a GitHub host.
pub fn allowed(url: &str) -> bool {
    host_of(url).is_some_and(|host| HOSTS.contains(&host.as_str()))
}

/// Whether the person's token rides along to this address: to the API over https, nowhere else.
pub fn gets_token(url: &str) -> bool {
    host_of(url).as_deref() == Some("api.github.com")
}

/// The real network: `ureq` with its own redirects off, so each one is checked against `allowed` here.
pub struct GitHub {
    agent: ureq::Agent,
    token: Option<String>,
}

impl GitHub {
    pub fn new(token: Option<String>) -> GitHub {
        let agent = ureq::Agent::config_builder().http_status_as_error(false).max_redirects(0).timeout_global(Some(std::time::Duration::from_secs(30))).build().into();
        GitHub { agent, token: token.filter(|token| !token.trim().is_empty()) }
    }
}

/// Whether a pasted token can be one: printable ASCII without spaces, as GitHub's tokens are. Anything else is never
/// sent anywhere.
pub fn token_looks_valid(token: &str) -> bool {
    (20..=255).contains(&token.len()) && token.bytes().all(|b| b.is_ascii_graphic())
}

/// What GitHub allows the token an hour (`/rate_limit`, which is not counted itself): the limit, or `bad-token` when
/// GitHub doesn't know it.
pub fn limit(fetch: &dyn Fetch) -> Result<u64> {
    let (body, status) = fetch.get(&format!("{API}/rate_limit"))?;
    match status {
        200 => {}
        401 => return Err("bad-token".into()),
        403 | 429 => return Err("rate-limit".into()),
        status => return Err(format!("HTTP {status}").into()),
    }
    let root: serde_json::Value = serde_json::from_slice(&body).map_err(|_| "unreadable")?;
    Ok(root["resources"]["core"]["limit"].as_u64().unwrap_or(0))
}

impl Fetch for GitHub {
    fn get(&self, url: &str) -> Result<(Vec<u8>, u16)> {
        let mut url = url.to_owned();
        for _ in 0..5 {
            if !allowed(&url) {
                return Err("host".into());
            }
            let mut request = self.agent.get(&url).header("Accept", "application/vnd.github+json").header("X-GitHub-Api-Version", "2022-11-28").header("User-Agent", "AIHubBar");
            if let (Some(token), true) = (&self.token, gets_token(&url)) {
                request = request.header("Authorization", &format!("Bearer {token}"));
            }
            let mut response = request.call().map_err(|_| "network")?;
            let status = response.status().as_u16();
            if matches!(status, 301 | 302 | 303 | 307 | 308) {
                let next = response.headers().get("location").and_then(|value| value.to_str().ok()).ok_or("network")?;
                url = if next.starts_with('/') { format!("https://{}{next}", host_of(&url).unwrap_or_default()) } else { next.to_owned() };
                continue;
            }
            let body = response.body_mut().with_config().limit(Limits::default().max_file_bytes * 16).read_to_vec().map_err(|_| "network")?;
            return Ok((body, status));
        }
        Err("network".into())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Repository {
    pub branch: String,
    pub stars: Option<i64>,
    pub license: Option<String>,
    pub sha: String,
    pub tree: Vec<TreeEntry>,
    pub tree_truncated: bool,
}

fn json(fetch: &dyn Fetch, url: &str) -> Result<serde_json::Value> {
    let (body, status) = fetch.get(url)?;
    match status {
        200 => {}
        404 => return Err("not-found".into()),
        403 | 429 => return Err("rate-limit".into()),
        status => return Err(format!("HTTP {status}").into()),
    }
    serde_json::from_slice(&body).map_err(|_| "unreadable".into())
}

/// Percent-encodes everything but letters, digits and `-._~`: a path part can't become `/`, `?` or `#`.
pub(crate) fn encode(part: &str) -> String {
    part.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// The repository at the tip of its default branch.
pub fn repository(fetch: &dyn Fetch, repo: &GitHubRepo) -> Result<Repository> {
    let meta = json(fetch, &format!("{API}/repos/{}/{}", repo.owner, repo.repo))?;
    if meta["private"].as_bool() == Some(true) {
        return Err("not-found".into());
    }
    let branch = meta["default_branch"].as_str().unwrap_or("main").to_owned();
    let license = meta["license"]["spdx_id"].as_str().filter(|id| *id != "NOASSERTION").map(str::to_owned);
    let commit = json(fetch, &format!("{API}/repos/{}/{}/commits/{}", repo.owner, repo.repo, encode(&branch)))?;
    let sha = commit["sha"].as_str().filter(|sha| sha.len() == 40 && sha.bytes().all(|b| b.is_ascii_hexdigit())).ok_or("unreadable")?.to_owned();
    let tree = json(fetch, &format!("{API}/repos/{}/{}/git/trees/{sha}?recursive=1", repo.owner, repo.repo))?;
    let entries = tree["tree"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|item| {
            Some(TreeEntry { path: item["path"].as_str()?.to_owned(), kind: item["type"].as_str()?.to_owned(), mode: item["mode"].as_str().unwrap_or_default().to_owned(), size: item["size"].as_u64().unwrap_or(0) })
        })
        .collect();
    Ok(Repository { branch, stars: meta["stargazers_count"].as_i64(), license, sha, tree: entries, tree_truncated: tree["truncated"].as_bool().unwrap_or(false) })
}

/// A path inside the cache folder, or None for anything that would leave it.
fn inside(base: &Path, relative: &str) -> Option<PathBuf> {
    (!relative.starts_with('/') && portable(relative)).then(|| relative.split('/').fold(base.to_owned(), |path, part| path.join(part)))
}

/// Downloads one skill's files at a commit into `cache/<owner>/<repo>/<sha>/files/<folder>`. A folder already there
/// from an earlier check of the same commit is used as it is: a marker in `<sha>/done/` (outside the skill, so it is
/// neither checked nor copied) says it was downloaded whole.
pub fn download(fetch: &dyn Fetch, skill: &RemoteSkill, repo: &GitHubRepo, sha: &str, cache: &Path) -> Result<PathBuf> {
    if !sha.bytes().all(|b| b.is_ascii_hexdigit()) || sha.len() != 40 {
        return Err("unreadable".into());
    }
    let commit_folder = cache.join(&repo.owner).join(&repo.repo).join(sha);
    // Beside `files`, not in it: no folder of the repository can share its place.
    let folder = if skill.folder.is_empty() { commit_folder.join("root") } else { inside(&commit_folder.join("files"), &skill.folder).ok_or("path")? };
    // Every character but letters and digits is percent-encoded, so `-` names the root skill and nothing else.
    let marker = if skill.folder.is_empty() { "-".to_owned() } else { skill.folder.bytes().map(|b| if b.is_ascii_alphanumeric() { (b as char).to_string() } else { format!("%{b:02X}") }).collect() };
    let done = commit_folder.join("done").join(marker);
    if done.is_file() {
        return Ok(folder);
    }
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder)?;
    for file in &skill.files {
        let target = inside(&folder, &file.path).ok_or("path")?;
        let repo_path = if skill.folder.is_empty() { file.path.clone() } else { format!("{}/{}", skill.folder, file.path) };
        let encoded: Vec<String> = repo_path.split('/').map(encode).collect();
        let (body, status) = fetch.get(&format!("{RAW}/{}/{}/{sha}/{}", repo.owner, repo.repo, encoded.join("/")))?;
        if status != 200 {
            return Err(if status == 404 { "not-found".into() } else { format!("HTTP {status}").into() });
        }
        if body.len() as u64 > Limits::default().max_file_bytes {
            return Err("too-large".into());
        }
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(&target, &body)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&target, std::fs::Permissions::from_mode(if file.mode == "100755" { 0o755 } else { 0o644 }))?;
        }
    }
    std::fs::create_dir_all(done.parent().unwrap_or(&commit_folder))?;
    std::fs::write(&done, b"")?;
    Ok(folder)
}

// MARK: - Importing what was downloaded

pub struct Downloaded {
    pub folder: String,
    pub cache: PathBuf,
    pub truncated: bool,
}

/// Puts the skills of one commit, already in their cache folders, into the catalog and checks them. The source's
/// rows of older commits leave; a skill whose content didn't change keeps its check.
pub fn import(db: &mut Connection, repo: &GitHubRepo, found: &Repository, skills: &[Downloaded], now: &str) -> Result<usize> {
    let mut loaded = Vec::new();
    for skill in skills {
        let Ok(mut files) = skill_scanner::read_folder(&skill.cache, Limits::default()) else { continue };
        files.truncated |= skill.truncated;
        loaded.push((skill, files));
    }
    let official = is_official(&repo.owner);
    let url = repo.url();
    let transaction = db.transaction()?;
    transaction.execute("DELETE FROM skills WHERE source = 'github' AND repo_url = ?1 AND ifnull(commit_sha, '') <> ?2", params![url, found.sha])?;
    for (skill, files) in &loaded {
        let hash = skill_scanner::content_hash(files);
        let path = shown(&skill.cache);
        let name_folder = if skill.folder.is_empty() { PathBuf::from(&repo.repo) } else { PathBuf::from(&skill.folder) };
        let described = describe(files, &name_folder, None);
        let known: Option<i64> = transaction.query_row("SELECT id FROM skills WHERE repo_url = ?1 AND path = ?2 AND content_hash = ?3", params![url, path, hash], |row| row.get(0)).optional()?;
        let id = match known {
            Some(id) => id,
            None => {
                transaction.execute(
                    "INSERT INTO skills (kind, name, description, source, repo_url, path, commit_sha, content_hash, license, agents, official, stars, updated_at, repo_path)
                     VALUES ('skill', ?1, ?2, 'github', ?3, ?4, ?5, ?6, ?7, '[]', ?8, ?9, ?10, ?11)",
                    params![described.name, described.description, url, path, found.sha, hash, described.license.clone().or_else(|| found.license.clone()), official, found.stars, now, skill.folder],
                )?;
                transaction.last_insert_rowid()
            }
        };
        transaction.execute("UPDATE skills SET stars = ?2, official = ?3 WHERE id = ?1", params![id, found.stars, official])?;
        let checked: bool = transaction.query_row("SELECT EXISTS (SELECT 1 FROM scan_results WHERE skill_id = ?1 AND scanner_version = ?2)", params![id, SCANNER_VERSION], |row| row.get(0))?;
        if !checked {
            save_report(&transaction, id, Some(&found.sha), &skill_scanner::scan(files), now)?;
        }
    }
    transaction.execute(
        "UPDATE skill_sources SET branch = ?3, commit_sha = ?4, stars = ?5, license = ?6, checked_at = ?7, error = NULL, official = ?8 WHERE kind = 'github' AND owner = ?1 AND repo = ?2",
        params![repo.owner, repo.repo, found.branch, found.sha, found.stars, found.license, now, official],
    )?;
    transaction.commit()?;
    Ok(loaded.len())
}

/// Checks one source: a new commit is downloaded and checked, an unchanged one only gets its stars. On failure the
/// reason is kept with the source and returned.
pub fn check(db: &mut Connection, fetch: &dyn Fetch, source: &RemoteSource, cache: &Path, now: &str) -> Result<usize> {
    let repo = source.repo();
    let outcome = (|| -> Result<usize> {
        let found = repository(fetch, &repo)?;
        let mut downloaded = Vec::new();
        for skill in remote_skills(&found.tree, Limits::default()) {
            let folder = download(fetch, &skill, &repo, &found.sha, cache)?;
            downloaded.push(Downloaded { folder: skill.folder.clone(), cache: folder, truncated: skill.truncated || found.tree_truncated });
        }
        import(db, &repo, &found, &downloaded, now)
    })();
    match outcome {
        Ok(count) => {
            prune_cache(db, cache)?;
            Ok(count)
        }
        Err(error) => {
            let reason = reason(&error.to_string());
            note_failed(db, source.id, &reason, now)?;
            Err(reason.into())
        }
    }
}

/// A failure as one of the codes the window explains; anything else (a file or a socket error) is `network`.
pub fn reason(error: &str) -> String {
    if ["not-found", "rate-limit", "unreadable", "path", "too-large", "host", "topic", "bad-token"].contains(&error) || error.starts_with("HTTP ") { error.to_owned() } else { "network".to_owned() }
}

/// The cache folders the catalog still points at: everything else in the cache can go.
fn cache_folders(db: &Connection) -> Result<Vec<String>> {
    Ok(db.prepare("SELECT path FROM skills WHERE source = 'github'")?.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?)
}

/// Deletes downloaded commits the catalog no longer points at.
pub fn prune_cache(db: &Connection, cache: &Path) -> Result<()> {
    let kept = cache_folders(db)?;
    let children = |folder: &Path| -> Vec<PathBuf> { std::fs::read_dir(folder).into_iter().flatten().flatten().map(|entry| entry.path()).filter(|path| path.is_dir()).collect() };
    for owner in children(cache) {
        for repo in children(&owner) {
            for commit in children(&repo) {
                let prefix = shown(&commit);
                if !kept.iter().any(|path| Path::new(path).starts_with(&prefix)) {
                    let _ = std::fs::remove_dir_all(&commit);
                }
            }
            let _ = std::fs::remove_dir(&repo);
        }
        let _ = std::fs::remove_dir(&owner);
    }
    Ok(())
}

/// Where a remote skill's files are now, for a copy the catalog installed from it: its row of the newest commit.
pub(crate) fn remote_folder(db: &Connection, repo_url: &str, repo_path: &str) -> Result<Option<PathBuf>> {
    Ok(db
        .query_row("SELECT path FROM skills WHERE source = 'github' AND repo_url = ?1 AND ifnull(repo_path, '') = ?2 ORDER BY id DESC LIMIT 1", params![repo_url, repo_path], |row| row.get::<_, String>(0))
        .optional()?
        .map(PathBuf::from))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::collections::HashMap;

    fn blob(path: &str, size: u64) -> TreeEntry {
        TreeEntry { path: path.into(), kind: "blob".into(), mode: "100644".into(), size }
    }

    #[test]
    fn a_repository_is_parsed_from_what_people_paste() {
        let repo = |owner: &str, name: &str| Some(GitHubRepo { owner: owner.into(), repo: name.into() });
        assert_eq!(GitHubRepo::parse("anthropics/skills"), repo("anthropics", "skills"));
        assert_eq!(GitHubRepo::parse(" https://github.com/anthropics/skills.git "), repo("anthropics", "skills"));
        assert_eq!(GitHubRepo::parse("github.com/a-b/c_d.e/tree/main/x"), repo("a-b", "c_d.e"));
        assert_eq!(GitHubRepo::parse("HTTPS://WWW.GitHub.com/o/r"), repo("o", "r"));
        for bad in ["", "skills", "https://gitlab.com/o/r", "https://github.example.com/o/r", "o/../r", "o/.r", "o/r?x", "o b/r", "../x/y", "o/r%2F"] {
            assert_eq!(GitHubRepo::parse(bad), None, "{bad}");
        }
        assert_eq!(repo("o", "r").unwrap().url(), "https://github.com/o/r");
    }

    #[test]
    fn the_skills_of_a_tree() {
        let mut tree = vec![
            blob("README.md", 10),
            blob("skills/pdf/SKILL.md", 100),
            blob("skills/pdf/scripts/run.py", 200),
            blob("skills/pdf/node_modules/x/index.js", 1),
            TreeEntry { path: "skills/pdf/link".into(), kind: "blob".into(), mode: "120000".into(), size: 4 },
            blob("skills/pdf/bad:name.txt", 3),
            blob("skills/PDF/SKILL.md", 100),
            blob("node_modules/pkg/SKILL.md", 1),
            blob("skills/big/SKILL.md", 1),
            blob("skills/big/blob.bin", 3 * 1024 * 1024),
            TreeEntry { path: "skills/sub".into(), kind: "commit".into(), mode: "160000".into(), size: 0 },
        ];
        tree.push(blob("SKILL.md", 5));
        let found = remote_skills(&tree, Limits::default());
        let folders: Vec<&str> = found.iter().map(|skill| skill.folder.as_str()).collect();
        assert_eq!(folders, ["", "skills/PDF", "skills/big"], "the root, one of two folders differing in case, no node_modules");
        let root = &found[0];
        assert!(root.files.iter().any(|f| f.path == "skills/pdf/scripts/run.py"), "a root skill holds the whole repository");
        let big = &found[2];
        assert!(big.truncated && big.files.len() == 1, "a file over 2 MB is not downloaded");

        let only = remote_skills(&tree[1..7], Limits::default());
        assert_eq!(only.len(), 1);
        let pdf = &only[0];
        assert_eq!(pdf.folder, "skills/PDF");
    }

    #[test]
    fn a_skill_leaves_out_links_dependencies_and_names_windows_refuses() {
        let tree = [blob("s/SKILL.md", 1), blob("s/run.py", 1), blob("s/node_modules/x/i.js", 1), TreeEntry { path: "s/link".into(), kind: "blob".into(), mode: "120000".into(), size: 1 }, blob("s/a:b.txt", 1), blob("s/CON.txt", 1), blob("s/Run.py", 1)];
        let skill = &remote_skills(&tree, Limits::default())[0];
        assert_eq!(skill.files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["SKILL.md", "run.py"]);
        assert_eq!(skill.left_out, ["node_modules/", "link", "a:b.txt", "CON.txt", "Run.py"]);
        assert!(skill.truncated, "a file that can't be written here makes the check partial");
        assert!(portable("a/b.c") && !portable("a/../b") && !portable("a/b.") && !portable("aux.md") && !portable("a\\b") && !portable(""));
    }

    #[test]
    fn a_token_is_checked_with_the_rate_limit() {
        let mut table = HashMap::new();
        table.insert(format!("{API}/rate_limit"), (br#"{"resources": {"core": {"limit": 5000, "remaining": 4999}}}"#.to_vec(), 200));
        assert_eq!(limit(&Table(table)).unwrap(), 5000);
        let mut table = HashMap::new();
        table.insert(format!("{API}/rate_limit"), (b"{}".to_vec(), 401));
        assert_eq!(limit(&Table(table)).unwrap_err().to_string(), "bad-token");
        assert!(token_looks_valid("github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz"));
        for bad in ["", "short", "ghp_ with a space inside it at all", "ghp_токен_не_ascii_символы_тут"] {
            assert!(!token_looks_valid(bad), "{bad}");
        }
    }

    #[test]
    fn requests_stay_on_github_and_the_token_goes_to_the_api_only() {
        assert!(allowed("https://api.github.com/repos/o/r") && allowed("https://raw.githubusercontent.com/o/r/sha/a"));
        for url in ["http://api.github.com/x", "https://example.com/x", "https://api.github.com.evil.com/x", "https://user@api.github.com/x", "https://api.github.com:444/x"] {
            assert!(!allowed(url), "{url}");
        }
        assert!(gets_token("https://api.github.com/rate_limit"));
        assert!(!gets_token("https://raw.githubusercontent.com/o/r/x") && !gets_token("http://api.github.com/x"));
        assert_eq!(encode("a b/c?d#é"), "a%20b%2Fc%3Fd%23%C3%A9");
    }

    pub(crate) struct Table(pub HashMap<String, (Vec<u8>, u16)>);

    impl Fetch for Table {
        fn get(&self, url: &str) -> Result<(Vec<u8>, u16)> {
            assert!(allowed(url), "{url}");
            Ok(self.0.get(url).cloned().unwrap_or((Vec::new(), 404)))
        }
    }

    pub(crate) const SHA: &str = "0123456789abcdef0123456789abcdef01234567";

    /// GitHub as the tests see it: `o/r` with one skill `skills/demo` at `SHA`.
    pub(crate) fn github(skill_md: &str) -> Table {
        github_at(SHA, skill_md)
    }

    pub(crate) fn github_at(sha: &str, skill_md: &str) -> Table {
        let mut table = HashMap::new();
        let ok = |value: serde_json::Value| (serde_json::to_vec(&value).unwrap(), 200);
        table.insert(format!("{API}/repos/o/r"), ok(serde_json::json!({"default_branch": "main", "stargazers_count": 42, "license": {"spdx_id": "MIT"}, "private": false})));
        table.insert(format!("{API}/repos/o/r/commits/main"), ok(serde_json::json!({"sha": sha})));
        table.insert(
            format!("{API}/repos/o/r/git/trees/{sha}?recursive=1"),
            ok(serde_json::json!({"tree": [
                {"path": "skills/demo/SKILL.md", "type": "blob", "mode": "100644", "size": skill_md.len()},
                {"path": "skills/demo/notes one.md", "type": "blob", "mode": "100644", "size": 5},
            ], "truncated": false})),
        );
        table.insert(format!("{RAW}/o/r/{sha}/skills/demo/SKILL.md"), (skill_md.as_bytes().to_vec(), 200));
        table.insert(format!("{RAW}/o/r/{sha}/skills/demo/notes%20one.md"), (b"notes".to_vec(), 200));
        Table(table)
    }

    pub(crate) struct Scratch(pub PathBuf);

    impl Scratch {
        pub(crate) fn new(name: &str) -> Scratch {
            let path = std::env::temp_dir().join(format!("skill-remote-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            Scratch(path)
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    pub(crate) const DEMO: &str = "---\nname: demo\ndescription: A demo skill from a source.\nlicense: Apache-2.0\n---\n# Demo\n";

    #[test]
    fn a_source_is_downloaded_checked_and_listed() {
        let cache = Scratch::new("check");
        let mut db = crate::open_in_memory().unwrap();
        let id = add_source(&db, &GitHubRepo::parse("o/r").unwrap(), "2026-11-29T10:00:00Z").unwrap();
        assert_eq!(add_source(&db, &GitHubRepo::parse("o/r").unwrap(), "later").unwrap(), id, "added once");
        let source = sources(&db).unwrap().remove(0);
        assert_eq!(check(&mut db, &github(DEMO), &source, &cache.0, "2026-11-29T10:00:00Z").unwrap(), 1);

        let source = &sources(&db).unwrap()[0];
        assert_eq!((source.skills, source.stars, source.commit_sha.as_deref(), source.error.as_deref(), source.official), (1, Some(42), Some(SHA), None, false));
        let (name, license, path, repo_path, verdict): (String, String, String, String, String) = db
            .query_row("SELECT s.name, s.license, s.path, s.repo_path, r.verdict FROM skills s JOIN scan_results r ON r.skill_id = s.id WHERE s.source = 'github'", [], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)))
            .unwrap();
        assert_eq!((name.as_str(), license.as_str(), repo_path.as_str(), verdict.as_str()), ("demo", "Apache-2.0", "skills/demo", "safe"));
        assert!(Path::new(&path).join("notes one.md").is_file() && path.contains(SHA));

        // The same commit again: nothing new downloaded or checked, the stars follow.
        let again = sources(&db).unwrap().remove(0);
        assert_eq!(check(&mut db, &github(DEMO), &again, &cache.0, "2026-11-29T22:00:00Z").unwrap(), 1);
        let rows: i64 = db.query_row("SELECT count(*) FROM skills WHERE source = 'github'", [], |row| row.get(0)).unwrap();
        assert_eq!(rows, 1);

        remove_source(&mut db, id).unwrap();
        assert!(sources(&db).unwrap().is_empty());
        let rows: i64 = db.query_row("SELECT count(*) FROM skills WHERE source = 'github'", [], |row| row.get(0)).unwrap();
        assert_eq!(rows, 0);
        prune_cache(&db, &cache.0).unwrap();
        assert!(!cache.0.join("o").exists(), "the cache follows the catalog");
    }

    #[test]
    fn a_failed_check_is_kept_with_the_source() {
        let cache = Scratch::new("fail");
        let mut db = crate::open_in_memory().unwrap();
        add_source(&db, &GitHubRepo::parse("anthropics/missing").unwrap(), "now").unwrap();
        let source = sources(&db).unwrap().remove(0);
        assert!(source.official, "an agent maker's repository is official");
        assert_eq!(check(&mut db, &Table(HashMap::new()), &source, &cache.0, "now").unwrap_err().to_string(), "not-found");
        assert_eq!(sources(&db).unwrap()[0].error.as_deref(), Some("not-found"));
    }

    #[test]
    fn a_private_or_unreadable_repository_is_refused() {
        let mut table = github(DEMO).0;
        table.insert(format!("{API}/repos/o/r"), (serde_json::to_vec(&serde_json::json!({"private": true})).unwrap(), 200));
        assert_eq!(repository(&Table(table), &GitHubRepo::parse("o/r").unwrap()).unwrap_err().to_string(), "not-found");
        let mut table = github(DEMO).0;
        table.insert(format!("{API}/repos/o/r/commits/main"), (br#"{"sha": "../../etc"}"#.to_vec(), 200));
        assert_eq!(repository(&Table(table), &GitHubRepo::parse("o/r").unwrap()).unwrap_err().to_string(), "unreadable");
        let mut table = github(DEMO).0;
        table.insert(format!("{API}/repos/o/r"), (Vec::new(), 403));
        assert_eq!(repository(&Table(table), &GitHubRepo::parse("o/r").unwrap()).unwrap_err().to_string(), "rate-limit");
    }
}
