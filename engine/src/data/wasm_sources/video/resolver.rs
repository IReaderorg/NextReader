//! A network lookup is a separate, reviewed operation. Discovery, ordinary
//! previews, playback and downloads can consume a result but cannot initiate it.
use super::super::{health, jobs};
use super::{
    DENIED, EXPIRED, Grant, INVALID, LIMIT, STALE, WasmSourceSelection, resolve, sha256_hex,
};
use crate::domain::video::{
    VideoCatalog, VideoEpisode, VideoQualityPage, VideoResolutionRequest, VideoResolutionReview,
};
use omnira_source_host::content::{Request, Work};
use omnira_source_host::{content::Response, runtime::PlaybackSession};
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const MAX_BYTES: usize = 8 * 1024 * 1024;
const TTL: Duration = Duration::from_secs(10 * 60);

#[derive(Clone)]
struct Cached {
    binding: String,
    key: String,
    when: Instant,
    bytes: Arc<[u8]>,
    session: Option<PlaybackSession>,
}

// Cache individual pages, not an entire source or a live account session.
// Nothing here is written to the library or sent to diagnostics.
static PAGES: Mutex<VecDeque<Cached>> = Mutex::new(VecDeque::new());

fn digest(value: &impl serde::Serialize) -> Result<String, String> {
    Ok(sha256_hex(&serde_json::to_vec(value).map_err(|_| INVALID)?))
}

fn cached_page(key: &str) -> Result<Option<Cached>, String> {
    let mut pages = PAGES.lock().map_err(|_| STALE)?;
    pages.retain(|entry| entry.when.elapsed() < TTL);
    Ok(pages.iter().find(|entry| entry.key == key).cloned())
}

fn cached(key: &str, provider: &Grant) -> Result<Option<Response>, String> {
    let Some(page) = cached_page(key)? else {
        return Ok(None);
    };
    let response: Response = serde_json::from_slice(&page.bytes).map_err(|_| INVALID)?;
    // A page can outlive a short-lived URL. A valid sibling remains
    // selectable, while a fully expired page needs a new approved lookup.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|_| EXPIRED)?
        .as_secs();
    let mut tracks = response
        .work
        .parts
        .iter()
        .flat_map(|part| &part.segments)
        .flat_map(|segment| &segment.tracks)
        .filter(|track| matches!(track.kind.as_str(), "audio" | "video"))
        .peekable();
    if tracks.peek().is_some() && tracks.all(|track| track.expires_at.is_some_and(|end| end <= now))
    {
        return Ok(None);
    }
    provider.restore_playback(page.session)?;
    Ok(Some(response))
}

fn remember_bytes(
    binding: &str,
    key: String,
    bytes: Arc<[u8]>,
    session: Option<PlaybackSession>,
    cancelled: &AtomicBool,
) -> Result<(), String> {
    if bytes.len() > MAX_BYTES {
        return Err(LIMIT.into());
    }
    let mut pages = PAGES.lock().map_err(|_| STALE)?;
    // Revocation signals the job before clearing this cache. Test the
    // signal inside the same lock so a late response cannot refill it.
    if cancelled.load(Ordering::Acquire) {
        return Err("source.cancelled".into());
    }
    pages.retain(|entry| entry.when.elapsed() < TTL && entry.key != key);
    let mut bytes_used = bytes.len() + pages.iter().map(|p| p.bytes.len()).sum::<usize>();
    while pages.len() >= 24 || bytes_used > MAX_BYTES {
        bytes_used -= pages.pop_front().ok_or(LIMIT)?.bytes.len();
    }
    pages.push_back(Cached {
        binding: binding.into(),
        key,
        when: Instant::now(),
        bytes,
        session,
    });
    Ok(())
}

pub(super) fn clear(profile: &str) {
    if let Ok(mut pages) = PAGES.lock() {
        let binding = sha256_hex(profile.as_bytes());
        pages.retain(|entry| entry.binding != binding);
    }
}

#[derive(Default)]
pub(super) enum Lookup {
    #[default]
    Passive,
    CatalogPlan(Option<(VideoResolutionReview, bool)>),
    CatalogFetch {
        token: String,
        started: Instant,
        cancelled: Arc<AtomicBool>,
        pending: Option<Arc<[u8]>>,
    },
    Review(Option<VideoResolutionReview>),
    Approved {
        token: String,
        page: u32,
        started: Instant,
        cancelled: Arc<AtomicBool>,
    },
}

/// Cache an index as a single unit. A cancelled request never exposes a
/// partial set of episodes or mixes pages from two server revisions.
pub(super) struct CatalogPages {
    pub fingerprint: String,
    pub pages: std::vec::IntoIter<Response>,
}

const CATALOG_BYTES: usize = MAX_BYTES / 2;

fn index_pages(
    grant: &Grant,
    wasm: &[u8],
    work: &Work,
    started: Instant,
    cancelled: &Arc<AtomicBool>,
) -> Result<(Vec<Response>, Arc<[u8]>), String> {
    let mut pages = Vec::new();
    let mut body = vec![b'['];
    let mut request = Request {
        work_key: work.key.clone(),
        ..Default::default()
    };
    let audio = matches!(work.kind.as_str(), "audiobook" | "podcast");
    let mut seen = std::collections::HashSet::new();
    for _ in 0..4 {
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        // Each anonymous invocation is capped at twelve seconds. Keep room
        // for its whole deadline inside the twenty-four second operation.
        if started.elapsed() > Duration::from_secs(12) {
            return Err("source.timeout".into());
        }
        let page = grant.playback_index_page(wasm, &request, Arc::clone(cancelled))?;
        if page.work.key != work.key
            || page.work.kind != work.kind
            || page.work.title != work.title
            || page.work.language != work.language
        {
            return Err(STALE.into());
        }
        if audio
            && page
                .work
                .parts
                .iter()
                .flat_map(|p| &p.segments)
                .any(|s| s.kind == "video")
        {
            return Err(INVALID.into());
        }
        if !pages.is_empty() {
            body.push(b',');
        }
        serde_json::to_writer(&mut body, &page).map_err(|_| INVALID)?;
        if body.len() >= CATALOG_BYTES {
            return Err(LIMIT.into());
        }
        request.cursor.clone_from(&page.next_cursor);
        pages.push(page);
        let Some(cursor) = &request.cursor else {
            body.push(b']');
            return Ok((pages, body.into()));
        };
        if !seen.insert(cursor.clone()) {
            return Err(INVALID.into());
        }
    }
    Err(LIMIT.into())
}

impl Lookup {
    pub(super) fn catalog_pages(
        &mut self,
        grant: &Grant,
        wasm: &[u8],
        work: &Work,
    ) -> Result<Option<CatalogPages>, String> {
        let scope = digest(&(
            "playback-index/v1",
            &work.key,
            &work.kind,
            &work.title,
            &work.language,
        ))?;
        let key = authority(grant, grant, &scope)?;
        let (pages, body) = match self {
            Self::CatalogPlan(review) => {
                *review = Some((
                    VideoResolutionReview {
                        source_id: grant.source_id.clone(),
                        origins: grant.policy.approved_origins.clone(),
                        token: key,
                    },
                    matches!(work.kind.as_str(), "audiobook" | "podcast"),
                ));
                return Ok(None);
            }
            Self::CatalogFetch {
                token,
                started,
                cancelled,
                pending,
            } => {
                if token.as_str() != key {
                    return Err(STALE.into());
                }
                let (pages, body) = index_pages(grant, wasm, work, *started, cancelled)?;
                *pending = Some(Arc::clone(&body));
                (pages, body)
            }
            _ => {
                // A playback or quality selection cannot initiate a catalog request.
                let body = cached_page(&key)?.ok_or(EXPIRED)?.bytes;
                let pages = serde_json::from_slice::<Vec<Response>>(&body).map_err(|_| INVALID)?;
                (pages, body)
            }
        };
        Ok(Some(CatalogPages {
            fingerprint: sha256_hex(&body),
            pages: pages.into_iter(),
        }))
    }

    /// Returns true if this call is only collecting the user's review.
    pub(super) fn inspect(
        &mut self,
        owner: &Grant,
        provider: &Grant,
        choice: &str,
        network: bool,
    ) -> Result<bool, String> {
        if let Self::Review(result) = self {
            if network {
                *result = Some(VideoResolutionReview {
                    token: authority(owner, provider, choice)?,
                    source_id: provider.source_id.clone(),
                    origins: provider.policy.approved_origins.clone(),
                });
            }
            return Ok(true);
        }
        if let Self::Approved { token, .. } = self
            && (!network || *token != authority(owner, provider, choice)?)
        {
            return Err(STALE.into());
        }
        Ok(false)
    }

    /// Follow an already-reviewed redirect while planning the next lookup.
    /// Never execute a guest or initiate a refresh from this path.
    pub(super) fn cached_first(
        owner: &Grant,
        provider: &Grant,
        choice: &str,
    ) -> Result<Option<Response>, String> {
        let token = authority(owner, provider, choice)?;
        cached(&digest(&(&token, 0u32, None::<&str>))?, provider)
    }

    pub(super) fn load(
        &self,
        owner: &Grant,
        provider: &Grant,
        choice: &str,
        index: u32,
        cursor: Option<&str>,
        load: impl FnOnce(Arc<AtomicBool>) -> Result<Response, String>,
    ) -> Result<Response, String> {
        let token = authority(owner, provider, choice)?;
        let key = digest(&(&token, index, cursor))?;
        let refresh = matches!(self, Self::Approved { page, .. } if index == *page);
        if !refresh && let Some(result) = cached(&key, provider)? {
            return Ok(result);
        }
        let Self::Approved {
            token: approved,
            page,
            started,
            cancelled,
        } = self
        else {
            return Err(EXPIRED.into());
        };
        if *approved != token || index > *page {
            return Err(DENIED.into());
        }
        if started.elapsed() > Duration::from_secs(12) {
            return Err("source.timeout".into());
        }
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        jobs::using_extractor(cancelled, &provider.source_id)?;
        owner.current()?;
        provider.current()?;
        let result = load(Arc::clone(cancelled))?;
        owner.current()?;
        provider.current()?;
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        remember_bytes(
            &sha256_hex(owner.profile.as_bytes()),
            key,
            serde_json::to_vec(&result).map_err(|_| INVALID)?.into(),
            provider.playback_session().cloned(),
            cancelled,
        )?;
        Ok(result)
    }
}

fn authority(owner: &Grant, provider: &Grant, choice: &str) -> Result<String, String> {
    digest(&(
        "resolve/v1",
        &owner.profile,
        &owner.source_id,
        &owner.revision,
        choice,
        &provider.source_id,
        &provider.revision,
        &provider.policy.approved_origins,
    ))
}

pub fn catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book: &str,
) -> Result<VideoCatalog, String> {
    let mut lookup = Lookup::CatalogPlan(None);
    let (episodes, _) = resolve(dir, selection, book, None, None, &mut lookup)?;
    let Lookup::CatalogPlan(plan) = lookup else {
        return Err(STALE.into());
    };
    let (review, audio_only) = match plan {
        Some((review, audio)) => (Some(review), audio),
        None => (
            None,
            !episodes.is_empty()
                && episodes
                    .iter()
                    .all(|e| !e.choices.is_empty() && e.choices.iter().all(|t| t.audio_only)),
        ),
    };
    Ok(VideoCatalog {
        episodes,
        review,
        audio_only,
    })
}

pub fn fetch_catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book: &str,
    token: &str,
    operation: &str,
    consent: bool,
) -> Result<Vec<VideoEpisode>, String> {
    if !consent || token.len() != 64 || !token.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(DENIED.into());
    }
    let job = jobs::Job::start(dir, selection, operation)?;
    let started = Instant::now();
    let mut lookup = Lookup::CatalogFetch {
        token: token.to_owned(),
        started,
        cancelled: Arc::clone(&job.0),
        pending: None,
    };
    let (episodes, _) = resolve(dir, selection, book, None, None, &mut lookup)?;
    let Lookup::CatalogFetch {
        pending: Some(body),
        ..
    } = lookup
    else {
        return Err(STALE.into());
    };
    if episodes.is_empty() {
        return Err(super::UNSUPPORTED.into());
    }
    if started.elapsed() > Duration::from_secs(24) {
        return Err("source.timeout".into());
    }
    job.current()?;
    remember_bytes(
        &sha256_hex(dir.as_bytes()),
        token.to_owned(),
        body,
        None,
        &job.0,
    )?;
    job.current()?;
    Ok(episodes)
}

pub fn review(
    dir: &str,
    selection: &WasmSourceSelection,
    book: &str,
    id: &str,
) -> Result<Option<VideoResolutionReview>, String> {
    if id.len() != 64 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let mut lookup = Lookup::Review(None);
    resolve(dir, selection, book, Some(id), None, &mut lookup)?;
    let Lookup::Review(review) = lookup else {
        return Err(STALE.into());
    };
    Ok(review)
}

pub fn fetch(
    dir: &str,
    selection: &WasmSourceSelection,
    request: VideoResolutionRequest,
    consent: bool,
) -> Result<VideoQualityPage, String> {
    let VideoResolutionRequest {
        book_url,
        choice_id,
        page,
        token,
        operation_id,
    } = request;
    if !consent || token.len() != 64 {
        return Err(DENIED.into());
    }
    if !matches!(choice_id.len(), 64 | 128)
        || !choice_id.bytes().all(|b| b.is_ascii_hexdigit())
        || page >= 8
    {
        return Err(INVALID.into());
    }
    let job = jobs::Job::start(dir, selection, &operation_id)?;
    let started = Instant::now();
    let mut lookup = Lookup::Approved {
        token,
        page,
        started,
        cancelled: Arc::clone(&job.0),
    };
    let mut result = VideoQualityPage::default();
    let output = resolve(
        dir,
        selection,
        &book_url,
        Some(&choice_id),
        Some((page, &mut result)),
        &mut lookup,
    )
    .and_then(|(_, asset)| {
        job.current()?;
        super::finish_options(page, result, asset)
    });
    health::record(
        dir,
        &selection.source_id,
        &selection.expected_sha256,
        "source_playback",
        output.as_ref().err().map(String::as_str),
        started.elapsed(),
    );
    output
}

pub fn cancel(dir: &str, selection: &WasmSourceSelection, operation: &str) -> Result<(), String> {
    jobs::cancel(dir, selection, operation)
}

#[test]
fn reviewed_page_expires_and_withdrawal_fences_a_late_refresh() {
    use crate::data::wasm_sources::{browser_tests::fixture, install_from_bytes, uninstall_source};

    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let origins = vec!["https://fixture.example.test".to_owned()];
    let row = install_from_bytes(dir, &fixture(), origins.clone(), vec![]).expect("install");
    let selection = WasmSourceSelection::from(&row);
    let grant = Grant::authority(dir, &selection).expect("active source");
    let choice = "a".repeat(64);
    let mut plan = Lookup::Review(None);
    assert!(plan.inspect(&grant, &grant, &choice, true).expect("review"));
    let Lookup::Review(Some(review)) = plan else {
        panic!("missing approval scope");
    };
    assert_eq!(review.source_id, row.id);
    assert_eq!(review.origins, origins);

    // Exercise the shared page cache with the direct guest's real grant.
    // Only the selected response is synthetic. Passive reads must never fetch.
    let job = jobs::Job::start(dir, &selection, "reviewed-page").expect("lookup");
    let approved = Lookup::Approved {
        token: review.token,
        page: 0,
        started: Instant::now(),
        cancelled: Arc::clone(&job.0),
    };
    let response = || {
        serde_json::from_value(serde_json::json!({
            "kind":"content", "version":1,
            "work":{"key":"opaque","kind":"mixed","title":"Edition","parts":[{
                "key":"episode","kind":"episode","title":"First","segments":[{
                    "key":"media","kind":"video","tracks":[{
                        "key":"main","kind":"video","label":"Original",
                        "url":"https://fixture.example.test/main.mp4","download":false
                    }]
                }]
            }]}
        }))
        .expect("synthetic page")
    };
    let read = || {
        Lookup::Passive.load(&grant, &grant, &choice, 0, None, |_| {
            panic!("passive playback attempted a lookup")
        })
    };
    let refresh = || {
        approved
            .load(&grant, &grant, &choice, 0, None, |_| Ok(response()))
            .expect("approved page");
        let page = read().expect("replay selected track");
        let track = &page.work.parts[0].segments[0].tracks[0];
        assert_eq!(track.key, "main");
        assert!(!track.download);
    };
    let mut expired = response();
    expired.work.parts[0].segments[0].tracks[0].expires_at = Some(1);
    approved
        .load(&grant, &grant, &choice, 0, None, |_| Ok(expired))
        .expect("received before replay");
    assert!(matches!(read(), Err(issue) if issue == EXPIRED));
    refresh();
    // A warm page is scoped to the reviewed choice, page and cursor.
    let other = "b".repeat(64);
    for (id, page, cursor) in [
        (other.as_str(), 0, None),
        (choice.as_str(), 1, None),
        (choice.as_str(), 0, Some("different")),
    ] {
        let result = Lookup::Passive.load(&grant, &grant, id, page, cursor, |_| {
            panic!("out-of-scope passive lookup")
        });
        assert!(matches!(result, Err(issue) if issue == EXPIRED));
    }
    let wrong = approved.load(&grant, &grant, &other, 0, None, |_| {
        panic!("approval for another choice reached the loader")
    });
    assert!(matches!(wrong, Err(issue) if issue == DENIED));
    read().expect("scope misses preserve the approved page");
    let binding = sha256_hex(dir.as_bytes());
    {
        let mut pages = PAGES.lock().expect("page cache");
        let page = pages
            .iter_mut()
            .find(|p| p.binding == binding)
            .expect("page");
        page.when -= TTL;
    }
    assert!(matches!(read(), Err(issue) if issue == EXPIRED));

    refresh();
    let late = approved.load(&grant, &grant, &choice, 0, None, |_| {
        uninstall_source(dir, &row.id).expect("withdraw approval during refresh");
        Ok(response())
    });
    assert!(matches!(late, Err(issue) if issue == "source.stale"));
    assert_eq!(job.current(), Err("source.cancelled".into()));
    assert!(matches!(read(), Err(issue) if issue == EXPIRED));
}
