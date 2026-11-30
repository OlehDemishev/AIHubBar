//! «Экономика AI» (the Mac's `ModelPrices`, `ModelSpeeds`, `ModelPriceStore`): public list prices of the models behind
//! an API, to compare what one task would cost with each, what the person's own 30 days of Claude Code would cost at
//! each model's prices, and how long the model takes to answer a task.
//!
//! The prices are not shipped (they change): they come from models.dev — an open list under the MIT licence, dollars
//! per million tokens — when the window opens, and are kept in `model-prices.json` until the next day. The speeds come
//! from OpenRouter's statistics of the last 30 minutes, which it gives only with a key: the person's own («Сервисы AI»
//! → OpenRouter) is used, and reading statistics costs no credits; kept in `model-speeds.json` for a day. Only model
//! names go out; the key goes to openrouter.ai only.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::Path;
use std::time::Duration;

pub const PRICES_URL: &str = "https://models.dev/api.json";
pub const OPENROUTER_MODELS: &str = "https://openrouter.ai/api/v1/models";

/// The app's providers under models.dev's ids, with their author and their own API's name at OpenRouter. Only a
/// provider's own API is taken — the same model resold by a cloud is another price list.
const SOURCES: [(&str, &str, &str, &str); 10] = [
    ("anthropic", "anthropic", "anthropic", "Anthropic"),
    ("openai", "openai", "openai", "OpenAI"),
    ("google", "google", "google", "Google AI Studio"),
    ("xai", "xai", "x-ai", "xAI"),
    ("deepseek", "deepseek", "deepseek", "DeepSeek"),
    ("mistral", "mistral", "mistralai", "Mistral"),
    ("qwen", "alibaba", "qwen", "Alibaba"),
    ("kimi", "moonshotai", "moonshotai", "Moonshot AI"),
    ("glm", "zai", "z-ai", "Z.AI"),
    ("minimax", "minimax", "minimax", "MiniMax"),
];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelPrice {
    /// The app's provider id (`ai::PROVIDERS`).
    pub provider: String,
    /// The model's id as the provider's API takes it.
    pub model: String,
    pub name: String,
    /// Dollars per million tokens.
    pub input: f64,
    pub output: f64,
    #[serde(default)]
    pub cache_read: Option<f64>,
    #[serde(default)]
    pub cache_write: Option<f64>,
    /// The context window, in tokens.
    #[serde(default)]
    pub context: Option<u64>,
    /// `yyyy-MM-dd`.
    #[serde(default)]
    pub released: Option<String>,
}

impl ModelPrice {
    pub fn id(&self) -> String {
        format!("{}/{}", self.provider, self.model)
    }

    /// What `tokens` would cost. A provider that names no cache price is counted as the app counts elsewhere: a cache
    /// read at a tenth of the input price, a cache write a quarter above it.
    pub fn cost(&self, tokens: &TaskTokens) -> f64 {
        let read = self.cache_read.unwrap_or(self.input * 0.1);
        let write = self.cache_write.unwrap_or(self.input * 1.25);
        (tokens.input as f64 * self.input + tokens.cache_read as f64 * read + tokens.cache_write as f64 * write + tokens.output as f64 * self.output) / 1_000_000.0
    }
}

/// The tokens of one piece of work, split the way the providers bill them.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskTokens {
    pub input: u64,
    pub cache_read: u64,
    pub cache_write: u64,
    pub output: u64,
}

impl TaskTokens {
    /// The person's own Claude Code tokens of these days.
    pub fn of(days: &[crate::token_usage::UsageDay]) -> TaskTokens {
        days.iter().fold(TaskTokens::default(), |sum, day| TaskTokens { input: sum.input + day.input, cache_read: sum.cache_read + day.cache_read, cache_write: sum.cache_write + day.cache_write, output: sum.output + day.output })
    }
}

/// Three sizes of work to price a model with. An assumption, not a measurement: an agent rereads its context at every
/// step, so most of a long task is cache reads.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TaskSize {
    Question,
    Task,
    Large,
}

impl TaskSize {
    /// Requests to the model the work takes: each waits for the first token.
    pub fn steps(self) -> u32 {
        match self {
            TaskSize::Question => 1,
            TaskSize::Task => 20,
            TaskSize::Large => 120,
        }
    }

    pub fn tokens(self) -> TaskTokens {
        match self {
            TaskSize::Question => TaskTokens { input: 3_000, output: 1_000, ..TaskTokens::default() },
            TaskSize::Task => TaskTokens { input: 40_000, cache_read: 1_200_000, cache_write: 80_000, output: 12_000 },
            TaskSize::Large => TaskTokens { input: 200_000, cache_read: 9_000_000, cache_write: 500_000, output: 80_000 },
        }
    }
}

fn number(value: &serde_json::Value) -> Option<f64> {
    value.as_f64().filter(|_| !value.is_boolean())
}

/// Reads models.dev's `api.json`: `{provider id: {"models": {model id: {...}}}}`. Text models that take tools and have a
/// price; embeddings, image and audio models and retired ones are left out. Sorted by provider, newest first.
pub fn parse_prices(body: &[u8]) -> Vec<ModelPrice> {
    let Ok(root) = serde_json::from_slice::<serde_json::Value>(body) else { return Vec::new() };
    let mut found = Vec::new();
    for (provider, source, _, _) in SOURCES {
        let Some(models) = root[source]["models"].as_object() else { continue };
        for (key, entry) in models {
            let cost = &entry["cost"];
            let (Some(input), Some(output)) = (number(&cost["input"]), number(&cost["output"])) else { continue };
            if input <= 0.0 || output <= 0.0 || entry["tool_call"].as_bool() != Some(true) || entry["status"].as_str() == Some("deprecated") {
                continue;
            }
            if !entry["modalities"]["output"].as_array().is_some_and(|list| list.iter().any(|kind| kind == "text")) {
                continue;
            }
            let model = entry["id"].as_str().unwrap_or(key).to_owned();
            found.push(ModelPrice {
                provider: provider.to_owned(),
                name: entry["name"].as_str().map(str::to_owned).unwrap_or_else(|| model.clone()),
                model,
                input,
                output,
                cache_read: number(&cost["cache_read"]),
                cache_write: number(&cost["cache_write"]),
                context: number(&entry["limit"]["context"]).map(|n| n as u64),
                released: entry["release_date"].as_str().map(str::to_owned),
            });
        }
    }
    let order: HashMap<&str, usize> = SOURCES.iter().enumerate().map(|(i, s)| (s.0, i)).collect();
    found.sort_by(|a, b| order[a.provider.as_str()].cmp(&order[b.provider.as_str()]).then(b.released.cmp(&a.released)).then(a.model.cmp(&b.model)));
    found
}

// MARK: - Speeds from OpenRouter

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelSpeed {
    pub tokens_per_second: f64,
    /// Seconds to the first token.
    pub latency: f64,
    /// False when the model's own provider isn't on OpenRouter and the figures are the median of other hosts.
    pub own_provider: bool,
}

impl ModelSpeed {
    /// Seconds the model spends answering `output` tokens over `steps` requests. Tools and pauses are not in it.
    pub fn seconds(&self, output: u64, steps: u32) -> f64 {
        steps as f64 * self.latency + output as f64 / self.tokens_per_second.max(0.1)
    }
}

/// One way to write a model's name for both lists: lowercase, dots as hyphens, no `:variant`, no date at the end.
pub fn normalized(name: &str) -> String {
    let mut text = name.to_lowercase();
    if let Some(colon) = text.find(':') {
        text.truncate(colon);
    }
    let text = text.replace('.', "-");
    let bytes = text.as_bytes();
    let digits = |range: std::ops::Range<usize>| range.clone().all(|i| bytes.get(i).is_some_and(u8::is_ascii_digit));
    let n = bytes.len();
    // `-2026-11-09` or `-20261109` at the end.
    if n > 11 && bytes[n - 11] == b'-' && digits(n - 10..n - 6) && bytes[n - 6] == b'-' && digits(n - 5..n - 3) && bytes[n - 3] == b'-' && digits(n - 2..n) {
        return text[..n - 11].to_owned();
    }
    if n > 9 && bytes[n - 9] == b'-' && digits(n - 8..n) {
        return text[..n - 9].to_owned();
    }
    text
}

/// OpenRouter's slug for each priced model it also lists, by `ModelPrice::id`. A provider's model found under its own
/// author, else — when the name is one author's only — under that one (another provider resells it).
pub fn slugs(models: &[ModelPrice], openrouter: &[u8]) -> HashMap<String, String> {
    let Ok(root) = serde_json::from_slice::<serde_json::Value>(openrouter) else { return HashMap::new() };
    let (mut by_name, mut any_author): (HashMap<String, String>, HashMap<String, Vec<String>>) = (HashMap::new(), HashMap::new());
    for id in root["data"].as_array().into_iter().flatten().filter_map(|entry| entry["id"].as_str()) {
        if id.contains(':') {
            continue;
        }
        let Some((author, rest)) = id.split_once('/') else { continue };
        let name = normalized(rest);
        by_name.insert(format!("{author}/{name}"), id.to_owned());
        let list = any_author.entry(name).or_default();
        if !list.iter().any(|known| known == id) {
            list.push(id.to_owned());
        }
    }
    let mut found = HashMap::new();
    for model in models {
        let Some((_, _, author, _)) = SOURCES.iter().find(|s| s.0 == model.provider) else { continue };
        let full = normalized(&model.model);
        let name = full.rsplit('/').next().unwrap_or(&full).to_owned();
        if let Some(slug) = by_name.get(&format!("{author}/{name}")) {
            found.insert(model.id(), slug.clone());
        } else if let Some([only]) = any_author.get(&name).map(Vec::as_slice) {
            found.insert(model.id(), only.clone());
        }
    }
    found
}

fn median(values: &mut [f64]) -> f64 {
    values.sort_by(|a, b| a.total_cmp(b));
    match values.len() {
        0 => 0.0,
        n if n % 2 == 1 => values[n / 2],
        n => (values[n / 2 - 1] + values[n / 2]) / 2.0,
    }
}

/// The speed of one model from its endpoints: the own provider's medians when it is there, else the median over the
/// hosts that have figures. None when none has.
pub fn speed(endpoints: &[u8], host: &str) -> Option<ModelSpeed> {
    let root: serde_json::Value = serde_json::from_slice(endpoints).ok()?;
    let measured: Vec<(String, f64, f64)> = root["data"]["endpoints"]
        .as_array()?
        .iter()
        .filter_map(|endpoint| {
            let tps = endpoint["throughput_last_30m"]["p50"].as_f64().filter(|v| *v > 0.0)?;
            let latency = endpoint["latency_last_30m"]["p50"].as_f64().filter(|v| *v >= 0.0)?;
            Some((endpoint["provider_name"].as_str().unwrap_or_default().to_owned(), tps, latency / 1000.0))
        })
        .collect();
    let own: Vec<&(String, f64, f64)> = measured.iter().filter(|m| m.0.eq_ignore_ascii_case(host)).collect();
    let chosen: Vec<&(String, f64, f64)> = if own.is_empty() { measured.iter().collect() } else { own.clone() };
    if chosen.is_empty() {
        return None;
    }
    Some(ModelSpeed { tokens_per_second: median(&mut chosen.iter().map(|m| m.1).collect::<Vec<_>>()), latency: median(&mut chosen.iter().map(|m| m.2).collect::<Vec<_>>()), own_provider: !own.is_empty() })
}

/// An alias such as «Ministral 3 3B (latest)» answers as fast as the model of the same name without the mark.
pub fn with_aliases(mut speeds: HashMap<String, ModelSpeed>, models: &[ModelPrice]) -> HashMap<String, ModelSpeed> {
    let by_name: HashMap<String, ModelSpeed> = models.iter().filter_map(|model| speeds.get(&model.id()).map(|speed| (format!("{}\n{}", model.provider, model.name), *speed))).collect();
    for model in models {
        if speeds.contains_key(&model.id()) {
            continue;
        }
        if let Some(base) = model.name.strip_suffix("(latest)") {
            if let Some(speed) = by_name.get(&format!("{}\n{}", model.provider, base.trim())) {
                speeds.insert(model.id(), *speed);
            }
        }
    }
    speeds
}

// MARK: - The table

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    #[serde(flatten)]
    pub price: ModelPrice,
    pub provider_title: String,
    /// The chosen task at this model's prices, in dollars.
    pub task_cost: f64,
    /// The person's own tokens of the last 30 days at this model's prices.
    pub month_cost: f64,
    pub speed: Option<ModelSpeed>,
    /// Seconds the model spends answering the chosen task; none without a speed.
    pub task_seconds: Option<f64>,
}

/// The rows for a task, a provider (or all), words of a search and, with `since` (`yyyy-MM-dd`), only models released
/// that day or later.
pub fn rows(models: &[ModelPrice], size: TaskSize, month: &TaskTokens, provider: Option<&str>, search: &str, since: Option<&str>, speeds: &HashMap<String, ModelSpeed>) -> Vec<Row> {
    let words: Vec<String> = search.to_lowercase().split_whitespace().map(str::to_owned).collect();
    let task = size.tokens();
    models
        .iter()
        .filter(|model| provider.is_none_or(|p| model.provider == p))
        .filter(|model| since.is_none_or(|since| model.released.as_deref().unwrap_or("") >= since))
        .filter_map(|model| {
            let title = crate::ai::provider(&model.provider).map(|p| p.title.to_owned()).unwrap_or_else(|| model.provider.clone());
            let text = format!("{} {} {}", model.name, model.model, title).to_lowercase();
            if !words.iter().all(|word| text.contains(word.as_str())) {
                return None;
            }
            let speed = speeds.get(&model.id()).copied();
            Some(Row { provider_title: title, task_cost: model.cost(&task), month_cost: model.cost(month), task_seconds: speed.map(|s| s.seconds(task.output, size.steps())), speed, price: model.clone() })
        })
        .collect()
}

// MARK: - Kept for a day

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PriceList {
    /// RFC 3339.
    pub fetched_at: String,
    pub models: Vec<ModelPrice>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedList {
    /// RFC 3339.
    pub fetched_at: String,
    pub speeds: HashMap<String, ModelSpeed>,
}

/// A day: list prices change a few times a year, and the download is several megabytes.
pub fn is_stale(fetched_at: &str, now: DateTime<Utc>) -> bool {
    DateTime::parse_from_rfc3339(fetched_at).map(|at| now - at.with_timezone(&Utc) > chrono::Duration::hours(24)).unwrap_or(true)
}

fn moment(now: DateTime<Utc>) -> String {
    now.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

pub fn load<T: for<'de> Deserialize<'de>>(path: &Path) -> Option<T> {
    serde_json::from_str(&std::fs::read_to_string(path).ok()?).ok()
}

pub fn save<T: Serialize>(path: &Path, value: &T) {
    if let Some(folder) = path.parent() {
        let _ = std::fs::create_dir_all(folder);
    }
    if let Ok(text) = serde_json::to_string(value) {
        let _ = std::fs::write(path, text);
    }
}

/// A JSON GET; the key, when given, goes only to openrouter.ai over https.
pub fn get(url: &str, key: Option<&str>, timeout: Duration) -> Result<Vec<u8>, String> {
    let agent: ureq::Agent = ureq::Agent::config_builder().http_status_as_error(false).timeout_global(Some(timeout)).build().into();
    let mut request = agent.get(url).header("Accept", "application/json").header("User-Agent", "AIHubBar");
    if let Some(key) = key.filter(|_| url.starts_with("https://openrouter.ai/")) {
        request = request.header("Authorization", &format!("Bearer {key}"));
    }
    let mut response = request.call().map_err(|error| error.to_string())?;
    if response.status().as_u16() != 200 {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    response.body_mut().with_config().limit(64 * 1024 * 1024).read_to_vec().map_err(|error| error.to_string())
}

/// Downloads the prices and keeps them. An answer with nothing recognised keeps the old list.
pub fn refresh_prices(path: &Path, now: DateTime<Utc>) -> Result<PriceList, String> {
    let body = get(PRICES_URL, None, Duration::from_secs(60))?;
    let models = parse_prices(&body);
    if models.is_empty() {
        return Err("unreadable".into());
    }
    let list = PriceList { fetched_at: moment(now), models };
    save(path, &list);
    Ok(list)
}

/// Asks OpenRouter how fast each priced model answers: its public model list to find the models, then each model's
/// endpoints with the person's key, six at a time. Only model names go out.
pub fn refresh_speeds(path: &Path, models: &[ModelPrice], key: &str, now: DateTime<Utc>) -> Result<SpeedList, String> {
    let catalog = get(OPENROUTER_MODELS, None, Duration::from_secs(30))?;
    let found_slugs: Vec<(String, String)> = slugs(models, &catalog).into_iter().collect();
    let hosts: HashMap<String, &str> = models.iter().map(|model| (model.id(), SOURCES.iter().find(|s| s.0 == model.provider).map(|s| s.3).unwrap_or(""))).collect();
    let mut found = HashMap::new();
    for batch in found_slugs.chunks(6) {
        let answers: Vec<(String, Option<ModelSpeed>)> = std::thread::scope(|scope| {
            let handles: Vec<_> = batch
                .iter()
                .map(|(id, slug)| {
                    let host = hosts.get(id).copied().unwrap_or("");
                    scope.spawn(move || (id.clone(), get(&format!("https://openrouter.ai/api/v1/models/{slug}/endpoints"), Some(key), Duration::from_secs(30)).ok().and_then(|body| speed(&body, host))))
                })
                .collect();
            handles.into_iter().filter_map(|handle| handle.join().ok()).collect()
        });
        found.extend(answers.into_iter().filter_map(|(id, speed)| speed.map(|speed| (id, speed))));
    }
    if found.is_empty() {
        return Err("no figures".into());
    }
    let list = SpeedList { fetched_at: moment(now), speeds: with_aliases(found, models) };
    save(path, &list);
    Ok(list)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn models_dev() -> Vec<u8> {
        serde_json::to_vec(&serde_json::json!({
            "anthropic": {"models": {
                "claude-fable-5-2": {"id": "claude-fable-5-2", "name": "Claude Fable 5.2", "tool_call": true, "modalities": {"output": ["text"]}, "cost": {"input": 5, "output": 25, "cache_read": 0.5, "cache_write": 6.25}, "limit": {"context": 1000000}, "release_date": "2026-11-09"},
                "claude-old": {"name": "Old", "tool_call": true, "status": "deprecated", "modalities": {"output": ["text"]}, "cost": {"input": 1, "output": 2}},
                "embed": {"name": "Embed", "tool_call": true, "modalities": {"output": ["embedding"]}, "cost": {"input": 1, "output": 1}},
                "free": {"name": "Free", "tool_call": true, "modalities": {"output": ["text"]}, "cost": {"input": 0, "output": 0}},
            }},
            "mistral": {"models": {
                "ministral-3b-latest": {"name": "Ministral 3 3B (latest)", "tool_call": true, "modalities": {"output": ["text"]}, "cost": {"input": 0.1, "output": 0.1}, "release_date": "2026-10-01"},
                "ministral-3b-2510": {"name": "Ministral 3 3B", "tool_call": true, "modalities": {"output": ["text"]}, "cost": {"input": 0.1, "output": 0.1}, "release_date": "2026-10-01"},
                "no-tools": {"name": "No tools", "tool_call": false, "modalities": {"output": ["text"]}, "cost": {"input": 1, "output": 1}},
            }},
            "amazon-bedrock": {"models": {"claude-fable-5-2": {"tool_call": true, "modalities": {"output": ["text"]}, "cost": {"input": 9, "output": 9}}}},
        }))
        .unwrap()
    }

    #[test]
    fn prices_are_read_from_the_providers_own_apis() {
        let models = parse_prices(&models_dev());
        assert_eq!(models.iter().map(|m| m.id()).collect::<Vec<_>>(), ["anthropic/claude-fable-5-2", "mistral/ministral-3b-2510", "mistral/ministral-3b-latest"], "no retired, embedding, free, tool-less or resold models");
        let fable = &models[0];
        assert_eq!((fable.context, fable.cache_read, fable.released.as_deref()), (Some(1_000_000), Some(0.5), Some("2026-11-09")));
        assert!(parse_prices(b"not json").is_empty());
    }

    #[test]
    fn a_task_and_a_month_are_priced() {
        let models = parse_prices(&models_dev());
        let fable = &models[0];
        let task = TaskSize::Task.tokens();
        let expected = (40_000.0 * 5.0 + 1_200_000.0 * 0.5 + 80_000.0 * 6.25 + 12_000.0 * 25.0) / 1e6;
        assert!((fable.cost(&task) - expected).abs() < 1e-9);
        let mistral = &models[1];
        assert!((mistral.cost(&TaskTokens { cache_read: 1_000_000, ..TaskTokens::default() }) - 0.01).abs() < 1e-9, "a cache read at a tenth of the input price when none is named");
        let month = TaskTokens { input: 1_000_000, ..TaskTokens::default() };
        let rows = rows(&models, TaskSize::Question, &month, Some("anthropic"), "", Some("2025-11-30"), &HashMap::new());
        assert_eq!(rows.len(), 1);
        assert_eq!((rows[0].provider_title.as_str(), rows[0].month_cost, rows[0].task_seconds), ("Anthropic", 5.0, None));
        assert_eq!(super::rows(&models, TaskSize::Question, &month, None, "ministral latest", None, &HashMap::new()).len(), 1, "every word of the search");
        assert!(super::rows(&models, TaskSize::Question, &month, None, "", Some("2026-11-01"), &HashMap::new()).iter().all(|r| r.price.provider == "anthropic"), "only the last year's");
    }

    #[test]
    fn speeds_come_from_the_models_own_host() {
        assert_eq!(normalized("claude-fable-5.2:batch"), "claude-fable-5-2");
        assert_eq!(normalized("claude-fable-5-2-20261109"), "claude-fable-5-2");
        assert_eq!(normalized("gpt-6-2026-10-01"), "gpt-6");
        let models = parse_prices(&models_dev());
        let openrouter = serde_json::to_vec(&serde_json::json!({"data": [{"id": "anthropic/claude-fable-5.2"}, {"id": "anthropic/claude-fable-5.2:thinking"}, {"id": "mistralai/ministral-3b-2510"}]})).unwrap();
        let found = slugs(&models, &openrouter);
        assert_eq!(found.get("anthropic/claude-fable-5-2").map(String::as_str), Some("anthropic/claude-fable-5.2"));
        assert_eq!(found.get("mistral/ministral-3b-2510").map(String::as_str), Some("mistralai/ministral-3b-2510"));

        let endpoints = serde_json::to_vec(&serde_json::json!({"data": {"endpoints": [
            {"provider_name": "Anthropic", "throughput_last_30m": {"p50": 40}, "latency_last_30m": {"p50": 800}},
            {"provider_name": "Amazon Bedrock", "throughput_last_30m": {"p50": 90}, "latency_last_30m": {"p50": 300}},
            {"provider_name": "Google Vertex", "throughput_last_30m": null, "latency_last_30m": null},
        ]}}))
        .unwrap();
        let own = speed(&endpoints, "Anthropic").unwrap();
        assert_eq!((own.tokens_per_second, own.latency, own.own_provider), (40.0, 0.8, true));
        let others = speed(&endpoints, "OpenAI").unwrap();
        assert_eq!((others.tokens_per_second, others.own_provider), (65.0, false), "the median of the other hosts");
        assert!(speed(br#"{"data": {"endpoints": []}}"#, "Anthropic").is_none());
        assert!((own.seconds(12_000, 20) - (20.0 * 0.8 + 300.0)).abs() < 1e-9);

        let mut speeds = HashMap::new();
        speeds.insert("mistral/ministral-3b-2510".to_owned(), own);
        let with = with_aliases(speeds, &models);
        assert!(with.contains_key("mistral/ministral-3b-latest"), "«(latest)» answers as its model");
    }

    #[test]
    fn a_list_is_kept_for_a_day() {
        let now = Utc::now();
        assert!(!is_stale(&moment(now - chrono::Duration::hours(23)), now) && is_stale(&moment(now - chrono::Duration::hours(25)), now) && is_stale("garbage", now));
        let folder = std::env::temp_dir().join(format!("economics-{}", std::process::id()));
        let path = folder.join("model-prices.json");
        let list = PriceList { fetched_at: moment(now), models: parse_prices(&models_dev()) };
        save(&path, &list);
        let back: PriceList = load(&path).unwrap();
        assert_eq!(back.models, list.models);
        let _ = std::fs::remove_dir_all(&folder);
    }
}
