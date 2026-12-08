//! `claudepult` — the console side of AI Hub Bar (docs/specs/SPEC-windows.md §4.8). `AIHubBar.exe` is a window
//! program and can't print to a console, so commands live here and reach the running app through
//! `claudepult_core::ipc`. More commands (`--usage`, `--sessions`, `--hooks` …) come with their stages.

mod skills;

use claudepult_core::ipc::{self, Reply, Request, APP_COMMANDS};
use std::process::ExitCode;

fn usage() -> String {
    format!(
        "AI Hub Bar {}\n\nUsage:\n  claudepult --app-command <{}>   ask the running app\n  claudepult skills list [--json]                   installed skills and plugins with the scanner's verdicts\n  claudepult skills scan <folder> [--json]          check one skill's folder; nothing in it is run\n  claudepult skills order                           conflicts, copies, unused skills, the context every session carries\n  claudepult skills export | compare <file>         the installed skills with their files' hashes; what changed since\n  claudepult skills sources [add <owner/repo> | check [id] | remove <id> | index [words] | refresh-index | search <topic> [words] | limit]\n                                                    GitHub repositories as sources, and where to find them\n  claudepult economics [--speeds] [--json]          «Экономика AI»: the models' prices, a task's cost and time, your 30 days\n  claudepult --mcp                                  an MCP server over stdio: limits, sessions, background tasks (read-only)\n  claudepult --version\n",
        env!("CARGO_PKG_VERSION"),
        APP_COMMANDS.join("|")
    )
}

fn economics(json: bool, speeds: bool) -> ExitCode {
    use claudepult_core::economics::{self, PriceList, SpeedList, TaskSize, TaskTokens};
    let data = claudepult_core::paths::data_dir();
    let now = chrono::Utc::now();
    let prices = match economics::load::<PriceList>(&data.join("model-prices.json")).filter(|list| !economics::is_stale(&list.fetched_at, now)) {
        Some(list) => list,
        None => match economics::refresh_prices(&data.join("model-prices.json"), now) {
            Ok(list) => list,
            Err(error) => {
                eprintln!("error: {error}");
                return ExitCode::FAILURE;
            }
        },
    };
    let mut speed_list: Option<SpeedList> = economics::load(&data.join("model-speeds.json"));
    if speeds {
        match claudepult_core::keys::read("hub-openrouter") {
            Some(key) => match economics::refresh_speeds(&data.join("model-speeds.json"), &prices.models, &key, now) {
                Ok(list) => speed_list = Some(list),
                Err(error) => eprintln!("speeds: {error}"),
            },
            None => eprintln!("speeds: no OpenRouter key in «Сервисы AI»"),
        }
    }
    let days: Vec<claudepult_core::token_usage::UsageDay> = economics::load(&data.join("usage-days.json")).unwrap_or_default();
    let since = (chrono::Local::now() - chrono::Duration::days(30)).format("%Y-%m-%d").to_string();
    let month = TaskTokens::of(&days.into_iter().filter(|day| day.day >= since).collect::<Vec<_>>());
    let year = (chrono::Local::now() - chrono::Duration::days(365)).format("%Y-%m-%d").to_string();
    let empty = std::collections::HashMap::new();
    let rows = economics::rows(&prices.models, TaskSize::Task, &month, None, "", Some(&year), speed_list.as_ref().map(|list| &list.speeds).unwrap_or(&empty));
    if json {
        println!("{}", serde_json::to_string_pretty(&rows).unwrap_or_default());
    } else {
        println!("{} models of the last year (of {}), prices of {}; an agent's task:", rows.len(), prices.models.len(), prices.fetched_at);
        for row in &rows {
            let time = row.task_seconds.map(|s| format!("{:.0} s", s)).unwrap_or_else(|| "—".into());
            println!("  {:<12} {:<34} in ${:<7} out ${:<7} task ${:<8.3} {:<8} month ${:.2}", row.provider_title, row.price.name, row.price.input, row.price.output, row.task_cost, time, row.month_cost);
        }
    }
    ExitCode::SUCCESS
}

fn main() -> ExitCode {
    // Started by `ssh` (MCP's `run_task`) as its askpass: the passphrase of AI Hub Bar's own key, nothing else.
    if let Some(code) = claudepult_core::ssh_setup::app_key::askpass_main() {
        return ExitCode::from(code as u8);
    }
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("--version") => {
            println!("{}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        Some("skills") => skills::run(&args[1..]),
        // AI Hub Bar as an MCP server over stdio: limits, sessions and background tasks, read-only. Nothing else is
        // printed on stdout. Connected by the person with Claude Code's own `mcp add`.
        Some("--mcp") => {
            let context = claudepult_core::mcp::Context::real(env!("CARGO_PKG_VERSION"));
            claudepult_core::mcp::serve(&context, std::io::stdin().lock(), std::io::stdout().lock());
            ExitCode::SUCCESS
        }
        // «Экономика AI» from the console: the prices (downloaded when a day old) and, with the OpenRouter key from
        // «Сервисы AI», the speeds; `--json` prints the rows.
        Some("economics") => economics(args.iter().any(|arg| arg == "--json"), args.iter().any(|arg| arg == "--speeds")),
        Some("--app-command") => {
            let Some(name) = args.get(1).filter(|name| APP_COMMANDS.contains(&name.as_str())) else {
                eprint!("{}", usage());
                return ExitCode::from(2);
            };
            match ipc::send(&Request::AppCommand(name.clone())) {
                Ok(Reply::Ok) => {
                    println!("sent {name} to the running app");
                    ExitCode::SUCCESS
                }
                Ok(Reply::Unknown) => {
                    eprintln!("the running app doesn't know «{name}» (an older version?)");
                    ExitCode::FAILURE
                }
                Ok(Reply::Error(text)) => {
                    eprintln!("error: {text}");
                    ExitCode::FAILURE
                }
                Err(_) => {
                    eprintln!("AI Hub Bar is not running");
                    ExitCode::FAILURE
                }
            }
        }
        _ => {
            print!("{}", usage());
            if args.is_empty() { ExitCode::SUCCESS } else { ExitCode::from(2) }
        }
    }
}
