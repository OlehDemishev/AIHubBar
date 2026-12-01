//! Bytes and text (protocol README «Encoding»): hex, the limits on names, JSON in as the phone's JavaScript reads it
//! and JSON out as `JSON.stringify` writes it (the Mac's `MobileEncoding.swift`).

use serde_json::Value;

use super::{Refusal, MAX_SAFE_INTEGER};

pub fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(DIGITS[(byte >> 4) as usize] as char);
        out.push(DIGITS[(byte & 0x0F) as usize] as char);
    }
    out
}

/// Lowercase hex only; None otherwise.
pub fn unhex(text: &str) -> Option<Vec<u8>> {
    let bytes = text.as_bytes();
    if bytes.len() % 2 != 0 {
        return None;
    }
    let nibble = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    };
    bytes.chunks(2).map(|pair| Some(nibble(pair[0])? << 4 | nibble(pair[1])?)).collect()
}

pub fn is_lower_hex(text: &str, count: usize) -> bool {
    text.len() == count && unhex(text).is_some()
}

pub fn u64be(value: i64) -> [u8; 8] {
    (value as u64).to_be_bytes()
}

/// Names, models, app versions: not empty after trimming, at most 128 UTF-8 bytes, no control characters.
pub const TEXT_MAX_BYTES: usize = 128;

pub fn text_fits(text: &str) -> bool {
    !text.trim().is_empty() && text.len() <= TEXT_MAX_BYTES && !text.chars().any(|c| (c as u32) <= 0x1F || c as u32 == 0x7F)
}

/// Every character is ASCII and passes `allowed`, and the count is in `lengths`.
pub fn ascii(text: &str, lengths: std::ops::RangeInclusive<usize>, allowed: impl Fn(u8) -> bool) -> bool {
    lengths.contains(&text.len()) && text.bytes().all(|c| c < 0x80 && allowed(c))
}

/// `^[A-Za-z0-9._:|-]{1,128}$`
pub fn is_id(text: &str) -> bool {
    ascii(text, 1..=128, |c| c.is_ascii_alphanumeric() || b"._:|-".contains(&c))
}

/// A whole number within ±(2⁵³ − 1) (JavaScript's `Number.isSafeInteger`); `1.0` is one too.
pub fn safe_integer(value: &Value) -> Option<i64> {
    if let Some(n) = value.as_i64() {
        return (n.abs() <= MAX_SAFE_INTEGER).then_some(n);
    }
    let n = value.as_f64()?;
    (n.trunc() == n && n.abs() <= MAX_SAFE_INTEGER as f64).then_some(n as i64)
}

/// UTF-8 JSON text; `shape` on anything else.
pub fn parse_json(bytes: &[u8]) -> Result<Value, Refusal> {
    if bytes.contains(&0) {
        return Err(Refusal::Shape);
    }
    serde_json::from_slice(bytes).map_err(|_| Refusal::Shape)
}

/// JSON the hub writes: fields in the order given, text as JavaScript's `JSON.stringify` writes it. What is sealed is
/// exactly these bytes.
#[derive(Debug, Clone)]
pub enum Out {
    Null,
    Bool(bool),
    Integer(i64),
    /// A whole number is written without a fraction, as JavaScript writes it.
    Number(f64),
    String(String),
    Array(Vec<Out>),
    Object(Vec<(String, Out)>),
}

impl Out {
    pub fn str(text: impl Into<String>) -> Out {
        Out::String(text.into())
    }

    pub fn object(fields: Vec<(&str, Out)>) -> Out {
        Out::Object(fields.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
    }

    pub fn text(&self) -> String {
        let mut out = String::new();
        self.write(&mut out);
        out
    }

    pub fn bytes(&self) -> Vec<u8> {
        self.text().into_bytes()
    }

    fn write(&self, out: &mut String) {
        match self {
            Out::Null => out.push_str("null"),
            Out::Bool(value) => out.push_str(if *value { "true" } else { "false" }),
            Out::Integer(value) => out.push_str(&value.to_string()),
            Out::Number(value) => {
                if value.is_finite() && value.round() == *value && value.abs() <= MAX_SAFE_INTEGER as f64 {
                    out.push_str(&(*value as i64).to_string());
                } else if value.is_finite() {
                    out.push_str(&value.to_string());
                } else {
                    out.push_str("null");
                }
            }
            Out::String(value) => quote(value, out),
            Out::Array(items) => {
                out.push('[');
                for (index, item) in items.iter().enumerate() {
                    if index > 0 {
                        out.push(',');
                    }
                    item.write(out);
                }
                out.push(']');
            }
            Out::Object(fields) => {
                out.push('{');
                for (index, (key, value)) in fields.iter().enumerate() {
                    if index > 0 {
                        out.push(',');
                    }
                    quote(key, out);
                    out.push(':');
                    value.write(out);
                }
                out.push('}');
            }
        }
    }
}

fn quote(text: &str, out: &mut String) {
    out.push('"');
    for c in text.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}
