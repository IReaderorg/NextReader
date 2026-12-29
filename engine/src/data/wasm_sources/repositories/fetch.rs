use super::super::{MAX_REPO_INDEX_BYTES, download_package};
use super::{
    HttpTransport, INVALID, LIMIT, NETWORK, NetworkPolicy, SIGNATURE, STALE, STORAGE, address, hex,
    icons,
    preferences::{self, Saved},
    random, sha256_hex, source_guard, source_write_guard, validate_public_https_url,
};
use groups::Groups;
use omnira_source_host::http::RawHttpResponse;
use omnira_source_host::repository::releases::{SignedIndex, verify_signature};
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

mod groups;
#[cfg(test)]
mod tests;

const TTL: Duration = Duration::from_secs(300);
const MAX_INDEXES: usize = 6;
static CACHE: Mutex<VecDeque<Arc<Index>>> = Mutex::new(VecDeque::new());
static FETCHES: [Mutex<Weak<Flight>>; 8] = [const { Mutex::new(Weak::new()) }; 8];

// Keep the bounded reservation through projection. A lock or removal must
// cancel even an unsigned index whose default policy has no revision.
struct Flight {
    scope: String,
    profile: String,
    cancelled: AtomicBool,
}

impl Flight {
    fn begin(dir: &str, scope: &str) -> Result<Arc<Self>, String> {
        let slot = hex::<32>(scope).ok_or(INVALID)?[0] as usize % FETCHES.len();
        let mut active = FETCHES[slot].try_lock().map_err(|_| "repository.busy")?;
        if active.upgrade().is_some() {
            return Err("repository.busy".into());
        }
        let flight = Arc::new(Self {
            scope: scope.into(),
            profile: sha256_hex(dir.as_bytes()),
            cancelled: AtomicBool::new(false),
        });
        *active = Arc::downgrade(&flight);
        Ok(flight)
    }

    fn cancel(matches: impl Fn(&Self) -> bool) {
        for slot in &FETCHES {
            if let Some(flight) = slot.lock().unwrap_or_else(|e| e.into_inner()).upgrade()
                && matches(&flight)
            {
                flight.cancelled.store(true, Ordering::Release);
            }
        }
    }
}

// Keep raw bytes and response validators in memory only. Persist just the
// signed high-water mark, digest and package ownership with the user's pins.
pub(super) struct Index {
    scope: String,
    pub policy: Saved,
    issued: Instant,
    pub nonce: String,
    pub bytes: Arc<[u8]>,
    groups: Groups,
    digest: String,
    validator: Option<(String, String)>,
    pub unchanged: bool,
    pub sequence: Option<i64>,
    expires: Option<i64>,
}

pub(super) struct CatalogPage<'a> {
    pub raw: &'a [u8],
    pub child_url: Option<&'a str>,
    pub cached_only: bool,
}

impl Index {
    pub fn index_count(&self) -> u32 {
        1 + self.groups.expected as u32
    }

    pub fn partial(&self) -> bool {
        self.groups.partial()
    }

    /// Only fresh, pinned catalogs participate in an installation. The
    /// optional old pages are emitted last so current IDs always win.
    pub fn pages(&self) -> impl Iterator<Item = CatalogPage<'_>> {
        std::iter::once(CatalogPage {
            raw: &self.bytes,
            child_url: None,
            cached_only: false,
        })
        .chain(self.groups.pages())
    }
}

fn now() -> Result<i64, String> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|t| t.as_secs() as i64)
        .map_err(|_| STALE.into())
}

fn scope(dir: &str, url: &str) -> String {
    sha256_hex(format!("{dir}\0{url}").as_bytes())
}

/// Invalidate consent handles in this profile when access is sealed.
pub fn clear_reviews(dir: &str) {
    let profile = sha256_hex(dir.as_bytes());
    Flight::cancel(|flight| flight.profile == profile);
    icons::clear_reviews(dir);
    if let Ok(mut cache) = CACHE.lock() {
        cache.retain(|entry| entry.scope != scope(dir, &entry.policy.url));
    }
}

pub(super) fn revoke(dir: &str, url: &str) {
    let key = scope(dir, url);
    Flight::cancel(|flight| flight.scope == key);
    if let Ok(mut cache) = CACHE.lock() {
        cache.retain(|entry| entry.scope != key);
    }
}

fn cached(dir: &str, saved: &Saved) -> Result<Option<Arc<Index>>, String> {
    let key = scope(dir, &saved.url);
    let cache = CACHE.lock().map_err(|_| STORAGE)?;
    Ok(cache
        .iter()
        .find(|index| {
            index.scope == key
                && index.policy.policy == saved.policy
                && (saved.policy.public_key.is_none()
                    || (saved.sequence == index.sequence
                        && saved.digest.as_ref() == Some(&index.digest)))
        })
        .cloned())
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

fn signed(primary: &str, address: &str, key: &str, bytes: &[u8]) -> Result<SignedIndex, String> {
    let raw = download_package(&format!("{address}.sig"), 130).map_err(|_| SIGNATURE)?;
    verify_signature(primary, key, bytes, &raw)
}

fn conditional(response: &RawHttpResponse) -> Option<(String, String)> {
    let header = |name: &str| {
        let mut matches = response
            .headers
            .iter()
            .filter(|(k, _)| k.eq_ignore_ascii_case(name));
        let (_, value) = matches.next()?;
        (matches.next().is_none()
            && value.len() <= 256
            && value.bytes().all(|b| (32..=126).contains(&b)))
        .then_some(value)
    };
    if let Some(tag) = header("etag") {
        let quoted = tag.strip_prefix("W/").unwrap_or(tag);
        if quoted.len() >= 2
            && quoted.starts_with('"')
            && quoted.ends_with('"')
            && !quoted[1..quoted.len() - 1].contains('"')
        {
            return Some(("If-None-Match".into(), tag.clone()));
        }
    }
    header("last-modified")
        .filter(|s| s.len() == 29 && s.ends_with(" GMT"))
        .map(|s| ("If-Modified-Since".into(), s.clone()))
}

fn request(address: &str, validator: Option<&(String, String)>) -> Result<RawHttpResponse, String> {
    let url = validate_public_https_url(address).map_err(|_| INVALID)?;
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| INVALID)?;
    let policy = NetworkPolicy::strict(vec![origin]);
    let target = policy
        .validate_request_url(url.as_str(), false)
        .map_err(|_| INVALID)?;
    let mut headers = vec![
        ("Accept".into(), "application/json".into()),
        ("Cache-Control".into(), "no-cache".into()),
    ];
    if let Some(header) = validator {
        headers.push(header.clone());
    }
    icons::TRANSPORT
        .send_once(
            &target,
            "GET",
            &headers,
            None,
            Duration::from_secs(20),
            MAX_REPO_INDEX_BYTES,
        )
        .map_err(|_| NETWORK.into())
}

pub(in crate::data) struct Pending {
    index: Arc<Index>,
    signature: Option<SignedIndex>,
    flight: Arc<Flight>,
}

pub(in crate::data) fn fetch(dir: &str, url: &str) -> Result<Pending, String> {
    fetch_with(dir, url, Purpose::Raw, request)
}

pub(super) fn for_review(dir: &str, url: &str) -> Result<Pending, String> {
    // Profile-scoped reviews have always rejected an unbindable artwork
    // scope before repository admission. Raw index and plugin reads use INVALID.
    fetch_with(dir, url, Purpose::Review, request)
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Purpose {
    Review,
    Raw,
}

fn fetch_with(
    dir: &str,
    url: &str,
    purpose: Purpose,
    mut send: impl FnMut(&str, Option<&(String, String)>) -> Result<RawHttpResponse, String>,
) -> Result<Pending, String> {
    let scope = icons::scope(dir, url).ok_or(match purpose {
        Purpose::Review => icons::CONFLICT,
        Purpose::Raw => INVALID,
    })?;
    let url = address(url)?;
    let (saved, previous, flight) = {
        let _guard = source_guard();
        let flight = Flight::begin(dir, &scope)?;
        let saved = preferences::load(dir, &url)?;
        let previous = cached(dir, &saved)?;
        (saved, previous, flight)
    };
    let address = saved.policy.mirror_url.as_deref().unwrap_or(&url);
    // Validators belong to the original address. A fresh branch URL needs
    // its own response body, even if the previous read supplied an ETag.
    let fresh = if saved.managed() || saved.policy.mirror_url.is_some() {
        None
    } else {
        super::branch_request(address)
    };
    let validator = previous
        .as_ref()
        .filter(|_| fresh.is_none())
        .and_then(|old| old.validator.as_ref());
    let response = send(fresh.as_deref().unwrap_or(address), validator)?;
    let (bytes, validator, signature) = match response.status {
        304 if validator.is_some() && response.body.is_empty() => {
            let old = previous.as_ref().ok_or(STALE)?;
            let envelope = old
                .sequence
                .map(|_| serde_json::from_slice::<SignedIndex>(&old.bytes))
                .transpose()
                .map_err(|_| INVALID)?;
            (Arc::clone(&old.bytes), old.validator.clone(), envelope)
        }
        200 if !response.body.is_empty() && response.body.len() <= MAX_REPO_INDEX_BYTES => {
            let signature = saved
                .policy
                .public_key
                .as_deref()
                .map(|key| signed(&url, address, key, &response.body))
                .transpose()?;
            let validator = conditional(&response);
            (Arc::from(response.body), validator, signature)
        }
        200 => return Err(LIMIT.into()),
        _ => return Err(NETWORK.into()),
    };
    let digest = sha256_hex(&bytes);
    if let Some(envelope) = &signature {
        envelope.check(&saved.url)?;
        if saved.sequence.is_some_and(|floor| {
            envelope.sequence < floor
                || (envelope.sequence == floor && saved.digest.as_ref() != Some(&digest))
        }) {
            return Err(STALE.into());
        }
    }
    let same_parent = previous.as_ref().filter(|old| old.digest == digest);
    let groups = if purpose == Purpose::Review || signature.is_some() {
        // The signed ownership floor can advance only as a complete set.
        Groups::load(&saved, &bytes, previous.as_deref(), &flight, |child| {
            let fresh = if saved.managed() {
                None
            } else {
                super::branch_request(child)
            };
            send(fresh.as_deref().unwrap_or(child), None)
        })?
    } else {
        // An unrelated plugin read must neither contact source sub-indexes
        // nor evict their validated cache when the parent hasn't changed.
        same_parent
            .map(|old| old.groups.clone())
            .unwrap_or_default()
    };
    let index = Arc::new(Index {
        scope,
        policy: saved,
        issued: Instant::now(),
        nonce: random()?,
        unchanged: !groups.partial()
            && same_parent
                .is_some_and(|old| !old.partial() && old.groups.expected == groups.expected),
        groups,
        digest,
        bytes,
        validator,
        sequence: signature.as_ref().map(|s| s.sequence),
        expires: signature.as_ref().map(|s| s.expires_at),
    });
    Ok(Pending {
        index,
        signature,
        flight,
    })
}

impl Pending {
    pub(in crate::data) fn bytes(&self) -> &[u8] {
        &self.index.bytes
    }

    pub(super) fn review(
        &self,
        dir: &str,
        project: impl FnOnce(&Index) -> Result<Vec<Vec<u8>>, String>,
    ) -> Result<super::WasmRepoIndex, String> {
        icons::review(
            dir,
            &self.index.policy.url,
            || project(&self.index),
            || self.publish_guarded(dir),
        )
    }

    // Caller holds the installation write guard. Do not advance the signed
    // high-water mark, validators or receipt nonce on a failed projection.
    pub(in crate::data) fn publish_guarded(&self, dir: &str) -> Result<(), String> {
        let index = &self.index;
        let saved = &index.policy;
        if self.flight.cancelled.load(Ordering::Acquire)
            || self.flight.scope != scope(dir, &saved.url)
            || index.issued.elapsed() > TTL
            || preferences::load(dir, &saved.url)?.policy != saved.policy
        {
            return Err(STALE.into());
        }
        let mut cache = CACHE.lock().map_err(|_| STORAGE)?;
        if let Some(envelope) = &self.signature {
            let protected = envelope.check(&saved.url)?;
            preferences::accept(
                dir,
                saved,
                envelope.sequence,
                &index.digest,
                protected,
                index.groups.protected()?,
            )?;
        } else if saved.policy.public_key.is_some() {
            return Err(SIGNATURE.into());
        }
        cache.retain(|old| old.scope != index.scope);
        if cache.len() >= MAX_INDEXES {
            cache.pop_front();
        }
        cache.push_back(Arc::clone(index));
        Ok(())
    }
}

pub fn index_bytes(dir: &str, url: &str) -> Result<Vec<u8>, String> {
    let pending = fetch(dir, url)?;
    let _guard = source_write_guard();
    pending.publish_guarded(dir)?;
    Ok(pending.bytes().to_vec())
}

#[test]
fn failed_refresh_keeps_the_receipt_and_revoked_responses_cannot_restore_it() {
    use crate::data::wasm_sources::{add_repository, remove_repository};

    let _slot = tests::REFRESH.lock().expect("refresh test slot");
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let url = "https://8.8.8.8/index.json";
    add_repository(dir, url).expect("register");
    let body = serde_json::json!({"repo_version": 1, "sources": [{
        "id": "test.fixture.novel", "name": "Fixture", "lang": "en",
        "abi": 1, "version": 1, "sha256": "a".repeat(64),
        "origins": ["https://books.example.test"],
        "wasm_url": "https://8.8.8.8/fixture.wasm"
    }]})
    .to_string();
    let stage = |raw: &str| {
        fetch_with(dir, url, Purpose::Review, |_, _| {
            Ok(RawHttpResponse {
                status: 200,
                headers: vec![],
                body: raw.as_bytes().to_vec(),
            })
        })
    };
    let publish = |pending: Pending| pending.review(dir, |index| Ok(vec![index.bytes.to_vec()]));
    let active = || {
        let _guard = source_guard();
        current(dir, url)
    };

    stage(&body).and_then(publish).expect("valid review");
    let first = active().expect("receipt");
    assert_eq!(
        fetch_with(dir, url, Purpose::Review, |_, _| Err(NETWORK.into()))
            .err()
            .as_deref(),
        Some(NETWORK)
    );
    assert!(stage("{").and_then(publish).is_err());
    assert!(stage("{}").and_then(publish).is_err());
    assert!(Arc::ptr_eq(&first, &active().expect("retained receipt")));

    let pending = stage(&body).expect("offline response");
    assert_eq!(
        fetch_with(dir, url, Purpose::Review, |_, _| panic!(
            "overlapping request"
        ))
        .err()
        .as_deref(),
        Some("repository.busy")
    );
    remove_repository(dir, url).expect("remove");
    add_repository(dir, url).expect("register again");
    assert_eq!(publish(pending).err().as_deref(), Some(STALE));
    assert_eq!(active().err().as_deref(), Some(STALE));

    stage(&body).and_then(publish).expect("fresh review");
    assert_ne!(first.nonce, active().expect("replacement").nonce);
    let pending = stage(&body).expect("offline response");
    {
        let _guard = source_write_guard();
        clear_reviews(dir);
    }
    assert_eq!(publish(pending).err().as_deref(), Some(STALE));
    assert_eq!(active().err().as_deref(), Some(STALE));
}

#[cfg(test)]
pub(super) fn offline_index(dir: &str, url: &str, bytes: Vec<u8>) -> Index {
    Index {
        scope: scope(dir, url),
        policy: preferences::load(dir, url).expect("offline policy"),
        issued: Instant::now(),
        nonce: "review".into(),
        digest: sha256_hex(&bytes),
        bytes: bytes.into(),
        groups: Groups::default(),
        validator: None,
        unchanged: false,
        sequence: None,
        expires: None,
    }
}
