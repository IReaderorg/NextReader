//! Offline WASM discovery and an explicit, revocable selection. Neither
//! descriptors nor origin URLs with temporary credentials cross the bridge.
use super::{
    NetworkPolicy, SourceContext, WasmSourceSelection,
    attachments::CaptionScope,
    host,
    resolution::{Grant, book},
    sha256_hex, validate_public_https_url,
};
use crate::domain::video::{VideoEpisode, VideoQuality, VideoQualityPage, VideoTimeline};
use omnira_source_host::media::supports;
use omnira_source_sdk::media::{Part, Request, Response, VideoChoice};
use std::time::{SystemTime, UNIX_EPOCH};
use url::{Position, Url};

mod adaptive;
mod broadcast;
mod content;
#[cfg(feature = "cli-dev")]
pub mod probe;
mod redirect;
pub mod resolver;
mod storyboard;
mod stream;
use resolver::Lookup;
pub(super) fn clear_lookups(dir: &str) {
    resolver::clear(dir);
}
pub(crate) use adaptive::Session as AdaptiveSession;
pub use stream::VideoStream;
pub(super) use stream::caption_format;

const DENIED: &str = "video.permission";
const INVALID: &str = "video.invalid";
const STALE: &str = "video.stale";
const EXPIRED: &str = "video.expired";
const UNSUPPORTED: &str = "video.unsupported";
const LIMIT: &str = "video.limit";

// The original ABI 1 Subtitle carries only a language and URL. Keep the
// additional metadata from a resolved track local to the playback ticket.
#[derive(Clone, Copy, Default)]
struct CaptionAccess {
    expires_at: Option<u64>,
    format: Option<&'static str>,
}

/// One selected direct file and its same-origin tracks. No serialization or Debug.
pub struct VideoAsset {
    grant: Grant,
    redirects: redirect::Approvals,
    shelf: Option<ShelfEpisode>,
    extractor: Option<Grant>,
    choice: VideoChoice,
    quality: VideoQuality,
    timeline: VideoTimeline,
    progress: String,
    captions: Vec<CaptionAccess>,
    caption_scope: Option<CaptionScope>,
    storyboard: Option<storyboard::Storyboard>,
}

// The progress ledger remains authoritative. The shelf displays labels from
// the chosen catalog row, never an extractor URL, playback ticket or cookie.
struct ShelfEpisode {
    book: String,
    title: String,
    kind: &'static str,
    part_digest: String,
    current: String,
    next: Option<String>,
}

impl ShelfEpisode {
    fn for_choice(
        book: &str,
        choice: Option<&str>,
        episodes: &[VideoEpisode],
        work: Option<&content::Episode>,
    ) -> Option<Self> {
        let selected = choice?;
        if !super::saved::public_work(book) {
            return None;
        }
        // The suffix of a resolved selection identifies the rendition. The
        // leading catalog choice still belongs to the same episode.
        let parent = selected.get(..64)?;
        let index = episodes
            .iter()
            .position(|row| row.choices.iter().any(|quality| quality.id == parent))?;
        Some(Self {
            book: book.to_owned(),
            part_digest: sha256_hex(episodes[index].key.as_bytes()),
            title: work.map_or_else(|| episodes[index].title.clone(), |w| w.work_title.clone()),
            kind: if episodes.len() > 1
                || work.is_some_and(|w| {
                    matches!(
                        w.work_kind.as_str(),
                        "series" | "serial" | "anime" | "tv" | "tv_series"
                    )
                }) {
                "series"
            } else {
                "movie"
            },
            current: episodes[index].title.clone(),
            next: episodes.get(index + 1).map(|row| row.title.clone()),
        })
    }
}

impl VideoAsset {
    pub(in crate::data) fn shelf_position(
        &self,
        conn: &rusqlite::Connection,
        key: &str,
    ) -> Result<(), String> {
        if let Some(episode) = &self.shelf {
            let saved = super::saved::shelf::playback(
                conn,
                &self.grant.source_id,
                &episode.book,
                (key, &episode.part_digest),
                Some(&episode.current),
                episode.next.as_deref(),
            )?;
            if !saved
                && !self.quality.audio_only
                && !self.quality.replay
                && self
                    .grant
                    .policy
                    .approved_origins
                    .first()
                    .is_some_and(|origin| {
                        work_key(&episode.book, std::slice::from_ref(origin)).is_ok()
                    })
            {
                super::saved::visits::playback(
                    conn,
                    &self.grant.source_id,
                    &episode.book,
                    &episode.title,
                    episode.kind,
                    (key, &episode.part_digest),
                    (&episode.current, episode.next.as_deref()),
                )?;
            }
        }
        Ok(())
    }

    pub(crate) fn caption_scope(&self) -> Option<(&str, &CaptionScope)> {
        self.caption_scope
            .as_ref()
            .map(|scope| (self.grant.profile.as_str(), scope))
    }

    pub(crate) fn progress_key(&self) -> Option<String> {
        (self.quality.seekable && !self.quality.live).then(|| self.progress.clone())
    }

    pub(crate) fn belongs_to(&self, dir: &str) -> bool {
        self.grant.profile == dir
    }

    pub(in crate::data) fn uses_source(&self, dir: &str, id: Option<&str>) -> bool {
        let matches =
            |grant: &Grant| grant.profile == dir && id.is_none_or(|id| grant.uses_source(id));
        matches(&self.grant) || self.extractor.as_ref().is_some_and(matches)
    }

    fn caption_current(&self, index: usize) -> bool {
        self.captions.get(index).is_some_and(|caption| {
            caption.expires_at.is_none_or(|until| {
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .is_ok_and(|now| now.as_secs() < until)
            })
        })
    }

    pub(crate) fn downloadable_subtitle(&self, index: usize) -> bool {
        self.quality.download_allowed
            && !self.quality.live
            && !self.quality.adaptive
            && self.caption_current(index)
            && u32::try_from(index).is_ok_and(|id| self.quality.subtitle_downloads.contains(&id))
    }

    pub fn quality(&self) -> &VideoQuality {
        &self.quality
    }

    pub(crate) fn offline_identity(&self, dir: &str) -> Result<String, String> {
        if self.grant.profile != dir
            || !self.quality.download_allowed
            || self.quality.live
            || self.quality.adaptive
            || self.quality.deferred
        {
            return Err(DENIED.into());
        }
        self.check()?;
        let url = validate_public_https_url(&self.choice.url).map_err(|_| DENIED)?;
        self.policy()
            .validate_cached_response(&self.choice.url, "")
            .map_err(|_| DENIED)?;
        let identity = (
            &self.grant.source_id,
            &self.quality.id,
            &self.quality.format,
            self.extractor.as_ref().map(|g| &g.source_id),
            url.origin().ascii_serialization(),
            url.path(),
        );
        Ok(sha256_hex(
            &serde_json::to_vec(&identity).map_err(|_| INVALID)?,
        ))
    }

    pub fn timeline(&self) -> &VideoTimeline {
        &self.timeline
    }
}

impl VideoAsset {
    pub fn subtitles(&self) -> usize {
        self.choice.subtitles.len()
    }

    fn playback_session(&self) -> Option<&omnira_source_host::runtime::PlaybackSession> {
        self.extractor.as_ref().and_then(Grant::playback_session)
    }

    fn check(&self) -> Result<(), String> {
        if let Some(expiry) = self.choice.expires_at {
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|_| EXPIRED)?;
            if expiry <= now.as_secs() {
                return Err(EXPIRED.into());
            }
        }
        // A revoked install or extractor invalidates this video ticket.
        // Use the player's stale result (410), never a network error (502).
        self.grant.current().map_err(|_| STALE)?;
        if let Some(extractor) = &self.extractor {
            extractor.current().map_err(|_| STALE)?;
        }
        Ok(())
    }

    fn policy(&self) -> &super::NetworkPolicy {
        &self.extractor.as_ref().unwrap_or(&self.grant).policy
    }

    /// The source's public primary origin, used as the Referer for media
    /// requests when no session supplies one. Only the origin leaves the
    /// engine (no path or query), matching browser cross-origin defaults.
    pub(super) fn media_referer(&self) -> Option<String> {
        self.grant
            .policy
            .approved_origins
            .first()
            .map(|origin| format!("{}/", origin.trim_end_matches('/')))
    }

    pub(crate) fn destination_allowed(&self) -> bool {
        self.quality.cast_allowed
            && !self.quality.live
            && !self.quality.adaptive
            && !self.quality.deferred
            && validate_public_https_url(&self.choice.url)
                .is_ok_and(|url| url.query().is_none() && url.fragment().is_none())
            && self
                .policy()
                .validate_cached_response(&self.choice.url, "")
                .is_ok()
            && self.still_allowed()
    }

    pub(crate) fn stream_health(&self, error: Option<&str>, elapsed: std::time::Duration) {
        // The resolver that provided the stream owns its health signal.
        self.extractor
            .as_ref()
            .unwrap_or(&self.grant)
            .record("source_stream", error, elapsed);
    }

    pub fn still_allowed(&self) -> bool {
        self.check().is_ok()
    }

    pub fn open(
        &self,
        range: Option<&str>,
        subtitle: Option<usize>,
    ) -> Result<VideoStream, String> {
        self.open_while(range, subtitle, &|| true)
    }

    pub(in crate::data) fn open_while(
        &self,
        range: Option<&str>,
        subtitle: Option<usize>,
        active: &dyn Fn() -> bool,
    ) -> Result<VideoStream, String> {
        if !active() {
            return Err(STALE.into());
        }
        let (raw, format) = match subtitle {
            Some(index) => {
                let caption = self.choice.subtitles.get(index).ok_or(INVALID)?;
                if !self.caption_current(index) {
                    return Err(EXPIRED.into());
                }
                (
                    &caption.url,
                    self.captions.get(index).and_then(|c| c.format),
                )
            }
            None => (&self.choice.url, self.quality.format.as_deref()),
        };
        let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
        self.check()?;
        if subtitle.is_some()
            && self
                .extractor
                .as_ref()
                .is_some_and(Grant::can_propose_media)
        {
            // Apply the same per-ticket policy to captions and video redirects.
            self.media_origin(&url, true)?;
        } else {
            self.policy()
                .validate_cached_response(raw, "")
                .map_err(|_| DENIED)?;
        }
        let stream = stream::open(
            &url,
            range,
            subtitle.is_some(),
            format,
            self.quality.audio_only,
            self.quality.live && !self.quality.seekable && subtitle.is_none(),
            &redirect::FileRoute::new(self, &url, subtitle, active),
        )?;
        // Recheck before releasing any bytes. No install lock spans network I/O.
        if !active() {
            return Err(STALE.into());
        }
        self.check()?;
        if subtitle.is_some_and(|i| !self.caption_current(i)) {
            return Err(EXPIRED.into());
        }
        Ok(stream)
    }
}

pub fn catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<Vec<VideoEpisode>, String> {
    resolve(dir, selection, book_url, None, None, &mut Lookup::Passive)
        .map(|(episodes, _)| episodes)
}

// One catalog ID, zero or more selected intermediate routes, and at
// most one final rendition. Each component is a complete SHA-256 digest.
fn selection_path(id: &str, terminal: bool) -> bool {
    let limit = omnira_source_host::dependencies::MAX_EXTRACTORS + usize::from(terminal);
    !id.is_empty()
        && id.len() <= 64 * limit
        && id.len().is_multiple_of(64)
        && id.bytes().all(|b| b.is_ascii_hexdigit())
}

/// Expand one explicitly selected server at a time. Return public labels only.
pub fn options(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    choice_id: &str,
    page: u32,
) -> Result<VideoQualityPage, String> {
    if !selection_path(choice_id, false) || page >= 8 {
        return Err(INVALID.into());
    }
    let mut result = VideoQualityPage::default();
    let (_, asset) = resolve(
        dir,
        selection,
        book_url,
        Some(choice_id),
        Some((page, &mut result)),
        &mut Lookup::Passive,
    )?;
    finish_options(page, result, asset)
}

fn finish_options(
    page: u32,
    mut result: VideoQualityPage,
    asset: Option<VideoAsset>,
) -> Result<VideoQualityPage, String> {
    if result.choices.is_empty() && !result.has_next_page {
        let asset = asset.filter(|_| page == 0).ok_or(STALE)?;
        result.choices.push(asset.quality);
    }
    Ok(result)
}

pub fn select(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    choice_id: &str,
) -> Result<VideoAsset, String> {
    if !selection_path(choice_id, true) {
        return Err(INVALID.into());
    }
    let (_, asset) = resolve(
        dir,
        selection,
        book_url,
        Some(choice_id),
        None,
        &mut Lookup::Passive,
    )?;
    asset.ok_or_else(|| STALE.into())
}

// Only the relative path is a work identity. Never send tracking parameters,
// fragments, credentials or ambiguous path separators into the guest.
pub(super) fn work_key(book_url: &str, origins: &[String]) -> Result<String, String> {
    if book_url.len() > 4096 {
        return Err(LIMIT.into());
    }
    let clean = book_url.split(['?', '#']).next().ok_or(INVALID)?;
    let url = NetworkPolicy::strict(origins.to_vec())
        .validate_cached_url(clean, false)
        .map_err(|_| DENIED)?;
    let key = url.path().strip_prefix('/').ok_or(INVALID)?;
    let lower = key.to_ascii_lowercase();
    if key.is_empty()
        || key.len() > 1024
        || key.starts_with('/')
        || key.contains("//")
        || key.split('/').any(|part| matches!(part, "." | ".."))
        || key.chars().any(char::is_control)
        || ["%3f", "%23", "%5c", "%2f%2f", "%25"]
            .into_iter()
            .any(|s| lower.contains(s))
    {
        return Err(INVALID.into());
    }
    Ok(key.to_owned())
}

// Deliberately independent of the installed revision, signed URL, server,
// quality and extractor. The original source owns the episode identity.
fn position_key(
    source: &str,
    work: &str,
    part: &str,
    segment: &str,
    kind: &str,
) -> Result<String, String> {
    let identity = ("media.position.v1", source, work, part, segment, kind);
    Ok(sha256_hex(
        &serde_json::to_vec(&identity).map_err(|_| INVALID)?,
    ))
}

/// Recover a checkpoint only when the local declaration identifies one
/// seekable video. Never resolve an edition or guess which episode was last.
pub(super) fn declared_position(
    grant: &Grant,
    book: &str,
    page: &omnira_source_host::content::Response,
) -> Option<String> {
    let work = &page.work;
    let [part] = work.parts.as_slice() else {
        return None;
    };
    let mut videos = part.segments.iter().filter(|row| row.kind == "video");
    let segment = videos.next()?;
    if videos.next().is_some()
        || page.next_cursor.is_some()
        || omnira_source_host::content::playback_index(work)
        || !segment
            .tracks
            .iter()
            .any(|track| track.kind == "video" && track.seekable)
        || work_key(book, grant.policy.approved_origins.get(..1)?).ok()? != work.key
        || broadcast::Guide::read(work, part).ok()?.is_some()
    {
        return None;
    }
    position_key(
        &grant.source_id,
        &work.key,
        &part.key,
        &segment.key,
        "video",
    )
    .ok()
}

/// The visible catalog and, only for a matching selection, its private playback data.
type Projection<T> = (Vec<VideoEpisode>, Option<T>);

fn resolve(
    dir: &str,
    selected: &WasmSourceSelection,
    book_url: &str,
    choice_id: Option<&str>,
    previews: Option<(u32, &mut VideoQualityPage)>,
    lookup: &mut Lookup,
) -> Result<Projection<VideoAsset>, String> {
    let snapshot =
        book::inspect(dir, selected, book::Area::Video).map_err(|error| match error.as_str() {
            "source.invalid_response" => INVALID.to_owned(),
            "source.permission" => DENIED.to_owned(),
            _ => error,
        })?;
    let Some(book::Snapshot {
        grant,
        wasm,
        review,
        features,
    }) = snapshot
    else {
        return if choice_id.is_some() {
            Err(STALE.into())
        } else {
            Ok((Vec::new(), None))
        };
    };
    let ctx = SourceContext::new(grant.policy.clone());
    let runtime = host().for_source(&grant.source_id)?;
    if features
        .enabled
        .iter()
        .any(|entry| entry.id == "source.content" && entry.version == 1)
    {
        let key = work_key(book_url, &grant.policy.approved_origins)?;
        let metadata_only = features.enabled.iter().any(|e| e.id == "source.metadata");
        let broadcast = features
            .enabled
            .iter()
            .any(|e| e.id == omnira_source_host::broadcast::ID);
        match content::resolve(content::Query {
            dir,
            grant: &grant,
            wasm: &wasm,
            ctx: &ctx,
            key,
            selected: choice_id,
            previews,
            metadata_only,
            extractor_choices: features.extractor_choices(),
            playback_links: features.enabled.iter().any(|e| {
                e.id == omnira_source_host::content::PLAYBACK_LINKS_ID
                    && e.version == omnira_source_host::content::VERSION
            }),
            lookup,
            network: features
                .enabled
                .iter()
                .any(|e| e.id == omnira_source_host::content::RESOLVE_ID),
        }) {
            Ok((episodes, chosen)) if !episodes.is_empty() => {
                grant.current()?;
                let shelf = ShelfEpisode::for_choice(
                    book_url,
                    choice_id,
                    &episodes,
                    chosen.as_ref().map(|(_, episode)| episode),
                );
                return Ok((
                    episodes,
                    chosen.map(|((track, extractor), episode)| {
                        let content::Selected {
                            choice,
                            quality,
                            timeline,
                            storyboard,
                            captions,
                        } = track;
                        let content::Episode {
                            subtitle_handles,
                            progress,
                            part_key,
                            segment_key,
                            ..
                        } = episode;
                        let caption_scope = (!quality.live && !quality.replay).then(|| {
                            let clean = book_url.split(['?', '#']).next().unwrap_or_default();
                            let mut scope = CaptionScope::new(
                                selected.clone(),
                                clean.to_owned(),
                                part_key,
                                segment_key,
                                format!("https://{}", quality.host),
                            );
                            if features.enabled.iter().any(|e| {
                                e.id == omnira_source_host::capabilities::SUBTITLE_PROVIDERS
                                    && e.version == 1
                            }) {
                                scope.attach_providers(&grant, subtitle_handles);
                            }
                            scope
                        });
                        VideoAsset {
                            grant,
                            redirects: redirect::Approvals::default(),
                            shelf,
                            choice,
                            quality,
                            timeline,
                            storyboard,
                            extractor,
                            progress,
                            caption_scope,
                            captions,
                        }
                    }),
                ));
            }
            Err(error) if broadcast || error != "source.unsupported" => return Err(error),
            _ => {}
        }
        if matches!(lookup, Lookup::CatalogPlan(Some(_))) {
            grant.current()?;
            return Ok((Vec::new(), None));
        }
        if !matches!(lookup, Lookup::Passive | Lookup::CatalogPlan(None)) {
            return Err(STALE.into());
        }
        // A non-video work never marks the whole module as video-free.
        if review.media.is_none() || metadata_only || broadcast {
            return Ok((Vec::new(), None));
        }
    }
    if matches!(
        lookup,
        Lookup::Approved { .. } | Lookup::CatalogFetch { .. }
    ) {
        return Err(STALE.into());
    }
    let Some(ad) = review
        .media
        .filter(|ad| supports(ad, "movie") || supports(ad, "serial"))
    else {
        return Ok((Vec::new(), None));
    };
    for kind in &ad.kinds {
        if !matches!(kind.as_str(), "movie" | "serial") {
            continue;
        }
        let request = Request {
            media_kind: kind.clone(),
            work_key: work_key(book_url, &grant.policy.approved_origins)?,
        };
        // A mixed source may expose only one of its declared kinds for a work.
        let response = match runtime.media(&wasm, &request, &ctx) {
            Ok(response) => response,
            Err(error) => match error.as_str() {
                "media.invalid" | "media.unsupported" => continue,
                "media.expired" => return Err(EXPIRED.into()),
                "media.permission" => return Err(DENIED.into()),
                "media.limit" => return Err(LIMIT.into()),
                _ => return Err(INVALID.into()),
            },
        };
        let (episodes, choice) = project(response, &grant.revision, choice_id)?;
        if episodes.is_empty() {
            continue;
        }
        grant.current()?;
        let asset = match choice {
            Some((choice, part_key, segment_key)) => {
                let progress = position_key(
                    &grant.source_id,
                    &request.work_key,
                    &part_key,
                    &segment_key,
                    &request.media_kind,
                )?;
                let quality = episodes
                    .iter()
                    .flat_map(|episode| &episode.choices)
                    .find(|row| choice_id == Some(row.id.as_str()))
                    .cloned()
                    .ok_or(STALE)?;
                Some(VideoAsset {
                    grant,
                    redirects: redirect::Approvals::default(),
                    shelf: ShelfEpisode::for_choice(book_url, choice_id, &episodes, None),
                    progress,
                    quality,
                    timeline: VideoTimeline::default(),
                    storyboard: None,
                    extractor: None,
                    caption_scope: None,
                    captions: vec![CaptionAccess::default(); choice.subtitles.len()],
                    choice,
                })
            }
            None => None,
        };
        return Ok((episodes, asset));
    }
    Err(UNSUPPORTED.into())
}

fn project(
    response: Response,
    revision: &str,
    selected: Option<&str>,
) -> Result<Projection<(VideoChoice, String, String)>, String> {
    let mut result = Vec::new();
    let mut picked = None;
    for item in response.items {
        let Some(Part::Video { key, choices }) = item.parts.into_iter().next() else {
            return Err(INVALID.into());
        };
        let mut qualities = Vec::new();
        for (index, mut choice) in choices.into_iter().enumerate() {
            let url = validate_public_https_url(&choice.url).map_err(|_| DENIED)?;
            let Some(format) = stream::format(&url, None, false) else {
                continue;
            };
            // The approved playback host is the only host the viewer sees.
            // Never make an implicit request to another host for captions.
            choice.subtitles.retain(|track| {
                validate_public_https_url(&track.url).is_ok_and(|sub| {
                    sub.origin() == url.origin() && caption_format(&sub, None).is_some()
                })
            });
            let binding = (
                revision,
                &response.work_key,
                &response.media_kind,
                &item.key,
                &item.title,
                item.season,
                item.episode,
                &key,
                index,
                &choice,
            );
            let id = sha256_hex(&serde_json::to_vec(&binding).map_err(|_| INVALID)?);
            let chosen = selected == Some(id.as_str());
            qualities.push(VideoQuality {
                id,
                label: choice.quality.clone(),
                host: url[Position::BeforeHost..Position::AfterPort].to_owned(),
                subtitles: choice
                    .subtitles
                    .iter()
                    .map(|s| s.language.clone())
                    .collect(),
                subtitle_downloads: Vec::new(),
                server: None,
                language: None,
                edition: None,
                codec: None,
                format: Some(format.into()),
                resolution: None,
                audio_only: false,
                deferred: false,
                adaptive: matches!(format, "hls" | "dash"),
                seekable: true,
                live: false,
                replay: false,
                cast_allowed: false,
                download_allowed: false,
                expires_at: choice
                    .expires_at
                    .map(i64::try_from)
                    .transpose()
                    .map_err(|_| INVALID)?,
            });
            if chosen {
                picked = Some((choice, item.key.clone(), key.clone()));
            }
        }
        if !qualities.is_empty() {
            result.push(VideoEpisode {
                key: item.key,
                title: item.title,
                season: item.season,
                episode: item.episode,
                broadcast: None,
                choices: qualities,
            });
        }
    }
    Ok((result, picked))
}

fn extension(url: &Url) -> String {
    url.path()
        .rsplit_once('.')
        .map(|(_, ext)| ext.to_ascii_lowercase())
        .unwrap_or_default()
}
