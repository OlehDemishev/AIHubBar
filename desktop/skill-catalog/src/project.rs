//! What a project is made of, read from its folder on this computer for «Скиллы для проекта» (docs/specs/SPEC-skills.md
//! §4b, the Mac's `SkillProjectStack`): its languages by file count, the tools its files show (Docker, GitHub Actions…)
//! and the packages its manifests name. Only names leave the computer, and only to the person's own model; no file's
//! content is sent, and nothing is run. The model's picks are remembered per project with the stack they were made for.

use crate::ask::{Item, Pick};
use crate::Result;
use regex::Regex;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};

pub(crate) const MIGRATION: &str = "
-- What the person's model picked for a project («Скиллы для проекта»), with the stack it was asked about: the same stack
-- shows the same picks without asking again.
CREATE TABLE llm_project_picks (
    path        TEXT PRIMARY KEY,
    summary     TEXT NOT NULL,
    picks_json  TEXT NOT NULL,
    picked_at   TEXT NOT NULL
);
";

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Stack {
    pub languages: Vec<String>,
    pub tools: Vec<String>,
    pub packages: Vec<String>,
}

const MAX_PACKAGES: usize = 30;
const MAX_FILE_BYTES: u64 = 512 * 1024;
const MAX_ENTRIES: usize = 20_000;
const SKIPPED: [&str; 14] = ["node_modules", "Pods", "build", "Build", "DerivedData", "dist", "target", "vendor", "venv", "__pycache__", "Carthage", "out", "coverage", "SourcePackages"];

fn language_of(extension: &str) -> Option<&'static str> {
    Some(match extension {
        "swift" => "Swift",
        "m" | "mm" => "Objective-C",
        "kt" | "kts" => "Kotlin",
        "java" => "Java",
        "py" => "Python",
        "ts" | "tsx" => "TypeScript",
        "js" | "jsx" | "mjs" => "JavaScript",
        "rs" => "Rust",
        "go" => "Go",
        "rb" => "Ruby",
        "php" => "PHP",
        "cs" => "C#",
        "cpp" | "cc" => "C++",
        "c" | "h" => "C",
        "dart" => "Dart",
        "scala" => "Scala",
        "ex" | "exs" => "Elixir",
        "lua" => "Lua",
        "r" => "R",
        "sql" => "SQL",
        "sh" => "Shell",
        "ps1" => "PowerShell",
        "vue" => "Vue",
        "svelte" => "Svelte",
        "html" => "HTML",
        "css" | "scss" => "CSS",
        "md" => "Markdown",
        "tex" => "LaTeX",
        "ipynb" => "Jupyter",
        "tf" => "Terraform",
        "scad" => "OpenSCAD",
        "fcstd" => "FreeCAD",
        _ => return None,
    })
}

impl Stack {
    pub fn is_empty(&self) -> bool {
        self.languages.is_empty() && self.tools.is_empty() && self.packages.is_empty()
    }

    /// One short paragraph for the model, at most `limit` characters.
    pub fn summary(&self, limit: usize) -> String {
        let mut parts = Vec::new();
        if !self.languages.is_empty() {
            parts.push(format!("Languages: {}.", self.languages.join(", ")));
        }
        if !self.tools.is_empty() {
            parts.push(format!("Tools: {}.", self.tools.join(", ")));
        }
        if !self.packages.is_empty() {
            parts.push(format!("Packages: {}.", self.packages.join(", ")));
        }
        let text = parts.join(" ");
        if text.chars().count() > limit {
            format!("{}…", text.chars().take(limit - 1).collect::<String>())
        } else {
            text
        }
    }

    /// The words the catalog is searched with besides the model's: languages and tools.
    pub fn search_words(&self) -> Vec<String> {
        self.languages.iter().chain(&self.tools).map(|name| name.split(" (").next().unwrap_or(name).to_owned()).take(8).collect()
    }

    /// Reads a project folder: languages from up to 20,000 files four levels deep, manifests at the top and one level
    /// down (a monorepo's parts). Hidden folders, dependencies and build output are not walked, links never followed.
    pub fn read(folder: &Path) -> Stack {
        let mut counts: HashMap<&'static str, usize> = HashMap::new();
        let mut stack = Stack::default();
        let mut seen = 0;
        walk(folder, 0, &mut seen, &mut counts, &mut stack);
        // Markdown counts as a language only when the folder is mostly texts.
        let code: usize = counts.iter().filter(|(language, _)| !["Markdown", "HTML", "CSS"].contains(language)).map(|(_, n)| n).sum();
        if code > 0 && counts.get("Markdown").copied().unwrap_or(0) < code * 3 {
            counts.remove("Markdown");
        }
        let mut languages: Vec<(&str, usize)> = counts.into_iter().collect();
        languages.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
        stack.languages = languages.into_iter().take(5).map(|(language, _)| language.to_owned()).collect();

        let mut places = vec![folder.to_owned()];
        let mut children: Vec<PathBuf> = std::fs::read_dir(folder)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
            .map(|entry| entry.path())
            .filter(|path| path.file_name().is_some_and(|name| !name.to_string_lossy().starts_with('.') && !SKIPPED.contains(&name.to_string_lossy().as_ref())))
            .collect();
        children.sort();
        places.extend(children.into_iter().take(30));
        if folder.join(".github").join("workflows").is_dir() {
            stack.tool("GitHub Actions");
        }
        if folder.join(".gitlab-ci.yml").is_file() {
            stack.tool("GitLab CI");
        }
        for place in &places {
            stack.manifests(place);
        }
        if folder.join("CLAUDE.md").is_file() || folder.join("AGENTS.md").is_file() {
            stack.tool("agent instructions (CLAUDE.md/AGENTS.md)");
        }
        stack.packages.truncate(MAX_PACKAGES);
        stack
    }

    fn tool(&mut self, name: &str) {
        if !self.tools.iter().any(|known| known == name) {
            self.tools.push(name.to_owned());
        }
    }

    fn add(&mut self, names: impl IntoIterator<Item = String>) {
        for name in names {
            let clean: String = name.chars().filter(|c| c.is_alphanumeric() || "@/._-".contains(*c)).take(60).collect();
            if !clean.is_empty() && !self.packages.iter().any(|known| known.eq_ignore_ascii_case(&clean)) {
                self.packages.push(clean);
            }
        }
    }

    fn manifests(&mut self, place: &Path) {
        let text = |name: &str| -> Option<String> {
            let path = place.join(name);
            let meta = std::fs::symlink_metadata(&path).ok()?;
            (meta.is_file() && meta.len() <= MAX_FILE_BYTES).then(|| std::fs::read_to_string(&path).ok()).flatten()
        };
        let json_keys = |text: &str, keys: &[&str]| -> Vec<String> {
            let root: serde_json::Value = serde_json::from_str(text).unwrap_or_default();
            let mut names: Vec<String> = keys.iter().flat_map(|key| root[*key].as_object().map(|map| map.keys().cloned().collect::<Vec<_>>()).unwrap_or_default()).collect();
            names.sort();
            names
        };
        if let Some(json) = text("package.json") {
            self.tool("Node.js");
            self.add(json_keys(&json, &["dependencies", "devDependencies"]));
        }
        if let Some(swift) = text("Package.swift") {
            self.tool("Swift Package Manager");
            self.add(matches(r#"\.package\(\s*(?:name:\s*"[^"]*",\s*)?url:\s*"[^"]*/([^/"]+?)(?:\.git)?""#, &swift));
        }
        if text("project.yml").is_some() {
            self.tool("XcodeGen");
        }
        if let Some(pods) = text("Podfile") {
            self.tool("CocoaPods");
            self.add(matches(r#"pod\s+['"]([^'"]+)['"]"#, &pods));
        }
        if let Some(requirements) = text("requirements.txt") {
            self.add(requirements.lines().filter(|line| !line.starts_with('#') && !line.starts_with('-')).filter_map(|line| line.split(|c: char| "<>=~;[ !#".contains(c)).next().filter(|name| !name.is_empty()).map(str::to_owned)).collect::<Vec<_>>());
        }
        if let Some(pyproject) = text("pyproject.toml") {
            self.tool("Python project");
            self.add(matches(r#"(?m)^\s*"([A-Za-z0-9_.\-]+)[^"]*",?\s*$"#, &pyproject));
        }
        if let Some(cargo) = text("Cargo.toml") {
            self.tool("Cargo");
            self.add(toml_keys(&cargo, &["dependencies", "dev-dependencies", "workspace.dependencies"]));
        }
        if let Some(go) = text("go.mod") {
            self.tool("Go modules");
            self.add(matches(r"(?m)^\s*(?:require\s+)?([a-z0-9.\-]+\.[a-z]+/[^\s]+)\s+v", &go).into_iter().map(|path| path.rsplit('/').next().unwrap_or(&path).to_owned()).collect::<Vec<_>>());
        }
        if let Some(gems) = text("Gemfile") {
            self.tool("Bundler");
            self.add(matches(r#"gem\s+['"]([^'"]+)['"]"#, &gems));
        }
        if let Some(composer) = text("composer.json") {
            self.tool("Composer");
            self.add(json_keys(&composer, &["require"]).into_iter().filter(|name| name != "php").collect::<Vec<_>>());
        }
        if let Some(pubspec) = text("pubspec.yaml") {
            self.tool("Flutter");
            self.add(matches(r"(?m)^  ([a-z0-9_]+):", &pubspec).into_iter().filter(|name| name != "flutter" && name != "sdk").collect::<Vec<_>>());
        }
        for gradle in ["build.gradle", "build.gradle.kts"] {
            if let Some(file) = text(gradle) {
                self.tool("Gradle");
                if file.contains("com.android") {
                    self.tool("Android");
                }
            }
        }
        if text("app.json").is_some_and(|app| app.contains("\"expo\"")) {
            self.tool("Expo");
        }
        if text("tauri.conf.json").is_some() || text("src-tauri/tauri.conf.json").is_some() {
            self.tool("Tauri");
        }
        if text("Dockerfile").is_some() {
            self.tool("Docker");
        }
        if text("docker-compose.yml").is_some() || text("compose.yaml").is_some() {
            self.tool("Docker Compose");
        }
        if text("prisma/schema.prisma").is_some() {
            self.tool("Prisma");
        }
        if text("vercel.json").is_some() {
            self.tool("Vercel");
        }
        if text("firebase.json").is_some() {
            self.tool("Firebase");
        }
        if text("Makefile").is_some() {
            self.tool("Make");
        }
        if std::fs::read_dir(place).into_iter().flatten().flatten().any(|entry| entry.path().extension().is_some_and(|e| e.eq_ignore_ascii_case("sln") || e.eq_ignore_ascii_case("csproj"))) {
            self.tool(".NET");
        }
    }
}

fn walk(folder: &Path, depth: usize, seen: &mut usize, counts: &mut HashMap<&'static str, usize>, stack: &mut Stack) {
    let Ok(entries) = std::fs::read_dir(folder) else { return };
    for entry in entries.flatten() {
        *seen += 1;
        if *seen > MAX_ENTRIES {
            return;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let Ok(kind) = entry.file_type() else { continue };
        if kind.is_symlink() {
            continue;
        }
        let path = entry.path();
        if kind.is_dir() {
            if name.ends_with(".xcodeproj") {
                stack.tool("Xcode");
            }
            if name == "fastlane" {
                stack.tool("fastlane");
            }
            if name == "supabase" {
                stack.tool("Supabase");
            }
            if !SKIPPED.contains(&name.as_str()) && depth + 1 < 4 && !name.ends_with(".xcodeproj") {
                walk(&path, depth + 1, seen, counts, stack);
            }
            continue;
        }
        if let Some(language) = path.extension().and_then(|e| e.to_str()).and_then(|e| language_of(e).or_else(|| language_of(&e.to_ascii_lowercase()))) {
            *counts.entry(language).or_default() += 1;
        }
    }
}

fn matches(pattern: &str, text: &str) -> Vec<String> {
    let Ok(regex) = Regex::new(pattern) else { return Vec::new() };
    regex.captures_iter(text).filter_map(|captures| captures.get(1).map(|m| m.as_str().to_owned())).collect()
}

fn toml_keys(text: &str, sections: &[&str]) -> Vec<String> {
    let mut inside = false;
    let mut keys = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') {
            inside = sections.contains(&trimmed.trim_matches(|c| c == '[' || c == ']' || c == ' '));
            continue;
        }
        if inside {
            if let Some(key) = trimmed.split('=').next().map(str::trim).filter(|key| !key.is_empty() && !key.starts_with('#')) {
                keys.push(key.to_owned());
            }
        }
    }
    keys
}

// MARK: - Remembered picks for a project

#[derive(Serialize, Deserialize)]
struct StoredPick {
    id: String,
    name: String,
    description: String,
    why: String,
}

pub fn save_picks(db: &Connection, picks: &[Pick], path: &str, summary: &str, now: &str) -> Result<()> {
    let stored: Vec<StoredPick> = picks
        .iter()
        .map(|pick| StoredPick {
            id: match (&pick.item.skill, &pick.item.repo) {
                (Some(id), _) => format!("skill:{id}"),
                (_, Some(slug)) => format!("repo:{slug}"),
                _ => String::new(),
            },
            name: pick.item.name.clone(),
            description: pick.item.description.clone(),
            why: pick.why.clone(),
        })
        .collect();
    db.execute("INSERT OR REPLACE INTO llm_project_picks (path, summary, picks_json, picked_at) VALUES (?1, ?2, ?3, ?4)", params![path, summary, serde_json::to_string(&stored)?, now])?;
    Ok(())
}

/// The remembered picks for a project, when they were made for this same stack. A skill that left the catalog is
/// dropped; the others show the catalog's verdict as it is now.
pub fn remembered(db: &Connection, path: &str, summary: &str) -> Result<Option<(Vec<Pick>, String)>> {
    let Some((json, at)) = db.query_row("SELECT picks_json, picked_at FROM llm_project_picks WHERE path = ?1 AND summary = ?2", params![path, summary], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))).optional()? else { return Ok(None) };
    let Ok(stored) = serde_json::from_str::<Vec<StoredPick>>(&json) else { return Ok(None) };
    let mut picks = Vec::new();
    for item in stored {
        if let Some(id) = item.id.strip_prefix("skill:").and_then(|id| id.parse::<i64>().ok()) {
            let verdict: Option<String> = db.query_row("SELECT effective FROM scan_results WHERE skill_id = ?1", params![id], |row| row.get(0)).optional()?;
            let Some(verdict) = verdict else { continue };
            picks.push(Pick { item: Item { skill: Some(id), repo: None, name: item.name, description: item.description, verdict: Some(verdict), excerpt: String::new() }, why: item.why });
        } else if let Some(slug) = item.id.strip_prefix("repo:").and_then(crate::remote::GitHubRepo::parse).map(|repo| repo.slug()) {
            picks.push(Pick { item: Item { skill: None, repo: Some(slug), name: item.name, description: item.description, verdict: None, excerpt: String::new() }, why: item.why });
        }
    }
    Ok(Some((picks, at)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::local::tests::Scratch;

    #[test]
    fn a_projects_stack_is_read_from_names_only() {
        let home = Scratch::new("stack");
        for (path, text) in [
            ("app/src/main.rs", "fn main() {}"),
            ("app/src/lib.rs", ""),
            ("app/Cargo.toml", "[package]\nname = \"app\"\n\n[dependencies]\nserde = \"1\"\ntauri = { version = \"2\" }\n# note\n\n[dev-dependencies]\ninsta = \"1\"\n"),
            ("web/package.json", r#"{"dependencies": {"react": "19", "vite": "6"}, "devDependencies": {"vitest": "3"}}"#),
            ("web/index.ts", ""),
            ("web/node_modules/huge/index.js", ""),
            ("README.md", "# Project\nSECRET=do-not-send"),
            ("Dockerfile", "FROM rust"),
            (".github/workflows/ci.yml", "on: push"),
            ("CLAUDE.md", "rules"),
            (".hidden/x.py", ""),
            ("a/b/c/d/deep.go", ""),
        ] {
            home.write(path, text);
        }
        let stack = Stack::read(&home.0);
        assert_eq!(stack.languages, ["Rust", "TypeScript"], "no node_modules, hidden folders or files five levels down; Markdown is not code here");
        assert!(stack.tools.iter().any(|t| t == "Cargo") && stack.tools.iter().any(|t| t == "Node.js") && stack.tools.iter().any(|t| t == "Docker"));
        assert!(stack.tools.iter().any(|t| t == "GitHub Actions") && stack.tools.iter().any(|t| t.starts_with("agent instructions")));
        assert_eq!(stack.packages, ["serde", "tauri", "insta", "react", "vite", "vitest"]);
        let summary = stack.summary(440);
        assert!(summary.starts_with("Languages: Rust, TypeScript. Tools: ") && !summary.contains("SECRET") && !summary.contains("do-not-send"));
        assert_eq!(stack.search_words()[..2], ["Rust".to_owned(), "TypeScript".to_owned()]);
        assert!(Stack::read(&home.0.join("nothing-here")).is_empty());
    }

    #[test]
    fn picks_are_remembered_for_the_same_stack() {
        let db = crate::open_in_memory().unwrap();
        db.execute("INSERT INTO skills (id, name, source, path, content_hash, updated_at) VALUES (7, 'pdf', 'local', '/p', 'h', 'now')", []).unwrap();
        db.execute("INSERT INTO scan_results (skill_id, scanner_version, risk_score, verdict, findings_json, scanned_at, effective) VALUES (7, 4, 13, 'review', '{}', 'now', 'review')", []).unwrap();
        let skill = Pick { item: Item { skill: Some(7), repo: None, name: "pdf".into(), description: "PDF".into(), verdict: Some("safe".into()), excerpt: String::new() }, why: "fits".into() };
        let gone = Pick { item: Item { skill: Some(99), ..skill.item.clone() }, why: "left".into() };
        let repo = Pick { item: Item { skill: None, repo: Some("acme/x".into()), name: "acme/x".into(), description: String::new(), verdict: None, excerpt: String::new() }, why: "repo".into() };
        save_picks(&db, &[skill, gone, repo], "C:/p", "Languages: Rust.", "2026-11-29T12:00:00Z").unwrap();
        let (picks, at) = remembered(&db, "C:/p", "Languages: Rust.").unwrap().unwrap();
        assert_eq!(at, "2026-11-29T12:00:00Z");
        assert_eq!(picks.iter().map(|p| (p.item.name.as_str(), p.item.verdict.as_deref())).collect::<Vec<_>>(), [("pdf", Some("review")), ("acme/x", None)], "today's verdict; a skill that left is dropped");
        assert!(remembered(&db, "C:/p", "Languages: Go.").unwrap().is_none(), "a changed stack asks again");
    }
}
