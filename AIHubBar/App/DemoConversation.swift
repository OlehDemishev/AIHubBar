import Foundation

/// The sample sessions' conversations (docs/specs/SPEC-session-window.md): files as Claude Code and Codex write them,
/// put into the copy's own home, so «Переписка» reads them the way it reads a real one. Invented, English like the rest
/// of `DemoData`.
enum DemoConversation {
    enum Step {
        case asks(String)
        case says(String)
        /// A tool, its one input, and what it gave; nil — still at work, or waiting for the person's answer.
        case uses(String, String, String, String?)
    }

    /// Session id → its conversation. Ends where the session's row says it is.
    static let steps: [String: [Step]] = [
        "demo-session-1": [
            .asks("Add rate limiting to the public API"),
            .says("I'll see how requests reach the public routes first."),
            .uses("Read", "file_path", "src/middleware/index.ts", "export const middleware = [requestId, auth, logger]"),
            .uses("Grep", "pattern", "express-rate-limit|redis", "src/lib/redis.ts:3: export const redis = new Redis(env.REDIS_URL)"),
            .says("""
            Redis is already here, so the counters can live there and work across instances. The plan:

            1. A `rate_limits` table with a limit per plan
            2. A middleware with a **sliding window** in Redis
            3. `429` with `Retry-After` when a key is over its limit
            """),
            .uses("Write", "file_path", "src/middleware/rateLimit.ts", "File created"),
            .uses("Write", "file_path", "migrations/0042_rate_limits.sql", "File created"),
            .uses("Bash", "command", "npm test", "Tests: 148 passed, 148 total"),
            .says("""
            Done, with 11 new tests. The limits:

            | Plan | Requests a minute |
            |---|---|
            | Free | 60 |
            | Team | 600 |

            The migration is not run anywhere yet.
            """),
            .asks("Run the migration on staging and check the logs"),
            .uses("Read", "file_path", "migrations/0042_rate_limits.sql", "CREATE TABLE rate_limits (plan text PRIMARY KEY, per_minute int NOT NULL);"),
            .says("The migration only adds a table, so it is safe to run while staging is up."),
            .uses("Bash", "command", "npm run migrate -- --env staging", nil),
        ],
        "demo-session-2": [
            .asks("Redesign the pricing page"),
            .uses("Read", "file_path", "src/pages/Pricing.tsx", "export function Pricing() { … }"),
            .says("The page has three plans and a long comparison table. I'll put the plans first and fold the table under them."),
            .uses("Edit", "file_path", "src/pages/Pricing.tsx", "The file has been updated"),
            .says("The new page is at `/pricing`. On a phone the table is still wider than the screen."),
            .asks("Make the pricing table work on phones"),
            .uses("Read", "file_path", "src/components/PricingTable.tsx", "export function PricingTable({ plans }: Props) { … }"),
            .says("Under 640 px I'll show one plan at a time, stacked, with the same rows in the same order."),
            .uses("Edit", "file_path", "src/components/PricingTable.tsx", nil),
        ],
        "demo-session-3": [
            .asks("Find why search is slow with many notes"),
            .uses("shell", "command", "rg -n 'func search' Sources", "Sources/Search/NoteSearch.swift:41: func search(_ query: String) -> [Note]"),
            .says("`search` lowercases every note's text on each key press. With 10,000 notes that is most of the time."),
            .uses("shell", "command", "swift test --filter SearchTests", nil),
        ],
        "demo-session-4": [
            .asks("Add the FAQ section"),
            .uses("Read", "file_path", "index.html", "<section id=\"contact\">…</section>"),
            .uses("Edit", "file_path", "index.html", "The file has been updated"),
            .says("""
            The FAQ is above the contact form: six questions, each opens on a click and works without JavaScript.

            Two answers are my guess, please check them: *refunds* and *team accounts*.
            """),
        ],
    ]

    /// Where a session's file is in the copy's home.
    static func path(_ session: String) -> String { NSHomeDirectory() + "/.claude/projects/demo/\(session).jsonl" }

    /// The file's text. The steps are spread evenly from the session's start to its last change.
    static func jsonl(_ session: String, agent: AgentKind, from start: Date, to end: Date) -> String {
        let steps = steps[session] ?? []
        let gap = end.timeIntervalSince(start) / Double(max(1, steps.count - 1))
        return steps.enumerated().flatMap { index, step in
            let at = start.addingTimeInterval(gap * Double(index)).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return (agent == .codex ? codex(step) : claude(step)).map { record in
                line(record.merging(["timestamp": at]) { old, _ in old })
            }
        }.joined(separator: "\n") + "\n"
    }

    private static func claude(_ step: Step) -> [[String: Any]] {
        func record(_ type: String, _ content: Any) -> [String: Any] { ["type": type, "message": ["role": type, "content": content]] }
        switch step {
        case let .asks(text):
            return [record("user", text)]
        case let .says(text):
            return [record("assistant", [["type": "text", "text": text]])]
        case let .uses(tool, key, value, result):
            return [record("assistant", [["type": "tool_use", "name": tool, "input": [key: value]]])]
                + (result.map { [record("user", [["type": "tool_result", "content": $0]])] } ?? [])
        }
    }

    private static func codex(_ step: Step) -> [[String: Any]] {
        func record(_ payload: [String: Any]) -> [String: Any] { ["type": "response_item", "payload": payload] }
        func message(_ role: String, _ kind: String, _ text: String) -> [String: Any] {
            record(["type": "message", "role": role, "content": [["type": kind, "text": text]]])
        }
        switch step {
        case let .asks(text):
            return [message("user", "input_text", text)]
        case let .says(text):
            return [message("assistant", "output_text", text)]
        case let .uses(tool, key, value, result):
            return [record(["type": "function_call", "name": tool, "arguments": line([key: value])])]
                + (result.map { [record(["type": "function_call_output", "output": $0])] } ?? [])
        }
    }

    private static func line(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
