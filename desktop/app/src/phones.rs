//! The phones paired with this computer, and pairing a new one (the Mac's `MobilePhones`, protocol README «Pairing»):
//! the hub and its LAN server run only while a code is open or a phone is paired. Shown in «Компьютеры» in a debug
//! build, or with `"mobile_phones": true` in `settings.json`, until the phone app is out (as the Mac hides it).

use std::sync::{Arc, Mutex};
use std::time::Duration;

use claudepult_core::mobile::hub::{Hub, HubEvent, HubInfo};
use claudepult_core::mobile::messages::MessageType;
use claudepult_core::mobile::identity::{self, Failure};
use claudepult_core::mobile::lan::{lan_addresses, LanServer, LAN_PORT};
use claudepult_core::mobile::pairing::CODE_LIFETIME;
use claudepult_core::mobile::store::{PairingRecord, PairingStore};
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager};

use crate::{strings, AppState};

/// No relay yet (the Mac's `noRelayURL`): the code names one that never answers, so the phone uses the LAN only.
const NO_RELAY: &str = "https://relay.invalid";

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Step {
    Idle,
    Starting,
    /// The QR code to show; `expires` in milliseconds since 1970.
    Showing { url: String, qr: String, expires: i64 },
    /// A phone asked: its six digits to compare.
    Waiting { name: String, digits: String },
    Expired,
    Conflict,
    Paired { name: String },
    Failed { text: String },
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PhoneRow {
    pairing: String,
    name: String,
    platform: String,
    /// Milliseconds since 1970.
    paired: i64,
}

impl PhoneRow {
    fn of(record: &PairingRecord) -> PhoneRow {
        PhoneRow { pairing: record.pairing.clone(), name: record.phone.name.clone(), platform: record.phone.platform.clone(), paired: record.paired * 1000 }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PhonesView {
    on: bool,
    phones: Vec<PhoneRow>,
    step: Step,
}

struct Inner {
    hub: Option<Arc<Mutex<Hub>>>,
    server: Option<LanServer>,
    port: u16,
    step: Step,
    phones: Vec<PhoneRow>,
}

/// Never held while the hub is locked: the hub's events take this lock from the server's threads.
#[derive(Clone)]
pub struct Phones {
    inner: Arc<Mutex<Inner>>,
}

impl Default for Phones {
    fn default() -> Self {
        Phones { inner: Arc::new(Mutex::new(Inner { hub: None, server: None, port: 0, step: Step::Idle, phones: Vec::new() })) }
    }
}

pub fn is_on(app: &AppHandle) -> bool {
    cfg!(debug_assertions) || app.state::<AppState>().settings.lock().unwrap().mobile_phones
}

fn name() -> String {
    std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).ok().map(|n| n.trim().to_owned()).filter(|n| !n.is_empty()).unwrap_or_else(|| "PC".into())
}

fn changed(app: &AppHandle) {
    let _ = app.emit("phones-changed", ());
}

impl Phones {
    /// At launch: phones paired earlier get their server back.
    pub fn start(&self, app: &AppHandle) {
        if !is_on(app) || PairingStore::standard().is_empty() {
            return;
        }
        let (this, app) = (self.clone(), app.clone());
        std::thread::spawn(move || {
            if let Err(error) = this.running(&app) {
                eprintln!("Mobile: not started: {error:?}");
            }
        });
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
                let info = HubInfo {
                    name: name(),
                    relay: NO_RELAY.into(),
                    app: env!("CARGO_PKG_VERSION").into(),
                    platform: if cfg!(windows) { "windows".into() } else { "linux".into() },
                };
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
                self.start_patches(&hub);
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
    fn start_patches(&self, hub: &Arc<Mutex<Hub>>) {
        let (inner, hub) = (self.inner.clone(), Arc::downgrade(hub));
        std::thread::spawn(move || loop {
            std::thread::sleep(Duration::from_secs(1));
            let Some(hub) = hub.upgrade() else { return };
            if inner.lock().unwrap().server.is_none() {
                continue;
            }
            let mut hub = hub.lock().unwrap();
            if !hub.has_connections() {
                continue;
            }
            if let Some(body) = hub.handler().patch() {
                hub.broadcast(MessageType::Patch, body);
            }
        });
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
                let port = this.inner.lock().unwrap().port;
                hub.lock().unwrap().new_code(&lan_addresses(port)).map_err(|refusal| format!("{} ({refusal})", strings(&app).t("Не получилось начать привязку.")))
            });
            match made {
                Ok(url) => {
                    let expires = chrono::Utc::now().timestamp_millis() + CODE_LIFETIME * 1000;
                    let qr = identity::qr_svg(&url).unwrap_or_default();
                    this.set_step(&app, Step::Showing { url: url.clone(), qr, expires });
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
        if let Some(hub) = self.hub() {
            hub.lock().unwrap().decide(accept);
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
        if let Some(server) = self.inner.lock().unwrap().server.take() {
            server.stop();
        }
    }
}

/// The hub's events, from whichever thread the hub runs on (the hub is locked there: only `inner` is taken).
fn handle(inner: &Mutex<Inner>, app: &AppHandle, event: HubEvent) {
    {
        let mut inner = inner.lock().unwrap();
        match event {
            HubEvent::Pending(Some(request)) => inner.step = Step::Waiting { name: request.name, digits: request.digits },
            HubEvent::Pending(None) => {
                if matches!(inner.step, Step::Waiting { .. }) {
                    inner.step = Step::Idle;
                }
            }
            HubEvent::Conflict => inner.step = Step::Conflict,
            HubEvent::Paired(record) => {
                inner.step = Step::Paired { name: record.phone.name.clone() };
                inner.phones.push(PhoneRow::of(&record));
            }
            HubEvent::Unpaired(pairing) => inner.phones.retain(|p| p.pairing != pairing),
            HubEvent::Lost(ids) => inner.phones.retain(|p| !ids.contains(&p.pairing)),
        }
    }
    changed(app);
}

#[tauri::command]
pub fn phones_view(app: AppHandle) -> PhonesView {
    let phones = app.state::<Phones>();
    let inner = phones.inner.lock().unwrap();
    PhonesView { on: is_on(&app), phones: inner.phones.clone(), step: inner.step.clone() }
}

#[tauri::command]
pub fn phones_pair(app: AppHandle) {
    app.state::<Phones>().pair(&app);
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
    app.state::<Phones>().unpair(&pairing);
}

