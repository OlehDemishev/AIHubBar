//! The relay (protocol README «Relay», «Push»; the Mac's `MobileRelay.swift`): from any network the hub and its phones
//! talk through it. It moves sealed frames and never opens them. This is the hub's side: its device registration, each
//! pairing registered after the press, one WebSocket per pairing, the rendezvous mailbox while a code is open, pushes,
//! unpairing there. Threads instead of the Mac's actor: nothing here is called with the hub locked except what is
//! marked as not waiting.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::{CloseFrame, WebSocketConfig};
use tungstenite::{Message, WebSocket};

use super::encoding::{hex, is_lower_hex, parse_json, Out};
use super::hub::{next_connection_id, Connection, Hub};
use super::pairing::is_relay_url;
use super::push::{PushKind, SealedPush};
use super::sodium;
use super::store::PairingRecord;

/// AI Hub Bar's own relay (AIHubBar-mobile `relay/`, deployed 2026-12-01), used unless `settings.json` names another
/// (`mobile_relay_url`; an empty value means the LAN only).
pub const BUILT_IN: &str = "https://aihubbar-relay.oleh-demishev.workers.dev";

/// What a code and `pair.accept` carry when there is no relay (both need one): `.invalid` never resolves.
pub const NO_RELAY_URL: &str = "https://relay.invalid";

/// What a stored value means: none → the built-in relay, empty → no relay, else that one if usable.
pub fn resolved(stored: Option<&str>) -> Option<String> {
    usable(stored.unwrap_or(BUILT_IN))
}

/// The base URL without trailing slashes, or None when it may not be used: `https://` only; a debug build may also
/// use a relay run on this computer (`http://localhost:8787`). Never plain http to anything else.
pub fn usable(text: &str) -> Option<String> {
    let url = text.trim().trim_end_matches('/');
    (!url.is_empty() && url.len() <= 200 && is_relay_url(url)).then(|| url.to_owned())
}

/// This hub as a device on one relay. The token is kept like every secret of the app (`TokenStore`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RelayAuth {
    pub url: String,
    pub device: String,
    pub token: String,
}

impl RelayAuth {
    pub fn header(&self) -> String {
        format!("Bearer {}.{}", self.device, self.token)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelayRegistration {
    Registered,
    /// The relay could not be reached (or answered something else): tried again in the background.
    Unreachable,
    /// 409 / 403: another hub has this pairing on the relay. Retrying can't help: the person pairs again.
    Taken,
    /// 429: more than 64 pairings for this hub.
    Full,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PushOutcome {
    Sent,
    None,
    Unconfirmed,
    Rate,
    Off,
    Failed,
    Unreachable,
}

/// The relay's notice on a pairing's socket (not a frame): `{"relay": "presence", "side", "online"}`. Unsigned — a
/// hint for «на связи» and for the choice to push, nothing more.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayNotice {
    pub side: String,
    pub online: bool,
}

/// None for anything that isn't a notice; `Some(None)` for a notice this hub doesn't know. Any text starting with
/// `{"relay"` is skipped before frames are parsed.
pub fn relay_notice(text: &[u8]) -> Option<Option<RelayNotice>> {
    if !text.starts_with(b"{\"relay\"") {
        return None;
    }
    let known = parse_json(text).ok().and_then(|value| {
        let object = value.as_object()?;
        let side = object.get("side")?.as_str()?;
        let online = object.get("online")?.as_bool()?;
        (object.get("relay")?.as_str()? == "presence" && matches!(side, "hub" | "phone")).then(|| RelayNotice { side: side.to_owned(), online })
    });
    Some(known)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeviceResult {
    Token(String),
    Taken,
    Unreachable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceCheck {
    Known,
    Unknown,
    Unreachable,
}

pub enum SocketRead {
    Text(String),
    /// Nothing came in the short while a read waits.
    Nothing,
    /// With the other side's close code, when it gave one.
    Closed(Option<u16>),
}

/// Why a pairing's socket didn't open: the HTTP status its upgrade was answered with (0 — no answer) and `Retry-After`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct SocketRefusal {
    pub status: u16,
    pub retry_after: Option<Duration>,
}

impl SocketRefusal {
    /// The relay itself is down or over its limits, not this socket wrong: Cloudflare's free plan answers 500 to
    /// everything once the day's requests are spent.
    pub(super) fn is_down(self) -> bool {
        self.status == 429 || (500..600).contains(&self.status)
    }
}

/// The relay's close code for a pairing beyond the free tier without Pro (README «Relay»).
pub const PRO_REQUIRED: u16 = 4402;

/// The pause after the relay answered a socket's upgrade with 5xx or 429: `first`, doubling up to `cap` while it stays
/// down, back to `first` once any socket opens. A socket waiting looks again every `recheck`.
#[derive(Debug, Clone, Copy)]
pub struct DownPause {
    pub first: Duration,
    pub cap: Duration,
    pub recheck: Duration,
}

/// Whether the relay is down and until when, for every pairing's socket at once (the Mac's `RelayOutage`): one refused
/// try pauses them all.
#[derive(Default)]
pub(super) struct Outage(Mutex<Option<(Instant, Duration)>>);

impl Outage {
    pub(super) fn paused_until(&self, now: Instant) -> Option<Instant> {
        self.0.lock().unwrap().map(|(until, _)| until).filter(|until| *until > now)
    }

    /// A pause still running is kept; otherwise the next is twice the last, at most `cap` and no shorter than
    /// `Retry-After` (capped too). One that ended more than `cap` ago is forgotten.
    pub(super) fn down(&self, refusal: SocketRefusal, pause: DownPause, now: Instant) {
        let mut entry = self.0.lock().unwrap();
        if entry.is_some_and(|(until, _)| until > now) {
            return;
        }
        let last = entry.filter(|(until, _)| now.duration_since(*until) <= pause.cap);
        let next = last.map_or(pause.first, |(_, last)| (last * 2).min(pause.cap));
        let wait = next.max(refusal.retry_after.filter(|_| matches!(refusal.status, 429 | 503)).unwrap_or_default()).min(pause.cap);
        *entry = Some((now + wait, next));
        eprintln!("Mobile: the relay answers {}, next try in {} s", refusal.status, wait.as_secs());
    }

    pub(super) fn up(&self) {
        if self.0.lock().unwrap().take().is_some() {
            eprintln!("Mobile: the relay answers again");
        }
    }
}

/// A pairing's socket on the relay, owned by its thread.
pub trait RelaySocket: Send {
    fn read(&mut self) -> SocketRead;
    /// False once the socket is broken.
    fn send(&mut self, text: &str) -> bool;
    fn close(&mut self);
    /// Asks the other side whether it is there once nothing came for `every`; false when nothing came for `wait` after
    /// that. A socket whose other side is gone stays open for ever otherwise.
    fn alive(&mut self, _every: Duration, _wait: Duration) -> bool {
        true
    }
}

/// The relay's calls (`relay/src/index.ts`); a status of 0 means the relay could not be reached. `HttpApi` is the
/// real one; the tests give their own.
pub trait RelayApi: Send + Sync {
    /// `POST /v1/devices {device, platform}` → 201 `{token}`; 409 when the id is taken.
    fn register_device(&self, url: &str, device: &str) -> DeviceResult;
    /// `GET /v1/devices/me`: 204 known, 401 not (the token was lost or the relay let the device go).
    fn check_device(&self, auth: &RelayAuth) -> DeviceCheck;
    /// `GET /v1/rendezvous/<rv>` → `{sealed: […]}`.
    fn read_rendezvous(&self, auth: &RelayAuth, rendezvous: &str) -> (u16, Vec<String>);
    /// `POST /v1/rendezvous/<rv> {sealed}`: a controller's request into the mailbox of another hub's code.
    fn post_rendezvous(&self, _auth: &RelayAuth, _rendezvous: &str, _sealed: &str) -> u16 {
        0
    }
    /// `POST /v1/pairings {relay, pairing, phone}`: 201 new, 200 again, 409 another hub's, 429 over 64.
    fn register_pairing(&self, auth: &RelayAuth, target: &RelayTarget) -> (u16, RelayRegistration);
    /// `DELETE /v1/pairings/<relay id>`: 204 removed, 404 gone already, 401 a token the relay doesn't know.
    fn remove_pairing(&self, auth: &RelayAuth, relay: &str) -> u16;
    /// `POST /v1/pairings/<relay id>/push {kind, collapse, sealed}`.
    fn send_push(&self, auth: &RelayAuth, relay: &str, kind: PushKind, collapse: &str, sealed: &SealedPush) -> (u16, PushOutcome);
    /// The pairing's WebSocket: `ws(s)://…/v1/pairings/<relay id>` with the subprotocols `aihb.v1` and
    /// `aihb.auth.<device>.<token>`.
    fn socket(&self, auth: &RelayAuth, relay: &str) -> Result<Box<dyn RelaySocket>, SocketRefusal>;
}

/// One pairing as the relay knows it: its relay id, the pairing id its frames carry, the phone's device id.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayTarget {
    pub relay: String,
    pub pairing: String,
    pub phone: String,
}

impl RelayTarget {
    /// None for a pairing made before the relay id was kept: it stays on the LAN until paired again.
    pub fn of(record: &PairingRecord) -> Option<RelayTarget> {
        let relay = record.relay.as_deref().filter(|relay| is_lower_hex(relay, 32))?;
        is_lower_hex(&record.phone.device, 16).then(|| RelayTarget { relay: relay.to_owned(), pairing: record.pairing.clone(), phone: record.phone.device.clone() })
    }
}

/// What the hub needs of the relay. `Relay` is the real one; the tests may give their own.
pub trait RelayRoute: Send + Sync {
    /// Asks the relay and waits for its answer: never called with the hub locked.
    fn register(&self, target: &RelayTarget) -> RelayRegistration;
    /// Keeps the pairing's socket open from now on (reconnecting). Doesn't wait.
    fn open(&self, target: &RelayTarget);
    /// `open`, then the socket once it is open; None if it did not open within a few seconds. Never called with the
    /// hub locked.
    fn connect(&self, target: &RelayTarget) -> Option<Arc<dyn Connection>>;
    /// The pairing is gone: its socket closed for good and the pairing removed on the relay. Doesn't wait.
    fn disconnect(&self, relay: &str);
    fn is_phone_online(&self, relay: &str) -> bool;
    /// Doesn't wait.
    fn push(&self, relay: &str, kind: PushKind, collapse: String, sealed: SealedPush);
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayProblem {
    /// Another hub has this pairing on the relay: the phone reaches this computer on the LAN only until paired again.
    Taken(String),
    /// 429: this computer has 64 pairings on the relay; this one is not there until others are unpaired.
    Full(String),
    /// The relay took the pairing after all (others were unpaired): the note goes.
    Cleared(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Removal {
    pub url: String,
    pub relay: String,
}

/// Pairings to remove on the relay that it hasn't confirmed yet (204 / 404), kept across restarts: a pairing the
/// relay kept would keep its phone's socket «active», so the phone would never hear 4000 and the relay's 30-day
/// cleanup would never come (README «Relay»).
#[derive(Debug, Clone)]
pub struct RelayRemovals {
    /// None: kept in memory only (tests).
    pub file: Option<PathBuf>,
}

impl RelayRemovals {
    pub fn standard() -> RelayRemovals {
        RelayRemovals { file: Some(super::folder().join("relay-removals.json")) }
    }

    pub fn load(&self) -> Vec<Removal> {
        self.file.as_ref().and_then(|file| std::fs::read(file).ok()).and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default()
    }

    pub fn save(&self, entries: &[Removal]) {
        let Some(file) = &self.file else { return };
        if entries.is_empty() {
            let _ = std::fs::remove_file(file);
            return;
        }
        if let Some(folder) = file.parent() {
            let _ = std::fs::create_dir_all(folder);
        }
        let _ = std::fs::write(file, serde_json::to_vec(entries).unwrap_or_default());
    }

    pub fn has_pending(&self) -> bool {
        !self.load().is_empty()
    }
}

/// Where the hub's relay token is kept: Windows' Credential Manager, like every secret of the app; where there is no
/// key store yet (Linux) a 0600 file beside the pairings, as the hub's key.
#[derive(Debug, Clone)]
pub enum TokenStore {
    Credentials(String),
    File(PathBuf),
    /// For tests.
    Memory(Arc<Mutex<HashMap<bool, String>>>),
}

impl TokenStore {
    pub fn standard() -> TokenStore {
        if crate::keys::available() {
            TokenStore::Credentials(if cfg!(debug_assertions) { "ClaudePult mobile relay (debug)".into() } else { "ClaudePult mobile relay".into() })
        } else {
            TokenStore::File(super::folder().join("relay-token"))
        }
    }

    pub fn memory() -> TokenStore {
        TokenStore::Memory(Arc::default())
    }

    /// `earlier`: the tokens of relays used before this one, kept only while they have removals to hear. An error: the
    /// store can't be read now, which is not «no token».
    fn read(&self, earlier: bool) -> std::io::Result<Option<String>> {
        match self {
            TokenStore::Credentials(name) => crate::keys::look_up_credential(&if earlier { format!("{name} earlier") } else { name.clone() }),
            TokenStore::File(path) => match std::fs::read_to_string(if earlier { path.with_extension("earlier") } else { path.clone() }) {
                Ok(text) => Ok(Some(text).filter(|text| !text.is_empty())),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
                Err(error) => Err(error),
            },
            TokenStore::Memory(values) => Ok(values.lock().unwrap().get(&earlier).cloned()),
        }
    }

    fn write(&self, earlier: bool, text: Option<&str>) {
        match self {
            TokenStore::Credentials(name) => {
                let name = if earlier { format!("{name} earlier") } else { name.clone() };
                let done = match text {
                    Some(text) => crate::keys::save_credential(&name, text),
                    None => crate::keys::delete_credential(&name),
                };
                if let Err(error) = done {
                    eprintln!("Mobile: the relay token could not be written: {error}");
                }
            }
            TokenStore::File(path) => {
                let path = if earlier { path.with_extension("earlier") } else { path.clone() };
                match text {
                    Some(text) => {
                        if let Err(error) = write_private(&path, text.as_bytes()) {
                            eprintln!("Mobile: the relay token could not be written: {error}");
                        }
                    }
                    None => {
                        let _ = std::fs::remove_file(path);
                    }
                }
            }
            TokenStore::Memory(values) => {
                let mut values = values.lock().unwrap();
                match text {
                    Some(text) => values.insert(earlier, text.to_owned()),
                    None => values.remove(&earlier),
                };
            }
        }
    }

    pub fn load(&self) -> std::io::Result<Option<RelayAuth>> {
        Ok(self.read(false)?.and_then(|text| serde_json::from_str(&text).ok()))
    }

    pub fn save(&self, auth: &RelayAuth) {
        self.write(false, serde_json::to_string(auth).ok().as_deref());
    }

    pub fn remove(&self) {
        self.write(false, None);
    }

    pub fn load_earlier(&self) -> Vec<RelayAuth> {
        self.read(true).ok().flatten().and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
    }

    pub fn save_earlier(&self, list: &[RelayAuth]) {
        if list.is_empty() {
            if matches!(self.read(true), Ok(Some(_))) {
                self.write(true, None);
            }
            return;
        }
        // A credential holds 2560 bytes: the newest few, each a relay this computer left with removals pending.
        let kept = &list[list.len().saturating_sub(4)..];
        self.write(true, serde_json::to_string(kept).ok().as_deref());
    }
}

fn write_private(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path)?;
    // The mode above is for a new file only: one left wider by an earlier version is narrowed too.
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    }
    file.write_all(bytes)
}

// The relay client

enum Outgoing {
    Text(String),
    Close,
}

/// A pairing's socket on the relay as the hub sees it (a LAN socket's twin): what it sends goes to the line's thread.
struct RelayLine {
    id: u64,
    out: Mutex<Sender<Outgoing>>,
}

impl Connection for RelayLine {
    fn id(&self) -> u64 {
        self.id
    }

    fn send(&self, text: String) {
        let _ = self.out.lock().unwrap().send(Outgoing::Text(text));
    }

    /// The hub's close codes are hints (README «Same network»): the socket closes and is opened again later.
    fn close(&self, _code: u16, _reason: &str) {
        let _ = self.out.lock().unwrap().send(Outgoing::Close);
    }

    fn is_relay(&self) -> bool {
        true
    }
}

struct Line {
    target: RelayTarget,
    /// Tells this line's thread from one started later for the same pairing.
    generation: u64,
    connection: Option<Arc<RelayLine>>,
    opened: bool,
    phone_online: bool,
    last_repair: Option<Instant>,
}

struct State {
    device: String,
    auth: Option<RelayAuth>,
    lines: HashMap<String, Line>,
    generations: u64,
    /// Pairings the relay refused with 429, by relay id: registered again once it confirms removing another one.
    full: BTreeMap<String, RelayTarget>,
    removals: Vec<Removal>,
    polling: bool,
    retrying: bool,
}

type Problems = Box<dyn Fn(RelayProblem) + Send + Sync>;
type NewDevice = Box<dyn Fn(&str) + Send + Sync>;

pub struct RelayOptions {
    pub url: String,
    pub device: String,
    pub api: Arc<dyn RelayApi>,
    pub tokens: TokenStore,
    pub removals: RelayRemovals,
    /// The first pause before removals are tried again; doubled up to an hour.
    pub removal_pause: Duration,
    /// A moment for a sealed `unpair` just sent on the relay socket to leave before the relay drops the pairing.
    pub unpair_pause: Duration,
    /// The first pause before a socket is opened again; doubled up to 30 times it.
    pub reconnect_pause: Duration,
    /// How often, at most, a socket that didn't open has the device checked and the pairing registered again.
    pub repair_pause: Duration,
    /// How long a pairing the relay closed with 4402 (Pro) is left alone: every try costs the relay, and the device and
    /// the pairing are fine.
    pub pro_pause: Duration,
    pub down_pause: DownPause,
    pub problems: Problems,
    /// A new device id after 409: kept by the app (the hub's `h` in every code).
    pub new_device: NewDevice,
}

impl RelayOptions {
    /// The real relay at `url` for this hub's `device` id.
    pub fn standard(url: &str, device: &str, problems: Problems, new_device: NewDevice) -> RelayOptions {
        RelayOptions {
            url: url.to_owned(),
            device: device.to_owned(),
            api: Arc::new(HttpApi::default()),
            tokens: TokenStore::standard(),
            removals: RelayRemovals::standard(),
            removal_pause: Duration::from_secs(30),
            unpair_pause: Duration::from_secs(2),
            reconnect_pause: Duration::from_secs(1),
            repair_pause: Duration::from_secs(60),
            pro_pause: Duration::from_secs(10 * 60),
            down_pause: DownPause { first: Duration::from_secs(2 * 60), cap: Duration::from_secs(15 * 60), recheck: Duration::from_secs(30) },
            problems,
            new_device,
        }
    }
}

struct Shared {
    url: String,
    api: Arc<dyn RelayApi>,
    tokens: TokenStore,
    removal_store: RelayRemovals,
    removal_pause: Duration,
    unpair_pause: Duration,
    reconnect_pause: Duration,
    repair_pause: Duration,
    pro_pause: Duration,
    down_pause: DownPause,
    outage: Outage,
    problems: Problems,
    new_device: NewDevice,
    hub: Mutex<Weak<Mutex<Hub>>>,
    state: Mutex<State>,
    /// One registration of the device at a time.
    registering: Mutex<()>,
    stopped: AtomicBool,
}

/// The hub's side of the relay: the device (registered before the first code, again on 401, a new id on 409), each
/// pairing's socket (reconnecting with a growing pause; a socket that didn't open has the device checked and the
/// pairing registered again, at most once a minute), the rendezvous mailbox while a code is open, pushes.
#[derive(Clone)]
pub struct Relay {
    shared: Arc<Shared>,
}

impl Relay {
    pub fn new(options: RelayOptions) -> Relay {
        let removals = options.removals.load();
        Relay {
            shared: Arc::new(Shared {
                url: options.url,
                api: options.api,
                tokens: options.tokens,
                removal_store: options.removals,
                removal_pause: options.removal_pause,
                unpair_pause: options.unpair_pause,
                reconnect_pause: options.reconnect_pause,
                repair_pause: options.repair_pause,
                pro_pause: options.pro_pause,
                down_pause: options.down_pause,
                outage: Outage::default(),
                problems: options.problems,
                new_device: options.new_device,
                hub: Mutex::new(Weak::new()),
                state: Mutex::new(State { device: options.device, auth: None, lines: HashMap::new(), generations: 0, full: BTreeMap::new(), removals, polling: false, retrying: false }),
                registering: Mutex::new(()),
                stopped: AtomicBool::new(false),
            }),
        }
    }

    pub fn url(&self) -> &str {
        &self.shared.url
    }

    pub fn attach(&self, hub: &Arc<Mutex<Hub>>) {
        *self.shared.hub.lock().unwrap() = Arc::downgrade(hub);
    }

    fn hub(&self) -> Option<Arc<Mutex<Hub>>> {
        self.shared.hub.lock().unwrap().upgrade()
    }

    fn stopped(&self) -> bool {
        self.shared.stopped.load(Ordering::Relaxed)
    }

    /// Waits in short steps; false once the relay client stopped or `alive` says no.
    fn wait(&self, pause: Duration, alive: impl Fn() -> bool) -> bool {
        let until = Instant::now() + pause;
        loop {
            if self.stopped() || !alive() {
                return false;
            }
            let left = until.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return true;
            }
            std::thread::sleep(left.min(Duration::from_millis(50)));
        }
    }

    // The device

    /// Registered on this relay (README «Relay»: before the first code; again after 401; a new id on 409). None when
    /// the relay could not be reached: the code still shows, the LAN still works.
    pub fn ensure_device(&self) -> Option<RelayAuth> {
        let _one = self.shared.registering.lock().unwrap();
        let device = {
            let state = self.shared.state.lock().unwrap();
            if let Some(auth) = state.auth.as_ref().filter(|auth| auth.url == self.shared.url && auth.device == state.device) {
                return Some(auth.clone());
            }
            state.device.clone()
        };
        // Only «not found» registers anew: a store that can't be read now would lose every pairing made with its token.
        let saved = match self.shared.tokens.load() {
            Ok(saved) => saved,
            Err(error) => {
                eprintln!("Mobile: the relay token can't be read now: {error}");
                return None;
            }
        };
        if let Some(saved) = saved {
            if saved.url == self.shared.url && saved.device == device {
                self.shared.state.lock().unwrap().auth = Some(saved.clone());
                return Some(saved);
            }
            // About to be replaced by this relay's token: kept aside while the earlier relay has removals to hear.
            self.keep_earlier(&saved);
        }
        let mut device = device;
        for _ in 0..3 {
            match self.shared.api.register_device(&self.shared.url, &device) {
                DeviceResult::Token(token) => {
                    let made = RelayAuth { url: self.shared.url.clone(), device: device.clone(), token };
                    self.shared.state.lock().unwrap().auth = Some(made.clone());
                    self.shared.tokens.save(&made);
                    eprintln!("Mobile: registered on the relay as {device}");
                    return Some(made);
                }
                DeviceResult::Taken => {
                    // Ids are first come, first served: this computer takes a new one for the relay (and every new code).
                    device = hex(&sodium::random(8));
                    self.shared.state.lock().unwrap().device = device.clone();
                    eprintln!("Mobile: the relay had this computer's id already; taking a new one");
                    (self.shared.new_device)(&device);
                }
                DeviceResult::Unreachable => return None,
            }
        }
        eprintln!("Mobile: the relay refused three ids for this computer");
        None
    }

    /// The token stopped working (401): registered again with the same id (a new one on 409).
    fn forget_token(&self) {
        self.shared.state.lock().unwrap().auth = None;
        self.shared.tokens.remove();
    }

    // Pairings

    fn register_once(&self, target: &RelayTarget) -> RelayRegistration {
        let Some(auth) = self.ensure_device() else { return RelayRegistration::Unreachable };
        let (status, result) = self.shared.api.register_pairing(&auth, target);
        if status == 401 {
            self.forget_token();
            let Some(again) = self.ensure_device() else { return RelayRegistration::Unreachable };
            return self.shared.api.register_pairing(&again, target).1;
        }
        result
    }

    /// A removal the relay confirmed may have made room: the pairings it had refused as one too many are registered
    /// again and get their socket, without waiting for the app to start again. Stops at the first one still refused.
    fn revive_full(&self) {
        let waiting: Vec<RelayTarget> = self.shared.state.lock().unwrap().full.values().cloned().collect();
        for target in waiting {
            if !self.shared.state.lock().unwrap().full.contains_key(&target.relay) {
                continue;
            }
            if self.register(&target) != RelayRegistration::Registered {
                return;
            }
            eprintln!("Mobile: pairing {} is on the relay now", &target.pairing[..target.pairing.len().min(8)]);
            (self.shared.problems)(RelayProblem::Cleared(target.pairing.clone()));
            self.open(&target);
        }
    }

    fn line_alive(&self, relay: &str, generation: u64) -> bool {
        !self.stopped() && self.shared.state.lock().unwrap().lines.get(relay).is_some_and(|line| line.generation == generation)
    }

    /// Whether the pairing's socket is open now.
    pub fn is_open(&self, relay: &str) -> bool {
        self.shared.state.lock().unwrap().lines.get(relay).is_some_and(|line| line.opened)
    }

    /// The relay ids still to remove on this relay.
    pub fn pending_removals(&self) -> Vec<String> {
        self.shared.state.lock().unwrap().removals.iter().filter(|entry| entry.url == self.shared.url).map(|entry| entry.relay.clone()).collect()
    }

    fn finish_disconnect(&self, relay: &str) {
        {
            let mut state = self.shared.state.lock().unwrap();
            state.lines.remove(relay);
            state.full.remove(relay);
            let entry = Removal { url: self.shared.url.clone(), relay: relay.to_owned() };
            if !state.removals.contains(&entry) {
                state.removals.push(entry);
                self.shared.removal_store.save(&state.removals);
            }
        }
        self.retry_removals();
    }

    /// Tries every removal not yet confirmed (after a restart too); those left are tried again later, the pause
    /// doubling to an hour, until the relay says 204 or 404.
    pub fn retry_removals(&self) {
        self.try_removals();
        let mut state = self.shared.state.lock().unwrap();
        if state.removals.is_empty() || state.retrying || self.stopped() {
            return;
        }
        state.retrying = true;
        drop(state);
        let this = self.clone();
        std::thread::spawn(move || {
            let mut pause = this.shared.removal_pause;
            loop {
                if !this.wait(pause, || true) {
                    break;
                }
                pause = (pause * 2).min(Duration::from_secs(3600));
                this.try_removals();
                if this.shared.state.lock().unwrap().removals.is_empty() {
                    break;
                }
            }
            this.shared.state.lock().unwrap().retrying = false;
        });
    }

    fn try_removals(&self) {
        self.try_earlier_removals();
        let mine: Vec<Removal> = self.shared.state.lock().unwrap().removals.iter().filter(|entry| entry.url == self.shared.url).cloned().collect();
        if mine.is_empty() {
            return;
        }
        let Some(auth) = self.ensure_device() else { return };
        let mut confirmed = false;
        for entry in mine {
            let status = self.shared.api.remove_pairing(&auth, &entry.relay);
            if status == 204 || status == 404 {
                let mut state = self.shared.state.lock().unwrap();
                state.removals.retain(|kept| *kept != entry);
                self.shared.removal_store.save(&state.removals);
                confirmed = true;
            } else if status == 401 {
                // Registered again on the next try.
                self.forget_token();
                break;
            }
        }
        if confirmed {
            self.revive_full();
        }
    }

    /// The token of a relay this computer used before, kept while that relay still has removals to hear.
    fn keep_earlier(&self, saved: &RelayAuth) {
        if saved.url == self.shared.url || !self.shared.state.lock().unwrap().removals.iter().any(|entry| entry.url == saved.url) {
            return;
        }
        let mut earlier = self.shared.tokens.load_earlier();
        if !earlier.iter().any(|auth| auth.url == saved.url) {
            earlier.push(saved.clone());
            self.shared.tokens.save_earlier(&earlier);
        }
    }

    /// Removals left for a relay used before this one (the relay setting changed while they were pending): tried with
    /// that relay's token. Without the token, or once the relay no longer knows it (401), nothing here can remove
    /// them — they are let go, and that relay drops the pairings itself after 30 days unused.
    fn try_earlier_removals(&self) {
        let (others, has_auth): (Vec<Removal>, bool) = {
            let state = self.shared.state.lock().unwrap();
            (state.removals.iter().filter(|entry| entry.url != self.shared.url).cloned().collect(), state.auth.is_some())
        };
        if others.is_empty() {
            return;
        }
        if !has_auth {
            if let Ok(Some(saved)) = self.shared.tokens.load() {
                self.keep_earlier(&saved);
            }
        }
        let mut earlier = self.shared.tokens.load_earlier();
        let mut done: Vec<Removal> = Vec::new();
        let addresses: Vec<String> = others.iter().map(|entry| entry.url.clone()).collect::<std::collections::BTreeSet<_>>().into_iter().collect();
        for address in addresses {
            let of_address: Vec<&Removal> = others.iter().filter(|entry| entry.url == address).collect();
            let mut all_gone = true;
            match earlier.iter().find(|auth| auth.url == address) {
                Some(old) => {
                    for entry in &of_address {
                        let status = self.shared.api.remove_pairing(old, &entry.relay);
                        if status == 204 || status == 404 {
                            done.push((*entry).clone());
                        } else if status == 401 {
                            done.extend(of_address.iter().map(|entry| (*entry).clone()));
                            break;
                        } else {
                            all_gone = false;
                        }
                    }
                }
                None => {
                    eprintln!("Mobile: {} removal(s) for an earlier relay let go: its token is gone", of_address.len());
                    done.extend(of_address.iter().map(|entry| (*entry).clone()));
                }
            }
            if all_gone {
                earlier.retain(|auth| auth.url != address);
            }
        }
        let mut state = self.shared.state.lock().unwrap();
        state.removals.retain(|entry| !done.contains(entry));
        self.shared.removal_store.save(&state.removals);
        drop(state);
        self.shared.tokens.save_earlier(&earlier);
    }

    /// Every socket closed (the relay setting changed, the app stops); nothing removed on the relay.
    pub fn stop(&self) {
        self.shared.stopped.store(true, Ordering::Relaxed);
        let mut state = self.shared.state.lock().unwrap();
        state.lines.clear();
        state.full.clear();
    }

    /// One pairing's socket for as long as the pairing is kept: the pause doubling between tries, at most 30 times
    /// the first one. After the relay's 4402 the long Pro pause, and while the relay is down the outage's, both with no
    /// repair: the device and the pairing are fine.
    fn keep_open(&self, relay: &str, generation: u64) {
        let alive = || self.line_alive(relay, generation);
        let mut pause = self.shared.reconnect_pause;
        while alive() {
            if let Some(until) = self.shared.outage.paused_until(Instant::now()) {
                let left = until.saturating_duration_since(Instant::now());
                if !self.wait(left.min(self.shared.down_pause.recheck), alive) {
                    return;
                }
                continue;
            }
            let mut opened = false;
            let mut code = None;
            let mut lasted = Duration::ZERO;
            let socket = match self.ensure_device().map(|auth| self.shared.api.socket(&auth, relay)) {
                Some(Ok(socket)) => Some(socket),
                Some(Err(refusal)) if refusal.is_down() => {
                    self.shared.outage.down(refusal, self.shared.down_pause, Instant::now());
                    pause = self.shared.reconnect_pause;
                    continue;
                }
                _ => None,
            };
            if let Some(socket) = socket {
                let (sender, receiver) = channel();
                let line = Arc::new(RelayLine { id: next_connection_id(), out: Mutex::new(sender) });
                if let Some(kept) = self.shared.state.lock().unwrap().lines.get_mut(relay).filter(|kept| kept.generation == generation) {
                    kept.connection = Some(line.clone());
                }
                let start = Instant::now();
                (opened, code) = self.receive(relay, generation, socket, &line, &receiver);
                lasted = start.elapsed();
                if let Some(kept) = self.shared.state.lock().unwrap().lines.get_mut(relay).filter(|kept| kept.generation == generation) {
                    kept.opened = false;
                    kept.phone_online = false;
                    kept.connection = None;
                }
                if let Some(hub) = self.hub() {
                    hub.lock().unwrap().closed(&*line);
                }
            }
            if code == Some(PRO_REQUIRED) {
                eprintln!("Mobile: the relay refused a pairing's socket (Pro), next try in {} s", self.shared.pro_pause.as_secs());
                if !self.wait(self.shared.pro_pause, alive) {
                    return;
                }
                pause = self.shared.reconnect_pause;
                continue;
            }
            // A socket closed soon after it opened (4005: another copy of this hub opened the same pairing) keeps the
            // pause growing, so two copies don't replace each other in a tight loop.
            if opened && lasted >= Duration::from_secs(10) {
                pause = self.shared.reconnect_pause;
            } else if !opened {
                self.repair(relay, generation);
            }
            if !self.wait(pause, alive) {
                return;
            }
            pause = (pause * 2).min(self.shared.reconnect_pause * 30);
        }
    }

    /// Reads one socket until it closes; whether it opened (the relay's presence notice always comes first) and the
    /// relay's close code.
    fn receive(&self, relay: &str, generation: u64, mut socket: Box<dyn RelaySocket>, line: &Arc<RelayLine>, outgoing: &Receiver<Outgoing>) -> (bool, Option<u16>) {
        let connection: Arc<dyn Connection> = line.clone();
        let mut opened = false;
        loop {
            if !self.line_alive(relay, generation) {
                socket.close();
                return (opened, None);
            }
            match socket.read() {
                SocketRead::Text(text) => {
                    if !opened {
                        opened = true;
                        self.shared.outage.up();
                        if let Some(kept) = self.shared.state.lock().unwrap().lines.get_mut(relay).filter(|kept| kept.generation == generation) {
                            kept.opened = true;
                        }
                    }
                    match relay_notice(text.as_bytes()) {
                        Some(notice) => {
                            if let Some(notice) = notice.filter(|notice| notice.side == "phone") {
                                if let Some(kept) = self.shared.state.lock().unwrap().lines.get_mut(relay).filter(|kept| kept.generation == generation) {
                                    kept.phone_online = notice.online;
                                }
                                // The phone left the relay: what the hub sends goes elsewhere (or into a push), not
                                // into its queue there.
                                if !notice.online {
                                    if let Some(hub) = self.hub() {
                                        hub.lock().unwrap().closed(&*connection);
                                    }
                                }
                            }
                        }
                        None => {
                            if let Some(hub) = self.hub() {
                                hub.lock().unwrap().received(text.as_bytes(), &connection);
                            }
                        }
                    }
                }
                SocketRead::Nothing => {}
                SocketRead::Closed(code) => return (opened, code),
            }
            while let Ok(message) = outgoing.try_recv() {
                match message {
                    Outgoing::Text(text) => {
                        if !socket.send(&text) {
                            return (opened, None);
                        }
                    }
                    Outgoing::Close => {
                        socket.close();
                        return (opened, None);
                    }
                }
            }
        }
    }

    /// A socket that didn't open (README «Relay»): at most once a minute the device's token is checked (401 → register
    /// again) and the pairing registered again (404: the relay let it go after 30 days unused, or the relay was down
    /// when it was made). 409 stops the socket: someone else has the pairing there.
    fn repair(&self, relay: &str, generation: u64) {
        let target = {
            let mut state = self.shared.state.lock().unwrap();
            let Some(line) = state.lines.get_mut(relay).filter(|line| line.generation == generation) else { return };
            if line.last_repair.is_some_and(|at| at.elapsed() < self.shared.repair_pause) {
                return;
            }
            line.last_repair = Some(Instant::now());
            line.target.clone()
        };
        let Some(auth) = self.ensure_device() else { return };
        if self.shared.api.check_device(&auth) == DeviceCheck::Unknown {
            self.forget_token();
            if self.ensure_device().is_none() {
                return;
            }
        }
        if matches!(self.register(&target), RelayRegistration::Taken | RelayRegistration::Full) {
            // Retrying can't help: the person pairs again (taken) or unpairs other phones (full); a note shows it.
            eprintln!("Mobile: pairing {} can't be on the relay; its socket stops", &target.pairing[..target.pairing.len().min(8)]);
            let mut state = self.shared.state.lock().unwrap();
            if state.lines.get(relay).is_some_and(|line| line.generation == generation) {
                state.lines.remove(relay);
            }
        }
    }

    // The rendezvous mailbox

    /// While the hub's code is open, its mailbox is read every 1.5 s, so a phone off the LAN can pair (README «Pairing
    /// through the relay»).
    pub fn watch_rendezvous(&self) {
        {
            let mut state = self.shared.state.lock().unwrap();
            if state.polling {
                return;
            }
            state.polling = true;
        }
        let this = self.clone();
        std::thread::spawn(move || {
            let mut seen: HashSet<String> = HashSet::new();
            let mut mailbox = String::new();
            loop {
                let Some(hub) = this.hub() else { break };
                let Some(rendezvous) = hub.lock().unwrap().open_rendezvous() else { break };
                if rendezvous != mailbox {
                    mailbox = rendezvous.clone();
                    seen.clear();
                }
                if let Some(auth) = this.ensure_device() {
                    let (status, sealed) = this.shared.api.read_rendezvous(&auth, &rendezvous);
                    if status == 401 {
                        this.forget_token();
                    }
                    for request in sealed {
                        if seen.insert(request.clone()) {
                            hub.lock().unwrap().mailbox_request(&request);
                        }
                    }
                }
                drop(hub);
                if !this.wait(Duration::from_millis(1500), || true) {
                    break;
                }
            }
            this.shared.state.lock().unwrap().polling = false;
        });
    }
}

impl RelayRoute for Relay {
    fn register(&self, target: &RelayTarget) -> RelayRegistration {
        let result = self.register_once(target);
        match result {
            RelayRegistration::Registered => {
                self.shared.state.lock().unwrap().full.remove(&target.relay);
            }
            RelayRegistration::Taken => {
                self.shared.state.lock().unwrap().full.remove(&target.relay);
                (self.shared.problems)(RelayProblem::Taken(target.pairing.clone()));
            }
            RelayRegistration::Full => {
                self.shared.state.lock().unwrap().full.insert(target.relay.clone(), target.clone());
                (self.shared.problems)(RelayProblem::Full(target.pairing.clone()));
            }
            RelayRegistration::Unreachable => {}
        }
        result
    }

    fn open(&self, target: &RelayTarget) {
        let generation = {
            let mut state = self.shared.state.lock().unwrap();
            if self.stopped() || state.lines.contains_key(&target.relay) {
                return;
            }
            state.generations += 1;
            let generation = state.generations;
            state.lines.insert(target.relay.clone(), Line { target: target.clone(), generation, connection: None, opened: false, phone_online: false, last_repair: None });
            generation
        };
        let (this, relay) = (self.clone(), target.relay.clone());
        std::thread::spawn(move || this.keep_open(&relay, generation));
    }

    fn connect(&self, target: &RelayTarget) -> Option<Arc<dyn Connection>> {
        self.open(target);
        for _ in 0..200 {
            {
                let state = self.shared.state.lock().unwrap();
                let line = state.lines.get(&target.relay)?;
                if let Some(connection) = line.connection.clone().filter(|_| line.opened) {
                    return Some(connection);
                }
            }
            if self.stopped() {
                return None;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        None
    }

    fn disconnect(&self, relay: &str) {
        let (this, relay) = (self.clone(), relay.to_owned());
        std::thread::spawn(move || {
            std::thread::sleep(this.shared.unpair_pause);
            this.finish_disconnect(&relay);
        });
    }

    fn is_phone_online(&self, relay: &str) -> bool {
        self.shared.state.lock().unwrap().lines.get(relay).is_some_and(|line| line.phone_online)
    }

    fn push(&self, relay: &str, kind: PushKind, collapse: String, sealed: SealedPush) {
        let (this, relay) = (self.clone(), relay.to_owned());
        std::thread::spawn(move || {
            let Some(auth) = this.ensure_device() else { return };
            let (status, outcome) = this.shared.api.send_push(&auth, &relay, kind, &collapse, &sealed);
            if status == 401 {
                this.forget_token();
            }
            // 204 nobody to push to, 409 the phone hasn't confirmed, 429 too many, 502/503 Apple / Google: all quiet.
            eprintln!("Mobile: push {} → {outcome:?}", kind.as_str());
        });
    }
}

// The real relay: HTTPS and a WebSocket

/// The relay over the network: `ureq` for the calls; the socket is `tungstenite` over TCP, inside TLS (`rustls` with
/// the same roots `ureq` trusts) for `https://`.
pub struct HttpApi {
    agent: ureq::Agent,
}

impl Default for HttpApi {
    fn default() -> Self {
        // The relay answers itself: a redirect would carry the hub's token and requests to a host the relay names.
        HttpApi { agent: ureq::Agent::config_builder().http_status_as_error(false).max_redirects(0).timeout_global(Some(Duration::from_secs(10))).build().into() }
    }
}

impl HttpApi {
    /// The status and body; None when the relay could not be reached.
    fn call(&self, method: &str, address: &str, auth: Option<&RelayAuth>, body: Option<&Out>) -> Option<(u16, Vec<u8>)> {
        let header = auth.map(RelayAuth::header);
        let response = match (method, body) {
            ("POST", body) => {
                let mut request = self.agent.post(address).header("Content-Type", "application/json");
                if let Some(header) = &header {
                    request = request.header("Authorization", header);
                }
                request.send(&body.map(Out::bytes).unwrap_or_default()[..])
            }
            (method, _) => {
                let mut request = if method == "DELETE" { self.agent.delete(address) } else { self.agent.get(address) };
                if let Some(header) = &header {
                    request = request.header("Authorization", header);
                }
                request.call()
            }
        };
        let mut response = response.ok()?;
        let status = response.status().as_u16();
        let body = response.body_mut().with_config().limit(256 * 1024).read_to_vec().unwrap_or_default();
        Some((status, body))
    }
}

impl RelayApi for HttpApi {
    fn register_device(&self, url: &str, device: &str) -> DeviceResult {
        let platform = if cfg!(windows) { "windows" } else { "linux" };
        let body = Out::object(vec![("device", Out::str(device)), ("platform", Out::str(platform))]);
        let Some((status, answer)) = self.call("POST", &format!("{url}/v1/devices"), None, Some(&body)) else { return DeviceResult::Unreachable };
        if status == 409 {
            return DeviceResult::Taken;
        }
        let token = parse_json(&answer).ok().and_then(|value| value.get("token")?.as_str().map(str::to_owned));
        match token.filter(|token| status == 201 && !token.is_empty() && token.len() <= 256) {
            Some(token) => DeviceResult::Token(token),
            None => DeviceResult::Unreachable,
        }
    }

    fn check_device(&self, auth: &RelayAuth) -> DeviceCheck {
        match self.call("GET", &format!("{}/v1/devices/me", auth.url), Some(auth), None).map(|(status, _)| status) {
            Some(204) => DeviceCheck::Known,
            Some(401) => DeviceCheck::Unknown,
            _ => DeviceCheck::Unreachable,
        }
    }

    fn read_rendezvous(&self, auth: &RelayAuth, rendezvous: &str) -> (u16, Vec<String>) {
        let Some((status, answer)) = self.call("GET", &format!("{}/v1/rendezvous/{rendezvous}", auth.url), Some(auth), None) else { return (0, Vec::new()) };
        if status != 200 {
            return (status, Vec::new());
        }
        let sealed = parse_json(&answer)
            .ok()
            .and_then(|value| value.get("sealed")?.as_array().cloned())
            .map(|list| list.iter().take(8).filter_map(|item| item.as_str().map(str::to_owned)).collect())
            .unwrap_or_default();
        (200, sealed)
    }

    fn post_rendezvous(&self, auth: &RelayAuth, rendezvous: &str, sealed: &str) -> u16 {
        let body = Out::object(vec![("sealed", Out::str(sealed))]);
        self.call("POST", &format!("{}/v1/rendezvous/{rendezvous}", auth.url), Some(auth), Some(&body)).map_or(0, |(status, _)| status)
    }

    fn register_pairing(&self, auth: &RelayAuth, target: &RelayTarget) -> (u16, RelayRegistration) {
        let body = Out::object(vec![("relay", Out::str(&target.relay)), ("pairing", Out::str(&target.pairing)), ("phone", Out::str(&target.phone))]);
        let Some((status, _)) = self.call("POST", &format!("{}/v1/pairings", auth.url), Some(auth), Some(&body)) else { return (0, RelayRegistration::Unreachable) };
        let result = match status {
            200 | 201 => RelayRegistration::Registered,
            403 | 409 => RelayRegistration::Taken,
            429 => RelayRegistration::Full,
            _ => RelayRegistration::Unreachable,
        };
        (status, result)
    }

    fn remove_pairing(&self, auth: &RelayAuth, relay: &str) -> u16 {
        self.call("DELETE", &format!("{}/v1/pairings/{relay}", auth.url), Some(auth), None).map_or(0, |(status, _)| status)
    }

    fn send_push(&self, auth: &RelayAuth, relay: &str, kind: PushKind, collapse: &str, sealed: &SealedPush) -> (u16, PushOutcome) {
        let body = Out::object(vec![("kind", Out::str(kind.as_str())), ("collapse", Out::str(collapse)), ("sealed", sealed.json())]);
        let Some((status, _)) = self.call("POST", &format!("{}/v1/pairings/{relay}/push", auth.url), Some(auth), Some(&body)) else { return (0, PushOutcome::Unreachable) };
        let outcome = match status {
            202 => PushOutcome::Sent,
            204 => PushOutcome::None,
            409 => PushOutcome::Unconfirmed,
            429 => PushOutcome::Rate,
            503 => PushOutcome::Off,
            _ => PushOutcome::Failed,
        };
        (status, outcome)
    }

    fn socket(&self, auth: &RelayAuth, relay: &str) -> Result<Box<dyn RelaySocket>, SocketRefusal> {
        open_socket(auth, relay).map(|socket| Box::new(socket) as Box<dyn RelaySocket>)
    }
}

/// TCP as it is, or inside TLS.
enum Stream {
    Plain(TcpStream),
    Tls(Box<rustls::StreamOwned<rustls::ClientConnection, TcpStream>>),
}

impl Stream {
    fn tcp(&self) -> &TcpStream {
        match self {
            Stream::Plain(stream) => stream,
            Stream::Tls(stream) => stream.get_ref(),
        }
    }
}

impl Read for Stream {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Stream::Plain(stream) => stream.read(buffer),
            Stream::Tls(stream) => stream.read(buffer),
        }
    }
}

impl Write for Stream {
    fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
        match self {
            Stream::Plain(stream) => stream.write(buffer),
            Stream::Tls(stream) => stream.write(buffer),
        }
    }

    fn flush(&mut self) -> std::io::Result<()> {
        match self {
            Stream::Plain(stream) => stream.flush(),
            Stream::Tls(stream) => stream.flush(),
        }
    }
}

fn tls_config() -> Arc<rustls::ClientConfig> {
    static CONFIG: OnceLock<Arc<rustls::ClientConfig>> = OnceLock::new();
    CONFIG
        .get_or_init(|| {
            let roots = rustls::RootCertStore { roots: webpki_roots::TLS_SERVER_ROOTS.to_vec() };
            let config = rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
                .with_safe_default_protocol_versions()
                .expect("the default TLS versions")
                .with_root_certificates(roots)
                .with_no_client_auth();
            Arc::new(config)
        })
        .clone()
}

/// `(secure, host, port, path)` of a relay's base URL.
fn parts(url: &str) -> Option<(bool, String, u16, String)> {
    let (secure, rest) = match (url.strip_prefix("https://"), url.strip_prefix("http://")) {
        (Some(rest), _) => (true, rest),
        (_, Some(rest)) => (false, rest),
        _ => return None,
    };
    let (authority, path) = rest.split_once('/').map_or((rest, String::new()), |(authority, path)| (authority, format!("/{path}")));
    let (host, port) = match authority.rsplit_once(':').filter(|(_, port)| !port.is_empty() && port.bytes().all(|c| c.is_ascii_digit())) {
        Some((host, port)) => (host, port.parse().ok()?),
        None => (authority, if secure { 443 } else { 80 }),
    };
    (!host.is_empty()).then(|| (secure, host.to_owned(), port, path))
}

pub(super) struct WebSocketLine {
    socket: WebSocket<Stream>,
    /// When anything last came, and when a ping went out since.
    heard: Instant,
    pinged: Option<Instant>,
}

impl WebSocketLine {
    fn new(socket: WebSocket<Stream>) -> WebSocketLine {
        let _ = socket.get_ref().tcp().set_read_timeout(Some(Duration::from_millis(50)));
        WebSocketLine { socket, heard: Instant::now(), pinged: None }
    }

    fn config() -> WebSocketConfig {
        WebSocketConfig::default().max_message_size(Some(128 * 1024)).max_frame_size(Some(128 * 1024))
    }
}

/// Another hub's socket in this network, `ws://<host:port>/v1` (README «Same network»); None unless it opens in `wait`.
pub(super) fn open_lan_socket(address: &str, wait: Duration) -> Option<WebSocketLine> {
    let tcp = address.to_socket_addrs().ok()?.find_map(|address| TcpStream::connect_timeout(&address, wait).ok())?;
    let _ = tcp.set_nodelay(true);
    let _ = tcp.set_read_timeout(Some(wait));
    let _ = tcp.set_write_timeout(Some(Duration::from_secs(10)));
    let request = tungstenite::ClientRequestBuilder::new(format!("ws://{address}/v1").parse().ok()?);
    let (socket, _) = tungstenite::client::client_with_config(request, Stream::Plain(tcp), Some(WebSocketLine::config())).ok()?;
    Some(WebSocketLine::new(socket))
}

/// The pairing's socket, or the status the relay refused the upgrade with (401 a token it doesn't know, 404 a pairing
/// it doesn't have); 0 when it could not be reached.
pub(super) fn open_socket(auth: &RelayAuth, relay: &str) -> Result<WebSocketLine, SocketRefusal> {
    let nowhere = SocketRefusal::default();
    let (secure, host, port, path) = parts(&auth.url).ok_or(nowhere)?;
    let timeout = Duration::from_secs(10);
    let tcp = (host.as_str(), port).to_socket_addrs().map_err(|_| nowhere)?.find_map(|address| TcpStream::connect_timeout(&address, timeout).ok()).ok_or(nowhere)?;
    let _ = tcp.set_nodelay(true);
    let _ = tcp.set_read_timeout(Some(timeout));
    let _ = tcp.set_write_timeout(Some(timeout));
    let stream = if secure {
        let name = rustls::pki_types::ServerName::try_from(host.clone()).map_err(|_| nowhere)?;
        let connection = rustls::ClientConnection::new(tls_config(), name).map_err(|_| nowhere)?;
        Stream::Tls(Box::new(rustls::StreamOwned::new(connection, tcp)))
    } else {
        Stream::Plain(tcp)
    };
    let address = format!("{}://{host}:{port}{path}/v1/pairings/{relay}", if secure { "wss" } else { "ws" });
    let request = tungstenite::ClientRequestBuilder::new(address.parse().map_err(|_| nowhere)?)
        .with_sub_protocol("aihb.v1")
        .with_sub_protocol(format!("aihb.auth.{}.{}", auth.device, auth.token));
    let (socket, _) = tungstenite::client::client_with_config(request, stream, Some(WebSocketLine::config())).map_err(|error| match error {
        tungstenite::HandshakeError::Failure(tungstenite::Error::Http(response)) => SocketRefusal {
            status: response.status().as_u16(),
            retry_after: response.headers().get("retry-after").and_then(|v| v.to_str().ok()?.trim().parse().ok()).map(Duration::from_secs),
        },
        _ => SocketRefusal::default(),
    })?;
    Ok(WebSocketLine::new(socket))
}

impl RelaySocket for WebSocketLine {
    fn read(&mut self) -> SocketRead {
        let read = self.socket.read();
        if read.is_ok() {
            (self.heard, self.pinged) = (Instant::now(), None);
        }
        match read {
            Ok(Message::Text(text)) => SocketRead::Text(text.as_str().to_owned()),
            Ok(Message::Close(frame)) => {
                let _ = self.socket.flush();
                SocketRead::Closed(frame.map(|frame| frame.code.into()))
            }
            // The relay sends text only; pings are answered by the library.
            Ok(_) => SocketRead::Nothing,
            Err(tungstenite::Error::Io(error)) if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => SocketRead::Nothing,
            Err(_) => SocketRead::Closed(None),
        }
    }

    fn send(&mut self, text: &str) -> bool {
        match self.socket.send(Message::text(text)) {
            Ok(()) => true,
            // Queued; it leaves with the next write.
            Err(tungstenite::Error::Io(error)) if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => true,
            Err(_) => false,
        }
    }

    fn close(&mut self) {
        let _ = self.socket.close(Some(CloseFrame { code: CloseCode::Normal, reason: "".into() }));
        let _ = self.socket.flush();
    }

    fn alive(&mut self, every: Duration, wait: Duration) -> bool {
        match self.pinged {
            Some(at) => at.elapsed() < wait,
            None if self.heard.elapsed() >= every => {
                self.pinged = Some(Instant::now());
                !matches!(self.socket.send(Message::Ping(Default::default())), Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed))
            }
            None => true,
        }
    }
}

#[cfg(test)]
mod outage_tests {
    use super::*;

    #[test]
    fn the_pause_doubles_and_starts_over() {
        let pause = DownPause { first: Duration::from_secs(120), cap: Duration::from_secs(900), recheck: Duration::from_secs(30) };
        let (outage, now, refused) = (Outage::default(), Instant::now(), |status, after: Option<u64>| SocketRefusal { status, retry_after: after.map(Duration::from_secs) });
        let wait = |at: Instant| outage.paused_until(at).map(|until| until.duration_since(at).as_secs());
        outage.down(refused(500, None), pause, now);
        assert_eq!(wait(now), Some(120));
        outage.down(refused(500, None), pause, now + Duration::from_secs(10));
        assert_eq!(wait(now), Some(120), "one still running is kept");
        let later = now + Duration::from_secs(121);
        assert_eq!(wait(later), None);
        outage.down(refused(429, Some(600)), pause, later);
        assert_eq!(wait(later), Some(600), "no shorter than Retry-After");
        let later = later + Duration::from_secs(601);
        outage.down(refused(500, Some(900)), pause, later);
        assert_eq!(wait(later), Some(480), "twice the last; Retry-After counts with 429 and 503 only");
        outage.up();
        outage.down(refused(503, None), pause, later);
        assert_eq!(wait(later), Some(120));
        let later = later + Duration::from_secs(120 + 901);
        outage.down(refused(500, None), pause, later);
        assert_eq!(wait(later), Some(120), "one long ago is forgotten");
        assert!(refused(429, None).is_down() && !refused(401, None).is_down() && !refused(0, None).is_down());
    }
}
