//! The row (`sessions/<id>.json`) of a Codex or Antigravity session AI Hub Bar runs itself, written here as the hook writes a terminal
//! session's (the same keys, the same `.lock`), as the Mac's `HostedRow`: `codex app-server` runs with its hooks off
//! (`codex_server`), and Antigravity has none, so nothing else writes it. The panel, the phone and other computers read it as any session's.

use serde_json::{json, Map, Value};
use std::fs::File;
use std::path::Path;

/// The hook's `PROMPT_LIMIT`.
pub const PROMPT_LIMIT: usize = 200;

#[derive(Debug, Clone, PartialEq)]
pub enum Change {
    /// The thread is there and waits for a message (`SessionStart`).
    Started { folder: String, project: String, transcript: Option<String>, pid: u32 },
    /// A message went in (`UserPromptSubmit`).
    Prompt(String),
    /// Waits for «Разрешить» or an answer (`PermissionRequest`); None — that wait ended.
    Waiting(Option<String>),
    /// What it does now (`PostToolUse`).
    Action { tool: String, target: String },
    /// The answer ended (`Stop`); a failed one says so.
    TurnEnded { failed: bool },
    Ended,
}

/// The hook's `now()`: local time with its offset, to the second.
pub fn stamp() -> String {
    chrono::Local::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, false)
}

/// Writes the change into the row, under the hooks' lock.
pub fn write(directory: &Path, id: &str, agent: &str, change: &Change) {
    if !crate::approvals::is_valid_id(id) {
        return;
    }
    let _ = std::fs::create_dir_all(directory);
    let lock = File::create(directory.join(".lock")).ok();
    if let Some(lock) = &lock {
        let _ = lock.lock();
    }
    let path = directory.join(format!("{id}.json"));
    let mut record: Map<String, Value> = std::fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let now = stamp();
    record.insert("version".into(), json!(1));
    record.insert("session_id".into(), json!(id));
    record.insert("updated_at".into(), json!(now));
    record.entry("started_at").or_insert(json!(now));
    record.insert("agent".into(), json!(agent));
    record.insert("entrypoint".into(), json!("aihubbar"));
    apply(change, &mut record, &now);
    let Ok(text) = serde_json::to_string_pretty(&Value::Object(record)) else { return };
    let tmp = path.with_extension("json.tmp");
    if std::fs::write(&tmp, text).is_ok() {
        let _ = std::fs::rename(&tmp, &path);
    }
}

pub fn apply(change: &Change, record: &mut Map<String, Value>, stamp: &str) {
    const TOOL: [&str; 3] = ["last_tool", "last_target", "last_tool_at"];
    match change {
        Change::Started { folder, project, transcript, pid } => {
            record.insert("cwd".into(), json!(folder));
            record.insert("project".into(), json!(project));
            record.insert("project_path".into(), json!(folder));
            if let Some(transcript) = transcript {
                record.insert("transcript_path".into(), json!(transcript));
            }
            record.insert("claude_pid".into(), json!(pid));
            if matches!(record.get("state").and_then(Value::as_str), None | Some("ended")) {
                record.insert("state".into(), json!("done"));
            }
            record.remove("message");
            record.remove("end_reason");
            record.insert("event".into(), json!("SessionStart"));
        }
        Change::Prompt(text) => {
            record.insert("state".into(), json!("running"));
            record.remove("message");
            record.insert("prompt_at".into(), json!(stamp));
            let prompt: String = text.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(PROMPT_LIMIT).collect();
            if !prompt.is_empty() {
                record.insert("last_prompt".into(), json!(prompt));
                record.entry("first_prompt").or_insert(json!(prompt));
            }
            record.insert("event".into(), json!("UserPromptSubmit"));
        }
        Change::Waiting(Some(tool)) => {
            record.insert("state".into(), json!("waiting"));
            // The hook's wording: the app shows it in its language.
            record.insert("message".into(), json!(format!("Нужно разрешение: {tool}")));
            record.insert("event".into(), json!("PermissionRequest"));
        }
        Change::Waiting(None) => {
            record.insert("state".into(), json!("running"));
            record.remove("message");
        }
        Change::Action { tool, target } => {
            record.insert("state".into(), json!("running"));
            record.remove("message");
            record.insert("last_tool".into(), json!(tool));
            record.insert("last_target".into(), json!(target));
            record.insert("last_tool_at".into(), json!(stamp));
            record.insert("event".into(), json!("PostToolUse"));
        }
        Change::TurnEnded { failed } => {
            record.insert("state".into(), json!("done"));
            if *failed {
                record.insert("message".into(), json!("Ответ прерван ошибкой API"));
            } else {
                record.remove("message");
            }
            for key in TOOL {
                record.remove(key);
            }
            record.insert("event".into(), json!("Stop"));
        }
        Change::Ended => {
            record.insert("state".into(), json!("ended"));
            record.insert("end_reason".into(), json!("aihubbar"));
            record.remove("message");
            for key in TOOL {
                record.remove(key);
            }
            record.insert("event".into(), json!("SessionEnd"));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_codex_row_is_written_as_the_hooks() {
        let dir = std::env::temp_dir().join(format!("hosted-row-{}", std::process::id()));
        let id = "019a-thread";
        write(&dir, id, "codex", &Change::Started { folder: r"C:\p\shop".into(), project: "shop".into(), transcript: Some(r"C:\r.jsonl".into()), pid: std::process::id() });
        write(&dir, id, "codex", &Change::Prompt("почини   корзину".into()));
        write(&dir, id, "codex", &Change::Action { tool: "Bash".into(), target: "npm test".into() });
        let (session, _) = crate::sessions::load(&dir, chrono::Utc::now(), |_| Some(true)).into_iter().find(|(s, _)| s.id == id).expect("read as any session");
        assert_eq!((session.agent.as_deref(), session.cwd.as_str(), session.transcript_path.as_deref()), (Some("codex"), r"C:\p\shop", Some(r"C:\r.jsonl")));
        let record: Value = serde_json::from_str(&std::fs::read_to_string(dir.join(format!("{id}.json"))).unwrap()).unwrap();
        assert_eq!((record["state"].as_str(), record["last_prompt"].as_str(), record["first_prompt"].as_str(), record["last_tool"].as_str()), (Some("running"), Some("почини корзину"), Some("почини корзину"), Some("Bash")));
        assert_eq!(record["entrypoint"], "aihubbar");

        write(&dir, id, "codex", &Change::Waiting(Some("Bash".into())));
        let record: Value = serde_json::from_str(&std::fs::read_to_string(dir.join(format!("{id}.json"))).unwrap()).unwrap();
        assert_eq!((record["state"].as_str(), record["message"].as_str()), (Some("waiting"), Some("Нужно разрешение: Bash")));
        write(&dir, id, "codex", &Change::TurnEnded { failed: true });
        write(&dir, id, "codex", &Change::Ended);
        let record: Value = serde_json::from_str(&std::fs::read_to_string(dir.join(format!("{id}.json"))).unwrap()).unwrap();
        assert_eq!((record["state"].as_str(), record["end_reason"].as_str(), record.get("last_tool")), (Some("ended"), Some("aihubbar"), None));
        write(&dir, "../x", "codex", &Change::Ended);
        assert!(!dir.parent().unwrap().join("x.json").exists());
        std::fs::remove_dir_all(&dir).ok();
    }
}
