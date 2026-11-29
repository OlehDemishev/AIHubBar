//! Finding repositories to add as sources (docs/specs/SPEC-skills.md §4a, the Mac's `SkillSourceFinder`). Three
//! documented, public ways, none needing a token:
//!
//! - **Awesome lists**: the READMEs of a few well-known lists of skills, read as plain Markdown from
//!   raw.githubusercontent.com (not counted against the API's 60 an hour). Every `github.com/<owner>/<repo>` link in a
//!   list item or table row is a candidate; the text after it is its description.
//! - **The official plugin marketplace** `anthropics/claude-plugins-official`: its `.claude-plugin/marketplace.json`
//!   names each plugin's repository in `source`.
//! - **GitHub's repository search** by topic (`topic:agent-skills`): 10 searches a minute without a token, so only on
//!   the person's click.
//!
//! What the lists name is kept as an index in the catalog's file, searched without the network. A candidate is only a
//! suggestion: nothing is added, downloaded or trusted until the person adds it, and then it is checked like any
//! source. Everything a list says is untrusted text: links, HTML, control and invisible characters go, and it is cut.

use crate::remote::{self, encode, Fetch, GitHubRepo, API, RAW};
use crate::Result;
use regex::Regex;
use rusqlite::{params, Connection};
use serde::Serialize;
use std::collections::HashMap;
use std::sync::OnceLock;

pub(crate) const MIGRATION: &str = "
-- The index of open sources: every repository the open lists name, searched without the network.
CREATE TABLE skill_index (
    slug        TEXT PRIMARY KEY COLLATE NOCASE,   -- owner/repo
    owner       TEXT NOT NULL,
    repo        TEXT NOT NULL,
    title       TEXT,
    summary     TEXT,
    lists       TEXT NOT NULL,                     -- the lists that name it, one per line
    paths       TEXT NOT NULL,                     -- folders inside it the lists point at, one per line
    position    INTEGER NOT NULL,                  -- most-named first
    fetched_at  TEXT NOT NULL
);
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Awesome,
    Marketplace,
}

#[derive(Debug, Clone)]
pub struct List {
    pub repo: GitHubRepo,
    /// The file to read, at the default branch (`HEAD`).
    pub file: &'static str,
    pub kind: Kind,
}

/// The lists that are read, the same as the Mac's.
pub fn lists() -> Vec<List> {
    let awesome = ["ComposioHQ/awesome-claude-skills", "VoltAgent/awesome-agent-skills", "travisvn/awesome-claude-skills", "BehiSecc/awesome-claude-skills", "heilcheng/awesome-agent-skills"];
    let mut found: Vec<List> = awesome.iter().filter_map(|slug| GitHubRepo::parse(slug)).map(|repo| List { repo, file: "README.md", kind: Kind::Awesome }).collect();
    found.push(List { repo: GitHubRepo { owner: "anthropics".into(), repo: "claude-plugins-official".into() }, file: ".claude-plugin/marketplace.json", kind: Kind::Marketplace });
    found
}

/// The topics GitHub's search is asked about.
pub const TOPICS: [&str; 2] = ["agent-skills", "claude-skills"];

/// Owners that are GitHub's own pages, not repositories.
const NOT_OWNERS: [&str; 17] = ["user-attachments", "sponsors", "orgs", "topics", "features", "marketplace", "apps", "settings", "login", "about", "pricing", "collections", "trending", "search", "explore", "notifications", "site"];

const MAX_SUMMARY: usize = 200;
pub const MAX_CANDIDATES: usize = 1000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Candidate {
    pub owner: String,
    pub repo: String,
    /// What the first list called it (a skill's or plugin's name), when it differs from the repository.
    pub title: Option<String>,
    pub summary: Option<String>,
    /// The lists that name it, by `owner/repo`.
    pub lists: Vec<String>,
    /// Folders inside it the lists point at (`skills/docx`).
    pub paths: Vec<String>,
    pub stars: Option<i64>,
    pub official: bool,
}

impl Candidate {
    fn new(repo: &GitHubRepo) -> Candidate {
        Candidate { owner: repo.owner.clone(), repo: repo.repo.clone(), title: None, summary: None, lists: Vec::new(), paths: Vec::new(), stars: None, official: remote::is_official(&repo.owner) }
    }

    fn key(&self) -> String {
        format!("{}/{}", self.owner, self.repo).to_lowercase()
    }
}

fn regex(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(pattern).expect("a finder pattern"))
}

/// A list's words as plain text: Markdown links keep their words, images and HTML go, invisible and control
/// characters go, the rest is cut to `limit` characters.
pub fn clean(text: &str, limit: usize) -> Option<String> {
    static IMAGE: OnceLock<Regex> = OnceLock::new();
    static LINK: OnceLock<Regex> = OnceLock::new();
    static TAG: OnceLock<Regex> = OnceLock::new();
    static MARKS: OnceLock<Regex> = OnceLock::new();
    static SPACE: OnceLock<Regex> = OnceLock::new();
    let value = regex(&IMAGE, r"!\[[^\]]*\]\([^)]*\)").replace_all(text, "");
    let value = regex(&LINK, r"\[([^\]]*)\]\([^)]*\)").replace_all(&value, "$1");
    let value = regex(&TAG, r"<[^>]*>").replace_all(&value, "");
    let value = regex(&MARKS, r"[*_`|]+").replace_all(&value, " ");
    let value: String = skill_scanner::text::without_hidden(&value).chars().filter(|c| !c.is_control() && !matches!(*c as u32, 0xAD | 0x34F | 0x17B4 | 0x17B5 | 0x2065 | 0xFE00..=0xFE0F)).collect();
    let value = regex(&SPACE, r"\s+").replace_all(&value, " ");
    let value = value.trim().trim_start_matches(|c: char| "-–—:·".contains(c) || c.is_whitespace()).trim();
    if value.is_empty() {
        return None;
    }
    Some(if value.chars().count() > limit { format!("{}…", value.chars().take(limit - 1).collect::<String>()) } else { value.to_owned() })
}

fn add(found: &mut HashMap<String, Candidate>, order: &mut Vec<String>, repo: &GitHubRepo, title: Option<String>, summary: Option<String>, list: &str, path: Option<&str>) {
    let key = repo.slug().to_lowercase();
    if !found.contains_key(&key) {
        if order.len() >= MAX_CANDIDATES {
            return;
        }
        found.insert(key.clone(), Candidate::new(repo));
        order.push(key.clone());
    }
    let candidate = found.get_mut(&key).expect("just added");
    if candidate.title.is_none() {
        candidate.title = title.filter(|title| title.to_lowercase() != repo.repo.to_lowercase() && title.to_lowercase() != key);
    }
    if candidate.summary.is_none() {
        candidate.summary = summary;
    }
    if !candidate.lists.iter().any(|known| known == list) {
        candidate.lists.push(list.to_owned());
    }
    if let Some(path) = path.and_then(|path| clean(path, 120)) {
        if !candidate.paths.contains(&path) && candidate.paths.len() < 20 {
            candidate.paths.push(path);
        }
    }
}

/// `%20` and the like read as the bytes they stand for; anything else stays as it is.
fn percent_decoded(text: &str) -> String {
    let bytes = text.as_bytes();
    let hex = |b: u8| (b as char).to_digit(16).map(|d| d as u8);
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(high), Some(low)) = (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                out.push(high * 16 + low);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The repositories an awesome list's Markdown links to, in the order they first appear.
pub fn from_markdown(text: &str, list: &GitHubRepo) -> Vec<Candidate> {
    static LINK: OnceLock<Regex> = OnceLock::new();
    let link = regex(&LINK, r"\[([^\]\n]{1,200})\]\(\s*https?://(?:www\.)?github\.com/([A-Za-z0-9-]{1,100})/([A-Za-z0-9._-]{1,100})(?:/tree/[^/\s)]+/([^\s)#?]+))?/?(?:[#?][^)\s]*)?\s*\)");
    let (mut found, mut order) = (HashMap::new(), Vec::new());
    let own = list.slug().to_lowercase();
    for line in text.lines().take(20_000) {
        let trimmed = line.trim();
        // Only list items and table rows: headers, badges and banners are not entries.
        if !(trimmed.starts_with('-') || trimmed.starts_with('*') || trimmed.starts_with('|') || trimmed.starts_with(|c: char| c.is_ascii_digit())) {
            continue;
        }
        let matches: Vec<regex::Captures> = link.captures_iter(line).collect();
        let Some(first) = matches.first() else { continue };
        let after = &line[first.get(0).map_or(0, |m| m.end())..];
        let summary = clean(after.split('|').find(|part| clean(part, MAX_SUMMARY).is_some()).unwrap_or(after), MAX_SUMMARY);
        for (index, captures) in matches.iter().enumerate() {
            let owner = &captures[2];
            let Some(repo) = GitHubRepo::parse(&format!("{owner}/{}", &captures[3])) else { continue };
            if NOT_OWNERS.contains(&owner.to_lowercase().as_str()) || repo.slug().to_lowercase() == own {
                continue;
            }
            let path = captures.get(4).map(|path| percent_decoded(path.as_str()));
            add(&mut found, &mut order, &repo, clean(&captures[1], 80), if index == 0 { summary.clone() } else { None }, &list.slug(), path.as_deref());
        }
    }
    order.into_iter().filter_map(|key| found.remove(&key)).collect()
}

/// `https://github.com/o/r(.git)`, and nothing on another host.
fn github_url(text: &str) -> Option<GitHubRepo> {
    let lower = text.to_lowercase();
    (lower.starts_with("https://github.com/") || lower.starts_with("https://www.github.com/")).then(|| GitHubRepo::parse(text)).flatten()
}

/// The repositories the plugins of a Claude Code marketplace come from. A plugin kept inside the marketplace's own
/// repository (a `./path` source) points at that repository.
pub fn from_marketplace(body: &[u8], list: &GitHubRepo) -> Vec<Candidate> {
    let Ok(root) = serde_json::from_slice::<serde_json::Value>(body) else { return Vec::new() };
    let (mut found, mut order) = (HashMap::new(), Vec::new());
    for plugin in root["plugins"].as_array().into_iter().flatten().take(MAX_CANDIDATES) {
        let (repo, path) = match &plugin["source"] {
            serde_json::Value::String(relative) => (Some(list.clone()), Some(relative.strip_prefix("./").unwrap_or(relative).to_owned())),
            serde_json::Value::Object(source) => match source.get("source").and_then(|kind| kind.as_str()) {
                Some("github") => (source.get("repo").and_then(|repo| repo.as_str()).and_then(GitHubRepo::parse), None),
                Some("url") => (source.get("url").and_then(|url| url.as_str()).and_then(github_url), None),
                Some("git-subdir") => (source.get("url").and_then(|url| url.as_str()).and_then(|url| github_url(url).or_else(|| GitHubRepo::parse(url))), source.get("path").and_then(|path| path.as_str()).map(str::to_owned)),
                _ => (None, None),
            },
            _ => (None, None),
        };
        let Some(repo) = repo.filter(|repo| !NOT_OWNERS.contains(&repo.owner.to_lowercase().as_str())) else { continue };
        let title = plugin["name"].as_str().and_then(|name| clean(name, 80));
        let summary = plugin["description"].as_str().and_then(|text| clean(text, MAX_SUMMARY));
        add(&mut found, &mut order, &repo, title, summary, &list.slug(), path.as_deref());
    }
    order.into_iter().filter_map(|key| found.remove(&key)).collect()
}

/// GitHub's answer to a repository search: public, not archived, not forks.
pub fn from_search(body: &[u8]) -> Vec<Candidate> {
    let Ok(root) = serde_json::from_slice::<serde_json::Value>(body) else { return Vec::new() };
    root["items"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|item| item["private"].as_bool() != Some(true) && item["archived"].as_bool() != Some(true) && item["fork"].as_bool() != Some(true))
        .filter_map(|item| {
            let repo = GitHubRepo::parse(item["full_name"].as_str()?)?;
            Some(Candidate { summary: item["description"].as_str().and_then(|text| clean(text, MAX_SUMMARY)), stars: item["stargazers_count"].as_i64(), ..Candidate::new(&repo) })
        })
        .collect()
}

/// Several lists together: one candidate per repository, named by every list that has it, most-named first, then the
/// official ones, then in the order the lists gave them.
pub fn merge(groups: Vec<Vec<Candidate>>) -> Vec<Candidate> {
    let (mut found, mut order): (HashMap<String, Candidate>, Vec<String>) = (HashMap::new(), Vec::new());
    for candidate in groups.into_iter().flatten() {
        let key = candidate.key();
        match found.get_mut(&key) {
            Some(known) => {
                for list in candidate.lists {
                    if !known.lists.contains(&list) {
                        known.lists.push(list);
                    }
                }
                for path in candidate.paths {
                    if !known.paths.contains(&path) && known.paths.len() < 20 {
                        known.paths.push(path);
                    }
                }
                known.title = known.title.take().or(candidate.title);
                known.summary = known.summary.take().or(candidate.summary);
                known.stars = known.stars.or(candidate.stars);
            }
            None => {
                order.push(key.clone());
                found.insert(key, candidate);
            }
        }
    }
    let mut merged: Vec<(usize, Candidate)> = order.into_iter().enumerate().filter_map(|(position, key)| found.remove(&key).map(|c| (position, c))).collect();
    merged.sort_by(|(pa, a), (pb, b)| b.lists.len().cmp(&a.lists.len()).then(b.official.cmp(&a.official)).then(pa.cmp(pb)));
    merged.into_iter().map(|(_, candidate)| candidate).collect()
}

// MARK: - Reading the lists and searching GitHub

/// One list's candidates, read from raw.githubusercontent.com at its default branch.
pub fn candidates(fetch: &dyn Fetch, list: &List) -> Result<Vec<Candidate>> {
    let file: Vec<String> = list.file.split('/').map(encode).collect();
    let (body, status) = fetch.get(&format!("{RAW}/{}/{}/HEAD/{}", list.repo.owner, list.repo.repo, file.join("/")))?;
    match status {
        200 => {}
        404 => return Err("not-found".into()),
        403 | 429 => return Err("rate-limit".into()),
        status => return Err(format!("HTTP {status}").into()),
    }
    if body.len() > 5_000_000 {
        return Err("too-large".into());
    }
    Ok(match list.kind {
        Kind::Awesome => from_markdown(std::str::from_utf8(&body).map_err(|_| "unreadable")?, &list.repo),
        Kind::Marketplace => from_marketplace(&body, &list.repo),
    })
}

/// GitHub's repository search for a topic, most stars first; `words` narrows it. Costs one of 10 searches a minute.
pub fn search(fetch: &dyn Fetch, topic: &str, words: &str) -> Result<Vec<Candidate>> {
    if !TOPICS.contains(&topic) {
        return Err("topic".into());
    }
    let typed: String = words.chars().filter(|c| !c.is_control()).take(100).collect();
    let typed = typed.trim();
    let query = format!("{}topic:{topic} fork:false archived:false", if typed.is_empty() { String::new() } else { format!("{typed} ") });
    let (body, status) = fetch.get(&format!("{API}/search/repositories?q={}&sort=stars&order=desc&per_page=50", encode(&query)))?;
    match status {
        200 => Ok(from_search(&body)),
        403 | 429 => Err("rate-limit".into()),
        422 => Ok(Vec::new()),
        status => Err(format!("HTTP {status}").into()),
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Gathered {
    pub candidates: usize,
    /// Lists that could not be read, with the reason.
    pub unread: Vec<(String, String)>,
}

/// Reads every list and replaces the index with what they say now. When no list could be read the old index stays.
pub fn refresh_index(db: &mut Connection, fetch: &dyn Fetch, now: &str) -> Result<Gathered> {
    let (mut groups, mut unread) = (Vec::new(), Vec::new());
    for list in lists() {
        match candidates(fetch, &list) {
            Ok(found) => groups.push(found),
            Err(error) => unread.push((list.repo.slug(), remote::reason(&error.to_string()))),
        }
    }
    let merged = merge(groups);
    replace_index(db, &merged, now)?;
    Ok(Gathered { candidates: merged.len(), unread })
}

/// Replaces the index. An empty answer (no list could be read) keeps the old one.
pub fn replace_index(db: &mut Connection, candidates: &[Candidate], now: &str) -> Result<()> {
    if candidates.is_empty() {
        return Ok(());
    }
    let transaction = db.transaction()?;
    transaction.execute("DELETE FROM skill_index", [])?;
    for (position, candidate) in candidates.iter().take(MAX_CANDIDATES * 2).enumerate() {
        transaction.execute(
            "INSERT OR IGNORE INTO skill_index (slug, owner, repo, title, summary, lists, paths, position, fetched_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![format!("{}/{}", candidate.owner, candidate.repo), candidate.owner, candidate.repo, candidate.title, candidate.summary, candidate.lists.join("\n"), candidate.paths.join("\n"), position as i64, now],
        )?;
    }
    transaction.commit()?;
    Ok(())
}

/// When the index was last filled, or None if never.
pub fn index_fetched_at(db: &Connection) -> Result<Option<String>> {
    Ok(db.query_row("SELECT max(fetched_at) FROM skill_index", [], |row| row.get(0))?)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexEntry {
    pub candidate: Candidate,
    /// Already a source: its skills are in the catalog.
    pub source_id: Option<i64>,
    /// Skills the catalog holds from it.
    pub skills: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexPage {
    pub entries: Vec<IndexEntry>,
    /// All matches, of which `entries` are the first.
    pub matches: i64,
    /// Everything in the index.
    pub total: i64,
    pub fetched_at: Option<String>,
}

/// The index matching every word of `query` in its name, title, description or folders; most-named first.
pub fn index(db: &Connection, query: &str, limit: usize) -> Result<IndexPage> {
    let words: Vec<String> = query.to_lowercase().split_whitespace().take(8).map(|word| format!("%{}%", word.replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_"))).collect();
    let filter = if words.is_empty() {
        String::new()
    } else {
        let conditions: Vec<String> = (1..=words.len()).map(|n| format!("(i.slug LIKE ?{n} ESCAPE '\\' OR ifnull(i.title, '') LIKE ?{n} ESCAPE '\\' OR ifnull(i.summary, '') LIKE ?{n} ESCAPE '\\' OR i.paths LIKE ?{n} ESCAPE '\\')")).collect();
        format!("WHERE {}", conditions.join(" AND "))
    };
    let values = rusqlite::params_from_iter(words.iter());
    let total: i64 = db.query_row("SELECT count(*) FROM skill_index", [], |row| row.get(0))?;
    let matches: i64 = db.query_row(&format!("SELECT count(*) FROM skill_index i {filter}"), rusqlite::params_from_iter(words.iter()), |row| row.get(0))?;
    let mut statement = db.prepare(&format!(
        "SELECT i.owner, i.repo, i.title, i.summary, i.lists, i.paths,
                (SELECT o.id FROM skill_sources o WHERE o.kind = 'github' AND lower(o.owner || '/' || o.repo) = lower(i.slug)),
                (SELECT count(*) FROM skills s WHERE s.source = 'github' AND lower(s.repo_url) = lower('https://github.com/' || i.slug))
         FROM skill_index i {filter} ORDER BY i.position LIMIT {}",
        limit.clamp(1, 1000)
    ))?;
    let lines = |text: String| -> Vec<String> { text.split('\n').filter(|line| !line.is_empty()).map(str::to_owned).collect() };
    let entries = statement
        .query_map(values, |row| {
            let repo = GitHubRepo { owner: row.get(0)?, repo: row.get(1)? };
            Ok(IndexEntry { candidate: Candidate { title: row.get(2)?, summary: row.get(3)?, lists: lines(row.get(4)?), paths: lines(row.get(5)?), ..Candidate::new(&repo) }, source_id: row.get(6)?, skills: row.get(7)? })
        })?
        .collect::<rusqlite::Result<_>>()?;
    Ok(IndexPage { entries, matches, total, fetched_at: index_fetched_at(db)? })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote::tests::Table;

    fn list() -> GitHubRepo {
        GitHubRepo::parse("someone/awesome-skills").unwrap()
    }

    #[test]
    fn an_awesome_lists_entries_become_candidates() {
        let text = "\
# Awesome skills [![badge](https://img.shields.io/x)](https://github.com/someone/awesome-skills)
See [the guide](https://github.com/orgs/community/discussions) first.
- [PDF tools](https://github.com/anthropics/skills/tree/main/skills/pdf) - Fill **PDF** forms <b>fast</b>.
- [docx](https://github.com/anthropics/skills/tree/main/skills/docx) — Word files
* [Deploy](https://github.com/acme/deploy-skill) : ships\u{200b} things | MIT |
| [Name](https://github.com/acme/table-skill) | A table row | ★ 12 |
1. [Sponsors](https://github.com/sponsors/someone) give money
- [Self](https://github.com/someone/awesome-skills) the list itself
- [Bad](https://github.com/../x) nothing
";
        let found = from_markdown(text, &list());
        let slugs: Vec<String> = found.iter().map(|c| format!("{}/{}", c.owner, c.repo)).collect();
        assert_eq!(slugs, ["anthropics/skills", "acme/deploy-skill", "acme/table-skill"], "only list items, no GitHub pages, not the list itself");
        let skills = &found[0];
        assert_eq!((skills.title.as_deref(), skills.summary.as_deref()), (Some("PDF tools"), Some("Fill PDF forms fast.")));
        assert_eq!(skills.paths, ["skills/pdf", "skills/docx"]);
        assert!(skills.official && skills.lists == ["someone/awesome-skills"]);
        assert_eq!(found[1].summary.as_deref(), Some("ships things"), "the text up to the next cell, without invisible characters");
        assert_eq!(found[2].summary.as_deref(), Some("A table row"));
    }

    #[test]
    fn a_marketplace_names_its_plugins_repositories() {
        let market = GitHubRepo::parse("anthropics/claude-plugins-official").unwrap();
        let body = serde_json::json!({"plugins": [
            {"name": "inside", "description": "Kept here", "source": "./plugins/inside"},
            {"name": "gh", "source": {"source": "github", "repo": "acme/gh-plugin"}},
            {"name": "url", "source": {"source": "url", "url": "https://github.com/acme/url-plugin.git"}},
            {"name": "elsewhere", "source": {"source": "url", "url": "https://gitlab.com/acme/x"}},
            {"name": "sub", "source": {"source": "git-subdir", "url": "acme/mono", "path": "plugins/sub"}},
            {"name": "npm", "source": {"source": "npm", "package": "x"}},
        ]});
        let found = from_marketplace(&serde_json::to_vec(&body).unwrap(), &market);
        let slugs: Vec<String> = found.iter().map(|c| format!("{}/{}", c.owner, c.repo)).collect();
        assert_eq!(slugs, ["anthropics/claude-plugins-official", "acme/gh-plugin", "acme/url-plugin", "acme/mono"]);
        assert_eq!((found[0].title.as_deref(), found[0].paths.clone()), (Some("inside"), vec!["plugins/inside".to_owned()]));
        assert_eq!(found[3].paths, ["plugins/sub"]);
    }

    #[test]
    fn a_search_keeps_public_repositories_and_the_most_named_come_first() {
        let body = serde_json::json!({"items": [
            {"full_name": "a/one", "description": "One", "stargazers_count": 9},
            {"full_name": "a/fork", "fork": true},
            {"full_name": "a/old", "archived": true},
            {"full_name": "a/private", "private": true},
        ]});
        let found = from_search(&serde_json::to_vec(&body).unwrap());
        assert_eq!((found.len(), found[0].stars), (1, Some(9)));

        let mut once = Candidate::new(&GitHubRepo::parse("x/once").unwrap());
        once.lists = vec!["l1".into()];
        let mut twice = Candidate::new(&GitHubRepo::parse("x/twice").unwrap());
        twice.lists = vec!["l1".into()];
        let mut official = Candidate::new(&GitHubRepo::parse("openai/skills").unwrap());
        official.lists = vec!["l1".into()];
        let mut again = Candidate::new(&GitHubRepo::parse("X/Twice").unwrap());
        again.lists = vec!["l2".into()];
        again.summary = Some("from the second list".into());
        let merged = merge(vec![vec![once, twice, official], vec![again]]);
        let order: Vec<&str> = merged.iter().map(|c| c.repo.as_str()).collect();
        assert_eq!(order, ["twice", "skills", "once"]);
        assert_eq!((merged[0].lists.len(), merged[0].summary.as_deref()), (2, Some("from the second list")));
    }

    #[test]
    fn clean_text_is_plain_and_short() {
        assert_eq!(clean(" — [a](http://x) <i>b</i> `c`\u{202e} ", 200).as_deref(), Some("a b c"));
        assert_eq!(clean(&"x".repeat(300), 10).map(|s| s.chars().count()), Some(10));
        assert_eq!(clean("  |  ", 200), None);
    }

    #[test]
    fn the_index_is_filled_from_the_lists_and_searched_offline() {
        let mut table = std::collections::HashMap::new();
        table.insert(format!("{RAW}/ComposioHQ/awesome-claude-skills/HEAD/README.md"), (b"- [Deploy](https://github.com/acme/deploy-skill) ships things\n- [PDF](https://github.com/anthropics/skills/tree/main/skills/pdf) forms\n".to_vec(), 200));
        table.insert(format!("{RAW}/VoltAgent/awesome-agent-skills/HEAD/README.md"), (b"- [skills](https://github.com/anthropics/skills) official\n".to_vec(), 200));
        table.insert(format!("{RAW}/anthropics/claude-plugins-official/HEAD/.claude-plugin/marketplace.json"), (br#"{"plugins": [{"name": "p", "source": "./plugins/p"}]}"#.to_vec(), 200));
        let mut db = crate::open_in_memory().unwrap();
        assert_eq!(index(&db, "", 100).unwrap(), IndexPage::default());
        let gathered = refresh_index(&mut db, &Table(table), "2026-11-29T12:00:00Z").unwrap();
        assert_eq!((gathered.candidates, gathered.unread.len()), (3, 3), "three lists answered 404");

        let page = index(&db, "", 100).unwrap();
        assert_eq!((page.total, page.matches, page.fetched_at.as_deref()), (3, 3, Some("2026-11-29T12:00:00Z")));
        assert_eq!(page.entries[0].candidate.repo, "skills", "named by two lists, first");
        assert_eq!(index(&db, "ships", 100).unwrap().entries.len(), 1);
        assert_eq!(index(&db, "PDF forms", 100).unwrap().entries.len(), 1, "every word, in the name, the summary or the folders");
        assert_eq!(index(&db, "100%_", 100).unwrap().matches, 0, "LIKE's own characters are only letters here");

        remote::add_source(&db, &GitHubRepo::parse("anthropics/skills").unwrap(), "now").unwrap();
        assert!(index(&db, "skills", 100).unwrap().entries.iter().any(|e| e.candidate.repo == "skills" && e.source_id.is_some()), "a repository already added says so");

        // No list answers: the index stays.
        refresh_index(&mut db, &Table(Default::default()), "later").unwrap();
        assert_eq!(index(&db, "", 100).unwrap().total, 3);
    }

    #[test]
    fn a_github_search_goes_to_the_api_with_the_words_encoded() {
        let url = format!("{API}/search/repositories?q={}&sort=stars&order=desc&per_page=50", encode("pdf tools topic:agent-skills fork:false archived:false"));
        let mut table = std::collections::HashMap::new();
        table.insert(url, (br#"{"items": [{"full_name": "a/pdf", "stargazers_count": 3}]}"#.to_vec(), 200));
        let found = search(&Table(table), "agent-skills", " pdf tools\n").unwrap();
        assert_eq!(found[0].repo, "pdf");
        assert_eq!(search(&Table(Default::default()), "anything", "").unwrap_err().to_string(), "topic");
    }
}
