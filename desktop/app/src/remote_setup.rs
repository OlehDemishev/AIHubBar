//! «Добавить компьютер» (the Mac's `RemoteSetupModel` and `RemoteSetupSheet`): pick a computer, then each check in turn,
//! with the one thing to do when one fails. The only step that needs the person at the other computer's password is a
//! login in a terminal, where ssh first shows a computer met for the first time by its key's fingerprint (the Mac's
//! #846); AI Hub Bar never sees the password. After it the computer is reached with AI Hub Bar's own key, which there
//! may run only the helper (`ssh_setup::app_key`).

use crate::remote::Remote;
use crate::strings;
use claudepult_core::remote::{self, Machine};
use claudepult_core::ssh_setup::{app_key, HostKey, Probe, Reply, TerminalLogin};
use serde::Serialize;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager};

const WINDOW: &str = "remote-setup";

#[derive(Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Row {
    Reach,
    Login,
    Install,
    Claude,
    Connect,
}

const ROWS: [Row; 5] = [Row::Reach, Row::Login, Row::Install, Row::Claude, Row::Connect];

impl Row {
    fn title(self) -> &'static str {
        match self {
            Row::Reach => "Компьютер отвечает по SSH",
            Row::Login => "Вход без пароля",
            Row::Install => "Отслеживание на том компьютере",
            Row::Claude => "Claude Code там",
            Row::Connect => "Сессии в панели",
        }
    }
}

#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase", tag = "kind", content = "text")]
pub enum Step {
    Waiting,
    Running(String),
    Ok(String),
    /// Fine to go on: something to know, not to fix.
    Notice(String),
    /// The person's step, with the wizard's button for it.
    Action(String),
    Failed(String),
}

/// What the failed or waiting step offers beside the text.
#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase", tag = "kind")]
pub enum Help {
    None,
    /// «Удалённый вход» is off, or the computer is not there: how to turn it on, on a Mac and on Linux.
    RemoteLogin,
    Python,
    HostKey { command: String },
    /// Claude Code's command is there but doesn't run: install it again.
    ReinstallClaude,
}

#[derive(Default)]
struct Inner {
    checking: bool,
    /// What `ssh` is given, and the name in the panel.
    target: String,
    name: String,
    /// Set up again: the computer the wizard was opened for.
    editing: Option<String>,
    states: HashMap<Row, Step>,
    help: Option<Help>,
    offers_login: bool,
    /// The key of a computer met for the first time, shown for comparing; the login keeps it and takes no other.
    host_key: Option<HostKey>,
    waiting_for_terminal: bool,
    connected: bool,
    busy: bool,
    /// A newer check or the window closed: what an older one finds is dropped.
    generation: u64,
    /// The address, the user and the name the window opens with.
    prefill: Option<Prefill>,
}

#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Prefill {
    address: String,
    user: String,
    name: String,
}

#[derive(Clone, Default)]
pub struct RemoteSetup {
    inner: Arc<Mutex<Inner>>,
}

/// One run of the checks: its generation, so a step of an older run changes nothing.
struct Run {
    setup: RemoteSetup,
    app: AppHandle,
    generation: u64,
}

impl Run {
    fn live(&self) -> bool {
        self.setup.inner.lock().unwrap().generation == self.generation
    }

    /// Changes the state if this run is still the one shown; false when it is not.
    fn set(&self, change: impl FnOnce(&mut Inner)) -> bool {
        {
            let mut inner = self.setup.inner.lock().unwrap();
            if inner.generation != self.generation {
                return false;
            }
            change(&mut inner);
        }
        let _ = self.app.emit("remote-setup-changed", ());
        true
    }

    fn t(&self, text: &str) -> String {
        strings(&self.app).t(text).to_owned()
    }

    fn row(&self, row: Row, step: Step) -> bool {
        self.set(|inner| {
            inner.states.insert(row, step);
        })
    }

    fn checks(&self, host: &str) {
        self.row(Row::Reach, Step::Running(self.t("подключаюсь…")));
        // A `.local` name Windows lost for a few seconds comes back (`remote::wait_for_name`); a wrong one doesn't.
        remote::wait_for_name(host, Duration::from_secs(12));
        if !self.live() {
            return;
        }

        // AI Hub Bar's own key first: a computer set up by the wizard before answers through its gate.
        if app_key::exists() {
            let key = app_key::private_key();
            let (code, stdout, stderr) = ssh(&remote::ssh_arguments_with(host, &remote::helper("check"), false, Some(&key)), "", 20);
            if !self.live() {
                return;
            }
            let probe = Probe::classify(code, &stderr);
            if matches!(probe, Probe::Refused | Probe::UnknownName | Probe::Unreachable) {
                self.reached(&probe);
                return;
            }
            if probe == Probe::HostKeyChanged {
                self.reached(&probe);
                return self.host_key_changed(host);
            }
            if remote::is_missing_helper(&stderr) {
                // The key is let in, but the helper it runs is gone (removed by hand): the login puts it back.
                self.reached(&Probe::LoggedIn);
                return self.needs_login(self.t("Помощник AI Hub Bar на том компьютере удалён. Войдите один раз с паролем — он установится снова."));
            }
            if probe == Probe::LoggedIn {
                self.reached(&probe);
                let reply = Reply::parse(&stdout);
                if reply.as_ref().and_then(|r| r.format) == Some(remote::FORMAT) {
                    self.row(Row::Login, Step::Ok(self.t("по ключу AI Hub Bar")));
                    self.row(Row::Install, Step::Ok(self.t("уже установлено")));
                    self.claude(reply.as_ref());
                    self.connect(host, true);
                } else {
                    self.needs_login(self.t("Там стоит прежняя версия помощника AI Hub Bar. Войдите один раз с паролем — она обновится."));
                }
                return;
            }
        }

        // The person's own keys, `~/.ssh/config` and the agent, as plain `ssh` would use them.
        let (code, _, stderr) = ssh(&remote::ssh_arguments(host, "true", false), "", 20);
        if !self.live() {
            return;
        }
        let probe = Probe::classify(code, &stderr);
        eprintln!("remote setup: {host} answers {probe:?} ({})", remote::reason(&stderr, code));
        if !self.reached(&probe) {
            return;
        }
        match probe {
            Probe::LoggedIn => {
                self.row(Row::Login, Step::Ok(self.t("по вашему ключу")));
                self.install(host);
            }
            Probe::HostKeyChanged => self.host_key_changed(host),
            _ => {
                self.row(Row::Login, Step::Running(self.t("читаю ключ компьютера…")));
                let key = HostKey::read(host);
                if !self.live() {
                    return;
                }
                self.needs_login(self.t("Нужно один раз войти с паролем от учётной записи на том компьютере. AI Hub Bar откроет Терминал — введите пароль там (при вводе он не виден). Пароль не попадает в AI Hub Bar; после входа там останется ключ AI Hub Bar, который может только показывать сессии и передавать ваши ответы."));
                self.set(|inner| inner.host_key = key);
            }
        }
    }

    /// The reach row from a probe; false when the wizard stops here.
    fn reached(&self, probe: &Probe) -> bool {
        if probe.reached_ssh() {
            self.row(Row::Reach, Step::Ok(self.t("«Удалённый вход» включён")));
            return true;
        }
        let (text, help) = match probe {
            Probe::Refused => (self.t("Компьютер в сети, но «Удалённый вход» на нём выключен."), Some(Help::RemoteLogin)),
            Probe::UnknownName => (self.t("Такого имени в сети нет. Проверьте адрес: у Mac он обычно вида «имя.local», его видно на том Mac в «Общий доступ» → «Удалённый вход»."), Some(Help::RemoteLogin)),
            Probe::Unreachable => (self.t("Компьютер не отвечает: проверьте, что он включён, не спит и в той же сети."), Some(Help::RemoteLogin)),
            Probe::Other(reason) => (reason.clone(), None),
            _ => return false,
        };
        self.set(|inner| {
            inner.states.insert(Row::Reach, Step::Failed(text));
            if help.is_some() {
                inner.help = help;
            }
        });
        false
    }

    fn host_key_changed(&self, host: &str) {
        let text = self.t("Ключ того компьютера не тот, что этот компьютер видел раньше. Если его переустанавливали или сменили адрес, уберите старую запись командой ниже и проверьте снова. Если нет — не продолжайте: кто-то может подменять компьютер.");
        let bare = host.rsplit('@').next().unwrap_or(host).to_owned();
        self.set(|inner| {
            inner.states.insert(Row::Login, Step::Failed(text));
            inner.help = Some(Help::HostKey { command: format!("ssh-keygen -R {bare}") });
        });
    }

    fn needs_login(&self, text: String) {
        self.set(|inner| {
            inner.states.insert(Row::Login, Step::Action(text));
            inner.offers_login = true;
        });
    }

    fn install(&self, host: &str) {
        self.row(Row::Install, Step::Running(self.t("устанавливаю…")));
        let (code, stdout, stderr) = ssh(&remote::ssh_arguments(host, "python3 -", false), &remote::bootstrap(), 60);
        if self.live() && self.installed(code, &stdout, &stderr) {
            self.connect(host, false);
        }
    }

    /// The install and Claude rows from the bootstrap's output; false when it failed.
    fn installed(&self, code: i32, stdout: &str, stderr: &str) -> bool {
        let setup = remote::setup_result(&strings(&self.app), code, stdout, stderr);
        if setup.is_error {
            let python = remote::lacks_python(stderr);
            self.set(|inner| {
                inner.states.insert(Row::Install, Step::Failed(setup.text));
                if python {
                    inner.help = Some(Help::Python);
                }
            });
            return false;
        }
        self.row(Row::Install, Step::Ok(setup.text));
        self.claude(Reply::parse(stdout).as_ref());
        true
    }

    fn claude(&self, reply: Option<&Reply>) {
        // A runnable command anywhere wins: the helper reports a broken one only when it found none that runs.
        if let Some(broken) = reply.and_then(|r| r.claude_broken.clone()).filter(|b| !b.is_empty()) {
            let text = strings(&self.app).format("Установлен не полностью: %@ есть, но не запускается. Установите Claude Code там заново и проверьте снова.", &[&broken]);
            self.set(|inner| {
                inner.states.insert(Row::Claude, Step::Action(text));
                inner.help = Some(Help::ReinstallClaude);
            });
            return;
        }
        let step = match reply.and_then(|r| r.claude) {
            Some(true) => Step::Ok(self.t("найден")),
            Some(false) => Step::Notice(self.t("Не найден. Сессии появятся, когда Claude Code будет установлен и запущен там.")),
            None => Step::Notice(self.t("Не удалось узнать: сессии появятся, когда Claude Code там запустят.")),
        };
        self.row(Row::Claude, step);
    }

    // The login in a terminal

    fn login(&self, host: &str, compared: Option<HostKey>) {
        let texts = strings(&self.app);
        let login = TerminalLogin::default();
        let computer = std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_default();
        let opened = (|| -> Result<(), String> {
            let key = app_key::ensure(&computer)?;
            if let Some(compared) = &compared {
                compared.remember(&HostKey::known_hosts()).map_err(|e| e.to_string())?;
                eprintln!("host key of {host} kept after comparing: {}", compared.fingerprint);
            }
            let intro = if compared.is_none() {
                texts.format("AI Hub Bar: вход на %@. Если ssh покажет отпечаток ключа и спросит, продолжать ли, — сравните его с тем, что печатает на том компьютере команда ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub, и только при совпадении ответьте yes. Затем введите пароль от этой учётной записи (при вводе он не виден).", &[host])
            } else {
                texts.format("AI Hub Bar: вход на %@. Введите пароль от этой учётной записи (при вводе он не виден).", &[host])
            };
            login
                .prepare(&remote::bootstrap_with_key(Some(&key)), &intro, texts.t("Готово. Это окно можно закрыть и вернуться в AI Hub Bar."), texts.t("Не получилось — подробности в AI Hub Bar. Это окно можно закрыть."))
                .map_err(|e| e.to_string())?;
            let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
            remote::wait_for_name(host, Duration::from_secs(10));
            claudepult_core::launch::open_line_in_terminal(&home, &login.script_text(host, compared.is_some(), &remote::ssh_program()))
                .map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
        })();
        if let Err(error) = opened {
            return self.needs_login(error);
        }
        self.set(|inner| {
            inner.waiting_for_terminal = true;
            inner.states.insert(Row::Login, Step::Running(texts.t("ждём вход в окне Терминала…").to_owned()));
        });
        // Up to fifteen minutes: the person may first walk to the other computer to turn something on.
        let mut outcome = None;
        for _ in 0..900 {
            if let Some(done) = login.finished() {
                outcome = Some(done);
                break;
            }
            std::thread::sleep(Duration::from_secs(1));
            if !self.live() {
                return;
            }
        }
        self.set(|inner| inner.waiting_for_terminal = false);
        let Some((code, stdout, stderr)) = outcome else {
            return self.needs_login(self.t("Терминал так и не ответил. Откройте его снова."));
        };
        login.clean();
        if code == 0 {
            self.row(Row::Login, Step::Ok(self.t("по ключу AI Hub Bar")));
            if self.installed(code, &stdout, &stderr) {
                self.connect(host, true);
            }
            return;
        }
        if remote::lacks_python(&stderr) {
            self.set(|inner| {
                inner.states.insert(Row::Login, Step::Ok(texts.t("пароль подошёл").to_owned()));
                inner.states.insert(Row::Install, Step::Failed(texts.t("На том компьютере нет python3: без него AI Hub Bar там не работает.").to_owned()));
                inner.help = Some(Help::Python);
            });
            return;
        }
        // ssh ended without a word (the window closed, Ctrl+C, the process stopped): the login was cancelled.
        let probe = if stderr.trim().is_empty() { Probe::NeedsLogin } else { Probe::classify(code, &stderr) };
        match probe {
            Probe::NeedsLogin => self.needs_login(self.t("Пароль не подошёл или вход отменён. Нужен пароль от учётной записи на том компьютере — попробуйте ещё раз.")),
            Probe::HostKeyChanged => self.host_key_changed(host),
            probe @ (Probe::Refused | Probe::UnknownName | Probe::Unreachable) => {
                self.set(|inner| {
                    inner.states.remove(&Row::Login);
                });
                self.reached(&probe);
            }
            Probe::Other(reason) => self.needs_login(reason),
            Probe::LoggedIn => {}
        }
    }

    // Connect

    fn connect(&self, host: &str, uses_app_key: bool) {
        self.row(Row::Connect, Step::Running(self.t("подключаюсь…")));
        let (title, editing) = {
            let inner = self.setup.inner.lock().unwrap();
            (inner.name.trim().to_owned(), inner.editing.clone())
        };
        let mut id = String::new();
        crate::save(&self.app, |settings| {
            let index = editing.as_ref().and_then(|e| settings.remote_machines.iter().position(|m| &m.id == e)).or_else(|| settings.remote_machines.iter().position(|m| m.host == host));
            let mut machine = index.map(|i| settings.remote_machines[i].clone()).unwrap_or_else(|| Machine { name: title.clone(), ..Machine::new() });
            machine.host = host.to_owned();
            machine.uses_app_key = uses_app_key;
            machine.is_on = true;
            if !title.is_empty() {
                machine.name = title.clone();
            }
            id = machine.id.clone();
            match index {
                Some(i) => settings.remote_machines[i] = machine,
                None => settings.remote_machines.push(machine),
            }
        });
        eprintln!("remote setup: {host} added ({})", if uses_app_key { "AI Hub Bar's key" } else { "own key" });
        let remote = self.app.state::<Remote>();
        remote.reconnect(&self.app, &id);
        // The helper's first line comes within a second or two; a link that fails says why.
        for _ in 0..60 {
            std::thread::sleep(Duration::from_millis(500));
            if !self.live() {
                return;
            }
            match remote.link_of(&id) {
                Some(("connected", _)) => {
                    let text = self.t("подключено — сессии того компьютера уже в панели");
                    self.set(|inner| {
                        inner.states.insert(Row::Connect, Step::Ok(text));
                        inner.connected = true;
                    });
                    return;
                }
                Some(("offline", reason)) => {
                    self.row(Row::Connect, Step::Failed(reason.unwrap_or_default()));
                    return;
                }
                Some(("needsSetup", _)) => {
                    self.row(Row::Connect, Step::Failed(self.t("Помощник AI Hub Bar там не найден. Проверьте снова.")));
                    return;
                }
                _ => {}
            }
        }
        self.row(Row::Connect, Step::Failed(self.t("Нет ответа за 30 секунд. Включён ли модуль «Сессии агентов»?")));
    }
}

/// One `ssh` to the end, its failure as ssh's own words.
fn ssh(arguments: &[String], input: &str, seconds: u64) -> (i32, String, String) {
    match remote::ssh_run(arguments, input.as_bytes(), Duration::from_secs(seconds)) {
        Ok((code, stdout, stderr)) => (code, String::from_utf8_lossy(&stdout).into_owned(), stderr),
        Err(error) => (-1, String::new(), error),
    }
}

impl RemoteSetup {
    /// A new run: everything older stops counting.
    fn begin(&self, app: &AppHandle) -> Run {
        let generation = {
            let mut inner = self.inner.lock().unwrap();
            inner.generation += 1;
            inner.generation
        };
        Run { setup: self.clone(), app: app.clone(), generation }
    }

    fn reset(inner: &mut Inner) {
        inner.states.clear();
        inner.help = None;
        inner.offers_login = false;
        inner.host_key = None;
        inner.waiting_for_terminal = false;
        inner.connected = false;
    }
}

/// Opens the window; `editing` — set up that computer again; `address` / `name` — one picked in «В этой сети».
pub(crate) fn show(app: &AppHandle, editing: Option<String>, address: Option<String>, name: Option<String>) {
    let setup = app.state::<RemoteSetup>();
    {
        let mut inner = setup.inner.lock().unwrap();
        inner.generation += 1;
        inner.checking = false;
        RemoteSetup::reset(&mut inner);
        let machine = editing.as_ref().and_then(|id| crate::remote::machines(app).into_iter().find(|m| &m.id == id));
        inner.editing = machine.as_ref().map(|m| m.id.clone());
        let default_user = std::env::var("USERNAME").or_else(|_| std::env::var("USER")).unwrap_or_default();
        inner.prefill = Some(match machine {
            Some(m) => {
                let (user, address) = m.host.split_once('@').map_or((String::new(), m.host.clone()), |(u, a)| (u.to_owned(), a.to_owned()));
                Prefill { address, user, name: m.name }
            }
            None => Prefill { address: address.unwrap_or_default(), user: default_user, name: name.unwrap_or_default() },
        });
    }
    let _ = app.emit("remote-setup-changed", ());
    if let Some(window) = app.get_webview_window(WINDOW) {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let title = format!("{} — {}", claudepult_core::APP_NAME, strings(app).t("Добавить компьютер"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let built = tauri::WebviewWindowBuilder::new(&app, WINDOW, tauri::WebviewUrl::App("remote-setup.html".into())).title(title).inner_size(600.0, 640.0).min_inner_size(480.0, 420.0).center().build();
        if let Ok(window) = built {
            let handle = app.clone();
            window.on_window_event(move |event| {
                if let tauri::WindowEvent::Destroyed = event {
                    closed(&handle);
                }
            });
        }
    });
}

#[tauri::command]
pub fn open_remote_setup(app: AppHandle, editing: Option<String>, address: Option<String>, name: Option<String>) {
    show(&app, editing, address, name);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RowView {
    key: Row,
    title: String,
    step: Step,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostKeyView {
    fingerprint: String,
    check_command: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SetupView {
    checking: bool,
    target: String,
    name: String,
    /// What the fields start with, once: taken by the window when it opens.
    prefill: Option<Prefill>,
    rows: Vec<RowView>,
    help: Help,
    offers_login: bool,
    host_key: Option<HostKeyView>,
    waiting_for_terminal: bool,
    connected: bool,
    busy: bool,
}

#[tauri::command]
pub fn remote_setup_view(app: AppHandle) -> SetupView {
    let texts = strings(&app);
    let setup = app.state::<RemoteSetup>();
    let mut inner = setup.inner.lock().unwrap();
    SetupView {
        checking: inner.checking,
        target: inner.target.clone(),
        name: inner.name.clone(),
        prefill: inner.prefill.take(),
        rows: ROWS.iter().map(|row| RowView { key: *row, title: texts.t(row.title()).to_owned(), step: inner.states.get(row).cloned().unwrap_or(Step::Waiting) }).collect(),
        help: inner.help.clone().unwrap_or(Help::None),
        offers_login: inner.offers_login,
        host_key: inner.host_key.as_ref().map(|key| HostKeyView { fingerprint: key.fingerprint.clone(), check_command: key.check_command() }),
        waiting_for_terminal: inner.waiting_for_terminal,
        connected: inner.connected,
        busy: inner.busy,
    }
}

/// «Проверить» / «Проверить снова».
#[tauri::command]
pub fn remote_setup_check(app: AppHandle, address: String, user: String, name: String) -> Result<(), String> {
    let address = address.trim().to_owned();
    let user = user.trim().to_owned();
    let target = if address.contains('@') || user.is_empty() { address } else { format!("{user}@{address}") };
    if !remote::is_valid_host(&target) {
        return Err("bad address".into());
    }
    let setup = app.state::<RemoteSetup>().inner().clone();
    let run = setup.begin(&app);
    {
        let mut inner = setup.inner.lock().unwrap();
        RemoteSetup::reset(&mut inner);
        inner.checking = true;
        inner.busy = true;
        inner.target = target.clone();
        inner.name = name.trim().to_owned();
    }
    let _ = app.emit("remote-setup-changed", ());
    std::thread::spawn(move || {
        run.checks(&target);
        run.set(|inner| inner.busy = false);
    });
    Ok(())
}

/// «Открыть Терминал и войти» / «Отпечаток совпадает — открыть Терминал и войти».
#[tauri::command]
pub fn remote_setup_login(app: AppHandle) {
    let setup = app.state::<RemoteSetup>().inner().clone();
    let run = setup.begin(&app);
    let (host, compared) = {
        let mut inner = setup.inner.lock().unwrap();
        if !inner.offers_login {
            return;
        }
        inner.help = None;
        inner.offers_login = false;
        inner.busy = true;
        for row in [Row::Install, Row::Claude, Row::Connect] {
            inner.states.remove(&row);
        }
        inner.states.insert(Row::Login, Step::Running(strings(&app).t("открываю Терминал…").to_owned()));
        (inner.target.clone(), inner.host_key.take())
    };
    let _ = app.emit("remote-setup-changed", ());
    std::thread::spawn(move || {
        run.login(&host, compared);
        run.set(|inner| inner.busy = false);
    });
}

/// «Назад», and the window closed: whatever runs stops counting.
#[tauri::command]
pub fn remote_setup_back(app: AppHandle) {
    let setup = app.state::<RemoteSetup>();
    let mut inner = setup.inner.lock().unwrap();
    inner.generation += 1;
    inner.checking = false;
    inner.busy = false;
    RemoteSetup::reset(&mut inner);
    let (user, address) = inner.target.split_once('@').map_or((String::new(), inner.target.clone()), |(u, a)| (u.to_owned(), a.to_owned()));
    inner.prefill = Some(Prefill { address, user, name: inner.name.clone() });
    drop(inner);
    let _ = app.emit("remote-setup-changed", ());
}

fn closed(app: &AppHandle) {
    let setup = app.state::<RemoteSetup>();
    let mut inner = setup.inner.lock().unwrap();
    inner.generation += 1;
    inner.busy = false;
}
