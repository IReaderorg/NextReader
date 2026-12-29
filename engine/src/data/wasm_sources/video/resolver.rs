//! A network lookup is a separate, reviewed operation. Discovery, ordinary
//! previews, playback and downloads can consume a result but cannot initiate it.
use super::super::{health, jobs};
use super::{
    DENIED, EXPIRED, Grant, INVALID, LIMIT, STALE, WasmSourceSelection, resolve, sha256_hex,
};
use crate::domain::video::{
    VideoCatalog, VideoEpisode, VideoQualityPage, VideoResolutionRequest, VideoResolutionReview,
};
use flate2::{Compression, Decompress, FlushDecompress, Status, write::ZlibEncoder};
use omnira_source_host::content::{Request, Work};
use omnira_source_host::{
    content::Response,
    runtime::{PlaybackIndexSnapshot, PlaybackSession},
};
use sha2::{Digest, Sha256};
use std::{
    collections::VecDeque,
    io::{self, Write},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const MAX_BYTES: usize = 8 * 1024 * 1024;
const TTL: Duration = Duration::from_secs(10 * 60);
const INDEX_TIMEOUT: Duration = Duration::from_secs(12);

#[derive(Clone)]
enum Payload {
    Resolution(Arc<[u8]>),
    Catalog(Arc<Catalog>),
}

impl Payload {
    fn bytes(&self) -> usize {
        match self {
            Self::Resolution(bytes) => bytes.len(),
            Self::Catalog(index) => index.bytes(),
        }
    }
}

#[derive(Clone)]
struct Cached {
    binding: String,
    key: String,
    when: Instant,
    payload: Payload,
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
    let Payload::Resolution(bytes) = page.payload else {
        return Err(INVALID.into());
    };
    let response: Response = serde_json::from_slice(&bytes).map_err(|_| INVALID)?;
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

fn remember(
    binding: &str,
    key: String,
    payload: Payload,
    session: Option<PlaybackSession>,
    cancelled: &AtomicBool,
) -> Result<(), String> {
    let size = payload.bytes();
    if size > MAX_BYTES || matches!(&payload, Payload::Catalog(_)) && size > CATALOG_BYTES {
        return Err(LIMIT.into());
    }
    let mut pages = PAGES.lock().map_err(|_| STALE)?;
    // Revocation signals the job before clearing this cache. Test the
    // signal inside the same lock so a late response cannot refill it.
    if cancelled.load(Ordering::Acquire) {
        return Err("source.cancelled".into());
    }
    pages.retain(|entry| entry.when.elapsed() < TTL && entry.key != key);
    let mut bytes_used = size + pages.iter().map(|p| p.payload.bytes()).sum::<usize>();
    while pages.len() >= 24 || bytes_used > MAX_BYTES {
        bytes_used -= pages.pop_front().ok_or(LIMIT)?.payload.bytes();
    }
    pages.push_back(Cached {
        binding: binding.into(),
        key,
        when: Instant::now(),
        payload,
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
        pending: Option<Box<Catalog>>,
    },
    Review(Option<VideoResolutionReview>),
    Approved {
        token: String,
        page: u32,
        started: Instant,
        cancelled: Arc<AtomicBool>,
    },
}

// Only an explicitly reviewed online catalog gets this larger projection.
// Each independent extractor and the legacy offline projection stay small.
pub(super) const INDEX_PAGES: usize = 32;
pub(super) const INDEX_EPISODES: usize = 4096;
pub(super) const INDEX_CHOICES: usize = INDEX_EPISODES * 6;
const CATALOG_BYTES: usize = MAX_BYTES / 2;
const EXPANDED_BYTES: usize = 32 * 1024 * 1024;

// Bound generated JSON while serializing. This also limits expansion when
// several quality choices duplicate subtitle labels in the UI projection.
struct Bounded<W> {
    inner: W,
    remaining: usize,
}

impl<W: Write> Write for Bounded<W> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if buf.len() > self.remaining {
            return Err(io::ErrorKind::WriteZero.into());
        }
        let written = self.inner.write(buf)?;
        self.remaining -= written;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.inner.flush()
    }
}

// Only host-generated, already validated pages enter this in-memory format.
// A selection never expands the entire catalog or a guest-provided archive.
struct PackedPage {
    data: Box<[u8]>,
    length: usize,
}

impl PackedPage {
    fn encode(raw: &[u8]) -> Result<Self, String> {
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(raw).map_err(|_| LIMIT)?;
        let data = encoder.finish().map_err(|_| LIMIT)?;
        Ok(Self {
            data: data.into_boxed_slice(),
            length: raw.len(),
        })
    }

    fn decode(&self) -> Result<Response, String> {
        if self.length > CATALOG_BYTES || self.data.len() > CATALOG_BYTES {
            return Err(LIMIT.into());
        }
        // Leave a single spare byte so the decoder can consume the trailer.
        let mut raw = vec![0; self.length + 1];
        let mut decoder = Decompress::new(true);
        let status = decoder
            .decompress(&self.data, &mut raw, FlushDecompress::Finish)
            .map_err(|_| INVALID)?;
        if status != Status::StreamEnd
            || decoder.total_in() != self.data.len() as u64
            || decoder.total_out() != self.length as u64
        {
            return Err(INVALID.into());
        }
        serde_json::from_slice(&raw[..self.length]).map_err(|_| INVALID.into())
    }
}

struct Locator {
    id: [u8; 32],
    page: u8,
    last_episode: bool,
}

// Store the entire generated identifier without allocating a String for
// every server. The public selection and its equality checks stay unchanged.
fn choice_bytes(id: &str) -> Result<[u8; 32], String> {
    if id.len() != 64 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let mut bytes = [0; 32];
    for (at, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&id[2 * at..2 * at + 2], 16).map_err(|_| INVALID)?;
    }
    Ok(bytes)
}

/// Published atomically after the complete cursor chain, projection and
/// duplicate checks succeed. Only visible choices are addressable.
pub(super) struct Catalog {
    fingerprint: String,
    pages: Arc<[PackedPage]>,
    locations: Vec<Locator>,
    visible: Vec<u8>,
    output_remaining: usize,
}

impl Catalog {
    fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.fingerprint.capacity()
            + self.locations.capacity() * size_of::<Locator>()
            + self.visible.capacity()
            + self
                .pages
                .iter()
                .map(|p| size_of::<PackedPage>() + p.data.len())
                .sum::<usize>()
    }

    fn record(&mut self, page: usize, episodes: &[VideoEpisode]) -> Result<(), String> {
        if episodes.is_empty() {
            return Ok(());
        }
        let mut output = Bounded {
            inner: io::sink(),
            remaining: self.output_remaining,
        };
        serde_json::to_writer(&mut output, episodes).map_err(|_| LIMIT)?;
        self.output_remaining = output.remaining;
        let page = u8::try_from(page).map_err(|_| LIMIT)?;
        self.visible.push(page);
        for (i, episode) in episodes.iter().enumerate() {
            for choice in &episode.choices {
                if self.locations.len() >= INDEX_CHOICES {
                    return Err(LIMIT.into());
                }
                self.locations.push(Locator {
                    id: choice_bytes(&choice.id)?,
                    page,
                    last_episode: i + 1 == episodes.len(),
                });
            }
        }
        Ok(())
    }

    fn finish(&mut self) -> Result<(), String> {
        self.locations.sort_unstable_by_key(|entry| entry.id);
        if self
            .locations
            .windows(2)
            .any(|pair| pair[0].id == pair[1].id)
        {
            return Err(INVALID.into());
        }
        self.locations.shrink_to_fit();
        if self.bytes() > CATALOG_BYTES {
            return Err(LIMIT.into());
        }
        Ok(())
    }

    fn open(&self, selected: Option<&str>) -> Result<CatalogPages, String> {
        let order = if let Some(id) = selected {
            // Only the root selects a catalog row. Each following component
            // must match a route on that exact response during resolution.
            if !super::selection_path(id, true) {
                return Err(INVALID.into());
            }
            let parent = choice_bytes(&id[..64])?;
            let at = self
                .locations
                .binary_search_by_key(&parent, |entry| entry.id)
                .map_err(|_| STALE)?;
            let row = &self.locations[at];
            let mut order = vec![usize::from(row.page)];
            // The shelf displays the following visible episode, even when
            // a page boundary separates it from the selected rendition.
            if row.last_episode
                && let Some(next) = self.visible.iter().find(|&&p| p > row.page)
            {
                order.push(usize::from(*next));
            }
            order
        } else {
            (0..self.pages.len()).collect()
        };
        Ok(CatalogPages {
            fingerprint: self.fingerprint.clone(),
            pages: Arc::clone(&self.pages),
            order: order.into_iter(),
        })
    }
}

pub(super) struct CatalogPages {
    pub fingerprint: String,
    pages: Arc<[PackedPage]>,
    order: std::vec::IntoIter<usize>,
}

impl CatalogPages {
    pub(super) fn paged(&self) -> bool {
        self.pages.len() > 1
    }

    pub(super) fn next(&mut self) -> Result<Response, String> {
        let at = self.order.next().ok_or(INVALID)?;
        self.pages.get(at).ok_or(INVALID)?.decode()
    }

    pub(super) fn done(&self) -> bool {
        self.order.as_slice().is_empty()
    }
}

fn index_pages(
    work: &Work,
    started: Instant,
    cancelled: &AtomicBool,
    mut load: impl FnMut(&Request) -> Result<Response, String>,
) -> Result<Catalog, String> {
    let mut pages = Vec::new();
    // Keep the original fingerprint over the exact JSON array. Cache storage
    // and compression levels never change existing choice IDs.
    let mut digest = Sha256::new();
    digest.update(b"[");
    let mut expanded = EXPANDED_BYTES;
    let mut packed = CATALOG_BYTES;
    let mut parts = std::collections::HashSet::new();
    let mut request = Request {
        work_key: work.key.clone(),
        ..Default::default()
    };
    let audio = matches!(work.kind.as_str(), "audiobook" | "podcast");
    let mut seen = std::collections::HashSet::new();
    for _ in 0..INDEX_PAGES {
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        // Keep the original invocation and total deadlines.
        if started.elapsed() >= INDEX_TIMEOUT {
            return Err("source.timeout".into());
        }
        let page = load(&request)?;
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        if started.elapsed() >= INDEX_TIMEOUT {
            return Err("source.timeout".into());
        }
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
        if parts.len() + page.work.parts.len() > INDEX_EPISODES {
            return Err(LIMIT.into());
        }
        if page
            .work
            .parts
            .iter()
            .any(|part| !parts.insert(part.key.clone()))
        {
            return Err(INVALID.into());
        }
        let mut raw = Bounded {
            inner: Vec::new(),
            remaining: CATALOG_BYTES.min(expanded),
        };
        serde_json::to_writer(&mut raw, &page).map_err(|_| LIMIT)?;
        expanded -= raw.inner.len();
        if !pages.is_empty() {
            digest.update(b",");
        }
        digest.update(&raw.inner);
        let encoded = PackedPage::encode(&raw.inner)?;
        packed = packed.checked_sub(encoded.data.len()).ok_or(LIMIT)?;
        request.cursor = page.next_cursor;
        pages.push(encoded);
        let Some(cursor) = &request.cursor else {
            digest.update(b"]");
            return Ok(Catalog {
                fingerprint: crate::domain::hex_digest(&digest.finalize()),
                pages: pages.into(),
                locations: Vec::new(),
                visible: Vec::new(),
                output_remaining: EXPANDED_BYTES,
            });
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
        selected: Option<&str>,
    ) -> Result<Option<CatalogPages>, String> {
        let scope = digest(&(
            "playback-index/v1",
            &work.key,
            &work.kind,
            &work.title,
            &work.language,
        ))?;
        let key = authority(grant, grant, &scope)?;
        let pages = match self {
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
                if token.as_str() != key || selected.is_some() {
                    return Err(STALE.into());
                }
                // One approved enumeration owns this read. Drop it before
                // opening the catalog or retaining any resolver choices.
                let index = {
                    let mut snapshot = PlaybackIndexSnapshot::default();
                    let deadline = *started + INDEX_TIMEOUT;
                    index_pages(work, *started, cancelled, |request| {
                        grant.playback_index_page(
                            wasm,
                            request,
                            Arc::clone(cancelled),
                            &mut snapshot,
                            deadline,
                        )
                    })?
                };
                let pages = index.open(None)?;
                *pending = Some(Box::new(index));
                pages
            }
            _ => {
                // A playback or quality selection cannot initiate a catalog request.
                let Payload::Catalog(index) = cached_page(&key)?.ok_or(EXPIRED)?.payload else {
                    return Err(INVALID.into());
                };
                index.open(Some(selected.ok_or(STALE)?))?
            }
        };
        Ok(Some(pages))
    }

    pub(super) fn record_episodes(
        &mut self,
        page: usize,
        episodes: &[VideoEpisode],
    ) -> Result<(), String> {
        if let Self::CatalogFetch {
            pending, cancelled, ..
        } = self
        {
            if cancelled.load(Ordering::Acquire) {
                return Err("source.cancelled".into());
            }
            pending.as_mut().ok_or(STALE)?.record(page, episodes)?;
        }
        Ok(())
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
        remember(
            &sha256_hex(owner.profile.as_bytes()),
            key,
            Payload::Resolution(serde_json::to_vec(&result).map_err(|_| INVALID)?.into()),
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
        pending: Some(mut body),
        ..
    } = lookup
    else {
        return Err(STALE.into());
    };
    if episodes.is_empty() {
        return Err(super::UNSUPPORTED.into());
    }
    body.finish()?;
    if started.elapsed() > Duration::from_secs(24) {
        return Err("source.timeout".into());
    }
    job.current()?;
    remember(
        &sha256_hex(dir.as_bytes()),
        token.to_owned(),
        Payload::Catalog(body.into()),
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
    if !super::selection_path(id, false) {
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
    if !consent || token.len() != 64 || !token.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(DENIED.into());
    }
    if !super::selection_path(&choice_id, true) || page >= 8 {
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

#[cfg(test)]
mod catalog_tests {
    use super::*;
    use omnira_source_host::content::{Part, Segment, Track};

    fn page(start: usize, count: usize, next_cursor: Option<String>) -> Response {
        let mut work = Work {
            key: "show".into(),
            kind: "series".into(),
            title: "Series".into(),
            ..Default::default()
        };
        for episode in start..start + count {
            let tracks = ["first", "second"].map(|server| Track {
                key: server.into(),
                label: server.into(),
                kind: "video".into(),
                deferred_key: Some(format!("links.v1.{server}.{episode}")),
                ..Default::default()
            });
            work.parts.push(Part {
                key: format!("e{episode}"),
                title: format!("Episode {episode}"),
                kind: "episode".into(),
                segments: vec![Segment {
                    key: "main".into(),
                    kind: "video".into(),
                    tracks: tracks.into(),
                    ..Default::default()
                }],
                ..Default::default()
            });
        }
        Response {
            kind: "content".into(),
            version: 1,
            work,
            next_cursor,
        }
    }

    fn episode(id: &str) -> VideoEpisode {
        serde_json::from_value(serde_json::json!({
            "key":"e1", "title":"Episode 1", "choices":[{
                "id":id, "label":"HD", "host":"video.test", "subtitles":[],
                "audioOnly":false, "deferred":true, "adaptive":false,
                "seekable":true, "castAllowed":false, "downloadAllowed":false
            }]
        }))
        .expect("deferred test episode")
    }

    #[test]
    fn long_index_follows_all_cursors_and_reads_only_the_selected_and_next_visible_page() {
        let work = page(0, 0, None).work;
        let mut at = 0;
        let mut catalog = index_pages(&work, Instant::now(), &AtomicBool::new(false), |request| {
            assert_eq!(request.cursor, (at != 0).then(|| format!("part-{at}")));
            let start = at;
            at += 128;
            Ok(page(start, 128, (at < 4096).then(|| format!("part-{at}"))))
        })
        .expect("index long catalog");
        assert_eq!(at, 4096);
        assert!(catalog.pages.iter().map(|p| p.length).sum::<usize>() > CATALOG_BYTES);
        let (first, last, next) = ("a".repeat(64), "b".repeat(64), "c".repeat(64));
        catalog
            .record(29, &[episode(&first), episode(&last)])
            .expect("record selected page");
        catalog.record(30, &[]).expect("record hidden page");
        catalog
            .record(31, &[episode(&next)])
            .expect("record next visible page");
        catalog.finish().expect("complete catalog");
        assert!(catalog.bytes() <= CATALOG_BYTES);
        let mut selected = catalog.open(Some(&first)).expect("open selected page");
        assert_eq!(
            selected.next().expect("read first episode").work.parts[0].key,
            "e3712"
        );
        assert!(selected.done());
        let mut selected = catalog
            .open(Some(&format!("{last}{first}")))
            .expect("open boundary selection");
        assert_eq!(
            selected.next().expect("read selected page").work.parts[0].key,
            "e3712"
        );
        assert_eq!(
            selected.next().expect("read next visible page").work.parts[127].key,
            "e4095"
        );
        assert!(selected.done());
        assert!(matches!(catalog.open(Some(&"d".repeat(64))), Err(err) if err == STALE));
    }

    #[test]
    fn original_choice_fingerprint_survives_packing_and_duplicate_ids_are_rejected() {
        let pages = [page(0, 2, Some("next".into())), page(2, 1, None)];
        let mut catalog = index_pages(
            &pages[0].work,
            Instant::now(),
            &AtomicBool::new(false),
            |r| Ok(pages[usize::from(r.cursor.is_some())].clone()),
        )
        .expect("index two pages");
        assert_eq!(
            catalog.fingerprint,
            sha256_hex(&serde_json::to_vec(&pages).expect("encode original pages"))
        );
        let id = "a".repeat(64);
        catalog
            .record(0, &[episode(&id)])
            .expect("record original id");
        catalog
            .record(1, &[episode(&id)])
            .expect("record duplicate id before validation");
        assert_eq!(catalog.finish(), Err(INVALID.into()));
    }

    #[test]
    fn repeated_cursors_excess_parts_and_cancellation_do_not_return_partial_catalogs() {
        let work = page(0, 0, None).work;
        let cancelled = AtomicBool::new(false);
        let duplicate = index_pages(&work, Instant::now(), &cancelled, |req| {
            Ok(page(
                usize::from(req.cursor.is_some()),
                1,
                Some("again".into()),
            ))
        });
        assert!(matches!(duplicate, Err(err) if err == INVALID));
        let repeated_part = index_pages(&work, Instant::now(), &cancelled, |req| {
            Ok(page(1, 1, req.cursor.is_none().then(|| "next".into())))
        });
        assert!(matches!(repeated_part, Err(err) if err == INVALID));
        let mut count = 0;
        let oversized = index_pages(&work, Instant::now(), &cancelled, |_| {
            let start = count;
            count += 256;
            Ok(page(start, 256, Some(format!("part-{count}"))))
        });
        assert!(matches!(oversized, Err(err) if err == LIMIT));
        cancelled.store(true, Ordering::Release);
        let stopped = index_pages(&work, Instant::now(), &cancelled, |_| panic!("cancelled"));
        assert!(matches!(stopped, Err(err) if err == "source.cancelled"));
    }

    #[test]
    fn packed_pages_reject_overexpansion_and_trailing_data() {
        let raw = serde_json::to_vec(&page(0, 1, None)).expect("encode test page");
        let mut packed = PackedPage::encode(&raw).expect("compress test page");
        packed.length = CATALOG_BYTES + 1;
        assert!(matches!(packed.decode(), Err(err) if err == LIMIT));
        packed.length = raw.len() - 1;
        assert!(matches!(packed.decode(), Err(err) if err == INVALID));
        packed.length = raw.len();
        packed.data = [packed.data.as_ref(), &[0]].concat().into_boxed_slice();
        assert!(matches!(packed.decode(), Err(err) if err == INVALID));
    }

    #[test]
    fn catalog_and_rendition_tokens_never_replace_explicit_consent() {
        let root = tempfile::tempdir().expect("temporary profile");
        let dir = root.path().to_str().expect("UTF-8 test profile path");
        let selection = WasmSourceSelection {
            source_id: "synthetic".into(),
            expected_sha256: "a".repeat(64),
            expected_origins: vec!["https://source.test".into()],
            expected_cover_origins: vec![],
        };
        let request = VideoResolutionRequest {
            book_url: "https://source.test/show".into(),
            choice_id: "b".repeat(64),
            page: 0,
            token: "c".repeat(64),
            operation_id: "test".into(),
        };
        assert!(matches!(
            fetch_catalog(dir, &selection, &request.book_url, &request.token, "test", false),
            Err(err) if err == DENIED
        ));
        assert!(matches!(
            fetch(dir, &selection, request, false), Err(err) if err == DENIED
        ));
    }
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
