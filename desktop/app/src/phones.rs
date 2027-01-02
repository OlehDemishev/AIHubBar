//! The phones paired with this computer, and pairing a new one (the Mac's `MobilePhones`, protocol README «Pairing»):
//! the hub and its LAN server run only while a code is open or a phone is paired. Shown in «Компьютеры» in a debug
//! build, or with `"mobile_phones": true` in `settings.json`, until the phone app is out (as the Mac hides it). From
//! any other network the phones come through the relay (`mobile::relay`; `"mobile_relay_url"` in `settings.json`
//! names another one, an empty value leaves the LAN only).

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use claudepult_core::i18n::Strings;
use claudepult_core::mobile::hub::{self, Hub, HubEvent, HubInfo};
use claudepult_core::mobile::relay::{self, Relay, RelayOptions, RelayProblem, RelayRegistration, RelayRemovals};
use claudepult_core::mobile::messages::MessageType;
use claudepult_core::mobile::identity::{self, Failure};
use claudepult_core::mobile::lan::{lan_addresses, LanServer, LAN_PORT};
use claudepult_core::mobile::pairing::{Platform, CODE_LIFETIME};
use claudepult_core::mobile::store::{PairingRecord, PairingStore};
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager};

use crate::{strings, AppState};

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Step {
    Idle,
    Starting,
    /// The QR code to show; `expires` in milliseconds since 1970.
    Showing { url: String, qr: String, expires: i64 },
    /// A phone asked: its six digits to compare.
    Waiting { name: String, digits: String, computer: bool },
    Expired,
    Conflict,
    Paired { name: String, computer: bool },
    Failed { text: String },
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PhoneRow {
    pairing: String,
    name: String,
    platform: String,
    /// Another computer that sees this one (`links.rs` there).
    computer: bool,
    /// Milliseconds since 1970.
    paired: i64,
    /// Why this phone reaches the computer on the LAN only, when the relay won't keep its pairing.
    note: Option<String>,
}

impl PhoneRow {
    fn of(record: &PairingRecord) -> PhoneRow {
        PhoneRow { pairing: record.pairing.clone(), name: record.phone.name.clone(), platform: record.phone.platform.clone(), computer: is_computer(record), paired: record.paired * 1000, note: None }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PhonesView {
    on: bool,
    /// Whether a relay is set: a phone off the LAN can pair and reach this computer.
    relay: bool,
    phones: Vec<PhoneRow>,
    step: Step,
}

struct Inner {
    hub: Option<Arc<Mutex<Hub>>>,
    relay: Option<Relay>,
    server: Option<LanServer>,
    port: u16,
    step: Step,
    phones: Vec<PhoneRow>,
    /// Pairings the relay won't keep (another hub has them, or this computer has 64 there), by pairing id.
    problems: HashMap<String, RelayProblem>,
}

/// Never held while the hub is locked: the hub's events take this lock from the server's threads.
#[derive(Clone)]
pub struct Phones {
    inner: Arc<Mutex<Inner>>,
}

impl Default for Phones {
    fn default() -> Self {
        Phones { inner: Arc::new(Mutex::new(Inner { hub: None, relay: None, server: None, port: 0, step: Step::Idle, phones: Vec::new(), problems: HashMap::new() })) }
    }
}

fn is_computer(record: &PairingRecord) -> bool {
    Platform::parse(&record.phone.platform).is_some_and(Platform::is_computer)
}

pub fn is_on(app: &AppHandle) -> bool {
    cfg!(debug_assertions) || app.state::<AppState>().settings.lock().unwrap().mobile_phones
}

pub(crate) fn name() -> String {
    std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).ok().map(|n| n.trim().to_owned()).filter(|n| !n.is_empty()).unwrap_or_else(|| "PC".into())
}

fn changed(app: &AppHandle) {
    let _ = app.emit("phones-changed", ());
}

/// The relay to use (`relay::resolved`), None for the LAN only.
fn relay_url(app: &AppHandle) -> Option<String> {
    relay::resolved(app.state::<AppState>().settings.lock().unwrap().mobile_relay_url.as_deref())
}

fn problem_note(texts: &Strings, problem: &RelayProblem) -> Option<String> {
    match problem {
        RelayProblem::Taken(_) => Some(texts.t("Ретранслятор занят другой привязкой: вне этой сети телефон не достучится до этого компьютера. Привяжите телефон заново.").to_owned()),
        RelayProblem::Full(_) => Some(texts.t("На ретрансляторе слишком много телефонов этого компьютера. Отвяжите лишние и попробуйте снова.").to_owned()),
        RelayProblem::Cleared(_) => None,
    }
}

fn failure_text(texts: &Strings, reason: RelayRegistration) -> String {
    match reason {
        RelayRegistration::Taken => texts.t("Ретранслятор не принял эту привязку. Сделайте новый код.").to_owned(),
        RelayRegistration::Full => texts.t("На ретрансляторе слишком много телефонов этого компьютера. Отвяжите лишние и попробуйте снова.").to_owned(),
        RelayRegistration::Registered | RelayRegistration::Unreachable => texts.t("Ретранслятор не отвечает. Попробуйте ещё раз или привяжите телефон в той же сети, что и этот компьютер.").to_owned(),
    }
}

impl Phones {
    /// At launch: phones paired earlier get their server back.
    pub fn start(&self, app: &AppHandle) {
        if !is_on(app) {
            return;
        }
        let (this, app) = (self.clone(), app.clone());
        if !PairingStore::standard().is_empty() {
            std::thread::spawn(move || {
                if let Err(error) = this.running(&app) {
                    eprintln!("Mobile: not started: {error:?}");
                }
            });
        } else if RelayRemovals::standard().has_pending() {
            // No phone left, but the relay hasn't confirmed removing the last one: tried again without the server.
            std::thread::spawn(move || {
                let (Some(url), Ok(identity)) = (relay_url(&app), identity::load()) else { return };
                this.made_relay(&app, &url, &identity.device).retry_removals();
            });
        }
    }

    /// This computer's registration at the relay, for its links to other computers. Waits for the relay.
    pub fn relay_auth(&self, app: &AppHandle) -> Option<relay::RelayAuth> {
        let url = relay_url(app)?;
        let identity = identity::load().ok()?;
        self.made_relay(app, &url, &identity.device).ensure_device()
    }

    /// The relay client, made once.
    fn made_relay(&self, app: &AppHandle, url: &str, device: &str) -> Relay {
        if let Some(relay) = self.inner.lock().unwrap().relay.clone() {
            return relay;
        }
        let (noted, problems_app) = (self.inner.clone(), app.clone());
        let renamed = self.inner.clone();
        let made = Relay::new(RelayOptions::standard(
            url,
            device,
            Box::new(move |problem| {
                {
                    let mut inner = noted.lock().unwrap();
                    match &problem {
                        RelayProblem::Taken(pairing) | RelayProblem::Full(pairing) => inner.problems.insert(pairing.clone(), problem.clone()),
                        RelayProblem::Cleared(pairing) => inner.problems.remove(pairing),
                    };
                }
                changed(&problems_app);
            }),
            // The relay's own threads call this, never with the hub locked.
            Box::new(move |device| {
                if let Err(error) = identity::replace_device(device) {
                    eprintln!("Mobile: the new device id could not be written: {error:?}");
                }
                let hub = renamed.lock().unwrap().hub.clone();
                if let Some(hub) = hub {
                    hub.lock().unwrap().set_device(device);
                }
            }),
        ));
        self.inner.lock().unwrap().relay.get_or_insert(made).clone()
    }

    fn set_step(&self, app: &AppHandle, step: Step) {
        self.inner.lock().unwrap().step = step;
        changed(app);
    }

    /// The hub, started with its server if it isn't running.
    fn running(&self, app: &AppHandle) -> Result<Arc<Mutex<Hub>>, String> {
        {
            let inner = self.inner.lock().unwrap();
            if let (Some(hub), Some(_)) = (&inner.hub, &inner.server) {
                return Ok(hub.clone());
            }
        }
        let texts = strings(app);
        let identity = identity::load().map_err(|failure| match failure {
            Failure::KeyUnreadable => texts.t("Не получилось прочитать ключ для телефонов в Диспетчере учётных данных Windows.").to_owned(),
            Failure::Write(_) => texts.t("Не получилось начать привязку.").to_owned(),
        })?;
        let existing = self.inner.lock().unwrap().hub.clone();
        let hub = match existing {
            Some(hub) => hub,
            None => {
                let relay_url = relay_url(app);
                let info = HubInfo {
                    name: name(),
                    // Without a relay the code names one that never answers, so the phone uses the LAN only.
                    relay: relay_url.clone().unwrap_or_else(|| relay::NO_RELAY_URL.into()),
                    app: env!("CARGO_PKG_VERSION").into(),
                    platform: if cfg!(windows) { "windows".into() } else { "linux".into() },
                };
                crate::continue_session::resume_later(app.clone(), info.name.clone());
                let (inner, events_app) = (self.inner.clone(), app.clone());
                let hub = Hub::new(
                    identity.clone(),
                    PairingStore::standard(),
                    Box::new(crate::phone_state::PhoneState::new(app.clone(), identity.computer.clone(), info.name.clone())),
                    info,
                    Hub::system_clock(),
                    Box::new(move |event| handle(&inner, &events_app, event)),
                );
                let phones = hub.pairings().iter().map(PhoneRow::of).collect();
                let hub = Arc::new(Mutex::new(hub));
                let mut inner = self.inner.lock().unwrap();
                inner.phones = phones;
                inner.hub = Some(hub.clone());
                drop(inner);
                self.start_patches(app, &hub);
                if let Some(url) = relay_url {
                    let relay = self.made_relay(app, &url, &identity.device);
                    relay.attach(&hub);
                    hub.lock().unwrap().attach_relay(Some(Arc::new(relay.clone())));
                    // Removals the relay hadn't confirmed when the app last ran; it may take a while to answer.
                    std::thread::spawn(move || relay.retry_removals());
                }
                hub
            }
        };
        let server = LanServer::start(hub.clone(), LAN_PORT, false, Some((&name(), &identity.device)))
            .map_err(|error| format!("{} ({error})", texts.t("Не получилось открыть сетевой порт для телефона.")))?;
        eprintln!("Mobile: listening on port {}", server.port());
        let mut inner = self.inner.lock().unwrap();
        inner.port = server.port();
        inner.server = Some(server);
        drop(inner);
        changed(app);
        Ok(hub)
    }

    /// Changes go to the connected phones as patches, at most once a second.
    fn start_patches(&self, app: &AppHandle, hub: &Arc<Mutex<Hub>>) {
        let (inner, hub, app) = (self.inner.clone(), Arc::downgrade(hub), app.clone());
        let mut was_connected = false;
        std::thread::spawn(move || loop {
            std::thread::sleep(Duration::from_secs(1));
            let Some(hub) = hub.upgrade() else { return };
            if inner.lock().unwrap().server.is_none() {
                continue;
            }
            // A phone came or went: «Не спать» looks again at once, not in its next 15 seconds.
            let connected = hub.lock().unwrap().has_connections();
            if connected != was_connected {
                was_connected = connected;
                let app = app.clone();
                std::thread::spawn(move || app.state::<crate::keep_awake::KeepAwake>().evaluate(&app));
            }
            let mut hub = hub.lock().unwrap();
            // A phone away from the computer hears of a request, a waiting session, a finished task through a push.
            if hub.has_relay() {
                for push in hub.handler().pushes() {
                    hub.push(&push);
                }
            }
            if !hub.has_connections() {
                continue;
            }
            if let Some(body) = hub.handler().patch() {
                hub.broadcast(MessageType::Patch, body);
            }
        });
    }

    /// For «Не спать» (#897): phones are paired with this computer, and one is connected now. The hub is locked
    /// only after this lock is let go.
    pub fn seen(&self, app: &AppHandle) -> (bool, bool) {
        if !is_on(app) {
            return (false, false);
        }
        let (paired, hub) = {
            let inner = self.inner.lock().unwrap();
            (!inner.phones.is_empty(), inner.hub.clone())
        };
        let connected = paired && hub.is_some_and(|hub| hub.lock().unwrap().has_connections());
        (paired, connected)
    }

    fn hub(&self) -> Option<Arc<Mutex<Hub>>> {
        self.inner.lock().unwrap().hub.clone()
    }

    fn stop_if_idle(&self) {
        let Some(hub) = self.hub() else { return };
        if hub.lock().unwrap().is_needed() {
            return;
        }
        if let Some(server) = self.inner.lock().unwrap().server.take() {
            server.stop();
            eprintln!("Mobile: stopped listening");
        }
    }

    pub fn pair(&self, app: &AppHandle) {
        self.set_step(app, Step::Starting);
        let (this, app) = (self.clone(), app.clone());
        std::thread::spawn(move || {
            let made = this.running(&app).and_then(|hub| {
                let (port, relay) = {
                    let inner = this.inner.lock().unwrap();
                    (inner.port, inner.relay.clone())
                };
                // The hub's id is in every code, so it is registered on the relay first (README «Relay»); a relay
                // that doesn't answer doesn't stop the code.
                if let Some(relay) = &relay {
                    relay.ensure_device();
                }
                hub.lock().unwrap().new_code(&lan_addresses(port)).map_err(|refusal| format!("{} ({refusal})", strings(&app).t("Не получилось начать привязку.")))
            });
            match made {
                Ok(url) => {
                    let expires = chrono::Utc::now().timestamp_millis() + CODE_LIFETIME * 1000;
                    let qr = identity::qr_svg(&url).unwrap_or_default();
                    this.set_step(&app, Step::Showing { url: url.clone(), qr, expires });
                    // A phone off the LAN drops its request in the code's mailbox on the relay.
                    if let Some(relay) = this.inner.lock().unwrap().relay.clone() {
                        relay.watch_rendezvous();
                    }
                    std::thread::sleep(Duration::from_secs(CODE_LIFETIME as u64));
                    let mut inner = this.inner.lock().unwrap();
                    if matches!(&inner.step, Step::Showing { url: shown, .. } if *shown == url) {
                        inner.step = Step::Expired;
                        drop(inner);
                        changed(&app);
                    }
                }
                Err(text) => this.set_step(&app, Step::Failed { text }),
            }
        });
    }

    pub fn decide(&self, app: &AppHandle, accept: bool) {
        if !matches!(self.inner.lock().unwrap().step, Step::Waiting { .. }) {
            return;
        }
        if !accept {
            self.set_step(app, Step::Idle);
        }
        // «Привязать» asks the relay before `pair.accept`: a few seconds at most, off this thread.
        if let Some(hub) = self.hub() {
            std::thread::spawn(move || hub::decide(&hub, accept, hub::RELAY_WAIT));
        }
    }

    /// The dialog closed: the code goes, and the server too if no phone is paired.
    pub fn cancel(&self, app: &AppHandle) {
        self.set_step(app, Step::Idle);
        if let Some(hub) = self.hub() {
            hub.lock().unwrap().cancel_code();
            self.stop_if_idle();
        }
    }

    pub fn unpair(&self, pairing: &str) {
        if let Some(hub) = self.hub() {
            hub.lock().unwrap().unpair(pairing);
            self.stop_if_idle();
        }
    }

    pub fn stop(&self) {
        let mut inner = self.inner.lock().unwrap();
        if let Some(server) = inner.server.take() {
            server.stop();
        }
        if let Some(relay) = &inner.relay {
            relay.stop();
        }
    }
}

/// The hub's events, from whichever thread the hub runs on (the hub is locked there: only `inner` is taken).
fn handle(inner: &Mutex<Inner>, app: &AppHandle, event: HubEvent) {
    {
        let mut inner = inner.lock().unwrap();
        match event {
            HubEvent::Pending(Some(request)) => inner.step = Step::Waiting { name: request.name, digits: request.digits, computer: request.platform.is_computer() },
            HubEvent::Pending(None) => {
                if matches!(inner.step, Step::Waiting { .. }) {
                    inner.step = Step::Idle;
                }
            }
            HubEvent::Conflict => inner.step = Step::Conflict,
            HubEvent::Paired(record) => {
                use claudepult_core::journal::{self, Entry, Kind, Origin};
                journal::record(Kind::PhonePaired, Entry::new().by(Origin::HERE).title(record.phone.name.clone()).detail(record.phone.platform.clone()));
                inner.step = Step::Paired { name: record.phone.name.clone(), computer: is_computer(&record) };
                inner.phones.push(PhoneRow::of(&record));
            }
            HubEvent::Failed(reason) => inner.step = Step::Failed { text: failure_text(&strings(app), reason) },
            HubEvent::Unpaired(pairing) => {
                use claudepult_core::journal::{self, Entry, Kind, Origin};
                let name = inner.phones.iter().find(|p| p.pairing == pairing).map(|p| p.name.clone()).unwrap_or_else(|| pairing.chars().take(8).collect());
                // «Отвязать» here, or the phone that unpaired itself.
                let origin = if UNPAIRING_HERE.with(std::cell::Cell::get) { Origin::HERE } else { Origin::phone(&name) };
                journal::record(Kind::PhoneUnpaired, Entry::new().by(origin).title(name));
                inner.phones.retain(|p| p.pairing != pairing);
                inner.problems.remove(&pairing);
            }
            HubEvent::Lost(ids) => {
                inner.phones.retain(|p| !ids.contains(&p.pairing));
                inner.problems.retain(|pairing, _| !ids.contains(pairing));
            }
        }
    }
    changed(app);
}

#[tauri::command]
pub fn phones_view(app: AppHandle) -> PhonesView {
    let phones = app.state::<Phones>();
    let texts = strings(&app);
    let relay = relay_url(&app).is_some();
    let inner = phones.inner.lock().unwrap();
    let rows = inner.phones.iter().map(|phone| PhoneRow { note: inner.problems.get(&phone.pairing).and_then(|problem| problem_note(&texts, problem)), ..phone.clone() }).collect();
    PhonesView { on: is_on(&app), relay, phones: rows, step: inner.step.clone() }
}

#[tauri::command]
pub fn phones_pair(app: AppHandle) {
    app.state::<Phones>().pair(&app);
}

/// «Скопировать код»: the code pairs a device, so clipboard histories are asked not to keep it. False — not copied here
/// (another system): the page copies it itself.
#[tauri::command]
pub fn phones_copy_code(app: AppHandle) -> bool {
    let phones = app.state::<Phones>();
    let inner = phones.inner.lock().unwrap();
    matches!(&inner.step, Step::Showing { url, .. } if claudepult_core::clipboard::write_secret(url))
}

#[tauri::command]
pub fn phones_decide(app: AppHandle, accept: bool) {
    app.state::<Phones>().decide(&app, accept);
}

#[tauri::command]
pub fn phones_cancel(app: AppHandle) {
    app.state::<Phones>().cancel(&app);
}

#[tauri::command]
pub fn phones_unpair(app: AppHandle, pairing: String) {
    // The hub's event comes back on this thread, inside the call.
    UNPAIRING_HERE.with(|here| here.set(true));
    app.state::<Phones>().unpair(&pairing);
    UNPAIRING_HERE.with(|here| here.set(false));
}

thread_local! {
    /// «Отвязать» pressed here: the unpairing under way on this thread is the person's at this computer.
    static UNPAIRING_HERE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

