//! What the hub keeps of each pairing and how (the Mac's `MobileStore.swift`): one file per pairing, so the keys, the
//! next counter to send and the replay window are always written together; written to a temporary file, flushed to
//! the disk and renamed before anything acts on it. Each file holds this computer's id, so a copy on another computer
//! reads as lost: a lost pairing is dropped and the phone pairs again. On Windows the file is sealed with DPAPI under
//! the user (`SEALED` and the blob): the session keys in it open only for this Windows account on this computer. A plain
//! file an earlier version wrote is read once and written again sealed. Elsewhere the file is plain JSON, 0600.

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::marker::PhantomData;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use super::encoding::is_lower_hex;
use super::frame::{seal_frame, FrameReceiver, ReplayWindow};
use super::messages::{parse_message, Envelope, Quiet};
use super::pairing::{Direction, SessionKeys};
use super::{sodium, Failure};

/// What the phone asked to be pushed (`push.prefs`; SPEC-mobile «Phone → hub»: as the Telegram bot's events and quiet
/// hours). A kind the phone did not name is pushed. Quiet hours (`from` up to `to`, this computer's local hours, across
/// midnight when `from` is later) hold back everything but `approval`: a request lives five minutes and waits for an
/// answer. Held back means dropped, not sent in the morning.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PushPrefs {
    pub events: BTreeMap<String, bool>,
    pub quiet: Option<Quiet>,
}

impl PushPrefs {
    /// Whether a push of `kind` (`approval`, `waiting`, `run`, `limit`, `stuck`) goes out at local `hour` (0…23).
    pub fn allows(&self, kind: &str, hour: i64) -> bool {
        if !self.events.get(kind).copied().unwrap_or(true) {
            return false;
        }
        let Some(quiet) = self.quiet.filter(|_| kind != "approval") else { return true };
        let inside = if quiet.from <= quiet.to { (quiet.from..quiet.to).contains(&hour) } else { hour >= quiet.from || hour < quiet.to };
        !inside
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Phone {
    pub device: String,
    pub name: String,
    pub platform: String,
    pub model: String,
    pub app: String,
}

/// One pairing as the hub keeps it; the field names are the Mac's.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairingRecord {
    pub pairing: String,
    pub phone: Phone,
    /// base64url, as on the wire.
    pub phone_key: String,
    pub tx: String,
    pub rx: String,
    /// Seconds since 1970.
    pub paired: i64,
    /// The next `q` the hub sends; on disk before a frame with it goes out.
    pub next: i64,
    pub window: ReplayWindow,
    /// The pairing's address on the relay, kept from the press on since the code's secret is forgotten.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
    /// What the phone asked to be pushed; None until it asks — then everything is pushed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushPrefs>,
}

/// What is kept of one pairing, on either side of it: the hub's `PairingRecord`, a controller's `link::LinkRecord`.
pub trait FramedRecord: Clone + Serialize + serde::de::DeserializeOwned {
    fn pairing(&self) -> &str;
    fn keys(&self) -> Option<SessionKeys>;
    fn next(&self) -> i64;
    fn window(&self) -> &ReplayWindow;
    fn set_next(&mut self, next: i64);
    fn set_window(&mut self, window: ReplayWindow);
}

impl FramedRecord for PairingRecord {
    fn pairing(&self) -> &str {
        &self.pairing
    }

    fn next(&self) -> i64 {
        self.next
    }

    fn window(&self) -> &ReplayWindow {
        &self.window
    }

    fn set_next(&mut self, next: i64) {
        self.next = next;
    }

    fn set_window(&mut self, window: ReplayWindow) {
        self.window = window;
    }

    fn keys(&self) -> Option<SessionKeys> {
        let tx = sodium::from_base64url(&self.tx).filter(|k| k.len() == sodium::KEY_BYTES)?;
        let rx = sodium::from_base64url(&self.rx).filter(|k| k.len() == sodium::KEY_BYTES)?;
        Some(SessionKeys { pairing: self.pairing.clone(), tx, rx, sends: Direction::HubToPhone })
    }
}

#[derive(Serialize, Deserialize)]
struct File<R> {
    machine: String,
    record: R,
}

/// The start of a sealed pairing file; what follows is DPAPI's blob of the JSON.
#[cfg(windows)]
const SEALED: &[u8] = b"AIHB-DPAPI1\n";

/// The file's bytes as JSON, and whether they were plain (to be sealed now).
fn opened(bytes: Vec<u8>) -> Option<(Vec<u8>, bool)> {
    #[cfg(windows)]
    if let Some(blob) = bytes.strip_prefix(SEALED) {
        return crate::dpapi::unprotect(blob).map(|json| (json, false));
    }
    Some((bytes, cfg!(windows)))
}

fn sealed(json: Vec<u8>) -> Result<Vec<u8>, String> {
    #[cfg(windows)]
    return crate::dpapi::protect(&json).map(|blob| [SEALED, &blob].concat());
    #[cfg(not(windows))]
    Ok(json)
}

#[derive(Debug, Clone)]
pub struct RecordStore<R> {
    pub folder: PathBuf,
    pub machine: String,
    records: PhantomData<fn() -> R>,
}

pub type PairingStore = RecordStore<PairingRecord>;

#[derive(Debug, PartialEq)]
pub struct Loaded<R> {
    pub records: Vec<R>,
    pub lost: Vec<String>,
}

impl PairingStore {
    /// `…\ClaudePult\Mobile\Pairings` (a debug build `Mobile-debug`, so trying it never touches the installed app's
    /// phones), held to this computer's id.
    pub fn standard() -> PairingStore {
        PairingStore::new(super::folder().join("Pairings"), machine_id().unwrap_or_else(|| "unknown".into()))
    }
}

impl<R: FramedRecord> RecordStore<R> {
    pub fn new(folder: PathBuf, machine: String) -> RecordStore<R> {
        RecordStore { folder, machine, records: PhantomData }
    }

    fn file(&self, pairing: &str) -> Option<PathBuf> {
        is_lower_hex(pairing, 32).then(|| self.folder.join(format!("{pairing}.json")))
    }

    fn names(&self) -> Vec<String> {
        let mut names: Vec<String> = fs::read_dir(&self.folder)
            .map(|entries| entries.filter_map(|e| e.ok()).map(|e| e.file_name().to_string_lossy().into_owned()).collect())
            .unwrap_or_default();
        names.retain(|name| name.ends_with(".json") && !name.starts_with('.'));
        names.sort();
        names
    }

    /// Whether any pairing file is there, without reading one.
    pub fn is_empty(&self) -> bool {
        self.names().is_empty()
    }

    /// Every pairing kept here. Files that can't be trusted — unreadable, from another computer, misnamed — are
    /// removed and their ids returned as `lost`.
    pub fn load_all(&self) -> Loaded<R> {
        let mut loaded = Loaded { records: Vec::new(), lost: Vec::new() };
        for name in self.names() {
            let pairing = name.trim_end_matches(".json").to_owned();
            let path = self.folder.join(&name);
            let saved = fs::read(&path).ok().and_then(opened).and_then(|(json, plain)| Some((serde_json::from_slice::<File<R>>(&json).ok()?, plain)));
            match saved {
                Some((file, plain)) if file.machine == self.machine && file.record.pairing() == pairing && file.record.keys().is_some() => {
                    // Written by an earlier version in the clear: sealed now. Kept plain if that fails — the phone stays paired.
                    if plain {
                        if let Err(error) = self.save(&file.record) {
                            eprintln!("pairing {pairing} not sealed: {error}");
                        }
                    }
                    loaded.records.push(file.record)
                }
                _ => {
                    let _ = fs::remove_file(&path);
                    loaded.lost.push(pairing);
                }
            }
        }
        loaded
    }

    /// Writes the record and flushes it to the disk before returning.
    pub fn save(&self, record: &R) -> Result<(), String> {
        let path = self.file(record.pairing()).ok_or("bad pairing id")?;
        let data = sealed(serde_json::to_vec(&File { machine: self.machine.clone(), record: record.clone() }).map_err(|e| e.to_string())?)?;
        fs::create_dir_all(&self.folder).map_err(|e| e.to_string())?;
        let temporary = self.folder.join(format!(".{}.tmp", record.pairing()));
        let written = (|| -> std::io::Result<()> {
            let mut file = open_private(&temporary)?;
            file.write_all(&data)?;
            file.sync_all()
        })();
        if let Err(error) = written {
            let _ = fs::remove_file(&temporary);
            return Err(error.to_string());
        }
        fs::rename(&temporary, &path).map_err(|e| e.to_string())?;
        sync_folder(&self.folder);
        Ok(())
    }

    pub fn remove(&self, pairing: &str) {
        if let Some(path) = self.file(pairing) {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(unix)]
fn open_private(path: &Path) -> std::io::Result<fs::File> {
    use std::os::unix::fs::OpenOptionsExt;
    use std::os::unix::fs::PermissionsExt;
    let file = fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(path)?;
    // The mode above is for a new file only: one left wider by an earlier version is narrowed too.
    file.set_permissions(fs::Permissions::from_mode(0o600))?;
    Ok(file)
}

/// `%LOCALAPPDATA%` is the user's own: other users can't read it.
#[cfg(not(unix))]
fn open_private(path: &Path) -> std::io::Result<fs::File> {
    fs::OpenOptions::new().write(true).create(true).truncate(true).open(path)
}

#[cfg(unix)]
fn sync_folder(folder: &Path) {
    if let Ok(dir) = fs::File::open(folder) {
        let _ = dir.sync_all();
    }
}

#[cfg(not(unix))]
fn sync_folder(_folder: &Path) {}

/// This computer's id, the same for every user and different on another computer: Windows' `MachineGuid`, Linux'
/// `machine-id`, the Mac's `IOPlatformUUID`.
pub fn machine_id() -> Option<String> {
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::Registry::{RegGetValueW, HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RRF_SUBKEY_WOW6464KEY};
        let wide = |text: &str| text.encode_utf16().chain(std::iter::once(0)).collect::<Vec<u16>>();
        let mut buffer = [0u16; 128];
        let mut size = (buffer.len() * 2) as u32;
        let status = unsafe {
            RegGetValueW(
                HKEY_LOCAL_MACHINE,
                wide("SOFTWARE\\Microsoft\\Cryptography").as_ptr(),
                wide("MachineGuid").as_ptr(),
                RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
                std::ptr::null_mut(),
                buffer.as_mut_ptr().cast(),
                &mut size,
            )
        };
        if status != 0 {
            return None;
        }
        let length = buffer.iter().position(|&c| c == 0).unwrap_or(buffer.len());
        Some(String::from_utf16_lossy(&buffer[..length])).filter(|id| !id.trim().is_empty())
    }
    #[cfg(target_os = "macos")]
    {
        let output = std::process::Command::new("/usr/sbin/ioreg").args(["-rd1", "-c", "IOPlatformExpertDevice"]).output().ok()?;
        let text = String::from_utf8_lossy(&output.stdout);
        let line = text.lines().find(|l| l.contains("IOPlatformUUID"))?;
        line.rsplit('"').nth(1).map(str::to_owned)
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        ["/etc/machine-id", "/var/lib/dbus/machine-id"]
            .iter()
            .find_map(|path| fs::read_to_string(path).ok())
            .map(|text| text.trim().to_owned())
            .filter(|id| !id.is_empty())
    }
}

/// One pairing after the handshake: seals with the counter on disk first, opens through the replay window on disk
/// first. The transport only moves the frames' text.
pub struct FrameSession<R> {
    record: R,
    pub keys: SessionKeys,
    pub store: Option<RecordStore<R>>,
}

pub type PairingSession = FrameSession<PairingRecord>;

impl<R: FramedRecord> FrameSession<R> {
    /// `store` None: nothing kept (a `pair.reject` sealed for a phone that is not paired).
    pub fn new(record: R, store: Option<RecordStore<R>>) -> Option<FrameSession<R>> {
        let keys = record.keys()?;
        Some(FrameSession { record, keys, store })
    }

    pub fn record(&self) -> &R {
        &self.record
    }

    /// The frame's JSON text for one message's bytes; the next counter is on disk before the frame exists.
    pub fn seal(&mut self, message: &[u8]) -> Result<String, Failure> {
        let mut next = self.record.clone();
        next.set_next(next.next() + 1);
        if let Some(store) = &self.store {
            store.save(&next).map_err(Failure::Store)?;
        }
        let frame = seal_frame(&self.keys, self.record.next(), message, None)?;
        self.record = next;
        Ok(frame.json())
    }

    /// Opens a frame (a refusal, or the store's failure: then nothing is handed on).
    pub fn open(&mut self, json: &[u8]) -> Result<Envelope, Failure> {
        let current = self.record.clone();
        let store = self.store.clone();
        let mut receiver = FrameReceiver::new(self.keys.clone(), self.record.window().clone(), |window: &ReplayWindow| {
            let mut next = current.clone();
            next.set_window(window.clone());
            match &store {
                Some(store) => store.save(&next),
                None => Ok(()),
            }
        });
        let message = receiver.receive(json)?;
        self.record.set_window(receiver.window().clone());
        Ok(parse_message(&message)?)
    }

}

impl PairingSession {
    /// The phone's `push.prefs`, on disk before it counts.
    pub fn set_push(&mut self, prefs: PushPrefs) -> Result<(), String> {
        let mut next = self.record.clone();
        next.push = Some(prefs);
        if let Some(store) = &self.store {
            store.save(&next)?;
        }
        self.record = next;
        Ok(())
    }
}
