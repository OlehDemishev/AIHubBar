//! Readings of the other services' limits over the last 8 days (`limit-history.json`, the Mac's `LimitHistory` and its
//! format): the forecast survives a restart, a service gets its week by day, and a paired phone its chart. Claude's own
//! history is apart (`usage-history.json`, and its journals for the week).

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use chrono::{DateTime, Duration, Local, NaiveDate, Utc};
use serde::{Deserialize, Serialize};

use crate::hub::{self, Limit};
use crate::token_usage::{WeekDay, WeekForecast, WeekUsage};
use crate::usage::UsageWindow;

pub const KEEP_DAYS: i64 = 8;

/// Dates are seconds since 2001, as Swift's encoder writes them.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Reading {
    #[serde(with = "reference")]
    pub at: DateTime<Utc>,
    pub percent: f64,
    #[serde(rename = "resetsAt", with = "optional_reference", default, skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<DateTime<Utc>>,
}

mod reference {
    use super::*;
    use crate::session_marks::{from_reference, to_reference};

    pub fn serialize<S: serde::Serializer>(at: &DateTime<Utc>, to: S) -> Result<S::Ok, S::Error> {
        to.serialize_f64(to_reference(*at))
    }

    pub fn deserialize<'a, D: serde::Deserializer<'a>>(from: D) -> Result<DateTime<Utc>, D::Error> {
        f64::deserialize(from).map(from_reference)
    }
}

mod optional_reference {
    use super::*;

    pub fn serialize<S: serde::Serializer>(at: &Option<DateTime<Utc>>, to: S) -> Result<S::Ok, S::Error> {
        at.map(crate::session_marks::to_reference).serialize(to)
    }

    pub fn deserialize<'a, D: serde::Deserializer<'a>>(from: D) -> Result<Option<DateTime<Utc>>, D::Error> {
        Ok(Option::<f64>::deserialize(from)?.map(crate::session_marks::from_reference))
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct LimitHistory {
    readings: HashMap<String, Vec<Reading>>,
}

pub fn file() -> PathBuf {
    crate::paths::data_dir().join("limit-history.json")
}

pub fn key(source: hub::Source, title: &str) -> String {
    format!("{}|{title}", source.id())
}

impl LimitHistory {
    /// A file that is missing or can't be read is no history.
    pub fn load(path: &Path) -> LimitHistory {
        std::fs::read(path).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default()
    }

    /// Written beside and put in place, so a crash leaves the old one whole.
    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        if let Some(folder) = path.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let beside = path.with_extension("json.new");
        std::fs::write(&beside, serde_json::to_vec(self)?)?;
        std::fs::rename(beside, path)
    }

    pub fn of(&self, key: &str) -> &[Reading] {
        self.readings.get(key).map_or(&[], Vec::as_slice)
    }

    /// An unchanged value is stored again only every 30 minutes; readings older than `KEEP_DAYS` go.
    pub fn record(&mut self, key: &str, percent: f64, resets_at: Option<DateTime<Utc>>, now: DateTime<Utc>) {
        let list = self.readings.entry(key.to_owned()).or_default();
        if list.last().is_some_and(|last| last.percent == percent && UsageWindow::same_reset(last.resets_at, resets_at) && now - last.at < Duration::minutes(30)) {
            return;
        }
        list.push(Reading { at: now, percent, resets_at });
        list.retain(|reading| now - reading.at <= Duration::days(KEEP_DAYS));
    }

    /// Records a service's windows and fills each one's «runs out at».
    pub fn apply(&mut self, limit: &mut Limit, now: DateTime<Utc>) {
        for window in &mut limit.windows {
            let Some(percent) = window.percent else { continue };
            let key = key(limit.source, &window.title);
            self.record(&key, percent, window.resets_at, now);
            window.runs_out_at = self.runs_out(&key, window.resets_at);
        }
    }

    /// Readings since the window's last reset: the same reset time and no drop (a drop is a reset the date didn't show).
    fn current_period(&self, key: &str, resets_at: Option<DateTime<Utc>>) -> Vec<&Reading> {
        let mut period: Vec<&Reading> = Vec::new();
        for reading in self.of(key) {
            if !UsageWindow::same_reset(reading.resets_at, resets_at) {
                period.clear();
                continue;
            }
            if period.last().is_some_and(|last| reading.percent < last.percent) {
                period.clear();
            }
            period.push(reading);
        }
        period
    }

    /// When the limit runs out at the pace since the current period's start, if before the reset.
    pub fn runs_out(&self, key: &str, resets_at: Option<DateTime<Utc>>) -> Option<DateTime<Utc>> {
        let period = self.current_period(key, resets_at);
        let (first, latest) = (period.first()?, period.last()?);
        hub::runs_out((first.at, first.percent), (latest.at, latest.percent), resets_at)
    }

    /// The last seven days: how many percent of the limit each took (growth within the day; after a reset the new value
    /// counts from zero). None until the readings cover 12 hours.
    fn week(&self, key: &str, resets_at: Option<DateTime<Utc>>, now: DateTime<Utc>) -> Option<WeekUsage> {
        let list = self.of(key);
        if now - list.first()?.at < Duration::hours(12) {
            return None;
        }
        let day_of = |at: DateTime<Utc>| at.with_timezone(&Local).date_naive();
        let today = day_of(now);
        let dates: Vec<NaiveDate> = (0..7).rev().map(|back| today - Duration::days(back)).collect();
        let mut days: Vec<WeekDay> = dates.iter().map(|date| WeekDay { day: date.format("%Y-%m-%d").to_string(), percent: 0.0, is_today: *date == today }).collect();
        for pair in list.windows(2) {
            let (previous, reading) = (&pair[0], &pair[1]);
            let goes_on = reading.percent >= previous.percent && UsageWindow::same_reset(previous.resets_at, reading.resets_at);
            let grown = if goes_on { reading.percent - previous.percent } else { reading.percent };
            if let Some(index) = dates.iter().position(|date| *date == day_of(reading.at)).filter(|_| grown > 0.0) {
                days[index].percent += grown;
            }
        }
        let forecast = self.runs_out(key, resets_at).map_or(WeekForecast::Unknown, WeekForecast::RunsOutAt);
        Some(WeekUsage { days, forecast })
    }

    /// A service's week by day: of the one of its first two limits that resets last (Codex: the week, not the 5 hours).
    /// With a single one its forecast is said already.
    pub fn service_week(&self, limit: &Limit, now: DateTime<Utc>) -> Option<WeekUsage> {
        let rings: Vec<&hub::Window> = limit.windows.iter().filter(|w| w.percent.is_some()).take(2).collect();
        let mut longest = *rings.first()?;
        for ring in &rings[1..] {
            if ring.resets_at > longest.resets_at {
                longest = ring;
            }
        }
        let mut week = self.week(&key(limit.source, &longest.title), longest.resets_at, now)?;
        if std::ptr::eq(longest, rings[0]) {
            week.forecast = WeekForecast::Unknown;
        }
        Some(week)
    }
}

pub const POINTS: usize = 400;
/// One reading for each half an hour: 8 days of them are 384.
pub const STEP: Duration = Duration::minutes(30);

/// The last reading of every `step`, the oldest first; of the days kept only.
pub fn thinned(readings: &[Reading], step: Duration, now: DateTime<Utc>) -> Vec<&Reading> {
    let mut kept: Vec<&Reading> = Vec::new();
    let mut slot = None;
    for reading in readings.iter().filter(|r| now - r.at <= Duration::days(KEEP_DAYS)) {
        let own = reading.at.timestamp().div_euclid(step.num_seconds());
        if slot == Some(own) {
            kept.pop();
        }
        kept.push(reading);
        slot = Some(own);
    }
    kept.split_off(kept.len().saturating_sub(POINTS))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hub::{Source, Window};
    use chrono::TimeZone;

    fn now() -> DateTime<Utc> {
        Utc.timestamp_opt(1_764_420_000, 0).unwrap()
    }

    fn window(title: &str, percent: f64, resets_at: Option<DateTime<Utc>>) -> Window {
        Window { title: title.into(), percent: Some(percent), detail: None, resets_at, runs_out_at: None }
    }

    /// The Mac's file is read as it is, and ours has its shape.
    #[test]
    fn the_macs_file() {
        let folder = std::env::temp_dir().join(format!("limit-history-{}", std::process::id()));
        let path = folder.join("limit-history.json");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(&path, r#"{"readings":{"codex|5 ч":[{"at":786112800,"percent":12.5,"resetsAt":786130800},{"at":786114600.5,"percent":20}]}}"#).unwrap();
        let history = LimitHistory::load(&path);
        let list = history.of("codex|5 ч");
        assert_eq!((list.len(), list[0].at.timestamp(), list[0].resets_at.map(|r| r.timestamp()), list[1].resets_at), (2, 1_764_420_000, Some(1_764_438_000), None));
        history.save(&path).unwrap();
        assert_eq!(LimitHistory::load(&path), history);
        std::fs::write(&path, "{").unwrap();
        assert_eq!(LimitHistory::load(&path), LimitHistory::default());
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn readings_are_kept_sparingly() {
        let mut history = LimitHistory::default();
        history.record("k", 1.0, None, now() - Duration::days(9));
        history.record("k", 10.0, None, now() - Duration::minutes(40));
        history.record("k", 10.0, None, now() - Duration::minutes(20));
        history.record("k", 10.0, None, now());
        assert_eq!(history.of("k").len(), 2, "the old one is gone, an unchanged one waits 30 minutes");
    }

    /// The pace is counted from the last reset, also one only a drop shows; another window's reset starts over.
    #[test]
    fn the_pace_since_the_reset() {
        let mut history = LimitHistory::default();
        for (ago, percent) in [(300, 10.0), (240, 90.0), (60, 20.0), (0, 60.0)] {
            history.record("k", percent, None, now() - Duration::minutes(ago));
        }
        assert_eq!(history.runs_out("k", None), Some(now() + Duration::hours(1)));
        assert_eq!(history.runs_out("k", Some(now() + Duration::hours(5))), None, "no readings of that window");
    }

    #[test]
    fn the_week_by_day() {
        let mut history = LimitHistory::default();
        let reset = Some(now() + Duration::days(3));
        let mut limit = Limit { source: Source::Codex, windows: vec![window("5 ч", 5.0, Some(now() + Duration::hours(2))), window("неделя", 30.0, reset)], error: None };
        assert_eq!(history.service_week(&limit, now()), None);
        let week = key(Source::Codex, "неделя");
        for (days, percent, resets) in [(3, 80.0, Some(now() - Duration::days(2))), (1, 10.0, reset), (0, 30.0, reset)] {
            history.record(&week, percent, resets, now() - Duration::days(days));
        }
        let made = history.service_week(&limit, now()).unwrap();
        assert_eq!(made.days.iter().map(|d| d.percent).collect::<Vec<_>>(), [0.0, 0.0, 0.0, 0.0, 0.0, 10.0, 20.0], "after a reset from zero");
        assert!(made.days[6].is_today && matches!(made.forecast, WeekForecast::Unknown), "20 % a day lasts three days");
        limit.windows.remove(0);
        assert!(history.service_week(&limit, now()).is_some());
    }
}
