//! Windows' DPAPI under the user (`CryptProtectData`): bytes only this Windows account on this computer opens. A copy of
//! the file — a backup, another account, the disk read from another system — opens nothing; a program running as the
//! person can still ask Windows to open it, as it can read Credential Manager.

use std::ptr::{null, null_mut};

use windows_sys::Win32::Foundation::LocalFree;
use windows_sys::Win32::Security::Cryptography::{CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB};

fn blob(bytes: &[u8]) -> CRYPT_INTEGER_BLOB {
    CRYPT_INTEGER_BLOB { cbData: bytes.len() as u32, pbData: bytes.as_ptr() as *mut u8 }
}

/// The out blob copied and its memory given back to Windows.
fn take(out: CRYPT_INTEGER_BLOB) -> Vec<u8> {
    if out.pbData.is_null() {
        return Vec::new();
    }
    // SAFETY: Windows filled `out` with `cbData` bytes it allocated with LocalAlloc.
    let bytes = unsafe { std::slice::from_raw_parts(out.pbData, out.cbData as usize) }.to_vec();
    unsafe { LocalFree(out.pbData as _) };
    bytes
}

pub fn protect(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let input = blob(bytes);
    let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: null_mut() };
    // SAFETY: the input outlives the call; the output is taken and freed below.
    if unsafe { CryptProtectData(&input, null(), null(), null(), null(), CRYPTPROTECT_UI_FORBIDDEN, &mut out) } == 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    Ok(take(out))
}

/// None — not this account's, or changed.
pub fn unprotect(bytes: &[u8]) -> Option<Vec<u8>> {
    let input = blob(bytes);
    let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: null_mut() };
    // SAFETY: as in `protect`.
    if unsafe { CryptUnprotectData(&input, null_mut(), null(), null(), null(), CRYPTPROTECT_UI_FORBIDDEN, &mut out) } == 0 {
        return None;
    }
    Some(take(out))
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_what_was_sealed_opens() {
        let sealed = super::protect(b"session keys").unwrap();
        assert!(!sealed.windows(12).any(|w| w == b"session keys"), "not in the clear");
        assert_eq!(super::unprotect(&sealed).as_deref(), Some(&b"session keys"[..]));
        let mut changed = sealed.clone();
        let last = changed.len() - 1;
        changed[last] ^= 1;
        assert_eq!(super::unprotect(&changed), None);
        assert_eq!(super::unprotect(b"plain"), None);
    }
}
