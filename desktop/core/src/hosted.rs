//! The stream-json side of a Claude Code session AI Hub Bar runs itself (docs/specs/SPEC-remote-sessions.md, stage 2,
//! «Two kinds of session»), as the Mac's `HostedStream`. The mode the Agent SDK uses:
//! - a message goes in as one line `{"type":"user","message":{"role":"user","content":…}}`; messages sent while it
//!   answers wait in Claude's own queue; the turn ends with a `result` line;
//! - with `--permission-prompt-tool stdio` a permission is asked as `control_request` `can_use_tool` (`request_id`,
//!   `tool_name`, `input`) and answered by `control_response` `{behavior: allow, updatedInput}` or `{behavior: deny,
//!   message}`;
//! - the PermissionRequest hook runs at the same time: when it answers first, Claude withdraws the request with
//!   `control_cancel_request` — so the hook leaves a hosted session's permissions to the host (`ENVIRONMENT_KEY`);
//! - `control_request` `interrupt` stops the answer in progress; the process stays and takes the next message.
//!
//! Windows has no answers with options on its cards yet, so `AskUserQuestion` is turned down at once and the agent asks
//! in its text (the Mac's answer to a question it can't show).

use serde_json::{json, Map, Value};

/// Set in a hosted session's environment: the hook opens no permission request of its own there.
pub const ENVIRONMENT_KEY: &str = "AIHUBBAR_HOSTED";

/// The longest message typed into a session (the wire's `session.send`).
pub const MAX_MESSAGE: usize = 16_000;

/// The command line: a new session gets its id from us, an existing one is resumed in place under its own.
pub fn arguments(session: &str, resume: bool) -> Vec<String> {
    let mut args: Vec<String> = [
        "-p",
        "--input-format",
        "stream-json",
        "--output-format",
        "stream-json",
        "--verbose",
        "--replay-user-messages",
        "--permission-prompt-tool",
        "stdio",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    args.push(if resume { "--resume" } else { "--session-id" }.to_owned());
    args.push(session.to_owned());
    args
}

// Lines in

fn line(value: Value) -> Vec<u8> {
    let mut bytes = serde_json::to_vec(&value).unwrap_or_default();
    bytes.push(b'\n');
    bytes
}

pub fn user_message(text: &str) -> Vec<u8> {
    line(json!({"type": "user", "message": {"role": "user", "content": text}}))
}

pub fn interrupt(request_id: &str) -> Vec<u8> {
    line(json!({"type": "control_request", "request_id": request_id, "request": {"subtype": "interrupt"}}))
}

/// The answer to `can_use_tool`. Allowing gives the tool its input back.
pub fn permission(request_id: &str, allow: bool, input: &Value, message: Option<&str>) -> Vec<u8> {
    let response = if allow {
        json!({"behavior": "allow", "updatedInput": if input.is_object() { input.clone() } else { json!({}) }})
    } else {
        json!({"behavior": "deny", "message": message.unwrap_or("Denied in AI Hub Bar")})
    };
    line(json!({"type": "control_response", "response": {"subtype": "success", "request_id": request_id, "response": response}}))
}

pub const QUESTION_TOOL: &str = "AskUserQuestion";
/// Why a question with options is turned down: AI Hub Bar couldn't show it as one. The agent asks in its text, the
/// person answers by typing.
pub const QUESTION_REFUSAL: &str = "AI Hub Bar couldn't show this question with options. Ask it in plain text and wait for the person's reply.";
/// No answer on the card in time.
pub const NO_ANSWER: &str = "No answer in AI Hub Bar in time";

/// What Claude is told about a permission: allowed, denied, or (no answer in time) denied with why.
pub fn reply(request_id: &str, input: &Value, decision: Option<bool>) -> Vec<u8> {
    match decision {
        Some(true) => permission(request_id, true, input, None),
        Some(false) => permission(request_id, false, input, None),
        None => permission(request_id, false, input, Some(NO_ANSWER)),
    }
}

// Lines out

#[derive(Debug, Clone, PartialEq)]
pub struct Permission {
    pub request_id: String,
    pub tool: String,
    /// What the approval card shows: the command, file or address, as the hook writes it.
    pub summary: String,
    /// The tool's input as Claude sent it, given back when allowed.
    pub input: Value,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    Permission(Permission),
    /// Answered elsewhere (the hook) or no longer needed.
    Cancelled(String),
    /// An answer ended (or was stopped): the session waits for the next message.
    TurnEnded,
    Other,
}

pub fn event(line: &str) -> Event {
    let Ok(Value::Object(object)) = serde_json::from_str::<Value>(line.trim()) else { return Event::Other };
    let text = |o: &Map<String, Value>, key: &str| o.get(key).and_then(Value::as_str).map(str::to_owned);
    match object.get("type").and_then(Value::as_str) {
        Some("control_request") => {
            let Some(id) = text(&object, "request_id") else { return Event::Other };
            let Some(request) = object.get("request").and_then(Value::as_object) else { return Event::Other };
            if request.get("subtype").and_then(Value::as_str) != Some("can_use_tool") {
                return Event::Other;
            }
            let Some(tool) = text(request, "tool_name") else { return Event::Other };
            let input = request.get("input").filter(|v| v.is_object()).cloned().unwrap_or_else(|| json!({}));
            Event::Permission(Permission { request_id: id, tool, summary: summary(&input), input })
        }
        Some("control_cancel_request") => text(&object, "request_id").map(Event::Cancelled).unwrap_or(Event::Other),
        Some("result") => Event::TurnEnded,
        _ => Event::Other,
    }
}

/// The hook's summary of a request: the first of these keys that is set, cut to the card's limit.
pub fn summary(input: &Value) -> String {
    ["command", "file_path", "url", "pattern", "description", "prompt"]
        .iter()
        .find_map(|key| input.get(*key).and_then(Value::as_str).filter(|t| !t.is_empty()))
        .map(|text| crate::approvals::shown(text, 200))
        .unwrap_or_default()
}

/// Splits what a process wrote into whole lines; the end of a line not finished yet waits for the next chunk.
#[derive(Debug, Default)]
pub struct LineSplitter {
    rest: Vec<u8>,
}

impl LineSplitter {
    pub fn lines(&mut self, chunk: &[u8]) -> Vec<String> {
        self.rest.extend_from_slice(chunk);
        let mut lines = Vec::new();
        while let Some(at) = self.rest.iter().position(|&b| b == b'\n') {
            let line: Vec<u8> = self.rest.drain(..=at).collect();
            let text = String::from_utf8_lossy(&line[..line.len() - 1]).trim_end_matches('\r').to_owned();
            if !text.is_empty() {
                lines.push(text);
            }
        }
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parsed(bytes: Vec<u8>) -> Value {
        assert_eq!(bytes.last(), Some(&b'\n'));
        serde_json::from_slice(&bytes).unwrap()
    }

    #[test]
    fn the_command_line_is_the_macs() {
        assert_eq!(arguments("abc", false)[9..], ["--session-id".to_owned(), "abc".to_owned()]);
        assert_eq!(arguments("abc", true)[9..], ["--resume".to_owned(), "abc".to_owned()]);
        assert_eq!(arguments("abc", true)[..2], ["-p".to_owned(), "--input-format".to_owned()]);
    }

    #[test]
    fn lines_going_in() {
        assert_eq!(parsed(user_message("Привет\nмир")), json!({"type": "user", "message": {"role": "user", "content": "Привет\nмир"}}));
        assert_eq!(parsed(interrupt("i-1")), json!({"type": "control_request", "request_id": "i-1", "request": {"subtype": "interrupt"}}));
        let input = json!({"command": "npm test"});
        assert_eq!(
            parsed(reply("r1", &input, Some(true))),
            json!({"type": "control_response", "response": {"subtype": "success", "request_id": "r1", "response": {"behavior": "allow", "updatedInput": {"command": "npm test"}}}})
        );
        assert_eq!(parsed(reply("r1", &input, Some(false)))["response"]["response"], json!({"behavior": "deny", "message": "Denied in AI Hub Bar"}));
        assert_eq!(parsed(reply("r1", &input, None))["response"]["response"]["message"], json!(NO_ANSWER));
    }

    #[test]
    fn lines_coming_out() {
        let asked = r#"{"type":"control_request","request_id":"r7","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm -rf build","description":"Clean"}}}"#;
        assert_eq!(
            event(asked),
            Event::Permission(Permission {
                request_id: "r7".into(),
                tool: "Bash".into(),
                summary: "rm -rf build".into(),
                input: json!({"command": "rm -rf build", "description": "Clean"})
            })
        );
        assert_eq!(event(r#"{"type":"control_cancel_request","request_id":"r7"}"#), Event::Cancelled("r7".into()));
        assert_eq!(event(r#"{"type":"result","subtype":"success"}"#), Event::TurnEnded);
        assert_eq!(event(r#"{"type":"assistant","message":{}}"#), Event::Other);
        assert_eq!(event(r#"{"type":"control_request","request_id":"x","request":{"subtype":"interrupt"}}"#), Event::Other);
        assert_eq!(event("not json"), Event::Other);
    }

    #[test]
    fn whole_lines_only() {
        let mut splitter = LineSplitter::default();
        assert_eq!(splitter.lines(b"{\"a\":1}\r\n{\"b\""), vec!["{\"a\":1}".to_owned()]);
        assert!(splitter.lines(b":2").is_empty());
        assert_eq!(splitter.lines(b"}\n\n"), vec!["{\"b\":2}".to_owned()]);
    }
}
