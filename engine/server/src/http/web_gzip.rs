//! Optional precompressed variants of fixed Flutter bundle members.
//! All other paths retain their existing response, including the SPA fallback.
use super::{Headers, Response, ServerState, content_type, file_response};
use nextreader_engine::data::ownership::{link, open_single};
use nextreader_source_host::runtime::sha256_hex;
use std::{fs::OpenOptions, io::Read, path::Path};

const MAX_SOURCE: u64 = 32 * 1024 * 1024;
const MAX_GZIP: u64 = 8 * 1024 * 1024;

pub(super) enum Variant {
    Ordinary,
    Identity,
    Gzip,
}

impl Variant {
    pub(super) fn fields(&self) -> &'static str {
        match self {
            Self::Ordinary => "Vary: Origin\r\n",
            Self::Identity => "Vary: Origin, Accept-Encoding\r\n",
            Self::Gzip => "Vary: Origin, Accept-Encoding\r\nContent-Encoding: gzip\r\n",
        }
    }
}

fn public(name: &str) -> bool {
    matches!(name, "main.dart.js" | "flutter_bootstrap.js" | "flutter.js")
        || matches!(
            name.rsplit_once('/'),
            Some((
                "canvaskit" | "canvaskit/chromium" | "canvaskit/webparagraph",
                "canvaskit.js" | "canvaskit.wasm"
            ))
        )
}

fn quality(weight: &str) -> Option<u16> {
    let (param, value) = weight.trim().split_once('=')?;
    if !param.trim().eq_ignore_ascii_case("q") {
        return None;
    }
    let value = value.trim();
    let (integer, decimals) = value.split_once('.').unwrap_or((value, ""));
    if decimals.len() > 3 || !decimals.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    match integer {
        "1" if decimals.bytes().all(|b| b == b'0') => Some(1000),
        "0" => Some(
            decimals
                .bytes()
                .zip([100, 10, 1])
                .map(|(b, unit)| u16::from(b - b'0') * unit)
                .sum(),
        ),
        _ => None,
    }
}

/// Prefer the smaller representation on ties. Treat malformed weights as zero,
/// and honor the most restrictive occurrence of any repeated coding.
fn preferences(accept: &str) -> (bool, bool) {
    let (mut gzip, mut identity, mut wildcard) = (None, None, None);
    for value in accept.split(',') {
        let (coding, weight) = value.split_once(';').map_or((value, 1000), |(key, attr)| {
            (key, quality(attr).unwrap_or(0))
        });
        let slot: &mut Option<u16> = match coding.trim().to_ascii_lowercase().as_str() {
            "gzip" | "x-gzip" => &mut gzip,
            "identity" => &mut identity,
            "*" => &mut wildcard,
            _ => continue,
        };
        *slot = Some(slot.unwrap_or(weight).min(weight));
    }
    let gzip = gzip.or(wildcard).unwrap_or(0);
    (
        gzip > 0 && gzip >= identity.unwrap_or(0),
        identity.map_or(wildcard != Some(0), |weight| weight > 0),
    )
}

fn read(path: &Path, max: u64) -> Option<Vec<u8>> {
    let mut file = open_single(path, OpenOptions::new().read(true)).ok()?;
    let size = file.metadata().ok()?.len();
    if size == 0 || size > max {
        return None;
    }
    let mut bytes = vec![0; size as usize];
    file.read_exact(&mut bytes).ok()?;
    (file.read(&mut [0]).ok()? == 0).then_some(bytes)
}

fn compressed(state: &ServerState, dir: &Path, name: &str, path: &Path) -> Option<Vec<u8>> {
    if link(&dir.symlink_metadata().ok()?) {
        return None;
    }
    let config = &state.config;
    let dir = dir.canonicalize().ok()?;
    let web = config.web_root.as_ref()?.canonicalize().ok()?;
    let profile = config.data_dir.canonicalize().ok()?;
    if path != web.join(name)
        || [web, profile]
            .iter()
            .any(|root| dir.starts_with(root) || root.starts_with(&dir))
    {
        return None;
    }
    let record = dir.join(format!("{}.nrgz", name.replace('/', "-")));
    let mut bytes = read(&record, MAX_GZIP + 256)?;
    let offset = bytes.iter().take(256).position(|b| *b == b'\n')? + 1;
    let (header, payload) = bytes.split_at(offset);
    if payload.len() as u64 > MAX_GZIP || !payload.starts_with(b"\x1f\x8b\x08") {
        return None;
    }
    let raw = read(path, MAX_SOURCE)?;
    let expected = format!(
        "nextreader.web.gzip.v1 {} {}\n",
        sha256_hex(&raw),
        sha256_hex(payload)
    );
    if header != expected.as_bytes() || payload.len() >= raw.len() {
        return None;
    }
    bytes.drain(..offset);
    Some(bytes)
}

pub(super) fn serve(
    state: &ServerState,
    headers: &Headers,
    uri: &str,
    path: &Path,
) -> Option<Response> {
    let dir = state.config.web_gzip_dir.as_deref()?;
    let name = uri.strip_prefix('/')?;
    if !public(name) {
        return None;
    }
    let (gzip, identity) = preferences(headers.accept_encoding.as_deref().unwrap_or_default());
    if gzip
        && !headers.no_transform
        && state.lan_tls.is_none()
        && let Some(data) = compressed(state, dir, name, path)
    {
        let mut response = Response::bytes(200, "OK", content_type(path), data);
        response.variant = Variant::Gzip;
        return Some(response);
    }
    let mut response = if identity {
        file_response(path)
    } else {
        Response::text(406, "Not Acceptable", "no acceptable representation")
    };
    response.variant = Variant::Identity;
    Some(response)
}

#[cfg(test)]
mod tests {
    use super::preferences;
    #[test]
    fn coding_quality_and_wildcards() {
        for (request, allowed) in [
            ("", (false, true)),
            ("gzip;q=1.000, identity;q=1", (true, true)),
            ("gzip;q=0.010", (true, true)),
            ("gzip; q=1.001, *", (false, true)),
            ("gzip; q=0.0001", (false, true)),
            ("*;q=0", (false, false)),
            ("gzip, *;q=0", (true, false)),
            ("identity, *;q=0", (false, true)),
            ("GZIP, gzip;q=0", (false, true)),
            ("gzip;q=0.2, identity;q=0.95", (false, true)),
        ] {
            assert_eq!(preferences(request), allowed, "{request}");
        }
    }
}
