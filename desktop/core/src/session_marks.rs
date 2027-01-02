//! The person's own marks on this computer's sessions (docs/specs/SPEC-remote-sessions.md stage 3, «managing»; the
//! Mac's `SessionMarks`): a title of AI Hub Bar's (the agent's own name for the session is not touched) and sessions
//! hidden from the lists. Kept in `session-marks.json` next to the sessions folder, in the Mac's format (`hidden`'s
//! times are seconds since 2001, as Swift's `JSONEncoder` writes a `Date`); the hub sends a title in a session's row
//! (`title`) and leaves a hidden session out of `sessions`.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Path, PathBuf};

use chrono::{DateTime, TimeZone, Utc};
use serde::{Deserialize, Serialize};

use crate::sessions::{Session, State};

/// The wire's limit for `title`.
pub const TITLE_LIMIT: usize = 120;
/// Marks of sessions whose files are gone are dropped past this many.
const KEEP: usize = 500;
/// 2001-01-01 in Unix seconds: where Swift's `Date` counts from.
const REFERENCE: f64 = 978_307_200.0;

#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
pub struct Marks {
    #[serde(default)]
    pub titles: BTreeMap<String, String>,
    /// When each was hidden, in seconds since 2001: it comes back by itself once it works again (`stays_hidden`).
    #[serde(default)]
    pub hidden: BTreeMap<String, f64>,
    /// Pinned ones: above the others in the lists, under what waits for an answer.
    #[serde(default)]
    pub pinned: BTreeSet<String>,
}

pub fn file() -> PathBuf {
    crate::paths::data_dir().join("session-marks.json")
}

pub fn to_reference(at: DateTime<Utc>) -> f64 {
    at.timestamp_millis() as f64 / 1000.0 - REFERENCE
}

pub(crate) fn from_reference(seconds: f64) -> DateTime<Utc> {
    Utc.timestamp_millis_opt(((seconds + REFERENCE) * 1000.0) as i64).single().unwrap_or(DateTime::<Utc>::MIN_UTC)
}

impl Marks {
    pub fn load(path: &Path) -> Marks {
        std::fs::read(path).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default()
    }

    pub fn save(&self, path: &Path) -> Result<(), String> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        }
        let temporary = path.with_extension("json.tmp");
        std::fs::write(&temporary, serde_json::to_vec(self).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
        std::fs::rename(&temporary, path).map_err(|e| e.to_string())
    }

    /// Only the marks of sessions still known, so the file doesn't grow for good.
    pub fn keep_only(&mut self, known: &HashSet<String>) {
        if self.titles.len() + self.hidden.len() + self.pinned.len() <= KEEP {
            return;
        }
        self.titles.retain(|id, _| known.contains(id));
        self.hidden.retain(|id, _| known.contains(id));
        self.pinned.retain(|id| known.contains(id));
    }

    /// The sessions with their titles, split into the shown and the hidden; a hidden one that works again comes back
    /// by itself and loses its mark (the bool: the marks changed). `asks`: the session waits on a permission or a
    /// question now.
    pub fn apply(&mut self, all: Vec<(Session, State)>, asks: impl Fn(&str) -> bool) -> (Vec<(Session, State)>, Vec<(Session, State)>, bool) {
        let (mut shown, mut hidden, mut changed) = (Vec::new(), Vec::new(), false);
        for (mut session, state) in all {
            session.title = self.titles.get(&session.id).cloned();
            session.pinned = self.pinned.contains(&session.id);
            if let Some(at) = self.hidden.get(&session.id).copied() {
                if stays_hidden(&session, state, from_reference(at), asks(&session.id)) {
                    hidden.push((session, state));
                    continue;
                }
                self.hidden.remove(&session.id);
                changed = true;
            }
            shown.push((session, state));
        }
        // A stable sort: the order within each part stays; with nothing pinned, all of it.
        if !self.pinned.is_empty() {
            shown.sort_by_key(|(session, state)| (*state != State::Waiting, *state != State::Waiting && !session.pinned));
        }
        (shown, hidden, changed)
    }
}

impl Marks {
    /// The closed sessions that left the list (`sessions::load_closed`, newest first), with their titles: the pinned
    /// ones above the newest `CLOSED_COUNT` others of each agent, and the hidden ones apart.
    pub fn closed(&self, loaded: Vec<Session>) -> (Vec<Session>, Vec<Session>) {
        let (mut pinned, mut others, mut hidden) = (Vec::new(), Vec::<Session>::new(), Vec::new());
        for mut session in loaded {
            session.title = self.titles.get(&session.id).cloned();
            session.pinned = self.pinned.contains(&session.id);
            if self.hidden.contains_key(&session.id) {
                hidden.push(session);
            } else if session.pinned {
                pinned.push(session);
            } else if others.iter().filter(|s| s.agent_name() == session.agent_name()).count() < crate::sessions::CLOSED_COUNT {
                others.push(session);
            }
        }
        pinned.extend(others);
        (pinned, hidden)
    }
}

/// A title as kept: one line, trimmed, at most `TITLE_LIMIT` characters; None when nothing is left (the title goes).
pub fn title(text: &str) -> Option<String> {
    let line = text.lines().collect::<Vec<_>>().join(" ");
    let line = line.trim();
    (!line.is_empty()).then(|| line.chars().take(TITLE_LIMIT).collect())
}

/// A session hidden at `hidden_at` stays out of the lists until it works again: a new message, or it waits for the
/// person (a permission, a question) — a hidden session never hides what it asks.
pub fn stays_hidden(session: &Session, state: State, hidden_at: DateTime<Utc>, asks: bool) -> bool {
    if asks {
        return false;
    }
    if session.prompt_at.is_some_and(|prompt| prompt > hidden_at) {
        return false;
    }
    !(state == State::Waiting && session.updated_at > hidden_at)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;

    fn session(id: &str, updated: DateTime<Utc>, prompt: Option<DateTime<Utc>>) -> Session {
        let mut session = Session::parse(&format!(r#"{{"session_id":"{id}","cwd":"C:\\p","state":"done","updated_at":"{}"}}"#, updated.to_rfc3339())).unwrap();
        session.prompt_at = prompt;
        session
    }

    #[test]
    fn closed_sessions_keep_their_marks() {
        let now = Utc::now();
        let loaded: Vec<Session> = (0..14).map(|i| session(&format!("s{i}"), now - Duration::hours(i), None)).collect();
        let marks = Marks {
            titles: BTreeMap::from([("s1".to_owned(), "Шапка".to_owned())]),
            hidden: BTreeMap::from([("s0".to_owned(), 1.0)]),
            pinned: BTreeSet::from(["s13".to_owned()]),
        };
        let (closed, hidden) = marks.closed(loaded);
        assert_eq!(hidden.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["s0"]);
        assert_eq!((closed.len(), closed[0].id.as_str(), closed[0].pinned), (11, "s13", true), "a pinned one is past the count");
        assert_eq!((closed[1].id.as_str(), closed[1].title.as_deref()), ("s1", Some("Шапка")));
    }

    #[test]
    fn a_title_is_one_trimmed_line() {
        assert_eq!(title("  Шапка\nсайта  ").as_deref(), Some("Шапка сайта"));
        assert_eq!(title(" \n "), None);
        assert_eq!(title(&"я".repeat(200)).map(|t| t.chars().count()), Some(TITLE_LIMIT));
    }

    #[test]
    fn the_file_is_the_macs() {
        let marks: Marks = serde_json::from_str(r#"{"titles":{"a":"Шапка"},"hidden":{"b":786000000.5}}"#).unwrap();
        assert_eq!(marks.titles["a"], "Шапка");
        assert_eq!(from_reference(marks.hidden["b"]).timestamp(), 786_000_000 + 978_307_200);
        assert_eq!(to_reference(from_reference(786_000_000.5)), 786_000_000.5);
    }

    #[test]
    fn a_hidden_session_comes_back_when_it_works_again() {
        let now = Utc::now();
        let hidden_at = now - Duration::minutes(10);
        let quiet = session("quiet", now - Duration::minutes(20), None);
        let asked_again = session("asked", now, Some(now - Duration::minutes(1)));
        let mut marks = Marks::default();
        for id in ["quiet", "asked", "asks"] {
            marks.hidden.insert(id.to_owned(), to_reference(hidden_at));
        }
        marks.titles.insert("quiet".to_owned(), "Своё".to_owned());
        let asks = session("asks", now - Duration::minutes(20), None);
        let (shown, hidden, changed) = marks.apply(vec![(quiet, State::Done), (asked_again, State::Running), (asks, State::Waiting)], |id| id == "asks");
        assert_eq!(hidden.iter().map(|(s, _)| (s.id.as_str(), s.title.as_deref())).collect::<Vec<_>>(), [("quiet", Some("Своё"))]);
        assert_eq!(shown.iter().map(|(s, _)| s.id.as_str()).collect::<Vec<_>>(), ["asked", "asks"]);
        assert!(changed);
        assert_eq!(marks.hidden.keys().collect::<Vec<_>>(), ["quiet"]);
        assert!(!stays_hidden(&session("w", now, None), State::Waiting, hidden_at, false));
    }

    #[test]
    fn a_pinned_session_stands_under_what_waits_and_above_the_rest() {
        let session = |id: &str| Session::parse(&format!(r#"{{"session_id":"{id}","updated_at":"2026-12-31T10:00:00Z"}}"#)).unwrap();
        let mut marks: Marks = serde_json::from_str(r#"{"titles":{"new":"t"},"hidden":{}}"#).unwrap();
        marks.pinned.insert("pinned".to_owned());
        let all = vec![(session("new"), State::Done), (session("waits"), State::Waiting), (session("pinned"), State::Done)];
        let (shown, _, _) = marks.apply(all, |_| false);
        assert_eq!(shown.iter().map(|(s, _)| (s.id.as_str(), s.pinned)).collect::<Vec<_>>(), [("waits", false), ("pinned", true), ("new", false)]);
    }
}
