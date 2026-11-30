//! The «Экономика AI» window (`claudepult_core::economics`, the Mac's `EconomicsWindow`): the models behind ten
//! providers' APIs side by side — input and output prices, the context window, what one task would cost and take, and
//! what the person's own 30 days of Claude Code would cost at each model's prices.

use claudepult_core::economics::{self, ModelSpeed, PriceList, Row, SpeedList, TaskSize, TaskTokens};
use claudepult_core::paths;
use serde::Serialize;
use std::collections::HashMap;
use tauri::{AppHandle, Manager};

/// The person's OpenRouter key from «Сервисы AI»; only read, only for OpenRouter's speed statistics.
const OPENROUTER_KEY: &str = "hub-openrouter";

fn prices_file() -> std::path::PathBuf {
    paths::data_dir().join("model-prices.json")
}

fn speeds_file() -> std::path::PathBuf {
    paths::data_dir().join("model-speeds.json")
}

/// Opens (or brings forward) the window.
pub(crate) fn show(app: &AppHandle) {
    if let Some(panel) = app.get_webview_window("panel") {
        let _ = panel.hide();
    }
    if let Some(window) = app.get_webview_window("economics") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let title = format!("{} — {}", claudepult_core::APP_NAME, crate::strings(app).t("Экономика AI"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let _ = tauri::WebviewWindowBuilder::new(&app, "economics", tauri::WebviewUrl::App("economics.html".into())).title(title).inner_size(1000.0, 640.0).min_inner_size(820.0, 460.0).center().build();
    });
}

#[tauri::command]
pub fn open_economics(app: AppHandle) {
    show(&app);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Provider {
    id: &'static str,
    title: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct View {
    rows: Vec<Row>,
    providers: Vec<Provider>,
    /// When the prices and the speeds were downloaded (RFC 3339); none when never.
    prices_at: Option<String>,
    speeds_at: Option<String>,
    /// The person has an OpenRouter key: «Время задачи» can be asked for.
    has_key: bool,
    /// The speeds are a day old or missing and a key is there: the window asks for them next.
    speeds_stale: bool,
    /// Why the prices could not be downloaded this time.
    failure: Option<String>,
    steps: u32,
    task: TaskTokens,
}

/// The person's Claude Code tokens of the last 30 days, from «История расхода»'s `usage-days.json`.
fn month() -> TaskTokens {
    let days: Vec<claudepult_core::token_usage::UsageDay> = economics::load(&paths::data_dir().join("usage-days.json")).unwrap_or_default();
    let since = (chrono::Local::now() - chrono::Duration::days(30)).format("%Y-%m-%d").to_string();
    TaskTokens::of(&days.into_iter().filter(|day| day.day >= since).collect::<Vec<_>>())
}

/// The table for a task size, a provider (or all), a search and «Только за последний год». The prices are downloaded
/// when there are none, when they are a day old, or on «Обновить цены».
#[tauri::command]
pub async fn economics_view(size: TaskSize, provider: Option<String>, search: String, recent: bool, refresh: bool) -> Result<View, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let now = chrono::Utc::now();
        let mut prices: Option<PriceList> = economics::load(&prices_file());
        let mut failure = None;
        if refresh || prices.as_ref().is_none_or(|list| economics::is_stale(&list.fetched_at, now)) {
            match economics::refresh_prices(&prices_file(), now) {
                Ok(list) => {
                    eprintln!("economics: {} models", list.models.len());
                    prices = Some(list);
                }
                Err(error) => {
                    eprintln!("economics: prices not downloaded: {error}");
                    failure = Some(error);
                }
            }
        }
        let speeds: Option<SpeedList> = economics::load(&speeds_file());
        let has_key = claudepult_core::keys::read(OPENROUTER_KEY).is_some();
        let speeds_stale = has_key && speeds.as_ref().is_none_or(|list| economics::is_stale(&list.fetched_at, now));
        let since = recent.then(|| (chrono::Local::now() - chrono::Duration::days(365)).format("%Y-%m-%d").to_string());
        let empty = HashMap::<String, ModelSpeed>::new();
        let rows = prices.as_ref().map(|list| economics::rows(&list.models, size, &month(), provider.as_deref(), &search, since.as_deref(), speeds.as_ref().map(|s| &s.speeds).unwrap_or(&empty))).unwrap_or_default();
        let providers = claudepult_core::ai::PROVIDERS.iter().filter(|p| p.id != "compatible").map(|p| Provider { id: p.id, title: p.title }).collect();
        View { rows, providers, prices_at: prices.map(|list| list.fetched_at), speeds_at: speeds.map(|list| list.fetched_at), has_key, speeds_stale, failure, steps: size.steps(), task: size.tokens() }
    })
    .await
    .map_err(|error| error.to_string())
}

/// «Время задачи»: OpenRouter's speeds for the priced models, with the person's key. Only asked when the window opens
/// and they are a day old.
#[tauri::command]
pub async fn economics_speeds() -> Result<bool, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let Some(key) = claudepult_core::keys::read(OPENROUTER_KEY) else { return Ok(false) };
        let Some(prices) = economics::load::<PriceList>(&prices_file()) else { return Ok(false) };
        let list = economics::refresh_speeds(&speeds_file(), &prices.models, &key, chrono::Utc::now())?;
        eprintln!("economics: speeds of {} models", list.speeds.len());
        Ok(true)
    })
    .await
    .map_err(|error| error.to_string())?
}
