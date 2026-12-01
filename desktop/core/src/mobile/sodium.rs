//! The part of libsodium the mobile protocol uses, in pure Rust (the Mac's `Libsodium.swift` calls libsodium itself):
//! every byte is what the phone and the test vectors expect, which `mobile::tests` checks case by case.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use x25519_dalek::{PublicKey, StaticSecret};

pub const KEY_BYTES: usize = 32;
/// `crypto_box_SEALBYTES`: the ephemeral key and the MAC.
pub const SEAL_BYTES: usize = 48;
/// `crypto_aead_xchacha20poly1305_ietf_NPUBBYTES`.
pub const NONCE_BYTES: usize = 24;
/// `crypto_aead_xchacha20poly1305_ietf_ABYTES`.
pub const TAG_BYTES: usize = 16;

pub fn random(count: usize) -> Vec<u8> {
    let mut out = vec![0u8; count];
    if count > 0 {
        getrandom::getrandom(&mut out).expect("the system's random numbers");
    }
    out
}

/// BLAKE2b (`crypto_generichash`) with a 16…64-byte output, keyed when `key` is given and not empty.
pub fn hash(length: usize, message: &[u8], key: Option<&[u8]>) -> Vec<u8> {
    let mut params = blake2b_simd::Params::new();
    params.hash_length(length);
    if let Some(key) = key.filter(|k| !k.is_empty()) {
        params.key(key);
    }
    params.hash(message).as_bytes().to_vec()
}

fn array(bytes: &[u8]) -> Option<[u8; KEY_BYTES]> {
    bytes.try_into().ok()
}

pub fn is_zero(bytes: &[u8]) -> bool {
    bytes.iter().fold(0u8, |acc, b| acc | b) == 0
}

/// `crypto_kx_keypair`.
pub fn kx_key_pair() -> (Vec<u8>, Vec<u8>) {
    let secret = random(KEY_BYTES);
    let public = public_key(&secret).expect("32 bytes");
    (public, secret)
}

/// `crypto_kx_seed_keypair`: the secret key is BLAKE2b-256 of the seed.
pub fn kx_key_pair_from_seed(seed: &[u8]) -> Option<(Vec<u8>, Vec<u8>)> {
    if seed.len() != KEY_BYTES {
        return None;
    }
    let secret = hash(KEY_BYTES, seed, None);
    Some((public_key(&secret)?, secret))
}

/// The X25519 public key of a secret key (`crypto_scalarmult_base`).
pub fn public_key(secret_key: &[u8]) -> Option<Vec<u8>> {
    let secret = StaticSecret::from(array(secret_key)?);
    Some(PublicKey::from(&secret).to_bytes().to_vec())
}

/// X25519. None when a key has the wrong length or the result is all zero (a low-order point).
pub fn scalar_mult(secret_key: &[u8], public_key: &[u8]) -> Option<Vec<u8>> {
    let secret = StaticSecret::from(array(secret_key)?);
    let shared = secret.diffie_hellman(&PublicKey::from(array(public_key)?));
    let bytes = shared.to_bytes();
    (!is_zero(&bytes)).then(|| bytes.to_vec())
}

/// `crypto_kx_server_session_keys` / `crypto_kx_client_session_keys`: `(rx, tx)`; None when the other key is refused.
pub fn kx_session_keys(server: bool, public_key: &[u8], secret_key: &[u8], other: &[u8]) -> Option<(Vec<u8>, Vec<u8>)> {
    if public_key.len() != KEY_BYTES || other.len() != KEY_BYTES {
        return None;
    }
    let q = scalar_mult(secret_key, other)?;
    let (client, server_key) = if server { (other, public_key) } else { (public_key, other) };
    let keys = hash(64, &[q.as_slice(), client, server_key].concat(), None);
    let (first, second) = (keys[..32].to_vec(), keys[32..].to_vec());
    Some(if server { (second, first) } else { (first, second) })
}

/// `crypto_box_seal_open`.
pub fn seal_open(sealed: &[u8], public_key: &[u8], secret_key: &[u8]) -> Option<Vec<u8>> {
    if sealed.len() < SEAL_BYTES || public_key.len() != KEY_BYTES {
        return None;
    }
    let secret = crypto_box::SecretKey::from(array(secret_key)?);
    if secret.public_key().as_bytes().as_slice() != public_key {
        return None;
    }
    // libsodium refuses an ephemeral key whose shared secret is all zero.
    scalar_mult(secret_key, &sealed[..KEY_BYTES])?;
    secret.unseal(sealed).ok()
}

/// `crypto_box_seal`: what the phone does with `pair.request`; here for the tests.
pub fn seal(message: &[u8], public_key: &[u8]) -> Option<Vec<u8>> {
    let public = crypto_box::PublicKey::from(array(public_key)?);
    public.seal(&mut crypto_box::aead::OsRng, message).ok()
}

pub fn aead_encrypt(message: &[u8], ad: &[u8], nonce: &[u8], key: &[u8]) -> Vec<u8> {
    assert!(nonce.len() == NONCE_BYTES && key.len() == KEY_BYTES);
    XChaCha20Poly1305::new(key.into())
        .encrypt(XNonce::from_slice(nonce), Payload { msg: message, aad: ad })
        .expect("XChaCha20-Poly1305 seals any length the protocol allows")
}

pub fn aead_decrypt(ciphertext: &[u8], ad: &[u8], nonce: &[u8], key: &[u8]) -> Option<Vec<u8>> {
    if ciphertext.len() < TAG_BYTES || nonce.len() != NONCE_BYTES || key.len() != KEY_BYTES {
        return None;
    }
    XChaCha20Poly1305::new(key.into()).decrypt(XNonce::from_slice(nonce), Payload { msg: ciphertext, aad: ad }).ok()
}

/// `sodium_pad`: ISO/IEC 7816-4 to the next multiple of `block_size` (a whole block more when it fits exactly).
pub fn pad(message: &[u8], block_size: usize) -> Option<Vec<u8>> {
    if block_size == 0 {
        return None;
    }
    let length = message.len() + (block_size - message.len() % block_size);
    let mut out = Vec::with_capacity(length);
    out.extend_from_slice(message);
    out.push(0x80);
    out.resize(length, 0);
    Some(out)
}

/// `sodium_unpad`: None on bad padding (no `0x80` after the zeros in the last block).
pub fn unpad(padded: &[u8], block_size: usize) -> Option<Vec<u8>> {
    if padded.is_empty() || block_size == 0 || padded.len() < block_size {
        return None;
    }
    let tail_start = padded.len() - block_size;
    for index in (tail_start..padded.len()).rev() {
        match padded[index] {
            0 => continue,
            0x80 => return Some(padded[..index].to_vec()),
            _ => return None,
        }
    }
    None
}

/// Constant time for equal lengths; different lengths are simply unequal.
pub fn equal(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// base64url without padding, as libsodium writes it.
pub fn base64url(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// None on anything that is not base64url without padding, including leftover bits that are not zero.
pub fn from_base64url(text: &str) -> Option<Vec<u8>> {
    if !text.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_') {
        return None;
    }
    URL_SAFE_NO_PAD.decode(text).ok()
}
