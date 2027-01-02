//! Pairing (protocol README «Pairing»): the QR code, the values both sides derive from it, opening `pair.request`,
//! the one-request-per-code rule and the session keys (the Mac's `MobilePairing.swift`).

use std::sync::OnceLock;

use regex::Regex;
use serde::{Deserialize, Serialize};

use super::encoding::{hex, is_lower_hex, parse_json, safe_integer, text_fits};
use super::sodium;
use super::{Refusal, MAX_SAFE_INTEGER};

pub const SECRET_BYTES: usize = 32;
/// A pairing code is valid this long after the hub shows it.
pub const CODE_LIFETIME: i64 = 300;
/// The sealed `pair.request` at most this many bytes.
pub const MAX_SEALED_REQUEST: usize = 4096;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyPair {
    pub public_key: Vec<u8>,
    pub secret_key: Vec<u8>,
}

impl KeyPair {
    /// The hub's long-term key; the phone makes a fresh one for every pairing.
    pub fn generate() -> KeyPair {
        let (public_key, secret_key) = sodium::kx_key_pair();
        KeyPair { public_key, secret_key }
    }

    pub fn from_seed(seed: &[u8]) -> Option<KeyPair> {
        sodium::kx_key_pair_from_seed(seed).map(|(public_key, secret_key)| KeyPair { public_key, secret_key })
    }

    /// The pair of a stored X25519 secret key.
    pub fn from_secret_key(secret_key: &[u8]) -> Option<KeyPair> {
        Some(KeyPair { public_key: sodium::public_key(secret_key)?, secret_key: secret_key.to_vec() })
    }
}

/// What the QR code says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairingCode {
    /// The hub's device id on the relay, 16 lowercase hex.
    pub hub: String,
    pub hub_key: Vec<u8>,
    pub secret: Vec<u8>,
    /// Seconds since 1970.
    pub expires: i64,
    pub name: String,
    /// The relay's `https://` base URL.
    pub relay: String,
    /// `host:port`, IPv6 in brackets; at most 4, may be empty.
    pub lan: Vec<String>,
}

pub const PAIRING_URL_PREFIX: &str = "aihubbar://pair?";

/// RFC 3986 percent-encoding: every UTF-8 byte but `A–Z a–z 0–9 - . _ ~` as `%XX`, upper-case hex.
pub fn percent_encode(text: &str) -> String {
    let mut out = String::new();
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// `%XX` (either case) back to bytes, which must be UTF-8; None on a broken escape.
fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let digits = std::str::from_utf8(bytes.get(i + 1..i + 3)?).ok()?;
            if !digits.bytes().all(|c| c.is_ascii_hexdigit()) {
                return None;
            }
            out.push(u8::from_str_radix(digits, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

pub fn pairing_url(code: &PairingCode) -> Result<String, Refusal> {
    check(code)?;
    let mut parts = vec![
        "v=1".to_owned(),
        format!("h={}", code.hub),
        format!("k={}", sodium::base64url(&code.hub_key)),
        format!("s={}", sodium::base64url(&code.secret)),
        format!("e={}", code.expires),
        format!("n={}", percent_encode(&code.name)),
        format!("r={}", percent_encode(&code.relay)),
    ];
    parts.extend(code.lan.iter().map(|l| format!("l={}", percent_encode(l))));
    Ok(format!("{PAIRING_URL_PREFIX}{}", parts.join("&")))
}

/// Reads a pairing code (the phone's side; the hub uses it to check what it shows). Does not look at the expiry.
pub fn parse_pairing_url(url: &str) -> Result<PairingCode, Refusal> {
    let query = url.strip_prefix(PAIRING_URL_PREFIX).ok_or(Refusal::Shape)?;
    let mut params: Vec<(String, String)> = Vec::new();
    for part in query.split('&') {
        let (key, value) = part.split_once('=').filter(|(key, _)| !key.is_empty()).ok_or(Refusal::Shape)?;
        params.push((key.to_owned(), percent_decode(value).ok_or(Refusal::Shape)?));
    }
    let one = |key: &str| -> Result<String, Refusal> {
        let values: Vec<&String> = params.iter().filter(|(k, _)| k == key).map(|(_, v)| v).collect();
        if values.len() == 1 { Ok(values[0].clone()) } else { Err(Refusal::Shape) }
    };
    if one("v")? != "1" {
        return Err(Refusal::Version);
    }
    let expires = one("e")?;
    if !is_seconds(&expires) {
        return Err(Refusal::Shape);
    }
    let code = PairingCode {
        hub: one("h")?,
        hub_key: sodium::from_base64url(&one("k")?).ok_or(Refusal::Shape)?,
        secret: sodium::from_base64url(&one("s")?).ok_or(Refusal::Shape)?,
        expires: expires.parse().map_err(|_| Refusal::Shape)?,
        name: one("n")?,
        relay: one("r")?,
        lan: params.iter().filter(|(k, _)| k == "l").map(|(_, v)| v.clone()).collect(),
    };
    check(&code)?;
    Ok(code)
}

/// `e`: digits only, no leading zero (`[1-9][0-9]{0,15}`).
fn is_seconds(text: &str) -> bool {
    (1..=16).contains(&text.len()) && text.bytes().all(|c| c.is_ascii_digit()) && !text.starts_with('0')
}

fn check(code: &PairingCode) -> Result<(), Refusal> {
    let fine = is_lower_hex(&code.hub, 16)
        && code.hub_key.len() == sodium::KEY_BYTES
        && code.secret.len() == SECRET_BYTES
        && code.expires > 0
        && code.expires <= MAX_SAFE_INTEGER
        && text_fits(&code.name)
        && is_relay_url(&code.relay)
        && code.lan.len() <= 4
        && code.lan.iter().all(|l| is_lan_address(l));
    if fine { Ok(()) } else { Err(Refusal::Shape) }
}

fn regex(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(pattern).expect("a fixed pattern"))
}

/// `https://host[:port][/path]`; in a debug build also a relay run on this computer (`http://localhost:<port>`,
/// `http://127.0.0.1:<port>`). Never plain http to anything else, and never in a release.
pub fn is_relay_url(text: &str) -> bool {
    static HTTPS: OnceLock<Regex> = OnceLock::new();
    regex(&HTTPS, r"^https://[A-Za-z0-9.\-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/\-]*)?$").is_match(text)
        || (cfg!(debug_assertions) && is_local_relay_url(text))
}

pub fn is_local_relay_url(text: &str) -> bool {
    static LOCAL: OnceLock<Regex> = OnceLock::new();
    regex(&LOCAL, r"^http://(localhost|127\.0\.0\.1)(:[0-9]{1,5})?$").is_match(text)
}

/// `host:port`, IPv6 in brackets.
pub fn is_lan_address(text: &str) -> bool {
    static LAN: OnceLock<Regex> = OnceLock::new();
    regex(&LAN, r"^(\[[0-9A-Fa-f:.]{2,45}\]|[A-Za-z0-9.\-]{1,253}):[0-9]{1,5}$").is_match(text)
}

// Derived values

fn h(length: usize, parts: &[&[u8]]) -> Vec<u8> {
    sodium::hash(length, &parts.concat(), None)
}

/// Where the phone drops `pair.request` on the relay.
pub fn rendezvous(secret: &[u8]) -> String {
    hex(&h(16, &[b"aihb-rv", secret]))
}

pub fn proof(secret: &[u8], phone_key: &[u8]) -> Vec<u8> {
    sodium::hash(32, phone_key, Some(secret))
}

/// The six digits both screens show.
pub fn sas(hub_key: &[u8], phone_key: &[u8], secret: &[u8]) -> String {
    let digest = h(32, &[b"aihb-sas", hub_key, phone_key, secret]);
    let value = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]);
    format!("{:06}", value % 1_000_000)
}

pub fn pairing_id(hub_key: &[u8], phone_key: &[u8], secret: &[u8]) -> String {
    hex(&h(16, &[b"aihb-pair", hub_key, phone_key, secret]))
}

/// The pairing's address on the relay: it needs the code's secret, so only the hub and the phone know it.
pub fn relay_id(hub_key: &[u8], phone_key: &[u8], secret: &[u8]) -> String {
    hex(&h(16, &[b"aihb-relay", secret, hub_key, phone_key]))
}

/// What `pair.accept` names to say which request it answers.
pub fn request_hash(sealed: &[u8]) -> String {
    hex(&h(16, &[b"aihb-req", sealed]))
}

// pair.request

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Platform {
    Ios,
    Android,
    /// Another computer pairing as a controller (README «Computers as controllers»).
    Macos,
    Windows,
    Linux,
}

impl Platform {
    pub fn as_str(self) -> &'static str {
        match self {
            Platform::Ios => "ios",
            Platform::Android => "android",
            Platform::Macos => "macos",
            Platform::Windows => "windows",
            Platform::Linux => "linux",
        }
    }

    pub fn parse(text: &str) -> Option<Platform> {
        Some(match text {
            "ios" => Platform::Ios,
            "android" => Platform::Android,
            "macos" => Platform::Macos,
            "windows" => Platform::Windows,
            "linux" => Platform::Linux,
            _ => return None,
        })
    }

    pub fn is_computer(self) -> bool {
        matches!(self, Platform::Macos | Platform::Windows | Platform::Linux)
    }
}

/// A computer id: the random UUID AI Hub Bar keeps per computer, compared ignoring case.
pub fn is_computer_id(text: &str) -> bool {
    let groups: Vec<&str> = text.split('-').collect();
    groups.len() == 5
        && groups.iter().zip([8, 4, 4, 4, 12]).all(|(group, length)| group.len() == length && group.bytes().all(|c| c.is_ascii_hexdigit()))
}

/// An opened, checked `pair.request`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairRequest {
    pub phone_key: Vec<u8>,
    pub device: String,
    pub name: String,
    pub platform: Platform,
    pub model: String,
    pub app: String,
    pub at: i64,
    /// `hex(H16("aihb-req" ‖ sealed))`, which `pair.accept` names.
    pub hash: String,
    /// A computer's id; a phone has none.
    pub computer: Option<String>,
    /// A computer offering to be seen back («Both ways in one step»).
    pub reverse: Option<bool>,
}

/// Opens and checks a request for one of the hub's open codes (`now` in seconds): `expired`, `shape`, `size`, `open`,
/// `version`, `proof`, `key`. A second valid request for the same code is `OpenCode`'s `conflict`.
pub fn open_pair_request(sealed: &str, hub: &KeyPair, secret: &[u8], expires: i64, now: i64) -> Result<PairRequest, Refusal> {
    if now > expires {
        return Err(Refusal::Expired);
    }
    let bytes = sodium::from_base64url(sealed).ok_or(Refusal::Shape)?;
    if bytes.len() > MAX_SEALED_REQUEST {
        return Err(Refusal::Size);
    }
    let opened = sodium::seal_open(&bytes, &hub.public_key, &hub.secret_key).ok_or(Refusal::Open)?;
    let value = parse_json(&opened)?;
    let request = value.as_object().ok_or(Refusal::Shape)?;
    if request.get("v").and_then(safe_integer) != Some(1) {
        return Err(Refusal::Version);
    }
    if request.get("t").and_then(|t| t.as_str()) != Some("pair.request") {
        return Err(Refusal::Shape);
    }
    let text = |key: &str| request.get(key).and_then(|v| v.as_str());
    let device = text("device").filter(|d| is_lower_hex(d, 16)).ok_or(Refusal::Shape)?;
    let platform = text("platform").and_then(Platform::parse).ok_or(Refusal::Shape)?;
    let name = text("name").filter(|n| text_fits(n)).ok_or(Refusal::Shape)?;
    let model = text("model").filter(|m| text_fits(m)).ok_or(Refusal::Shape)?;
    let app = text("app").filter(|a| text_fits(a)).ok_or(Refusal::Shape)?;
    let at = request.get("at").and_then(safe_integer).ok_or(Refusal::Shape)?;
    let phone_key = text("phone_key")
        .and_then(sodium::from_base64url)
        .filter(|k| k.len() == sodium::KEY_BYTES)
        .ok_or(Refusal::Shape)?;
    let given = text("proof").and_then(sodium::from_base64url).ok_or(Refusal::Shape)?;
    // A computer names itself; a phone has no computer id and offers no reverse pairing.
    let computer = match (request.get("computer"), platform.is_computer()) {
        (Some(id), true) => Some(id.as_str().filter(|id| is_computer_id(id)).ok_or(Refusal::Shape)?.to_owned()),
        (None, false) => None,
        _ => return Err(Refusal::Shape),
    };
    let reverse = match request.get("reverse") {
        None => None,
        Some(value) if platform.is_computer() => Some(value.as_bool().ok_or(Refusal::Shape)?),
        Some(_) => return Err(Refusal::Shape),
    };
    if !sodium::equal(&given, &proof(secret, &phone_key)) {
        return Err(Refusal::Proof);
    }
    // A low-order key now, not after the press.
    hub_session_keys(hub, &phone_key, secret)?;
    Ok(PairRequest {
        phone_key,
        device: device.to_owned(),
        name: name.to_owned(),
        platform,
        model: model.to_owned(),
        app: app.to_owned(),
        at,
        hash: request_hash(&bytes),
        computer,
        reverse,
    })
}

/// A pairing code the hub shows, until the person presses «Привязать»: the first valid request uses it up, the same
/// request again (a resend) is the same request, and a different valid one is `conflict`, after which the code is
/// dead for both.
#[derive(Debug, Clone)]
pub struct OpenCode {
    pub hub: KeyPair,
    pub secret: Vec<u8>,
    pub expires: i64,
    first: Option<PairRequest>,
    dead: bool,
}

impl OpenCode {
    pub fn new(hub: KeyPair, secret: Vec<u8>, expires: i64) -> OpenCode {
        OpenCode { hub, secret, expires, first: None, dead: false }
    }

    /// A new code with a fresh secret, valid for `CODE_LIFETIME` from `now`, and what its QR code says.
    pub fn make(hub_id: &str, hub: KeyPair, name: &str, relay: &str, lan: &[String], now: i64) -> Result<(OpenCode, String), Refusal> {
        let open = OpenCode::new(hub, sodium::random(SECRET_BYTES), now + CODE_LIFETIME);
        let url = pairing_url(&PairingCode {
            hub: hub_id.to_owned(),
            hub_key: open.hub.public_key.clone(),
            secret: open.secret.clone(),
            expires: open.expires,
            name: name.to_owned(),
            relay: relay.to_owned(),
            lan: lan.to_vec(),
        })?;
        Ok((open, url))
    }

    pub fn first(&self) -> Option<&PairRequest> {
        self.first.as_ref()
    }

    pub fn dead(&self) -> bool {
        self.dead
    }

    pub fn offer(&mut self, sealed: &str, now: i64) -> Result<PairRequest, Refusal> {
        if self.dead {
            return Err(Refusal::Conflict);
        }
        let request = open_pair_request(sealed, &self.hub, &self.secret, self.expires, now)?;
        if self.first.as_ref().is_some_and(|first| first.hash != request.hash) {
            self.dead = true;
            return Err(Refusal::Conflict);
        }
        self.first = Some(request.clone());
        Ok(request)
    }

    /// After the press: the six digits shown, then the pairing's keys.
    pub fn sas(&self, request: &PairRequest) -> String {
        sas(&self.hub.public_key, &request.phone_key, &self.secret)
    }

    pub fn session_keys(&self, request: &PairRequest) -> Result<SessionKeys, Refusal> {
        hub_session_keys(&self.hub, &request.phone_key, &self.secret)
    }

    pub fn relay_id(&self, request: &PairRequest) -> String {
        relay_id(&self.hub.public_key, &request.phone_key, &self.secret)
    }

    /// Where a phone off the LAN drops its request on the relay.
    pub fn rendezvous(&self) -> String {
        rendezvous(&self.secret)
    }
}

// Session keys

/// Frames' direction: 0 hub → phone, 1 phone → hub.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Direction {
    HubToPhone = 0,
    PhoneToHub = 1,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionKeys {
    /// 32 lowercase hex.
    pub pairing: String,
    /// Seals what this side sends.
    pub tx: Vec<u8>,
    /// Opens what the other side sends.
    pub rx: Vec<u8>,
    /// The direction this side sends in.
    pub sends: Direction,
}

fn mix(kx_key: &[u8], secret: &[u8]) -> Vec<u8> {
    sodium::hash(32, &[b"aihb-key".as_slice(), secret].concat(), Some(kx_key))
}

fn session_keys(server: bool, own: &KeyPair, other: &[u8], secret: &[u8], hub_key: &[u8], phone_key: &[u8]) -> Result<SessionKeys, Refusal> {
    sodium::scalar_mult(&own.secret_key, other).ok_or(Refusal::Key)?;
    let (rx, tx) = sodium::kx_session_keys(server, &own.public_key, &own.secret_key, other).ok_or(Refusal::Key)?;
    if sodium::is_zero(&rx) || sodium::is_zero(&tx) {
        return Err(Refusal::Key);
    }
    Ok(SessionKeys {
        pairing: pairing_id(hub_key, phone_key, secret),
        tx: mix(&tx, secret),
        rx: mix(&rx, secret),
        sends: if server { Direction::HubToPhone } else { Direction::PhoneToHub },
    })
}

/// The hub is the `crypto_kx` server. Every X25519 result is checked: `key` when it is all zero.
pub fn hub_session_keys(hub: &KeyPair, phone_key: &[u8], secret: &[u8]) -> Result<SessionKeys, Refusal> {
    session_keys(true, hub, phone_key, secret, &hub.public_key, phone_key)
}

/// The phone's side (the `crypto_kx` client): for the vectors and tests.
pub fn phone_session_keys(phone: &KeyPair, hub_key: &[u8], secret: &[u8]) -> Result<SessionKeys, Refusal> {
    session_keys(false, phone, hub_key, secret, hub_key, &phone.public_key)
}
