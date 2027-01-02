//! The hub's long-term key and ids (the Mac's `MobileIdentity.swift`): the secret key in Windows' Credential Manager
//! («ClaudePult mobile hub», DPAPI under the user), like every secret of the app; where there is no key store yet
//! (Linux, the Mac build for developing this one) a 0600 file `hub-key` beside the pairings. The device and computer
//! ids in `hub.json`. A debug build keeps its own (`Mobile-debug`, «… (debug)»).

use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use super::encoding::{hex, is_lower_hex};
use super::hub::HubIdentity;
use super::pairing::KeyPair;
use super::sodium;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    /// A key is stored but can't be read: never replaced by a new one, that would break every pairing.
    KeyUnreadable,
    Write(String),
}

#[derive(Serialize, Deserialize)]
struct Ids {
    device: String,
    computer: String,
}

pub fn credential_name() -> &'static str {
    if cfg!(debug_assertions) { "ClaudePult mobile hub (debug)" } else { "ClaudePult mobile hub" }
}

/// This hub's identity, made on the first call and read back afterwards.
pub fn load() -> Result<HubIdentity, Failure> {
    load_in(&super::folder(), crate::keys::available())
}

/// `use_credentials` false: the key is a file in `folder` (no key store on this system; the tests).
pub fn load_in(folder: &Path, use_credentials: bool) -> Result<HubIdentity, Failure> {
    let keys = if use_credentials {
        match crate::keys::look_up_credential(credential_name()).map_err(|_| Failure::KeyUnreadable)? {
            Some(text) => pair_of(&text)?,
            None => {
                let keys = KeyPair::generate();
                crate::keys::save_credential(credential_name(), &sodium::base64url(&keys.secret_key)).map_err(|e| Failure::Write(e.to_string()))?;
                keys
            }
        }
    } else {
        let path = folder.join("hub-key");
        match fs::read_to_string(&path) {
            Ok(text) => pair_of(text.trim())?,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                let keys = KeyPair::generate();
                write_private(&path, sodium::base64url(&keys.secret_key).as_bytes()).map_err(|e| Failure::Write(e.to_string()))?;
                keys
            }
            Err(_) => return Err(Failure::KeyUnreadable),
        }
    };
    let ids = ids(folder)?;
    Ok(HubIdentity { device: ids.device, computer: ids.computer, keys })
}

fn pair_of(text: &str) -> Result<KeyPair, Failure> {
    sodium::from_base64url(text).and_then(|secret| KeyPair::from_secret_key(&secret)).ok_or(Failure::KeyUnreadable)
}

/// A UUID as AI Hub Bar and the helper make them (any case).
pub fn is_uuid(text: &str) -> bool {
    let parts: Vec<&str> = text.split('-').collect();
    parts.len() == 5
        && parts.iter().zip([8, 4, 4, 4, 12]).all(|(part, length)| part.len() == length && part.bytes().all(|c| c.is_ascii_hexdigit()))
}

fn new_uuid() -> String {
    let mut bytes = sodium::random(16);
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    let text = hex(&bytes).to_uppercase();
    format!("{}-{}-{}-{}-{}", &text[..8], &text[8..12], &text[12..16], &text[16..20], &text[20..])
}

/// Made once; read back afterwards.
fn ids(folder: &Path) -> Result<Ids, Failure> {
    let path = folder.join("hub.json");
    if let Some(ids) = fs::read(&path).ok().and_then(|bytes| serde_json::from_slice::<Ids>(&bytes).ok()) {
        if is_lower_hex(&ids.device, 16) && is_uuid(&ids.computer) {
            return Ok(ids);
        }
    }
    let ids = Ids { device: hex(&sodium::random(8)), computer: new_uuid() };
    fs::create_dir_all(folder).map_err(|e| Failure::Write(e.to_string()))?;
    fs::write(&path, serde_json::to_vec(&ids).unwrap_or_default()).map_err(|e| Failure::Write(e.to_string()))?;
    Ok(ids)
}

/// The relay took a new device id for this computer (its own was taken there): kept for every later code.
pub fn replace_device(device: &str) -> Result<(), Failure> {
    replace_device_in(&super::folder(), device)
}

pub fn replace_device_in(folder: &Path, device: &str) -> Result<(), Failure> {
    if !is_lower_hex(device, 16) {
        return Err(Failure::Write("not a device id".into()));
    }
    let kept = ids(folder)?;
    let next = Ids { device: device.to_owned(), computer: kept.computer };
    fs::write(folder.join("hub.json"), serde_json::to_vec(&next).unwrap_or_default()).map_err(|e| Failure::Write(e.to_string()))
}

fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() {
        fs::create_dir_all(folder)?;
    }
    #[cfg(unix)]
    {
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let mut file = fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)?;
        file.write_all(bytes)?;
        file.sync_all()
    }
    #[cfg(not(unix))]
    {
        fs::write(path, bytes)
    }
}

/// The QR code of `text` as SVG, error correction M as on the Mac, with its quiet zone.
pub fn qr_svg(text: &str) -> Option<String> {
    let code = qrcode::QrCode::with_error_correction_level(text.as_bytes(), qrcode::EcLevel::M).ok()?;
    let svg = code
        .render::<qrcode::render::svg::Color>()
        .min_dimensions(220, 220)
        .dark_color(qrcode::render::svg::Color("#000000"))
        .light_color(qrcode::render::svg::Color("#ffffff"))
        .build();
    // Without the XML prolog: it goes into the page as markup.
    Some(svg.find("<svg").map(|start| svg[start..].to_owned()).unwrap_or(svg))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_identity_is_made_once_and_read_back() {
        let folder = std::env::temp_dir().join(format!("claudepult-mobile-identity-{}", sodium::base64url(&sodium::random(6))));
        let first = load_in(&folder, false).unwrap();
        assert!(is_lower_hex(&first.device, 16) && is_uuid(&first.computer), "{} {}", first.device, first.computer);
        let again = load_in(&folder, false).unwrap();
        assert_eq!((again.device, again.computer, again.keys), (first.device, first.computer, first.keys));
        fs::write(folder.join("hub-key"), "not a key").unwrap();
        assert_eq!(load_in(&folder, false).err(), Some(Failure::KeyUnreadable));
        let _ = fs::remove_dir_all(folder);
    }

    #[test]
    fn a_pairing_url_makes_a_qr_code() {
        let svg = qr_svg("aihubbar://pair?v=1&h=0123456789abcdef&k=qy_KMomDIsII-y2rUEi9Q8NVxkMPWIiXy1dJYc-pgG8").unwrap();
        assert!(svg.starts_with("<svg") && svg.contains("#000000"));
    }
}
