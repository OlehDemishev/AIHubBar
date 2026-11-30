//! The «Skills Catalog» window: every skill and plugin installed for Claude Code, Codex, Cursor and Gemini CLI in
//! one list, each with the scanner's verdict (`skill-scanner`, `skill-catalog`): search, filters, and a card with
//! the findings, the files and their text; installing, removing and updating through `manage`; GitHub repositories as
//! sources (`remote`), downloaded into the catalog's own cache. Nothing from a skill is ever run.

use claudepult_core::paths;
use serde::Serialize;
use skill_catalog::manage::{self, Done, FileDiff, LogRow, Plan, UpdateRow};
use skill_catalog::finder::{self, Candidate, Gathered, IndexPage};
use skill_catalog::remote::{self, GitHubRepo, RemoteSource};
use skill_catalog::{Card, Connection, Env, Filters, Preview, Refreshed, Roots, SearchResult};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_notification::NotificationExt;
use tauri::{AppHandle, Manager};

fn text(app: &AppHandle, key: &str) -> String {
    skill_catalog::texts::text(crate::language(app), key)
}

/// The tray menu's line.
pub(crate) fn menu_title(app: &AppHandle) -> String {
    text(app, "tray.item")
}

/// The folders the agents load skills from, with the projects folder of the current profile.
fn roots(app: &AppHandle) -> Roots {
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    let projects = app.state::<crate::AppState>().settings.lock().unwrap().projects_dir();
    Roots { home, claude_dir: paths::claude_dir(), codex_dir: paths::codex_dir(), projects_dir: projects.or_else(|| Some(paths::default_projects_dir())) }.or_test_home()
}

/// Opens (or brings forward) the window.
pub(crate) fn show(app: &AppHandle) {
    if let Some(panel) = app.get_webview_window("panel") {
        let _ = panel.hide();
    }
    if let Some(window) = app.get_webview_window("skills") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let title = format!("{} — {}", claudepult_core::APP_NAME, text(app, "window.title"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let _ = tauri::WebviewWindowBuilder::new(&app, "skills", tauri::WebviewUrl::App("skills.html".into())).title(title).inner_size(1040.0, 680.0).min_inner_size(820.0, 480.0).center().build();
    });
}

#[tauri::command]
pub fn open_skills(app: AppHandle) {
    show(&app);
}

/// The module's own texts in the interface language (`ui/skills-i18n/`), English where it has none.
#[tauri::command]
pub fn skills_texts(app: AppHandle) -> serde_json::Map<String, serde_json::Value> {
    skill_catalog::texts::texts(crate::language(&app))
}

/// The catalog's file is opened for each question and read off the window's thread: a file's text or a folder's
/// listing takes a moment.
async fn with_catalog<T: Send + 'static>(work: impl FnOnce(&mut Connection) -> skill_catalog::Result<T> + Send + 'static) -> Result<T, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut db = skill_catalog::open(&Roots::database(paths::skills_db()))?;
        work(&mut db)
    })
    .await
    .map_err(|error| error.to_string())?
    .map_err(|error| error.to_string())
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillsRefresh {
    refreshed: Refreshed,
    /// The home folder, for showing paths as `~/…`.
    home: String,
}

/// Looks through the agents' folders and checks what is new or changed.
#[tauri::command]
pub async fn skills_refresh(app: AppHandle) -> Result<SkillsRefresh, String> {
    let roots = roots(&app);
    let home = roots.home.to_string_lossy().into_owned();
    with_catalog(move |db| {
        let refreshed = skill_catalog::refresh_installed(db, &roots, &skill_catalog::now())?;
        if refreshed.scanned > 0 || refreshed.removed > 0 {
            eprintln!("skills: {} found, {} checked, {} gone", refreshed.found, refreshed.scanned, refreshed.removed);
        }
        Ok(SkillsRefresh { refreshed, home })
    })
    .await
}

#[tauri::command]
pub async fn skills_search(filters: Filters) -> Result<SearchResult, String> {
    with_catalog(move |db| skill_catalog::search(db, &filters)).await
}

#[tauri::command]
pub async fn skills_card(id: i64) -> Result<Option<Card>, String> {
    with_catalog(move |db| skill_catalog::card(db, id)).await
}

/// One of a skill's own files as text; the catalog refuses any other path.
#[tauri::command]
pub async fn skills_preview(id: i64, file: String) -> Result<Option<Preview>, String> {
    with_catalog(move |db| skill_catalog::preview(db, id, &file)).await
}

/// «Show in folder»: only a folder the catalog itself lists as an installed skill, never a path from the page.
#[tauri::command]
pub async fn skills_show_folder(id: i64, place: usize) -> Result<(), String> {
    let path = with_catalog(move |db| Ok(skill_catalog::card(db, id)?.and_then(|card| card.places.get(place).map(|place| place.install_path.clone())))).await?.ok_or("no such place")?;
    crate::projects::open_with_system(std::ffi::OsStr::new(&path))
}

// MARK: - Installing, removing, updating (stage 5)

/// Where what is taken out of an agent's folder is kept: beside the catalog's file.
fn backups() -> std::path::PathBuf {
    Roots::database(paths::skills_db()).with_file_name("backups")
}

/// The catalog's file and the place the work happens, for a step that may write into an agent's folder. Each such
/// step checks for itself what it may touch (`skill_catalog::manage`); a path from the page is never trusted.
async fn with_env<T: Send + 'static>(app: &AppHandle, work: impl FnOnce(&mut Connection, Env) -> skill_catalog::Result<T> + Send + 'static) -> Result<T, String> {
    let roots = roots(app);
    with_catalog(move |db| {
        let (backups, now) = (backups(), skill_catalog::now());
        work(db, Env { roots: &roots, backups: &backups, now: &now })
    })
    .await
}

/// «Add a folder…»: the person picks a folder with a skill; it is checked and listed, installed nowhere.
#[tauri::command]
pub async fn skills_add_folder(app: AppHandle) -> Result<Option<i64>, String> {
    let mut dialog = app.dialog().file().set_title(text(&app, "action.addFolder").trim_end_matches('…'));
    if let Some(window) = app.get_webview_window("skills") {
        dialog = dialog.set_parent(&window);
    }
    let Some(folder) = dialog.blocking_pick_folder().and_then(|folder| folder.into_path().ok()) else { return Ok(None) };
    with_catalog(move |db| Ok(Some(manage::import_folder(db, &folder, &skill_catalog::now())?))).await
}

#[tauri::command]
pub async fn skills_forget(id: i64) -> Result<bool, String> {
    with_catalog(move |db| manage::forget(db, id)).await
}

#[tauri::command]
pub async fn skills_plan_install(app: AppHandle, id: i64, agent: String) -> Result<Plan, String> {
    with_env(&app, move |db, env| manage::plan_install(db, env, id, &agent)).await
}

/// Installs what the person confirmed: the hash is the one their plan showed.
#[tauri::command]
pub async fn skills_install(app: AppHandle, id: i64, agent: String, content_hash: String, acknowledged: bool) -> Result<Done, String> {
    let done = with_env(&app, move |db, env| manage::install(db, env, id, &agent, &content_hash, acknowledged)).await?;
    eprintln!("skills: installed {}", done.install_path);
    Ok(done)
}

#[tauri::command]
pub async fn skills_remove(app: AppHandle, install_path: String) -> Result<Done, String> {
    let done = with_env(&app, move |db, env| manage::remove(db, env, &install_path)).await?;
    eprintln!("skills: removed {}", done.install_path);
    Ok(done)
}

#[tauri::command]
pub async fn skills_set_enabled(app: AppHandle, install_path: String, on: bool) -> Result<Done, String> {
    with_env(&app, move |db, env| manage::set_enabled(db, env, &install_path, on)).await
}

#[tauri::command]
pub async fn skills_journal() -> Result<Vec<LogRow>, String> {
    with_catalog(|db| manage::journal(db, 200)).await
}

#[tauri::command]
pub async fn skills_restore(app: AppHandle, journal_id: i64) -> Result<Done, String> {
    with_env(&app, move |db, env| manage::restore(db, env, journal_id)).await
}

#[tauri::command]
pub async fn skills_updates() -> Result<Vec<UpdateRow>, String> {
    with_catalog(|db| manage::updates(db)).await
}

#[derive(Serialize)]
pub struct UpdatePlan {
    plan: Plan,
    changes: Vec<FileDiff>,
}

/// What bringing the newer version in would do, with what it changes line by line.
#[tauri::command]
pub async fn skills_plan_update(app: AppHandle, install_path: String) -> Result<UpdatePlan, String> {
    with_env(&app, move |db, env| Ok(UpdatePlan { plan: manage::plan_update(db, env, &install_path)?, changes: manage::diff(db, &install_path)? })).await
}

#[tauri::command]
pub async fn skills_update(app: AppHandle, install_path: String, content_hash: String, acknowledged: bool) -> Result<Done, String> {
    let done = with_env(&app, move |db, env| manage::update(db, env, &install_path, &content_hash, acknowledged)).await?;
    eprintln!("skills: updated {}", done.install_path);
    Ok(done)
}

// MARK: - Sources: GitHub repositories (stage 3)

/// GitHub as the person reaches it: with their token when they signed in («Вход в GitHub»), else without one.
fn github() -> remote::GitHub {
    remote::GitHub::new(claudepult_core::keys::read(GITHUB_KEY))
}

/// The token's name in Credential Manager: «ClaudePult API key/github-skills», as the Mac's Keychain account.
const GITHUB_KEY: &str = "github-skills";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GitHubState {
    /// This system has somewhere to keep a token (Windows: Credential Manager).
    available: bool,
    signed_in: bool,
    /// What GitHub allows the token an hour; none while unknown.
    limit: Option<u64>,
}

/// Signed in or not, and what GitHub allows the token now (`/rate_limit` is not counted against it).
#[tauri::command]
pub async fn skills_github_state() -> Result<GitHubState, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let token = claudepult_core::keys::read(GITHUB_KEY);
        let limit = token.as_ref().and_then(|token| remote::limit(&remote::GitHub::new(Some(token.clone()))).ok());
        GitHubState { available: claudepult_core::keys::available(), signed_in: token.is_some(), limit }
    })
    .await
    .map_err(|error| error.to_string())
}

/// Checks a token with GitHub and keeps it in Credential Manager. It is never logged or written to a file.
#[tauri::command]
pub async fn skills_github_sign_in(token: String) -> Result<u64, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let token = token.trim().to_owned();
        if !remote::token_looks_valid(&token) {
            return Err("bad-token".to_owned());
        }
        let limit = remote::limit(&remote::GitHub::new(Some(token.clone()))).map_err(|error| remote::reason(&error.to_string()))?;
        claudepult_core::keys::save(GITHUB_KEY, &token).map_err(|_| "keychain".to_owned())?;
        eprintln!("skills: signed in to GitHub, {limit} requests an hour");
        Ok(limit)
    })
    .await
    .map_err(|error| error.to_string())?
}

#[tauri::command]
pub fn skills_github_sign_out() -> Result<(), String> {
    claudepult_core::keys::delete(GITHUB_KEY).map_err(|error| error.to_string())
}

/// GitHub's page for a new fine-grained token: public repositories only, no permissions.
#[tauri::command]
pub fn skills_github_new_token() -> Result<(), String> {
    crate::projects::open_with_system("https://github.com/settings/personal-access-tokens/new".as_ref())
}

/// Where downloaded skills are kept: one folder per repository and commit.
fn remote_cache() -> std::path::PathBuf {
    Roots::database(paths::skills_db()).with_file_name("remote")
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SourcesView {
    sources: Vec<RemoteSource>,
    /// Offered while there is no source yet.
    suggested: Vec<&'static str>,
}

#[tauri::command]
pub async fn skills_sources() -> Result<SourcesView, String> {
    with_catalog(|db| {
        let sources = remote::sources(db)?;
        let suggested = if sources.is_empty() { remote::SUGGESTED.to_vec() } else { Vec::new() };
        Ok(SourcesView { sources, suggested })
    })
    .await
}

/// Checks one source now: its newest commit downloaded and checked. The reason of a failure stays with the source.
fn check_source(db: &mut Connection, source: &RemoteSource) -> skill_catalog::Result<usize> {
    let count = remote::check(db, &github(), source, &remote_cache(), &skill_catalog::now());
    match &count {
        Ok(count) => eprintln!("skills: {} at {}: {count} skills", source.repo().slug(), remote::sources(db)?.iter().find(|s| s.id == source.id).and_then(|s| s.commit_sha.as_deref()).map(|sha| &sha[..7]).unwrap_or("?")),
        Err(error) => eprintln!("skills: checking {} failed: {error}", source.repo().slug()),
    }
    count
}

/// Adds a repository by `owner/repo` or its address and checks it at once. A refusal is a code: `repo` for what is
/// not a GitHub repository, else the check's reason.
#[tauri::command]
pub async fn skills_add_source(text: String) -> Result<i64, String> {
    let repo = GitHubRepo::parse(&text).ok_or("repo")?;
    with_catalog(move |db| {
        let id = remote::add_source(db, &repo, &skill_catalog::now())?;
        if let Some(source) = remote::sources(db)?.into_iter().find(|source| source.id == id) {
            check_source(db, &source)?;
        }
        Ok(id)
    })
    .await
}

/// Checks one source, or every one when `id` is none.
#[tauri::command]
pub async fn skills_check_sources(id: Option<i64>) -> Result<(), String> {
    with_catalog(move |db| {
        let mut failed = None;
        for source in remote::sources(db)?.into_iter().filter(|source| id.is_none_or(|id| source.id == id)) {
            if let Err(error) = check_source(db, &source) {
                failed.get_or_insert(error);
            }
        }
        failed.map_or(Ok(()), Err)
    })
    .await
}

/// Takes a source out with its skills; copies installed from it stay, their updates stop.
#[tauri::command]
pub async fn skills_remove_source(id: i64) -> Result<(), String> {
    with_catalog(move |db| {
        remote::remove_source(db, id)?;
        remote::prune_cache(db, &remote_cache())
    })
    .await
}

/// Opens a source's page on GitHub: only a repository the catalog holds, at its github.com address.
#[tauri::command]
pub async fn skills_open_source(id: i64) -> Result<(), String> {
    let url = with_catalog(move |db| Ok(remote::sources(db)?.into_iter().find(|source| source.id == id).map(|source| source.url))).await?.ok_or("missing")?;
    crate::projects::open_with_system(url.as_ref())
}

// MARK: - Finding sources: the open lists' index and GitHub's search

/// The index of what the open lists name, searched without the network.
#[tauri::command]
pub async fn skills_index(query: String) -> Result<IndexPage, String> {
    with_catalog(move |db| finder::index(db, &query, 100)).await
}

/// Reads the open lists again (six files from raw.githubusercontent.com, not counted by GitHub's API limit).
#[tauri::command]
pub async fn skills_refresh_index() -> Result<Gathered, String> {
    with_catalog(|db| refresh_index(db)).await
}

fn refresh_index(db: &mut Connection) -> skill_catalog::Result<Gathered> {
    let gathered = finder::refresh_index(db, &github(), &skill_catalog::now())?;
    eprintln!("skills: {} candidate sources, {} lists unread", gathered.candidates, gathered.unread.len());
    Ok(gathered)
}

/// GitHub's repository search for a topic, only on a click: 10 searches a minute without a token.
#[tauri::command]
pub async fn skills_search_github(topic: String, words: String) -> Result<Vec<Candidate>, String> {
    tauri::async_runtime::spawn_blocking(move || finder::search(&github(), &topic, &words).map_err(|error| remote::reason(&error.to_string())))
        .await
        .map_err(|error| error.to_string())?
}

/// Opens a repository's page: only `https://github.com/<owner>/<repo>`, built from a name GitHub would accept.
#[tauri::command]
pub fn skills_open_repo(slug: String) -> Result<(), String> {
    let repo = GitHubRepo::parse(&slug).ok_or("repo")?;
    crate::projects::open_with_system(repo.url().as_ref())
}

/// The index is read from the lists twice a day by itself; nothing of the repositories themselves is downloaded.
fn refresh_stale_index() {
    let Ok(mut db) = skill_catalog::open(&Roots::database(paths::skills_db())) else { return };
    let stale = chrono::Utc::now() - chrono::Duration::hours(12);
    let fetched = finder::index_fetched_at(&db).ok().flatten().and_then(|at| chrono::DateTime::parse_from_rfc3339(&at).ok());
    if fetched.is_none_or(|at| at < stale) {
        let _ = refresh_index(&mut db);
    }
}

/// Sources not checked for 12 hours are checked: each check costs three of the 60 API requests GitHub allows an
/// hour without a token, so twice a day is the most it does by itself.
fn check_stale_sources() {
    let Ok(mut db) = skill_catalog::open(&Roots::database(paths::skills_db())) else { return };
    let Ok(sources) = remote::sources(&db) else { return };
    let stale = chrono::Utc::now() - chrono::Duration::hours(12);
    for source in sources {
        let checked = source.checked_at.as_deref().and_then(|at| chrono::DateTime::parse_from_rfc3339(at).ok());
        if checked.is_none_or(|at| at < stale) {
            let _ = check_source(&mut db, &source);
        }
    }
}

/// A minute after the start and then every six hours: the sources not checked for 12 hours are checked and the open
/// lists' index read again when it is 12 hours old, then a
/// notification for each installed skill whose source has a newer version the person was not told about yet.
/// Nothing is updated by itself.
pub fn start_update_watch(app: AppHandle) {
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_secs(60));
        loop {
            check_stale_sources();
            refresh_stale_index();
            let fresh = skill_catalog::open(&Roots::database(paths::skills_db())).and_then(|db| manage::updates_to_announce(&db));
            match fresh {
                Ok(fresh) => {
                    for update in fresh {
                        let verdict = text(&app, &format!("verdict.{}", update.verdict));
                        let title = text(&app, "notify.updateTitle").replace("%1", &update.name);
                        let body = text(&app, "notify.updateBody").replace("%1", &verdict);
                        let _ = app.notification().builder().title(title).body(body).show();
                    }
                }
                Err(error) => eprintln!("skills: updates not checked: {error}"),
            }
            std::thread::sleep(std::time::Duration::from_secs(6 * 60 * 60));
        }
    });
}

// MARK: - The LLM review (stage 6)

/// The interface language's English name, for the reviewer's explanations.
fn language_name(code: &str) -> &'static str {
    match code {
        "ru" => "Russian",
        "uk" => "Ukrainian",
        "de" => "German",
        "fr" => "French",
        "es" => "Spanish",
        "pt-BR" => "Brazilian Portuguese",
        "it" => "Italian",
        "pl" => "Polish",
        "ja" => "Japanese",
        "ko" => "Korean",
        "id" => "Indonesian",
        "ar" => "Arabic",
        _ => "English",
    }
}

/// Who reviews: Claude Code when it is installed (the person's subscription, no key), else the Anthropic API with
/// the key kept in Settings → «Сервисы AI».
enum Reviewer {
    ClaudeCode(std::path::PathBuf),
    Api(String),
}

impl Reviewer {
    fn find() -> Option<Reviewer> {
        if let Some(program) = claudepult_core::command::find("claude") {
            return Some(Reviewer::ClaudeCode(program));
        }
        claudepult_core::keys::read("anthropic").filter(|key| !key.trim().is_empty()).map(Reviewer::Api)
    }

    fn via(&self) -> &'static str {
        match self {
            Reviewer::ClaudeCode(_) => "claude-code",
            Reviewer::Api(_) => "api",
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewState {
    review: Option<skill_catalog::review::LlmReview>,
    /// `claude-code`, `api`, or none when nothing can review.
    via: Option<&'static str>,
    /// About how many tokens of the skill would be sent.
    tokens: usize,
    incomplete: bool,
}

/// What the card shows: the remembered review in the interface language, and what asking would send.
#[tauri::command]
pub async fn skills_review_state(app: AppHandle, id: i64) -> Result<ReviewState, String> {
    let language = crate::language(&app);
    let via = Reviewer::find().map(|reviewer| reviewer.via());
    with_catalog(move |db| {
        let Some((hash, request)) = skill_catalog::review::prepare(db, id, language_name(language))? else { return Err("missing".into()) };
        Ok(ReviewState { review: skill_catalog::review::cached(db, &hash, language)?, via, tokens: (request.system.len() + request.user.len()) / 4, incomplete: request.incomplete })
    })
    .await
}

/// Asks the model, reads its answer strictly, remembers it by content. A review of the same content in the same
/// language is never asked for twice unless `again`.
#[tauri::command]
pub async fn skills_review(app: AppHandle, id: i64, again: bool) -> Result<skill_catalog::review::LlmReview, String> {
    use skill_catalog::review;
    let language = crate::language(&app).to_owned();
    let reviewer = Reviewer::find().ok_or("no-reviewer")?;
    let scratch = Roots::database(paths::skills_db()).with_file_name("review-scratch");
    let spend = crate::services::spend_path();
    with_catalog(move |db| {
        let (hash, request) = review::prepare(db, id, language_name(&language))?.ok_or("missing")?;
        if !again {
            if let Some(known) = review::cached(db, &hash, &language)? {
                return Ok(known);
            }
        }
        let model = skill_catalog::reviewer::DEFAULT_MODEL;
        let answer = match &reviewer {
            Reviewer::ClaudeCode(program) => skill_catalog::reviewer::via_claude(&request, program, &scratch, model),
            Reviewer::Api(key) => skill_catalog::reviewer::via_api(&request, key, model),
        }
        .map_err(|reason| -> Box<dyn std::error::Error + Send + Sync> { reason.into() })?;
        // What the API costs goes where the app counts API spend; Claude Code's is the subscription's.
        if let Reviewer::Api(_) = reviewer {
            let record = claudepult_core::ai::SpendRecord { date: chrono::Utc::now(), provider: "anthropic".into(), model: answer.model.clone(), input_tokens: answer.input_tokens, output_tokens: answer.output_tokens };
            if let Err(error) = claudepult_core::ai::record_spend(&spend, record) {
                eprintln!("API spend not saved: {error}");
            }
        }
        let (verdict, valid, summary, findings) = review::parse_answer(&answer.text, &request);
        let result = review::LlmReview { verdict, valid, incomplete: request.incomplete, summary, findings, model: answer.model, via: reviewer.via().into(), language: language.clone(), input_tokens: answer.input_tokens, output_tokens: answer.output_tokens, reviewed_at: skill_catalog::now() };
        review::save(db, &hash, &result)?;
        eprintln!("skills: reviewed {id} by {}: {}{}", result.via, result.verdict, if result.valid { "" } else { " (unreadable answer)" });
        Ok(result)
    })
    .await
}

// MARK: - The person's model helping: search in plain words and translations (SPEC-skills §4b)

/// Asks the person's model one of the catalog's small requests (`skill_catalog::ask`), counting what the API costs
/// where the app counts API spend.
fn ask_model(reviewer: &Reviewer, prompt: &skill_catalog::reviewer::Prompt) -> Result<skill_catalog::reviewer::Answer, String> {
    let model = skill_catalog::ask::MODEL;
    let answer = match reviewer {
        Reviewer::ClaudeCode(program) => skill_catalog::reviewer::ask_claude(prompt, program, &Roots::database(paths::skills_db()).with_file_name("ask-scratch"), model),
        Reviewer::Api(key) => skill_catalog::reviewer::ask_api(prompt, key, model),
    }?;
    if let Reviewer::Api(_) = reviewer {
        let record = claudepult_core::ai::SpendRecord { date: chrono::Utc::now(), provider: "anthropic".into(), model: answer.model.clone(), input_tokens: answer.input_tokens, output_tokens: answer.output_tokens };
        if let Err(error) = claudepult_core::ai::record_spend(&crate::services::spend_path(), record) {
            eprintln!("API spend not saved: {error}");
        }
    }
    Ok(answer)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AskAnswer {
    /// The words the catalog was searched with.
    words: Vec<String>,
    picks: Vec<skill_catalog::ask::Pick>,
    /// `claude-code` or `api`.
    via: &'static str,
}

/// «Найти по смыслу с AI»: two short requests. The model turns the question into search words, the catalog and the
/// index are searched here, and the model picks the best of what was found by number. Nothing else leaves here.
#[tauri::command]
pub async fn skills_ask(app: AppHandle, question: String) -> Result<AskAnswer, String> {
    use skill_catalog::ask;
    let language = language_name(crate::language(&app));
    let reviewer = Reviewer::find().ok_or("no-reviewer")?;
    let question: String = question.trim().chars().take(500).collect();
    if question.is_empty() {
        return Err("empty".into());
    }
    with_catalog(move |db| {
        // The person's own words count too: a skill named as they wrote it is found without the model.
        let typed: Vec<String> = question.split(|c: char| !c.is_alphanumeric()).filter(|word| word.chars().count() >= 3).take(6).map(str::to_owned).collect();
        let (words, picks) = pick(db, &reviewer, &question, &ask::words_prompt(&question, &skill_catalog::review::nonce()), &typed, language)?;
        Ok(AskAnswer { words, picks, via: reviewer.via() })
    })
    .await
}

/// The two requests of a search: words from the model, a search here, the model's picks by number.
fn pick(db: &mut Connection, reviewer: &Reviewer, question: &str, words_prompt: &skill_catalog::reviewer::Prompt, extra: &[String], language: &str) -> skill_catalog::Result<(Vec<String>, Vec<skill_catalog::ask::Pick>)> {
    use skill_catalog::ask;
    let answer = ask_model(reviewer, words_prompt)?;
    let mut words = ask::words_from(&answer.text).ok_or("unreadable")?;
    for word in extra {
        if !words.iter().any(|known| known.eq_ignore_ascii_case(word)) {
            words.push(word.clone());
        }
    }
    let items = ask::candidates(db, &words, ask::MAX_CANDIDATES)?;
    if items.is_empty() {
        return Ok((words, Vec::new()));
    }
    let answer = ask_model(reviewer, &ask::rank_prompt(question, &items, &skill_catalog::review::nonce(), language))?;
    let picks = ask::picks_from(&answer.text, &items).ok_or("unreadable")?;
    eprintln!("skills: picked by the model: {} words, {} candidates, {} picks", words.len(), items.len(), picks.len());
    Ok((words, picks))
}

// MARK: - Skills for a project

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectEntry {
    name: String,
    path: String,
}

/// The folders of the projects folder, for «Для проекта…».
#[tauri::command]
pub fn skills_projects(app: AppHandle) -> Vec<ProjectEntry> {
    let Some(folder) = roots(&app).projects_dir else { return Vec::new() };
    let mut found: Vec<ProjectEntry> = std::fs::read_dir(&folder)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .filter_map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            (!name.starts_with('.') && !name.starts_with('_')).then(|| ProjectEntry { name, path: entry.path().to_string_lossy().into_owned() })
        })
        .collect();
    found.sort_by_key(|entry| entry.name.to_lowercase());
    found
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectPicks {
    name: String,
    path: String,
    stack: skill_catalog::project::Stack,
    picks: Vec<skill_catalog::ask::Pick>,
    picked_at: String,
    /// Shown again without asking: the project's stack is the same as when they were made.
    remembered: bool,
}

/// «Скиллы для проекта»: what the project is made of is read here (names only), and the model picks from the catalog
/// and the index what would help an agent work on it. The same stack shows the remembered picks unless `fresh`.
#[tauri::command]
pub async fn skills_for_project(app: AppHandle, path: String, fresh: bool) -> Result<ProjectPicks, String> {
    use skill_catalog::{ask, project};
    let language = language_name(crate::language(&app));
    let folder = std::path::PathBuf::from(&path);
    if !folder.is_dir() {
        return Err("missing".into());
    }
    let reviewer = Reviewer::find();
    with_catalog(move |db| {
        let stack = project::Stack::read(&folder);
        if stack.is_empty() {
            return Err("empty-project".into());
        }
        let summary = stack.summary(440);
        let name = folder.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_else(|| path.clone());
        if !fresh {
            if let Some((picks, picked_at)) = project::remembered(db, &path, &summary)? {
                return Ok(ProjectPicks { name, path, stack, picks, picked_at, remembered: true });
            }
        }
        let reviewer = reviewer.ok_or("no-reviewer")?;
        let (_, picks) = pick(db, &reviewer, &ask::project_question(&summary), &ask::project_words_prompt(&summary, &skill_catalog::review::nonce()), &stack.search_words(), language)?;
        let now = skill_catalog::now();
        project::save_picks(db, &picks, &path, &summary, &now)?;
        Ok(ProjectPicks { name, path, stack, picks, picked_at: now, remembered: false })
    })
    .await
}

/// The project the panel asked about, for the window to pick up when it opens.
static PENDING_PROJECT: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// «Скиллы» in a project's card on the panel: the window opens on that project's picks.
#[tauri::command]
pub fn open_skills_for_project(app: AppHandle, path: String) {
    use tauri::Emitter;
    let open = app.get_webview_window("skills").is_some();
    if open {
        let _ = app.emit_to("skills", "skills-for-project", path);
    } else {
        *PENDING_PROJECT.lock().unwrap() = Some(path);
    }
    show(&app);
}

#[tauri::command]
pub fn skills_take_pending_project() -> Option<String> {
    PENDING_PROJECT.lock().unwrap().take()
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Translations {
    /// Remembered translations, keyed by the original text.
    translated: std::collections::HashMap<String, String>,
    /// Texts that read as another language and have no translation yet.
    waiting: Vec<String>,
    /// Who would translate them: `claude-code`, `api`, or none.
    via: Option<&'static str>,
}

/// What of these texts is translated already and what would be asked. Nothing is sent.
#[tauri::command]
pub async fn skills_translations(app: AppHandle, texts: Vec<String>) -> Result<Translations, String> {
    let language = crate::language(&app).to_owned();
    let via = Reviewer::find().map(|reviewer| reviewer.via());
    with_catalog(move |db| {
        let translated = skill_catalog::ask::translations(db, &texts, &language)?;
        let mut waiting: Vec<String> = texts.into_iter().filter(|text| !translated.contains_key(text) && skill_catalog::ask::needs_translation(text, &language)).collect();
        waiting.sort();
        waiting.dedup();
        Ok(Translations { translated, waiting, via })
    })
    .await
}

/// «Перевести описания»: the texts that read as another language go to the person's model, 40 at a time, and are
/// remembered by the text. Returns every translation of these texts there is now.
#[tauri::command]
pub async fn skills_translate(app: AppHandle, texts: Vec<String>) -> Result<std::collections::HashMap<String, String>, String> {
    use skill_catalog::ask;
    let code = crate::language(&app).to_owned();
    let reviewer = Reviewer::find().ok_or("no-reviewer")?;
    with_catalog(move |db| {
        let known = ask::translations(db, &texts, &code)?;
        let mut waiting: Vec<String> = texts.iter().filter(|text| !known.contains_key(*text) && ask::needs_translation(text, &code)).cloned().collect();
        waiting.sort();
        waiting.dedup();
        for batch in waiting.chunks(ask::MAX_TEXTS) {
            let answer = ask_model(&reviewer, &ask::translate_prompt(batch, &skill_catalog::review::nonce(), language_name(&code)))?;
            let made = ask::translations_from(&answer.text, batch).ok_or("unreadable")?;
            ask::save_translations(db, &made, &code, &answer.model, &skill_catalog::now())?;
        }
        Ok(ask::translations(db, &texts, &code)?)
    })
    .await
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentTranslation {
    text: Option<String>,
    /// The file reads as another language: the card offers «Перевести инструкции».
    needed: bool,
    /// Only the first 12,000 characters are translated.
    cut: bool,
}

/// A skill's SKILL.md as the catalog reads it, for the translation: a file of the catalog's readable folders, a link
/// never followed, at most 512 KB.
fn skill_md(db: &Connection, id: i64) -> skill_catalog::Result<Option<String>> {
    let Some(card) = skill_catalog::card(db, id)? else { return Ok(None) };
    if !["local", "folder", "github"].contains(&card.row.source.as_str()) {
        return Ok(None);
    }
    let file = std::path::Path::new(&card.row.path).join("SKILL.md");
    Ok(match std::fs::symlink_metadata(&file) {
        Ok(meta) if meta.is_file() && meta.len() <= 512 * 1024 => std::fs::read_to_string(&file).ok(),
        _ => None,
    })
}

/// Whether a skill's SKILL.md wants a translation, and the remembered one if there is. With `ask`, the model is asked
/// (on a click only, never by itself).
#[tauri::command]
pub async fn skills_translate_document(app: AppHandle, id: i64, ask: bool) -> Result<DocumentTranslation, String> {
    use skill_catalog::ask as helper;
    let code = crate::language(&app).to_owned();
    let reviewer = if ask { Some(Reviewer::find().ok_or("no-reviewer")?) } else { None };
    with_catalog(move |db| {
        let Some(original) = skill_md(db, id)? else { return Ok(DocumentTranslation { text: None, needed: false, cut: false }) };
        let needed = helper::needs_translation(&helper::instructions(&original, 4000), &code);
        let cut = original.chars().count() > helper::DOCUMENT_CHARS;
        let key = vec![original.clone()];
        if let Some(known) = helper::translations(db, &key, &code)?.remove(&original) {
            return Ok(DocumentTranslation { text: Some(known), needed, cut });
        }
        let Some(reviewer) = reviewer else { return Ok(DocumentTranslation { text: None, needed, cut }) };
        let answer = ask_model(&reviewer, &helper::document_prompt(&original, &skill_catalog::review::nonce(), language_name(&code)))?;
        let text = helper::document_from(&answer.text, &original).ok_or("unreadable")?;
        let mut made = std::collections::HashMap::new();
        made.insert(original, text.clone());
        helper::save_translations(db, &made, &code, &answer.model, &skill_catalog::now())?;
        Ok(DocumentTranslation { text: Some(text), needed, cut })
    })
    .await
}

// MARK: - «Создать скилл» and «Похожие скиллы» (SPEC-skills §4c, §4d)

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Created {
    /// The draft's id in the catalog, when the model wrote one.
    id: Option<i64>,
    /// Why the model would not write it, as it said.
    refused: Option<String>,
}

/// «Создать скилл»: the person's model writes a SKILL.md from what they described; it is written into the catalog's
/// drafts folder and checked like an added folder. Nothing is installed: the person reads the card first.
#[tauri::command]
pub async fn skills_create(request: String) -> Result<Created, String> {
    use skill_catalog::create;
    let request: String = request.trim().chars().take(1000).collect();
    if request.is_empty() {
        return Err("empty".into());
    }
    let reviewer = Reviewer::find().ok_or("no-reviewer")?;
    let drafts = Roots::database(paths::skills_db()).with_file_name("drafts");
    with_catalog(move |db| {
        let answer = ask_model(&reviewer, &create::create_prompt(&request, &skill_catalog::review::nonce()))?;
        match create::draft_from(&answer.text).ok_or("unreadable")? {
            create::DraftAnswer::Refused(reason) => Ok(Created { id: None, refused: Some(reason) }),
            create::DraftAnswer::Draft(draft) => {
                let id = create::save_draft(db, &draft, &drafts, &skill_catalog::now())?;
                eprintln!("skills: a draft written: {}", draft.name);
                Ok(Created { id: Some(id), refused: None })
            }
        }
    })
    .await
}

/// The groups found last time, with the set of skills they were found for.
static OVERLAPS: std::sync::Mutex<Option<(String, Vec<skill_catalog::create::OverlapGroup>)>> = std::sync::Mutex::new(None);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Overlaps {
    /// How many skills are switched on for Claude Code: what would be sent.
    skills: usize,
    /// The groups for this same set of skills, when they were asked for; none until then.
    groups: Option<Vec<skill_catalog::create::OverlapGroup>>,
    via: Option<&'static str>,
}

/// «Похожие скиллы»: the remembered groups for the skills switched on now, or — with `ask` — the model's new ones.
#[tauri::command]
pub async fn skills_overlaps(app: AppHandle, ask: bool) -> Result<Overlaps, String> {
    use skill_catalog::create;
    let language = language_name(crate::language(&app));
    let reviewer = Reviewer::find();
    let via = reviewer.as_ref().map(|reviewer| reviewer.via());
    with_catalog(move |db| {
        let skills = create::switched_on(db)?;
        let key = create::overlap_key(&skills);
        let known = OVERLAPS.lock().unwrap().as_ref().filter(|(found_for, _)| *found_for == key).map(|(_, groups)| groups.clone());
        if !ask || skills.len() < 2 {
            return Ok(Overlaps { skills: skills.len(), groups: known, via });
        }
        let reviewer = reviewer.ok_or("no-reviewer")?;
        let answer = ask_model(&reviewer, &create::overlap_prompt(&skills, &skill_catalog::review::nonce(), language))?;
        let groups = create::overlaps_from(&answer.text, &skills).ok_or("unreadable")?;
        *OVERLAPS.lock().unwrap() = Some((key, groups.clone()));
        Ok(Overlaps { skills: skills.len(), groups: Some(groups), via })
    })
    .await
}

// MARK: - «Порядок»: usage, conflicts, copies, unused skills, the context every session carries

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Order {
    context: Vec<skill_catalog::order::ContextCost>,
    /// About how many tokens every Claude Code session starts with for the skills' names and descriptions.
    context_tokens: usize,
    conflicts: Vec<skill_catalog::order::Group>,
    duplicates: Vec<skill_catalog::order::Group>,
    /// Switched on, not used for 30 days, not the Claude account's.
    unused: Vec<skill_catalog::order::Group>,
}

/// Reads what the agents' logs added since the last time, then puts the catalog in order. Nothing is changed.
#[tauri::command]
pub async fn skills_order(app: AppHandle) -> Result<Order, String> {
    use skill_catalog::order;
    let roots = roots(&app);
    with_catalog(move |db| {
        let month = std::time::Duration::from_secs(30 * 24 * 3600);
        let since = std::time::SystemTime::now() - month;
        let read = order::read_usage(db, &roots, since)?;
        if read > 0 {
            eprintln!("skills: {read} skill calls read from the agents' logs");
        }
        let context = order::context_costs(db, "claude")?;
        let since_text = order::month_ago();
        Ok(Order { context_tokens: context.iter().map(|cost| cost.tokens).sum(), context, conflicts: order::conflicts(db)?, duplicates: order::duplicates(db)?, unused: order::unused(db, &since_text)? })
    })
    .await
}

// MARK: - «Порядок», part 2: sets, the export with hashes and its comparison

#[tauri::command]
pub async fn skills_sets() -> Result<Vec<skill_catalog::order::SkillSet>, String> {
    with_catalog(|db| skill_catalog::order::sets(db)).await
}

#[tauri::command]
pub async fn skills_sets_of(id: i64) -> Result<Vec<String>, String> {
    with_catalog(move |db| skill_catalog::order::sets_of(db, id)).await
}

#[tauri::command]
pub async fn skills_add_to_set(set: String, id: i64) -> Result<(), String> {
    with_catalog(move |db| skill_catalog::order::add_to_set(db, &set, id, &skill_catalog::now())).await
}

#[tauri::command]
pub async fn skills_remove_from_set(set: String, id: i64) -> Result<(), String> {
    with_catalog(move |db| skill_catalog::order::remove_from_set(db, &set, id)).await
}

#[tauri::command]
pub async fn skills_delete_set(set: String) -> Result<(), String> {
    with_catalog(move |db| skill_catalog::order::delete_set(db, &set)).await
}

/// «Включить набор» / «Выключить набор»: every skill of the set in the person's own folders, each a step of the journal.
#[tauri::command]
pub async fn skills_switch_set(app: AppHandle, set: String, on: bool) -> Result<usize, String> {
    let moved = with_env(&app, move |db, env| skill_catalog::order::set_enabled(db, env, &set, on)).await?;
    eprintln!("skills: a set switched {}: {moved} places", if on { "on" } else { "off" });
    Ok(moved)
}

fn home_text() -> String {
    dirs::home_dir().map(|home| home.to_string_lossy().into_owned()).unwrap_or_default()
}

/// «Экспорт…»: every installed skill with its files' hashes into a file the person chooses. Returns where it went.
#[tauri::command]
pub async fn skills_export(app: AppHandle) -> Result<Option<String>, String> {
    let name = format!("aihubbar-skills-{}.json", chrono::Local::now().format("%Y-%m-%d"));
    let dialog = app.dialog().file().set_file_name(&name).add_filter("JSON", &["json"]);
    let Some(path) = tauri::async_runtime::spawn_blocking(move || dialog.blocking_save_file()).await.map_err(|error| error.to_string())?.and_then(|file| file.into_path().ok()) else { return Ok(None) };
    let export = with_catalog(|db| skill_catalog::order::export(db, &home_text(), &skill_catalog::now())).await?;
    let text = serde_json::to_string_pretty(&export).map_err(|error| error.to_string())?;
    std::fs::write(&path, text + "\n").map_err(|error| error.to_string())?;
    Ok(Some(path.to_string_lossy().into_owned()))
}

/// «Сверить с экспортом…»: what changed since an earlier export the person picks — which skills, which of their files.
#[tauri::command]
pub async fn skills_compare(app: AppHandle) -> Result<Option<skill_catalog::order::Comparison>, String> {
    let dialog = app.dialog().file().add_filter("JSON", &["json"]);
    let Some(path) = tauri::async_runtime::spawn_blocking(move || dialog.blocking_pick_file()).await.map_err(|error| error.to_string())?.and_then(|file| file.into_path().ok()) else { return Ok(None) };
    let bytes = std::fs::read(&path).map_err(|error| error.to_string())?;
    let old = skill_catalog::order::read_export(&bytes).map_err(|error| error.to_string())?;
    with_catalog(move |db| skill_catalog::order::compare(db, &old, &home_text(), &skill_catalog::now()).map(Some)).await
}
