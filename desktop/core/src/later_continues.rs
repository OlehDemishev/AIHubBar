//! `session.continue` with `when_limit` `after_reset`, kept on disk until its time (the Mac's `Mobile.LaterContinues`,
//! #934): the same request is sent again then with `force`, after a quit or a restart too. The file is the Mac's
//! format: a JSON list of `{id, at (ISO 8601), session, text, ifOpen?, from}`.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LaterContinue {
    pub id: String,
    /// When it goes: the limit's reset + 2 min.
    #[serde(with = "seconds_iso")]
    pub at: DateTime<Utc>,
    pub session: String,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub if_open: Option<String>,
    /// The paired device that asked (its name, for «Журнал»).
    pub from: String,
}

/// The Mac writes dates as `.iso8601`: whole seconds, `Z`.
mod seconds_iso {
    use chrono::{DateTime, SecondsFormat, Utc};
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(date: &DateTime<Utc>, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&date.to_rfc3339_opts(SecondsFormat::Secs, true))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<DateTime<Utc>, D::Error> {
        let text = String::deserialize(deserializer)?;
        DateTime::parse_from_rfc3339(&text).map(|d| d.with_timezone(&Utc)).map_err(serde::de::Error::custom)
    }
}

pub fn file() -> PathBuf {
    crate::paths::data_dir().join("later-continues.json")
}

/// The waiting continuations; a broken or missing file is an empty list.
pub fn load(file: &Path) -> Vec<LaterContinue> {
    std::fs::read_to_string(file).ok().and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

fn save(file: &Path, items: &[LaterContinue]) {
    let write = || -> std::io::Result<()> {
        if let Some(dir) = file.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = file.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_string(items).map_err(std::io::Error::other)?)?;
        std::fs::rename(&tmp, file)
    };
    if let Err(error) = write() {
        eprintln!("Later continuations not saved: {error}");
    }
}

/// The most that may wait for one device.
pub const PER_DEVICE: usize = 20;

/// False when the device already has `PER_DEVICE` waiting.
#[must_use]
pub fn add(file: &Path, item: LaterContinue) -> bool {
    let mut items: Vec<LaterContinue> = load(file).into_iter().filter(|i| i.id != item.id).collect();
    if items.iter().filter(|i| i.from == item.from).count() >= PER_DEVICE {
        return false;
    }
    items.push(item);
    save(file, &items);
    true
}

/// Takes the item out; false when it was already gone (sent, or taken by another copy of the scheduler).
pub fn take(file: &Path, id: &str) -> bool {
    let items = load(file);
    if !items.iter().any(|i| i.id == id) {
        return false;
    }
    save(file, &items.into_iter().filter(|i| i.id != id).collect::<Vec<_>>());
    true
}

/// How long to wait before sending: never less than `settle`, so that after a launch the sessions are read first.
pub fn delay(at: DateTime<Utc>, now: DateTime<Utc>, settle: Duration) -> Duration {
    (at - now).to_std().unwrap_or_default().max(settle)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(text: &str) -> DateTime<Utc> {
        DateTime::parse_from_rfc3339(text).unwrap().with_timezone(&Utc)
    }

    #[test]
    fn the_file_is_the_macs_and_an_item_is_taken_once() {
        let dir = std::env::temp_dir().join(format!("later-continues-{}", std::process::id()));
        let file = dir.join("later-continues.json");
        assert!(load(&file).is_empty());
        let item = LaterContinue { id: "A".into(), at: at("2026-12-08T10:02:00Z"), session: "s1".into(), text: "Дальше".into(), if_open: Some("fork".into()), from: "iPhone".into() };
        assert!(add(&file, item.clone()) && add(&file, LaterContinue { id: "B".into(), if_open: None, ..item.clone() }));
        let text = std::fs::read_to_string(&file).unwrap();
        assert!(text.contains(r#""at":"2026-12-08T10:02:00Z""#) && text.contains(r#""ifOpen":"fork""#), "{text}");
        // The Mac's own line reads back.
        let mac = r#"[{"id":"C","at":"2026-12-08T10:02:00Z","session":"s2","text":"go","from":"iPad"}]"#;
        std::fs::write(dir.join("mac.json"), mac).unwrap();
        assert_eq!(load(&dir.join("mac.json"))[0].if_open, None);
        assert!(take(&file, "A"));
        assert!(!take(&file, "A"));
        assert_eq!(load(&file).iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), vec!["B"]);
        std::fs::write(&file, "broken").unwrap();
        assert!(load(&file).is_empty());
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_passed_time_still_waits_to_settle() {
        let now = at("2026-12-08T10:00:00Z");
        assert_eq!(delay(at("2026-12-08T10:05:00Z"), now, Duration::ZERO), Duration::from_secs(300));
        assert_eq!(delay(at("2026-12-08T09:00:00Z"), now, Duration::from_secs(60)), Duration::from_secs(60));
    }

    #[test]
    fn a_device_fills_only_its_own_share() {
        let file = std::env::temp_dir().join(format!("later-share-{}.json", std::process::id()));
        let item = |id: usize, from: &str| LaterContinue { id: id.to_string(), at: at("2027-01-02T10:00:00Z"), session: "s".into(), text: "t".into(), if_open: None, from: from.into() };
        assert!((0..PER_DEVICE).all(|id| add(&file, item(id, "iPhone"))));
        assert!(!add(&file, item(99, "iPhone")));
        assert!(add(&file, item(3, "iPhone")) && add(&file, item(100, "iPad")), "one already there is replaced, another device has its own");
        assert_eq!(load(&file).len(), PER_DEVICE + 1);
        std::fs::remove_file(&file).unwrap();
    }
}
