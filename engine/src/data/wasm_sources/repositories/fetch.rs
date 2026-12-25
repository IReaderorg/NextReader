use super::{
    Deserialize, HttpTransport, INVALID, LIMIT, NETWORK, NetworkPolicy, SIGNATURE, STALE,
    STORAGE, address, hex, icons, is_valid_source_id, preferences::{self, Saved}, random,
    sha256_hex, source_guard, source_write_guard, validate_public_https_url,
};
use super::super::{MAX_REPO_INDEX_BYTES, download_package};
use nextreader_source_host::http::RawHttpResponse;
use ring::signature::{ED25519, UnparsedPublicKey};
use std::{
    collections::{BTreeSet, VecDeque},
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const TTL: Duration = Duration::from_secs(300);
const MAX_INDEXES: usize = 6;
static CACHE: Mutex<VecDeque<Arc<Index>>> = Mutex::new(VecDeque::new());
static FETCHES: [Mutex<()>; 8] = [const { Mutex::new(()) }; 8];

// Keep raw bytes and response validators in memory only. Persist just the
// signed high-water mark, digest and package ownership with the user's pins.
pub(super) struct Index {
    scope: String,
    pub policy: Saved,
    issued: Instant,
    pub nonce: String,
    pub bytes: Arc<[u8]>,
    digest: String,
    validator: Option<(String, String)>,
    pub unchanged: bool,
    pub sequence: Option<i64>,
    expires: Option<i64>,
}

fn now() -> Result<i64, String> {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|t| t.as_secs() as i64).map_err(|_| STALE.into())
}

fn scope(dir: &str, url: &str) -> String {
    sha256_hex(format!("{dir}\0{url}").as_bytes())
}

pub(super) fn revoke(dir: &str, url: &str) {
    let key = scope(dir, url);
    if let Ok(mut cache) = CACHE.lock() {
        cache.retain(|entry| entry.scope != key);
    }
}

fn cached(dir: &str, saved: &Saved) -> Result<Option<Arc<Index>>, String> {
    let key = scope(dir, &saved.url);
    let cache = CACHE.lock().map_err(|_| STORAGE)?;
    Ok(cache.iter().find(|index| {
        index.scope == key && index.policy.policy == saved.policy
            && (saved.policy.public_key.is_none()
                || (saved.sequence == index.sequence && saved.digest.as_ref() == Some(&index.digest)))
    }).cloned())
}

// The caller takes the installation read or write guard. Never fetch over
// the network while committing packages or validating a release receipt.
pub(super) fn current(dir: &str, url: &str) -> Result<Arc<Index>, String> {
    let saved = preferences::load(dir, &address(url)?)?;
    let index = cached(dir, &saved)?.ok_or(STALE)?;
    let timestamp = now()?;
    if index.issued.elapsed() > TTL || index.expires.is_some_and(|expiry| expiry <= timestamp) {
        return Err(STALE.into());
    }
    Ok(index)
}

pub fn current_index(dir: &str, url: &str, digest: &str) -> Result<(), String> {
    if current(dir, url)?.digest != digest {
        return Err(STALE.into());
    }
    Ok(())
}

#[derive(Deserialize)]
struct Package {
    id: String,
}

#[derive(Deserialize)]
struct Envelope {
    repository_url: String,
    repo_version: u32,
    sequence: i64,
    expires_at: i64,
    #[serde(default)]
    sources: Vec<Package>,
    #[serde(default)]
    releases: Vec<Package>,
}

impl Envelope {
    fn check(&self, primary: &str) -> Result<Vec<String>, String> {
        if self.repository_url != primary || self.repo_version != 1 || self.sequence <= 0
            || self.sources.len() + self.releases.len() > 500
        {
            return Err(INVALID.into());
        }
        if self.expires_at <= now()? {
            return Err(STALE.into());
        }
        let mut ids = BTreeSet::new();
        for package in self.sources.iter().chain(&self.releases) {
            if !is_valid_source_id(&package.id) {
                return Err(INVALID.into());
            }
            ids.insert(package.id.clone());
        }
        Ok(ids.into_iter().collect())
    }
}

fn signed(primary: &str, address: &str, key: &str, bytes: &[u8]) -> Result<Envelope, String> {
    let raw = download_package(&format!("{address}.sig"), 130).map_err(|_| SIGNATURE)?;
    let text = std::str::from_utf8(&raw).map_err(|_| SIGNATURE)?;
    let text = text.strip_suffix("\r\n").or_else(|| text.strip_suffix('\n')).unwrap_or(text);
    let signature = hex::<64>(text).ok_or(SIGNATURE)?;
    let public = hex::<32>(key).ok_or(SIGNATURE)?;
    UnparsedPublicKey::new(&ED25519, public).verify(bytes, &signature).map_err(|_| SIGNATURE)?;
    let envelope: Envelope = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    // Validate the signed source projection before advancing the replay floor.
    // A plugins-only index need not supply source rows.
    if !envelope.sources.is_empty() || !envelope.releases.is_empty() {
        super::releases::parse(bytes, primary)?;
    }
    Ok(envelope)
}

fn conditional(response: &RawHttpResponse) -> Option<(String, String)> {
    let header = |name: &str| {
        let mut matches = response.headers.iter().filter(|(k, _)| k.eq_ignore_ascii_case(name));
        let (_, value) = matches.next()?;
        (matches.next().is_none() && value.len() <= 256
            && value.bytes().all(|b| (32..=126).contains(&b))).then_some(value)
    };
    if let Some(tag) = header("etag") {
        let quoted = tag.strip_prefix("W/").unwrap_or(tag);
        if quoted.len() >= 2 && quoted.starts_with('"') && quoted.ends_with('"')
            && !quoted[1..quoted.len() - 1].contains('"')
        {
            return Some(("If-None-Match".into(), tag.clone()));
        }
    }
    header("last-modified").filter(|s| s.len() == 29 && s.ends_with(" GMT"))
        .map(|s| ("If-Modified-Since".into(), s.clone()))
}

fn request(address: &str, validator: Option<&(String, String)>) -> Result<RawHttpResponse, String> {
    let url = validate_public_https_url(address).map_err(|_| INVALID)?;
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| INVALID)?;
    let policy = NetworkPolicy::strict(vec![origin]);
    let target = policy.validate_request_url(url.as_str(), false).map_err(|_| INVALID)?;
    let mut headers = vec![("Accept".into(), "application/json".into())];
    if let Some(header) = validator {
        headers.push(header.clone());
    }
    icons::TRANSPORT.send_once(
        &target, "GET", &headers, None, Duration::from_secs(20), MAX_REPO_INDEX_BYTES,
    ).map_err(|_| NETWORK.into())
}

pub(super) fn fetch(dir: &str, url: &str) -> Result<Arc<Index>, String> {
    let url = address(url)?;
    let scope = scope(dir, &url);
    let slot = hex::<32>(&scope).ok_or(INVALID)?[0] as usize % FETCHES.len();
    let _slot = FETCHES[slot].try_lock().map_err(|_| "repository.busy")?;
    let (saved, previous) = {
        let _guard = source_guard();
        let saved = preferences::load(dir, &url)?;
        let previous = cached(dir, &saved)?;
        (saved, previous)
    };
    let address = saved.policy.mirror_url.as_deref().unwrap_or(&url);
    let validator = previous.as_ref().and_then(|old| old.validator.as_ref());
    let response = request(address, validator)?;
    let (bytes, validator, signature) = match response.status {
        304 if validator.is_some() && response.body.is_empty() => {
            let old = previous.as_ref().ok_or(STALE)?;
            let envelope = old.sequence.map(|_| serde_json::from_slice::<Envelope>(&old.bytes))
                .transpose().map_err(|_| INVALID)?;
            (Arc::clone(&old.bytes), old.validator.clone(), envelope)
        }
        200 if !response.body.is_empty() && response.body.len() <= MAX_REPO_INDEX_BYTES => {
            let signature = saved.policy.public_key.as_deref().map(|key| {
                signed(&url, address, key, &response.body)
            }).transpose()?;
            let validator = conditional(&response);
            (Arc::from(response.body), validator, signature)
        }
        200 => return Err(LIMIT.into()),
        _ => return Err(NETWORK.into()),
    };
    let digest = sha256_hex(&bytes);
    let _guard = source_write_guard();
    if preferences::load(dir, &url)?.policy != saved.policy {
        return Err(STALE.into());
    }
    if let Some(envelope) = &signature {
        let protected = envelope.check(&url)?;
        preferences::accept(dir, &saved, envelope.sequence, &digest, protected)?;
    } else if saved.policy.public_key.is_some() {
        return Err(SIGNATURE.into());
    }
    let index = Arc::new(Index {
        scope, policy: saved, issued: Instant::now(), nonce: random()?,
        unchanged: previous.as_ref().is_some_and(|old| old.digest == digest),
        digest, bytes, validator,
        sequence: signature.as_ref().map(|s| s.sequence),
        expires: signature.map(|s| s.expires_at),
    });
    let mut cache = CACHE.lock().map_err(|_| STORAGE)?;
    cache.retain(|old| old.scope != index.scope);
    if cache.len() >= MAX_INDEXES {
        cache.pop_front();
    }
    cache.push_back(Arc::clone(&index));
    Ok(index)
}

pub fn index_bytes(dir: &str, url: &str) -> Result<Vec<u8>, String> {
    Ok(fetch(dir, url)?.bytes.to_vec())
}
