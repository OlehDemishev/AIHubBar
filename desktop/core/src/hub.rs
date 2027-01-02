//! Limits and spend of AI services other than the Claude subscription (docs/specs/SPEC-hub.md), the Mac's `HubLimit`,
//! `HubParse`, `HubFetch` and `HubForecast`. Each source turns on by itself when its tool is here or its key is
//! saved; the formats come from third-party docs, so every parser is tolerant and a source that can't be read shows
//! its error instead of numbers. Cursor (its settings database, with consent) comes later on Windows; Antigravity's quota
//! comes from its own command, without the Mac's status line.

use crate::i18n::Strings;
use chrono::{DateTime, Datelike, Duration as Days, NaiveDate, TimeZone, Utc};
use serde::Serialize;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum Source {
    #[serde(rename = "codex")]
    Codex,
    #[serde(rename = "openRouter")]
    OpenRouter,
    #[serde(rename = "copilot")]
    Copilot,
    #[serde(rename = "gemini")]
    Gemini,
    #[serde(rename = "antigravity")]
    Antigravity,
    #[serde(rename = "openAICosts")]
    OpenAiCosts,
    #[serde(rename = "anthropicCosts")]
    AnthropicCosts,
}

/// The Mac's order.
pub const SOURCES: [Source; 7] =
    [Source::Codex, Source::OpenRouter, Source::Copilot, Source::Gemini, Source::Antigravity, Source::OpenAiCosts, Source::AnthropicCosts];

impl Source {
    /// The Mac's `HubLimit.Source` raw value (kept in `hub_disabled`).
    pub fn id(self) -> &'static str {
        match self {
            Source::Codex => "codex",
            Source::OpenRouter => "openRouter",
            Source::Copilot => "copilot",
            Source::Gemini => "gemini",
            Source::Antigravity => "antigravity",
            Source::OpenAiCosts => "openAICosts",
            Source::AnthropicCosts => "anthropicCosts",
        }
    }

    pub fn parse(id: &str) -> Option<Source> {
        SOURCES.into_iter().find(|s| s.id() == id)
    }

    pub fn title(self, s: &Strings) -> String {
        match self {
            Source::Codex => "Codex".into(),
            Source::OpenRouter => "OpenRouter".into(),
            Source::Copilot => "GitHub Copilot".into(),
            Source::Gemini => "Gemini CLI".into(),
            Source::Antigravity => "Antigravity".into(),
            Source::OpenAiCosts => s.t("OpenAI API").into(),
            Source::AnthropicCosts => s.t("Anthropic API").into(),
        }
    }

    /// For the tray's hint.
    pub fn short_title(self) -> &'static str {
        match self {
            Source::Codex => "Codex",
            Source::OpenRouter => "OpenRouter",
            Source::Copilot => "Copilot",
            Source::Gemini => "Gemini",
            Source::Antigravity => "Antigravity",
            Source::OpenAiCosts => "OpenAI",
            Source::AnthropicCosts => "Anthropic",
        }
    }

    /// Sources read with a key the person pastes: its name in the key store (the Mac's Keychain account).
    pub fn key_account(self) -> Option<&'static str> {
        match self {
            Source::OpenRouter => Some("hub-openrouter"),
            Source::OpenAiCosts => Some("hub-openai-admin"),
            Source::AnthropicCosts => Some("hub-anthropic-admin"),
            _ => None,
        }
    }

    pub fn key_page(self) -> Option<&'static str> {
        match self {
            Source::OpenRouter => Some("https://openrouter.ai/settings/keys"),
            Source::OpenAiCosts => Some("https://platform.openai.com/settings/organization/admin-keys"),
            Source::AnthropicCosts => Some("https://console.anthropic.com/settings/admin-keys"),
            _ => None,
        }
    }

    /// What it needs, for Settings.
    pub fn requirement(self, s: &Strings) -> String {
        match self {
            Source::Codex => s.t("установленный codex с входом через ChatGPT"),
            Source::OpenRouter => s.t("ключ OpenRouter"),
            Source::Copilot => s.t("установленный gh с входом в GitHub и Copilot"),
            Source::Gemini => s.t("установленный Gemini CLI"),
            Source::Antigravity => s.t("установленный agy 1.5.28 или новее, с входом"),
            Source::OpenAiCosts => s.t("админский ключ организации OpenAI (sk-admin-…)"),
            Source::AnthropicCosts => s.t("админский ключ Anthropic (sk-ant-admin…)"),
        }
        .to_owned()
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Window {
    pub title: String,
    /// 0…100 when the service says how much of a limit is used; None for plain spend.
    pub percent: Option<f64>,
    pub detail: Option<String>,
    pub resets_at: Option<DateTime<Utc>>,
    /// At the pace since this window was first seen, the limit runs out before the reset at this time.
    pub runs_out_at: Option<DateTime<Utc>>,
}

impl Window {
    fn new(title: String, percent: Option<f64>, detail: Option<String>, resets_at: Option<DateTime<Utc>>) -> Window {
        Window { title, percent: percent.map(|p| p.clamp(0.0, 100.0)), detail, resets_at, runs_out_at: None }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Limit {
    pub source: Source,
    pub windows: Vec<Window>,
    pub error: Option<String>,
}

impl Limit {
    /// The fullest limit, for the tray's hint.
    pub fn fullest(&self) -> Option<f64> {
        self.windows.iter().filter_map(|w| w.percent).reduce(f64::max)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum Error {
    Http(u16),
    Network,
    Unreadable,
    Missing,
    Failed(String),
}

impl Error {
    pub fn text(&self, s: &Strings) -> String {
        match self {
            Error::Http(code) if *code == 401 || *code == 403 => s.format("ключ или вход не подходят (HTTP %lld)", &[&code.to_string()]),
            Error::Http(code) => s.format("сервис ответил HTTP %lld", &[&code.to_string()]),
            Error::Network => s.t("нет связи").into(),
            Error::Unreadable => s.t("не удалось разобрать ответ — формат мог измениться").into(),
            Error::Missing => s.t("нет данных").into(),
            Error::Failed(message) => message.clone(),
        }
    }
}

// MARK: - Parsing the services' answers (the Mac's `HubParse`)

fn number(value: &Value) -> Option<f64> {
    value.as_f64().or_else(|| value.as_str()?.trim().parse().ok())
}

/// Unix seconds, Unix milliseconds or an ISO date — the services disagree, and change it between versions.
fn date(value: &Value) -> Option<DateTime<Utc>> {
    if let Some(n) = number(value) {
        let seconds = if n > 10_000_000_000.0 { n / 1000.0 } else { n };
        return DateTime::from_timestamp(seconds as i64, 0);
    }
    let text = value.as_str()?;
    DateTime::parse_from_rfc3339(text)
        .map(|d| d.with_timezone(&Utc))
        .ok()
        .or_else(|| NaiveDate::parse_from_str(text, "%Y-%m-%d").ok().and_then(|d| d.and_hms_opt(0, 0, 0)).map(|d| Utc.from_utc_datetime(&d)))
}

fn first<'a>(object: &'a Value, keys: &[&str]) -> &'a Value {
    keys.iter().map(|k| &object[*k]).find(|v| !v.is_null()).unwrap_or(&Value::Null)
}

/// «$12.34».
pub fn money(dollars: f64) -> String {
    format!("${dollars:.2}")
}

/// «5 ч», «неделя», «30 дн»; only a seven-day window is «неделя» (Codex's free plan has a 30-day one).
pub fn window_title(minutes: Option<f64>, s: &Strings) -> String {
    let Some(minutes) = minutes else { return s.t("лимит").into() };
    if minutes <= 24.0 * 60.0 {
        return s.format("%lld ч", &[&((minutes / 60.0).round() as i64).to_string()]);
    }
    if (minutes - 7.0 * 24.0 * 60.0).abs() <= 60.0 { s.t("неделя").into() } else { s.format("%lld дн", &[&((minutes / 1440.0).round() as i64).to_string()]) }
}

/// Codex `account/rateLimits/read`: rateLimits.primary / secondary — usedPercent, resetsAt, windowDurationMins.
pub fn codex_rpc(answer: &Value, now: DateTime<Utc>, s: &Strings) -> Option<Vec<Window>> {
    let result = if answer["result"].is_object() { &answer["result"] } else { answer };
    codex_windows(first(result, &["rateLimits", "rate_limits"]), now, s)
}

/// A session log line: `payload.type == "token_count"` with `payload.rate_limits`.
pub fn codex_session_line(line: &str, s: &Strings) -> Option<Vec<Window>> {
    let object: Value = serde_json::from_str(line).ok()?;
    let payload = &object["payload"];
    if payload["type"] != "token_count" {
        return None;
    }
    let written = object["timestamp"].as_str().and_then(|t| DateTime::parse_from_rfc3339(t).ok()).map_or_else(Utc::now, |d| d.with_timezone(&Utc));
    codex_windows(&payload["rate_limits"], written, s)
}

fn codex_windows(limits: &Value, now: DateTime<Utc>, s: &Strings) -> Option<Vec<Window>> {
    let windows: Vec<Window> = ["primary", "secondary"]
        .into_iter()
        .filter_map(|key| {
            let window = &limits[key];
            let used = number(first(window, &["used_percent", "usedPercent"]))?;
            let minutes = number(first(window, &["window_minutes", "windowDurationMins", "windowMinutes"])).unwrap_or(if key == "primary" { 300.0 } else { 10_080.0 });
            let reset = date(first(window, &["resets_at", "resetsAt"]))
                .or_else(|| number(first(window, &["resets_in_seconds", "resetsInSeconds"])).map(|sec| now + Days::seconds(sec as i64)));
            Some(Window::new(window_title(Some(minutes), s), Some(used), None, reset))
        })
        .collect();
    (!windows.is_empty()).then_some(windows)
}

/// OpenRouter `GET /api/v1/key`: data.limit, limit_remaining, usage, usage_monthly (dollars).
pub fn open_router(body: &Value, s: &Strings) -> Option<Vec<Window>> {
    let data = body.get("data").filter(|d| d.is_object())?;
    let mut windows = Vec::new();
    if let Some(limit) = number(&data["limit"]).filter(|l| *l > 0.0) {
        let remaining = number(&data["limit_remaining"]).unwrap_or(limit);
        windows.push(Window::new(s.t("кредиты").into(), Some((limit - remaining) / limit * 100.0), Some(s.format("осталось %@ из %@", &[&money(remaining), &money(limit)])), None));
    }
    if let Some(month) = number(&data["usage_monthly"]) {
        windows.push(Window::new(s.t("за месяц").into(), None, Some(money(month)), None));
    } else if let Some(usage) = number(&data["usage"]) {
        windows.push(Window::new(s.t("всего").into(), None, Some(money(usage)), None));
    }
    (!windows.is_empty()).then_some(windows)
}

/// Copilot `gh api /copilot_internal/user`: quota_snapshots.* — entitlement, remaining, unlimited; quota_reset_date.
pub fn copilot(body: &Value, s: &Strings) -> Option<Vec<Window>> {
    let snapshots = body.get("quota_snapshots").filter(|v| v.is_object())?;
    let reset = date(first(body, &["quota_reset_date_utc", "quota_reset_date"]));
    let windows: Vec<Window> = [("premium_interactions", "премиум-запросы"), ("chat", "чат"), ("completions", "дополнения")]
        .into_iter()
        .filter_map(|(key, title)| {
            let snapshot = &snapshots[key];
            if snapshot["unlimited"] == true {
                return None;
            }
            let entitlement = number(&snapshot["entitlement"]).filter(|e| *e > 0.0)?;
            let remaining = number(&snapshot["remaining"]).unwrap_or(entitlement);
            let detail = s.format("осталось %lld из %lld", &[&(remaining as i64).to_string(), &(entitlement as i64).to_string()]);
            Some(Window::new(s.t(title).into(), Some((entitlement - remaining) / entitlement * 100.0), Some(detail), reset))
        })
        .collect();
    (!windows.is_empty()).then_some(windows)
}

/// Pacific time's offset from UTC at this moment: −7 h from the second Sunday of March 2:00 to the first Sunday of
/// November 2:00 (US daylight saving), else −8 h. Gemini's daily limits reset at Pacific midnight.
pub fn pacific_offset_hours(at: DateTime<Utc>) -> i64 {
    let year = at.year();
    let nth_sunday = |month: u32, n: u32| {
        let first = NaiveDate::from_ymd_opt(year, month, 1).expect("a month");
        let to_sunday = (7 - first.weekday().num_days_from_sunday()) % 7;
        first + Days::days(i64::from(to_sunday + 7 * (n - 1)))
    };
    // 2:00 local: 10:00 UTC in March (still −8), 9:00 UTC in November (still −7).
    let start = Utc.from_utc_datetime(&nth_sunday(3, 2).and_hms_opt(10, 0, 0).expect("a time"));
    let end = Utc.from_utc_datetime(&nth_sunday(11, 1).and_hms_opt(9, 0, 0).expect("a time"));
    if at >= start && at < end { -7 } else { -8 }
}

/// The start of today's Pacific day, and of the next one.
pub fn pacific_day(now: DateTime<Utc>) -> (DateTime<Utc>, DateTime<Utc>) {
    let offset = Days::hours(pacific_offset_hours(now));
    let local = (now + offset).date_naive().and_hms_opt(0, 0, 0).expect("midnight");
    let start = Utc.from_utc_datetime(&local) - offset;
    (start, start + Days::days(1))
}

/// Without the quota call: today's requests from the CLI's session files against the plan's daily limit.
pub fn gemini_requests(count: usize, daily_limit: u64, now: DateTime<Utc>, s: &Strings) -> Window {
    Window::new(
        s.t("запросы за день").into(),
        Some(count as f64 / daily_limit.max(1) as f64 * 100.0),
        Some(s.format("%lld из %lld", &[&count.to_string(), &daily_limit.to_string()])),
        Some(pacific_day(now).1),
    )
}

/// User turns in a session file since `start`: «type» or «role» == "user". Older Gemini CLI kept one object with
/// `messages`; 0.73.0 writes a line per record: a header, the messages, `$set` updates that may carry the whole list
/// again. A message is written anew when it changes, and an old file taken up again is copied into a new one, so
/// `seen` counts each `id` once over all files.
pub fn gemini_user_turns(text: &str, start: DateTime<Utc>, seen: &mut std::collections::HashSet<String>) -> usize {
    let records: Vec<Value> = match serde_json::from_str(text) {
        Ok(body) => vec![body],
        Err(_) => text.lines().filter_map(|line| serde_json::from_str(line).ok()).collect(),
    };
    let mut count = 0;
    for record in &records {
        let list = record["messages"].as_array().or_else(|| record["$set"]["messages"].as_array());
        for message in list.map_or(std::slice::from_ref(record), Vec::as_slice) {
            if first(message, &["type", "role"]) == "user"
                && date(&message["timestamp"]).is_some_and(|t| t >= start)
                && message["id"].as_str().is_none_or(|id| seen.insert(id.to_owned()))
            {
                count += 1;
            }
        }
    }
    count
}

/// OpenAI `GET /v1/organization/costs`: data[].results[].amount.value (dollars).
pub fn openai_costs(body: &Value, s: &Strings) -> Option<Vec<Window>> {
    let total: f64 = body["data"].as_array()?.iter().flat_map(|b| b["results"].as_array().cloned().unwrap_or_default()).filter_map(|r| number(&r["amount"]["value"])).sum();
    Some(vec![Window::new(s.t("за месяц").into(), None, Some(money(total)), None)])
}

/// Anthropic's cost report: data[].results[].amount — a decimal string in cents.
pub fn anthropic_costs(body: &Value, s: &Strings) -> Option<Vec<Window>> {
    let cents: f64 = body["data"].as_array()?.iter().flat_map(|b| b["results"].as_array().cloned().unwrap_or_default()).filter_map(|r| number(&r["amount"])).sum();
    Some(vec![Window::new(s.t("за месяц").into(), None, Some(money(cents / 100.0)), None)])
}

// MARK: - «Главный сервис» (the Mac's `MainService`)

/// Whose limits lead the panel and the tray icon.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Main {
    Claude,
    Hub(Source),
}

/// The setting's values: `""` — automatic, `claude`, or a source's id.
pub const AUTO: &str = "";
pub const CLAUDE: &str = "claude";

fn has_limits(limit: &Limit) -> bool {
    limit.windows.iter().any(|w| w.percent.is_some())
}

/// Claude while it has limits to show, else the first other service that has them. A chosen service is main while
/// it has limits; without them the choice falls back to the automatic one, so the numbers never go blank because of
/// a setting.
pub fn pick(choice: &str, claude: bool, others: &[Limit]) -> Option<Main> {
    if choice == CLAUDE && claude {
        return Some(Main::Claude);
    }
    if let Some(chosen) = others.iter().find(|l| l.source.id() == choice && has_limits(l)) {
        return Some(Main::Hub(chosen.source));
    }
    if claude {
        return Some(Main::Claude);
    }
    others.iter().find(|l| has_limits(l)).map(|l| Main::Hub(l.source))
}

/// What the setting offers: the services that have limits now, and the saved one even when it has none.
pub fn choices(saved: &str, others: &[Limit]) -> Vec<Source> {
    let mut sources: Vec<Source> = others.iter().filter(|l| has_limits(l)).map(|l| l.source).collect();
    if let Some(kept) = Source::parse(saved).filter(|s| !sources.contains(s)) {
        sources.push(kept);
    }
    sources
}

// MARK: - «Хватит до сброса» (the Mac's `HubForecast`)

/// When the limit runs out at the pace from the first reading to the latest, if before the reset; None when it lasts
/// or there's too little to tell (under 15 minutes, or no growth).
pub fn runs_out(first: (DateTime<Utc>, f64), latest: (DateTime<Utc>, f64), resets_at: Option<DateTime<Utc>>) -> Option<DateTime<Utc>> {
    let elapsed = (latest.0 - first.0).num_seconds() as f64;
    let grown = latest.1 - first.1;
    if elapsed < 15.0 * 60.0 || grown <= 0.0 || latest.1 >= 100.0 {
        return None;
    }
    let at = latest.0 + Days::seconds(((100.0 - latest.1) / grown * elapsed) as i64);
    match resets_at {
        Some(reset) if at >= reset => None,
        _ => Some(at),
    }
}

/// Each window's highest threshold crossed, once per window and reset (the Mac's `HubLimitsStore.announce`): keys of
/// what was announced, and the (title, body) of the new ones.
pub fn alerts(limit: &Limit, thresholds: &[u32], notified: &mut std::collections::HashSet<String>, s: &Strings, now: DateTime<Utc>) -> Vec<(String, String)> {
    let mut found = Vec::new();
    for window in &limit.windows {
        let Some(percent) = window.percent else { continue };
        let Some(threshold) = thresholds.iter().copied().filter(|t| f64::from(*t) <= percent).max() else { continue };
        let reset = window.resets_at.map_or(0, |r| r.timestamp() / 600);
        if !notified.insert(format!("{}|{}|{reset}|{threshold}", limit.source.id(), window.title)) {
            continue;
        }
        let title = s.format("%@: использовано %lld %%", &[&limit.source.title(s), &(percent.round() as i64).to_string()]);
        let body = [Some(window.title.clone()), window.detail.clone(), crate::texts::reset_text(s, window.resets_at, now)].into_iter().flatten().collect::<Vec<_>>().join(" · ");
        found.push((title, body));
    }
    found
}

// MARK: - Reading each service (the Mac's `HubFetch`)

/// What a read needs from Settings and the key store.
#[derive(Debug, Clone, Default)]
pub struct Options {
    pub gemini_daily_limit: u64,
    pub key: Option<String>,
}

fn agent() -> ureq::Agent {
    ureq::Agent::config_builder().http_status_as_error(false).max_redirects(0).timeout_global(Some(Duration::from_secs(20))).build().into()
}

fn finish(response: Result<ureq::http::Response<ureq::Body>, ureq::Error>) -> Result<Value, Error> {
    let mut response = response.map_err(|_| Error::Network)?;
    let status = response.status().as_u16();
    if !(200..300).contains(&status) {
        return Err(Error::Http(status));
    }
    let text = response.body_mut().read_to_string().map_err(|_| Error::Unreadable)?;
    serde_json::from_str(&text).map_err(|_| Error::Unreadable)
}

fn get(url: &str, headers: &[(&str, &str)]) -> Result<Value, Error> {
    let mut request = agent().get(url).header("User-Agent", "AIHubBar");
    for (name, value) in headers {
        request = request.header(*name, *value);
    }
    finish(request.call())
}

/// Whether the source can be read here: its tool or folder found, or its key saved.
pub fn present(source: Source, home: &Path, has_key: bool) -> bool {
    match source {
        Source::Codex => crate::agents::kind("codex").and_then(crate::agents::detect).is_some() || home.join(".codex/sessions").is_dir(),
        Source::Copilot => crate::command::find("gh").is_some(),
        Source::Gemini => home.join(".gemini").is_dir(),
        Source::Antigravity => crate::agents::kind("antigravity").and_then(crate::agents::detect).is_some(),
        Source::OpenRouter | Source::OpenAiCosts | Source::AnthropicCosts => has_key,
    }
}

pub fn read(source: Source, options: &Options, home: &Path, now: DateTime<Utc>, s: &Strings) -> Limit {
    let done = |result: Result<Vec<Window>, Error>| match result {
        Ok(windows) => Limit { source, windows, error: None },
        Err(error) => Limit { source, windows: Vec::new(), error: Some(error.text(s)) },
    };
    let parsed = |result: Result<Value, Error>, parse: &dyn Fn(&Value) -> Option<Vec<Window>>| result.and_then(|body| parse(&body).ok_or(Error::Unreadable));
    let key = options.key.as_deref();
    match source {
        Source::Codex => {
            let rpc = crate::agents::kind("codex").and_then(crate::agents::detect).and_then(|path| codex_app_server(&path)).and_then(|answer| codex_rpc(&answer, now, s));
            done(rpc.or_else(|| codex_sessions(home, s)).ok_or(Error::Missing))
        }
        Source::OpenRouter => match key {
            Some(key) => done(parsed(get("https://openrouter.ai/api/v1/key", &[("Authorization", &format!("Bearer {key}"))]), &|b| open_router(b, s))),
            None => done(Err(Error::Missing)),
        },
        Source::Copilot => done(copilot_user().and_then(|body| copilot(&body, s).ok_or(Error::Unreadable))),
        Source::Gemini => {
            done(Ok(vec![gemini_requests(gemini_today_requests(home, now), options.gemini_daily_limit, now, s)]))
        }
        Source::Antigravity => antigravity_limit(ask_agy().as_deref(), &crate::paths::data_dir().join("antigravity-usage.json"), now, s),
        Source::OpenAiCosts => match key {
            Some(key) => {
                let start = month_start(now).timestamp();
                let url = format!("https://api.openai.com/v1/organization/costs?start_time={start}&bucket_width=1d&limit=31");
                done(parsed(get(&url, &[("Authorization", &format!("Bearer {key}"))]), &|b| openai_costs(b, s)))
            }
            None => done(Err(Error::Missing)),
        },
        Source::AnthropicCosts => match key {
            Some(key) => {
                let start = month_start(now).format("%Y-%m-%dT%H:%M:%SZ");
                let url = format!("https://api.anthropic.com/v1/organizations/cost_report?starting_at={start}&bucket_width=1d&limit=31");
                done(parsed(get(&url, &[("x-api-key", key), ("anthropic-version", "2023-06-01")]), &|b| anthropic_costs(b, s)))
            }
            None => done(Err(Error::Missing)),
        },
    }
}

/// Before this a bucket the service said nothing about came as «0 left» (Antigravity's changelog).
const AGY_WITH_USAGE: [u32; 3] = [1, 5, 28];

fn has_usage(version: &str) -> bool {
    version.split(|c: char| !(c.is_ascii_digit() || c == '.')).any(|word| {
        let parts: Vec<u32> = word.split('.').map_while(|part| part.parse().ok()).collect();
        parts.len() >= 3 && parts[..3] >= AGY_WITH_USAGE[..]
    })
}

/// `agy usage --json` (the Mac's `AntigravityUsage.askAgy`): no window has to be open and none of the quota is spent.
/// Runs only an `agy` known to have the command — an older one could take «usage» for something else — and only signed
/// in, so that no sign-in page opens by itself. None without an answer.
fn ask_agy() -> Option<String> {
    let agy = crate::agents::kind("antigravity").and_then(crate::agents::detect)?;
    let run = |arguments: &[&str], seconds: u64| {
        let mut command = crate::command::command(&agy);
        // No project's own settings: it runs in this app's folder.
        command.args(arguments).current_dir(crate::paths::data_dir());
        crate::command::run(command, Duration::from_secs(seconds)).filter(|output| output.ok()).map(|output| output.stdout)
    };
    run(&["--version"], 15).filter(|version| has_usage(version))?;
    run(&["login", "--status"], 15)?;
    run(&["usage", "--json"], 40)
}

/// «Gemini · 5 ч», «другие · неделя» for the buckets `gemini-5h` and `3p-weekly`.
fn antigravity_title(bucket: &str, s: &Strings) -> String {
    let (family, period) = bucket.rsplit_once('-').map_or((bucket, None), |(family, period)| (family, Some(period)));
    let name = match family {
        "gemini" => "Gemini",
        "3p" => s.t("другие"),
        other => other,
    };
    let Some(period) = period else { return name.to_owned() };
    let minutes = if period == "weekly" { Some(7.0 * 24.0 * 60.0) } else { period.strip_suffix('h').and_then(|hours| hours.parse::<f64>().ok()).map(|hours| hours * 60.0) };
    format!("{name} · {}", minutes.map_or_else(|| period.to_owned(), |minutes| window_title(Some(minutes), s)))
}

/// `command.data.groups[].buckets[]`: `remaining_fraction` and `reset_time` (none while nothing is used). A bucket
/// without `remaining_fraction` is one the service said nothing about, not an empty one. The fullest first.
pub fn antigravity_usage(text: &str, now: DateTime<Utc>, s: &Strings) -> Option<Vec<Window>> {
    let body: Value = serde_json::from_str(text).ok()?;
    let mut windows: Vec<Window> = body["command"]["data"]["groups"]
        .as_array()?
        .iter()
        .flat_map(|group| group["buckets"].as_array().into_iter().flatten())
        .filter_map(|bucket| {
            let left = number(&bucket["remaining_fraction"])?;
            let reset = date(&bucket["reset_time"]);
            if reset.is_some_and(|reset| reset <= now) {
                return None;
            }
            Some(Window::new(antigravity_title(bucket["id"].as_str()?, s), Some((1.0 - left.clamp(0.0, 1.0)) * 100.0), None, reset))
        })
        .collect();
    windows.sort_by(|a, b| b.percent.unwrap_or(0.0).total_cmp(&a.percent.unwrap_or(0.0)));
    (!windows.is_empty()).then_some(windows)
}

/// The command's answer, or the last one kept, which says its time once it is more than ten minutes old.
fn antigravity_limit(answer: Option<&str>, kept: &Path, now: DateTime<Utc>, s: &Strings) -> Limit {
    let source = Source::Antigravity;
    if let Some((text, windows)) = answer.and_then(|text| Some((text, antigravity_usage(text, now, s)?))) {
        if let Err(error) = std::fs::write(kept, text) {
            eprintln!("Antigravity's quota not kept: {error}");
        }
        return Limit { source, windows, error: None };
    }
    let old = std::fs::read_to_string(kept).ok().and_then(|text| antigravity_usage(&text, now, s));
    let at = std::fs::metadata(kept).and_then(|file| file.modified()).ok().map(DateTime::<Utc>::from);
    let (Some(windows), Some(at)) = (old, at) else { return Limit { source, windows: Vec::new(), error: Some(Error::Missing.text(s)) } };
    let error = (now - at > Days::minutes(10)).then(|| {
        let local = at.with_timezone(&chrono::Local);
        let time = if now - at < Days::hours(20) { local.format("%H:%M").to_string() } else { s.weekday_time(&local) };
        s.format("данные на %@ — Antigravity сейчас не отвечает", &[&time])
    });
    Limit { source, windows, error }
}

fn month_start(now: DateTime<Utc>) -> DateTime<Utc> {
    let local = now.with_timezone(&chrono::Local);
    local.date_naive().with_day(1).and_then(|d| d.and_hms_opt(0, 0, 0)).and_then(|d| d.and_local_timezone(chrono::Local).earliest()).map_or(now, |d| d.with_timezone(&Utc))
}

/// `codex app-server` over stdio: initialize, then `account/rateLimits/read`; 10 s at most. The CLI keeps its own
/// sign-in.
pub fn codex_app_server(program: &Path) -> Option<Value> {
    let mut command = crate::command::command(program);
    command.arg("app-server").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
    let mut child = command.spawn().ok()?;
    let mut input = child.stdin.take()?;
    let output = child.stdout.take()?;
    let (sender, answer) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines().map_while(Result::ok) {
            if let Ok(object) = serde_json::from_str::<Value>(&line) {
                if object["id"] == 2 {
                    let _ = sender.send(object);
                    return;
                }
            }
        }
    });
    let mut send = |object: Value| writeln!(input, "{object}").and_then(|_| input.flush());
    let sent = send(json!({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "AIHubBar", "version": "1"}}}))
        .and_then(|_| {
            std::thread::sleep(Duration::from_millis(500));
            send(json!({"jsonrpc": "2.0", "method": "initialized"}))
        })
        .and_then(|_| send(json!({"jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read", "params": {}})));
    let result = if sent.is_ok() { answer.recv_timeout(Duration::from_secs(10)).ok() } else { None };
    drop(input);
    let _ = child.kill();
    let _ = child.wait();
    result
}

fn newest(root: &Path, keep: &dyn Fn(&Path) -> bool, found: &mut Vec<(std::time::SystemTime, PathBuf)>, depth: usize) {
    if depth > 6 {
        return;
    }
    for entry in std::fs::read_dir(root).into_iter().flatten().flatten() {
        let path = entry.path();
        match entry.file_type() {
            Ok(kind) if kind.is_dir() => newest(&path, keep, found, depth + 1),
            Ok(_) if keep(&path) => {
                if let Ok(modified) = entry.metadata().and_then(|m| m.modified()) {
                    found.push((modified, path));
                }
            }
            _ => {}
        }
    }
}

/// The newest Codex session log's last rate-limit line.
pub fn codex_sessions(home: &Path, s: &Strings) -> Option<Vec<Window>> {
    let mut files = Vec::new();
    newest(&home.join(".codex/sessions"), &|p| p.extension().is_some_and(|e| e == "jsonl"), &mut files, 0);
    let (_, path) = files.into_iter().max_by_key(|(modified, _)| *modified)?;
    let text = std::fs::read_to_string(path).ok()?;
    text.lines().rev().find_map(|line| codex_session_line(line, s))
}

/// `gh api /copilot_internal/user`, with gh's own sign-in.
fn copilot_user() -> Result<Value, Error> {
    let gh = crate::command::find("gh").ok_or(Error::Missing)?;
    let mut command = crate::command::command(&gh);
    command.args(["api", "/copilot_internal/user"]);
    let output = crate::command::run(command, Duration::from_secs(20)).ok_or(Error::Missing)?;
    if !output.ok() {
        return Err(Error::Failed(format!("gh api: {}", output.code.unwrap_or(-1))));
    }
    serde_json::from_str(&output.stdout).map_err(|_| Error::Unreadable)
}

/// Gemini CLI's session files of today's Pacific day: their user turns.
pub fn gemini_today_requests(home: &Path, now: DateTime<Utc>) -> usize {
    let (start, _) = pacific_day(now);
    let since: std::time::SystemTime = start.into();
    let mut files = Vec::new();
    newest(&home.join(".gemini/tmp"), &|p| p.extension().is_some_and(|e| e == "json" || e == "jsonl") && p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("session")), &mut files, 0);
    let mut seen = std::collections::HashSet::new();
    files
        .into_iter()
        .filter(|(modified, _)| *modified >= since)
        .filter_map(|(_, path)| std::fs::read_to_string(path).ok())
        .map(|text| gemini_user_turns(&text, start, &mut seen))
        .sum()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s() -> Strings {
        Strings::from_json("{}")
    }

    fn at(text: &str) -> DateTime<Utc> {
        DateTime::parse_from_rfc3339(text).unwrap().with_timezone(&Utc)
    }

    #[test]
    fn codex_answers() {
        let now = at("2026-11-18T12:00:00Z");
        let rpc = json!({"id": 2, "result": {"rateLimits": {"primary": {"usedPercent": 42, "windowDurationMins": 300, "resetsAt": 1_795_000_000}, "secondary": {"usedPercent": "7.5", "windowDurationMins": 10080}}}});
        let windows = codex_rpc(&rpc, now, &s()).unwrap();
        assert_eq!(windows.iter().map(|w| (w.title.as_str(), w.percent)).collect::<Vec<_>>(), [("5 ч", Some(42.0)), ("неделя", Some(7.5))]);
        assert_eq!(windows[0].resets_at, DateTime::from_timestamp(1_795_000_000, 0));
        let line = r#"{"timestamp":"2026-11-18T11:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":90,"window_minutes":43200,"resets_in_seconds":3600}}}}"#;
        let windows = codex_session_line(line, &s()).unwrap();
        assert_eq!((windows[0].title.as_str(), windows[0].resets_at), ("30 дн", Some(at("2026-11-18T12:00:00Z"))));
        assert!(codex_session_line(r#"{"payload":{"type":"agent_message"}}"#, &s()).is_none());
        assert!(codex_rpc(&json!({"result": {}}), now, &s()).is_none());
    }

    #[test]
    fn other_services_answers() {
        let s = s();
        let router = open_router(&json!({"data": {"limit": 20, "limit_remaining": 15, "usage_monthly": 3.5}}), &s).unwrap();
        assert_eq!((router[0].percent, router[0].detail.as_deref(), router[1].detail.as_deref()), (Some(25.0), Some("осталось $15.00 из $20.00"), Some("$3.50")));
        let pilot = copilot(&json!({"quota_reset_date": "2026-12-01", "quota_snapshots": {"premium_interactions": {"entitlement": 300, "remaining": 75}, "chat": {"unlimited": true}}}), &s).unwrap();
        assert_eq!(pilot.len(), 1);
        assert_eq!((pilot[0].title.as_str(), pilot[0].percent, pilot[0].detail.as_deref()), ("премиум-запросы", Some(75.0), Some("осталось 75 из 300")));
        assert_eq!(pilot[0].resets_at, Some(at("2026-12-01T00:00:00Z")));
        let costs = openai_costs(&json!({"data": [{"results": [{"amount": {"value": 1.25}}, {"amount": {"value": "0.5"}}]}]}), &s).unwrap();
        assert_eq!(costs[0].detail.as_deref(), Some("$1.75"));
        let anthropic = anthropic_costs(&json!({"data": [{"results": [{"amount": "1234.5"}]}]}), &s).unwrap();
        assert_eq!(anthropic[0].detail.as_deref(), Some("$12.35"));
        assert!(open_router(&json!({}), &s).is_none() && copilot(&json!({"x": 1}), &s).is_none());
        assert_eq!(Error::Http(401).text(&s), "ключ или вход не подходят (HTTP 401)");
    }

    /// The answer of agy 1.6.3, 2026-12-25, as the Mac's test has it.
    #[test]
    fn antigravity_s_own_command() {
        let now = at("2026-12-25T05:10:00Z");
        let usage = r#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
            {"name":"Gemini","buckets":[{"id":"gemini-weekly","remaining_fraction":0.96,"reset_time":"2026-12-31T05:00:00Z"},{"id":"gemini-5h","remaining_fraction":0.85,"reset_time":"2026-12-25T08:32:34Z"}]},
            {"name":"3p","buckets":[{"id":"3p-weekly","remaining_fraction":1},{"id":"3p-5h"}]}]}}}"#;
        let windows = antigravity_usage(usage, now, &s()).unwrap();
        let shown: Vec<_> = windows.iter().map(|w| (w.title.as_str(), w.percent.unwrap().round())).collect();
        assert_eq!(shown, [("Gemini · 5 ч", 15.0), ("Gemini · неделя", 4.0), ("другие · неделя", 0.0)], "the fullest first; no figure, no limit");
        assert_eq!((windows[0].resets_at, windows[2].resets_at), (Some(at("2026-12-25T08:32:34Z")), None));
        assert_eq!(antigravity_usage(usage, now + Days::hours(6), &s()).unwrap().len(), 2, "a passed reset is no limit");
        assert!(antigravity_usage(r#"{"status":"ERROR","response":"sign in"}"#, now, &s()).is_none() && antigravity_usage("not json", now, &s()).is_none());
        assert!(["1.5.28\r\n", "1.6.4", "agy 1.10.0", "2.0.0"].into_iter().all(has_usage));
        assert!(!["1.5.27", "1.4.99", "", "dev"].into_iter().any(has_usage));

        let kept = std::env::temp_dir().join(format!("agy-usage-{}.json", std::process::id()));
        let _ = std::fs::remove_file(&kept);
        assert!(antigravity_limit(None, &kept, now, &s()).windows.is_empty(), "nothing yet");
        assert_eq!(antigravity_limit(Some(usage), &kept, now, &s()).error, None);
        // The file is written now; this answer's resets are in the past by then, so its time is moved instead.
        let file = std::fs::File::options().write(true).open(&kept).unwrap();
        file.set_modified((now - Days::minutes(5)).into()).unwrap();
        let missed = antigravity_limit(None, &kept, now, &s());
        assert_eq!((missed.windows.len(), missed.error), (3, None), "one missed answer, minutes old");
        file.set_modified((now - Days::hours(1)).into()).unwrap();
        assert!(antigravity_limit(None, &kept, now, &s()).error.is_some_and(|error| error.contains("Antigravity")));
        std::fs::remove_file(kept).unwrap();
    }

    #[test]
    fn gemini_days_and_turns() {
        assert_eq!(pacific_offset_hours(at("2026-07-01T12:00:00Z")), -7);
        assert_eq!(pacific_offset_hours(at("2026-12-01T12:00:00Z")), -8);
        assert_eq!(pacific_offset_hours(at("2026-03-08T09:59:00Z")), -8, "just before the switch in March 2026");
        assert_eq!(pacific_offset_hours(at("2026-03-08T10:00:00Z")), -7);
        assert_eq!(pacific_offset_hours(at("2026-11-01T08:59:00Z")), -7);
        assert_eq!(pacific_offset_hours(at("2026-11-01T09:00:00Z")), -8);
        let (start, next) = pacific_day(at("2026-11-18T05:00:00Z"));
        assert_eq!((start, next), (at("2026-11-17T08:00:00Z"), at("2026-11-18T08:00:00Z")));
        let session = json!({"messages": [
            {"type": "user", "timestamp": "2026-11-18T09:00:00Z"},
            {"role": "user", "timestamp": "2026-11-18T07:00:00Z"},
            {"type": "gemini", "timestamp": "2026-11-18T09:01:00Z"}
        ]});
        let mut seen = std::collections::HashSet::new();
        assert_eq!(gemini_user_turns(&session.to_string(), at("2026-11-18T08:00:00Z"), &mut seen), 1);
        // Gemini CLI 0.73.0: a line per record; a message again when it changes, the whole list in `$set`, a cut last line.
        let lines = r#"{"sessionId":"a","startTime":"2026-11-18T07:50:00Z","kind":"main"}
{"id":"u1","timestamp":"2026-11-18T07:59:00Z","type":"user"}
{"id":"u2","timestamp":"2026-11-18T09:00:00Z","type":"user"}
{"id":"g1","timestamp":"2026-11-18T09:00:05Z","type":"gemini"}
{"id":"u2","timestamp":"2026-11-18T09:00:00Z","type":"user"}
{"$set":{"messages":[{"id":"u2","timestamp":"2026-11-18T09:00:00Z","type":"user"},{"id":"u3","timestamp":"2026-11-18T10:00:00Z","type":"user"}]}}
{"id":"u4","timestamp":"2026-11-18T11:"#;
        assert_eq!(gemini_user_turns(lines, at("2026-11-18T08:00:00Z"), &mut seen), 2, "u2 and u3");
        assert_eq!(gemini_user_turns(lines, at("2026-11-18T08:00:00Z"), &mut seen), 0, "the same messages in another file");
        let window = gemini_requests(250, 1000, at("2026-11-18T09:00:00Z"), &s());
        assert_eq!((window.percent, window.detail.as_deref(), window.resets_at), (Some(25.0), Some("250 из 1000"), Some(at("2026-11-19T08:00:00Z"))));
    }

    #[test]
    fn forecast_and_alerts() {
        let start = at("2026-11-18T10:00:00Z");
        assert_eq!(runs_out((start, 20.0), (start + Days::minutes(10), 30.0), None), None, "under 15 minutes");
        assert_eq!(runs_out((start, 20.0), (start + Days::hours(1), 60.0), None), Some(start + Days::hours(2)));
        assert_eq!(runs_out((start, 20.0), (start + Days::hours(1), 60.0), Some(start + Days::minutes(90))), None, "the reset comes first");
        let mut history = crate::limit_history::LimitHistory::default();
        let mut limit = Limit { source: Source::Codex, windows: vec![Window::new("5 ч".into(), Some(20.0), None, None)], error: None };
        history.apply(&mut limit, start);
        limit.windows[0].percent = Some(60.0);
        history.apply(&mut limit, start + Days::hours(1));
        assert_eq!(limit.windows[0].runs_out_at, Some(start + Days::hours(2)));

        let s = s();
        let mut notified = std::collections::HashSet::new();
        limit.windows[0].percent = Some(85.0);
        let first = alerts(&limit, &[50, 80, 95], &mut notified, &s, start);
        assert_eq!(first.len(), 1);
        assert_eq!(first[0].0, "Codex: использовано 85 %");
        assert!(alerts(&limit, &[50, 80, 95], &mut notified, &s, start).is_empty(), "once per threshold");
        limit.windows[0].percent = Some(96.0);
        assert_eq!(alerts(&limit, &[50, 80, 95], &mut notified, &s, start).len(), 1, "the next threshold");
    }

    #[test]
    fn the_main_service() {
        let codex = Limit { source: Source::Codex, windows: vec![Window::new("5 ч".into(), Some(40.0), None, None)], error: None };
        let router = Limit { source: Source::OpenRouter, windows: vec![Window::new("за месяц".into(), None, Some("$1".into()), None)], error: None };
        let others = [router.clone(), codex.clone()];
        assert_eq!(pick(AUTO, true, &others), Some(Main::Claude));
        assert_eq!(pick(AUTO, false, &others), Some(Main::Hub(Source::Codex)), "spend alone has no limits to lead with");
        assert_eq!(pick("codex", true, &others), Some(Main::Hub(Source::Codex)));
        assert_eq!(pick("openRouter", true, &others), Some(Main::Claude), "a choice without limits falls back");
        assert_eq!(pick(CLAUDE, false, &others), Some(Main::Hub(Source::Codex)), "Claude chosen but not signed in");
        assert_eq!(pick(AUTO, false, &[router]), None);
        assert_eq!(choices("gemini", &others), [Source::Codex, Source::Gemini], "the saved one stays offered");
    }

    #[test]
    fn files_on_disk() {
        let home = std::env::temp_dir().join(format!("claudepult-hub-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        let day = home.join(".codex/sessions/2026/11/18");
        std::fs::create_dir_all(&day).unwrap();
        std::fs::write(day.join("rollout-a.jsonl"), "{\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":33}}}}\n{\"payload\":{\"type\":\"other\"}}\n").unwrap();
        let windows = codex_sessions(&home, &s()).unwrap();
        assert_eq!(windows[0].percent, Some(33.0));
        assert!(present(Source::Codex, &home, false));
        assert!(!present(Source::OpenRouter, &home, false) && present(Source::OpenRouter, &home, true));
        let gemini = home.join(".gemini/tmp/abc/chats");
        std::fs::create_dir_all(&gemini).unwrap();
        let now = Utc::now();
        std::fs::write(gemini.join("session-1.json"), json!({"messages": [{"type": "user", "timestamp": now.to_rfc3339()}, {"type": "user", "timestamp": now.to_rfc3339()}]}).to_string()).unwrap();
        assert_eq!(gemini_today_requests(&home, now), 2);
        std::fs::write(gemini.join("session-2.jsonl"), format!("{}\n{}\n", json!({"sessionId": "b"}), json!({"id": "u1", "type": "user", "timestamp": now.to_rfc3339()}))).unwrap();
        assert_eq!(gemini_today_requests(&home, now), 3);
        std::fs::remove_dir_all(home).unwrap();
    }
}
