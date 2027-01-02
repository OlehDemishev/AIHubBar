//! A conversation as it is drawn, the same for every agent (docs/specs/SPEC-session-window.md, «Part 2», stage 3): what
//! was said, and between that the agent's steps — each a tool call with its output, similar ones in a row as one. The
//! Mac's `ConversationBlock`.

use std::collections::HashMap;

use serde::Serialize;

use crate::i18n::Strings;
use crate::transcript::{Kind, Line};

/// One text of the conversation: the wire's lines with a long text's `cont` lines joined (the Mac's `entries`).
#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub n: usize,
    pub kind: Kind,
    /// Seconds since 1970.
    pub at: Option<i64>,
    pub text: String,
    pub tool: Option<String>,
    /// On a result: the `n` of the tool call it belongs to.
    pub of: Option<usize>,
    /// Written from AI Hub Bar into a session open elsewhere.
    pub hub: bool,
}

pub fn entries(lines: &[Line]) -> Vec<Entry> {
    let mut entries: Vec<Entry> = Vec::new();
    for line in lines {
        match entries.last_mut() {
            Some(last) if line.cont && last.kind == line.kind => last.text.push_str(&line.text),
            _ => entries.push(Entry { n: line.n, kind: line.kind, at: line.at.map(|a| a.timestamp()), text: line.text.clone(), tool: line.tool.clone(), of: line.of, hub: line.hub }),
        }
    }
    entries
}

/// What similar steps are: several in a row fold into one line.
#[derive(Debug, Clone, PartialEq)]
enum Group {
    Read,
    Edit,
    Search,
    Command,
    Web,
    Tool(String),
}

impl Group {
    /// Claude Code's tools, Codex's and Antigravity's by what they do.
    fn of(tool: &str) -> Group {
        match tool {
            "Read" | "NotebookRead" | "read_file" | "view_file" | "view_file_outline" | "view_code_item" => Group::Read,
            "Edit" | "Write" | "MultiEdit" | "NotebookEdit" | "apply_patch" | "write_to_file" | "replace_file_content" | "multi_replace_file_content" => Group::Edit,
            "Grep" | "Glob" | "LS" | "grep_search" | "list_dir" | "find_by_name" => Group::Search,
            "Bash" | "PowerShell" | "BashOutput" | "shell" | "shell_command" | "exec_command" | "run_command" | "local_shell" => Group::Command,
            "WebFetch" | "WebSearch" | "web_search" | "search_web" | "read_url_content" => Group::Web,
            other => Group::Tool(other.to_owned()),
        }
    }

    fn title(&self, count: usize, s: &Strings) -> String {
        let n = count.to_string();
        match self {
            Group::Read => s.format("Прочитано файлов: %lld", &[&n]),
            Group::Edit => s.format("Правок в файлах: %lld", &[&n]),
            Group::Search => s.format("Поисков: %lld", &[&n]),
            Group::Command => s.format("Команд: %lld", &[&n]),
            Group::Web => s.format("Запросов в интернет: %lld", &[&n]),
            Group::Tool(name) if name.is_empty() => format!("{} × {n}", s.t("Вывод")),
            Group::Tool(name) => format!("{name} × {n}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Step {
    pub n: usize,
    /// None — an output whose call is not in what was read.
    pub tool: Option<String>,
    pub call: String,
    /// None — not there yet.
    pub output: Option<String>,
    pub failed: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum Block {
    /// The person's or the agent's words, or a note of what happened. `opens`: its margin says who (the text before it
    /// was somebody else's, or long ago).
    /// `hub`: the person wrote it from AI Hub Bar into a session open elsewhere.
    Said { n: usize, kind: &'static str, at: Option<i64>, text: String, opens: bool, hub: bool },
    /// `title` names a row of several; one alone is its own line.
    Steps { n: usize, title: Option<String>, failures: usize, steps: Vec<Step> },
}

/// After this long the margin says the time again under the same name.
const SILENCE: i64 = 15 * 60;

pub fn blocks(entries: Vec<Entry>, s: &Strings) -> Vec<Block> {
    let mut blocks: Vec<Block> = Vec::new();
    // Each steps block's group, by its place.
    let mut groups: HashMap<usize, Group> = HashMap::new();
    // A call's entry → its block and its step there.
    let mut places: HashMap<usize, (usize, usize)> = HashMap::new();
    // Calls with no output yet, oldest first: for an agent whose outputs don't say whose they are.
    let mut open: Vec<usize> = Vec::new();
    let mut speaker: Option<Kind> = None;
    let mut spoke_at: Option<i64> = None;

    let add = |step: Step, group: Group, blocks: &mut Vec<Block>, groups: &mut HashMap<usize, Group>, places: &mut HashMap<usize, (usize, usize)>| {
        let last = blocks.len().wrapping_sub(1);
        let n = step.n;
        match blocks.last_mut() {
            Some(Block::Steps { steps, .. }) if groups.get(&last) == Some(&group) => {
                steps.push(step);
                places.insert(n, (last, steps.len() - 1));
            }
            _ => {
                groups.insert(blocks.len(), group);
                places.insert(n, (blocks.len(), 0));
                blocks.push(Block::Steps { n, title: None, failures: 0, steps: vec![step] });
            }
        }
    };

    for entry in entries {
        match entry.kind {
            Kind::User | Kind::Assistant | Kind::Note => {
                let mut opens = false;
                if entry.kind != Kind::Note {
                    let late = matches!((entry.at, spoke_at), (Some(at), Some(before)) if at - before > SILENCE);
                    let another = speaker != Some(entry.kind) || late;
                    opens = another || entry.kind == Kind::User;
                    if another {
                        spoke_at = entry.at;
                    }
                    speaker = Some(entry.kind);
                }
                blocks.push(Block::Said { n: entry.n, kind: entry.kind.as_str(), at: entry.at, text: entry.text, opens, hub: entry.hub });
            }
            Kind::Tool => {
                let tool = entry.tool.unwrap_or_default();
                let group = Group::of(&tool);
                open.push(entry.n);
                add(Step { n: entry.n, tool: Some(tool), call: entry.text, output: None, failed: false }, group, &mut blocks, &mut groups, &mut places);
            }
            Kind::Result | Kind::Error => {
                let failed = entry.kind == Kind::Error;
                let call = entry.of.or_else(|| open.first().copied());
                let waiting = call.and_then(|call| places.get(&call).copied()).and_then(|(block, step)| match &mut blocks[block] {
                    Block::Steps { steps, .. } => steps.get_mut(step).filter(|step| step.output.is_none()),
                    Block::Said { .. } => None,
                });
                match waiting {
                    Some(step) => {
                        step.output = Some(entry.text);
                        step.failed = failed;
                        open.retain(|n| Some(*n) != call);
                    }
                    None => add(Step { n: entry.n, tool: None, call: String::new(), output: Some(entry.text), failed }, Group::Tool(String::new()), &mut blocks, &mut groups, &mut places),
                }
            }
        }
    }
    for (place, group) in groups {
        if let Block::Steps { title, failures, steps, .. } = &mut blocks[place] {
            *failures = steps.iter().filter(|step| step.failed).count();
            *title = (steps.len() > 1).then(|| group.title(steps.len(), s));
        }
    }
    blocks
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcript::{lines_of, Labels};

    fn entry(n: usize, kind: Kind, text: &str, tool: Option<&str>, of: Option<usize>, at: i64) -> Entry {
        Entry { n, kind, at: Some(1_767_300_000 + at), text: text.into(), tool: tool.map(Into::into), of, hub: false }
    }
    fn said(n: usize, kind: Kind, at: i64) -> Entry {
        entry(n, kind, "x", None, None, at)
    }
    fn call(n: usize, tool: &str) -> Entry {
        entry(n, Kind::Tool, "/a", Some(tool), None, 0)
    }
    fn output(n: usize, text: &str, of: Option<usize>) -> Entry {
        entry(n, Kind::Result, text, None, of, 0)
    }
    fn n(block: &Block) -> usize {
        match block {
            Block::Said { n, .. } | Block::Steps { n, .. } => *n,
        }
    }
    fn steps(block: &Block) -> (Option<&str>, usize, Vec<Option<&str>>) {
        match block {
            Block::Steps { title, failures, steps, .. } => (title.as_deref(), *failures, steps.iter().map(|s| s.output.as_deref()).collect()),
            Block::Said { .. } => panic!("words"),
        }
    }

    #[test]
    fn a_long_text_is_one_entry() {
        let line = |n, kind, text: &str, cont| Line { n, kind, at: None, text: text.into(), tool: None, cont, call: None, of: None, hub: false };
        let lines = [line(0, Kind::User, "hi", false), line(1, Kind::Assistant, "a", false), line(2, Kind::Assistant, "b", true), line(3, Kind::Tool, "ls", false), line(4, Kind::Result, "x", true)];
        let joined = entries(&lines);
        assert_eq!(joined.iter().map(|e| (e.n, e.kind, e.text.as_str())).collect::<Vec<_>>(), [(0, Kind::User, "hi"), (1, Kind::Assistant, "ab"), (3, Kind::Tool, "ls"), (4, Kind::Result, "x")]);
    }

    #[test]
    fn similar_steps_fold_into_one_and_keep_their_outputs() {
        let found = blocks(
            vec![
                said(0, Kind::User, 0), call(1, "Read"), call(2, "Read"), output(3, "B", Some(2)), entry(4, Kind::Error, "A", None, Some(1), 0),
                call(5, "Bash"), output(6, "ok", Some(5)), said(7, Kind::Assistant, 0),
            ],
            &Strings::default(),
        );
        assert_eq!(found.iter().map(n).collect::<Vec<_>>(), [0, 1, 5, 7]);
        assert_eq!(steps(&found[1]), (Some("Прочитано файлов: 2"), 1, vec![Some("A"), Some("B")]));
        assert_eq!(steps(&found[2]), (None, 0, vec![Some("ok")]));
    }

    #[test]
    fn words_part_the_groups_and_outputs_without_a_call_go_in_order() {
        let found = blocks(
            vec![
                call(0, "shell"), output(1, "x", None), said(2, Kind::Assistant, 0), call(3, "shell"), call(4, "shell"), output(5, "first", None),
                output(6, "second", None), output(7, "nobody's", None),
            ],
            &Strings::default(),
        );
        assert_eq!(found.iter().map(n).collect::<Vec<_>>(), [0, 2, 3, 7]);
        assert_eq!(steps(&found[2]), (Some("Команд: 2"), 0, vec![Some("first"), Some("second")]));
        assert!(matches!(&found[3], Block::Steps { steps, .. } if steps[0].tool.is_none()));
    }

    #[test]
    fn the_margin_says_who_once_until_another_speaks() {
        let found = blocks(
            vec![
                said(0, Kind::Assistant, 0), said(1, Kind::Assistant, 60), said(2, Kind::Assistant, 3600), said(3, Kind::User, 3601), said(4, Kind::User, 3602),
                said(5, Kind::Note, 3603), said(6, Kind::Assistant, 3605),
            ],
            &Strings::default(),
        );
        let opens: Vec<bool> = found.iter().map(|b| matches!(b, Block::Said { opens: true, .. })).collect();
        assert_eq!(opens, [true, false, true, true, true, false, true]);
    }

    /// The same work by Claude Code, Codex and Antigravity: the same rows, whichever agent did it.
    #[test]
    fn every_agents_session_is_drawn_alike() {
        let claude = [
            r#"{"type":"user","message":{"content":"Почини"}}"#,
            r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a","name":"Bash","input":{"command":"ls"}},{"type":"tool_use","id":"b","name":"Bash","input":{"command":"npm test"}}]}}"#,
            r#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b","content":"1 failed","is_error":true}]}}"#,
            r#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":"src"}]}}"#,
            r#"{"type":"assistant","message":{"content":[{"type":"text","text":"Готово"}]}}"#,
        ];
        let codex = [
            r#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Почини"}]}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call","call_id":"a","name":"shell","arguments":"{\"command\":[\"bash\",\"-lc\",\"ls\"]}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call","call_id":"b","name":"shell","arguments":"{\"command\":[\"bash\",\"-lc\",\"npm test\"]}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"b","output":"{\"output\":\"1 failed\",\"metadata\":{\"exit_code\":1}}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"a","output":"{\"output\":\"src\",\"metadata\":{\"exit_code\":0}}"}}"#,
            r#"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Готово"}]}}"#,
        ];
        let antigravity = [
            r#"{"step_index":0,"type":"USER_INPUT","content":"<USER_REQUEST>Почини</USER_REQUEST>"}"#,
            r#"{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"ls"}},{"name":"run_command","args":{"CommandLine":"npm test"}}]}"#,
            r#"{"step_index":2,"type":"GENERIC","status":"DONE","content":"src"}"#,
            r#"{"step_index":3,"type":"GENERIC","status":"ERROR","content":"1 failed"}"#,
            r#"{"step_index":4,"type":"PLANNER_RESPONSE","content":"Готово"}"#,
        ];
        let labels = Labels { image: String::new(), compacted: String::new(), stopped: String::new() };
        let drawn = |records: &[&str]| {
            blocks(entries(&lines_of(&records.join("\n"), &labels)), &Strings::default())
                .into_iter()
                .map(|block| match block {
                    Block::Said { kind, text, opens, .. } => format!("{kind} {text} {opens}"),
                    Block::Steps { title, failures, steps, .. } => {
                        format!("{title:?} {failures} {:?}", steps.into_iter().map(|s| (s.call, s.output, s.failed)).collect::<Vec<_>>())
                    }
                })
                .collect::<Vec<_>>()
        };
        let expected = drawn(&claude);
        assert_eq!(expected.len(), 3);
        assert!(expected[1].starts_with("Some(\"Команд: 2\") 1"), "{}", expected[1]);
        assert_eq!(drawn(&codex), expected);
        assert_eq!(drawn(&antigravity), expected);
    }
}
