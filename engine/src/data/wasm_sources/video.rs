//! Offline WASM discovery and an explicit, revocable selection. Neither
//! descriptors nor origin URLs with temporary credentials cross the bridge.
use super::{
    SourceContext, WasmSourceSelection,
    attachments::CaptionScope,
    check_linked_origin, host,
    resolution::{Grant, book},
    sha256_hex, validate_public_https_url,
};
use crate::domain::video::{VideoEpisode, VideoQuality, VideoQualityPage, VideoTimeline};
use nextreader_source_host::media::supports;
use nextreader_source_sdk::media::{Part, Request, Response, VideoChoice};
use std::time::{SystemTime, UNIX_EPOCH};
use url::{Position, Url};

mod adaptive;
mod broadcast;
mod content;
pub mod resolver;
mod storyboard;
mod stream;
use resolver::Lookup;
pub(super) fn clear_lookups(dir: &str) {
    resolver::clear(dir);
}
pub(crate) use adaptive::Session as AdaptiveSession;
pub use stream::VideoStream;

const DENIED: &str = "video.permission";
const INVALID: &str = "video.invalid";
const STALE: &str = "video.stale";
const EXPIRED: &str = "video.expired";
const UNSUPPORTED: &str = "video.unsupported";
const LIMIT: &str = "video.limit";

/// One selected direct file and its same-origin tracks. No serialization or Debug.
pub struct VideoAsset {
    grant: Grant,
    extractor: Option<Grant>,
    choice: VideoChoice,
    quality: VideoQuality,
    timeline: VideoTimeline,
    progress: String,
    subtitle_expiry: Vec<Option<u64>>,
    caption_scope: Option<CaptionScope>,
    storyboard: Option<storyboard::Storyboard>,
}

impl VideoAsset {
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
            |grant: &Grant| grant.profile == dir && id.is_none_or(|id| grant.source_id == id);
        matches(&self.grant) || self.extractor.as_ref().is_some_and(matches)
    }

    fn caption_current(&self, index: usize) -> bool {
        self.subtitle_expiry.get(index).is_some_and(|expiry| {
            expiry.is_none_or(|until| {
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

    fn check(&self) -> Result<(), String> {
        if let Some(expiry) = self.choice.expires_at {
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|_| EXPIRED)?;
            if expiry <= now.as_secs() {
                return Err(EXPIRED.into());
            }
        }
        self.grant.current()?;
        if let Some(extractor) = &self.extractor {
            extractor.current()?;
        }
        Ok(())
    }

    fn policy(&self) -> &super::NetworkPolicy {
        &self.extractor.as_ref().unwrap_or(&self.grant).policy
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
        let raw = match subtitle {
            Some(index) => {
                let caption = self.choice.subtitles.get(index).ok_or(INVALID)?;
                if !self.caption_current(index) {
                    return Err(EXPIRED.into());
                }
                &caption.url
            }
            None => &self.choice.url,
        };
        let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
        self.policy()
            .validate_cached_response(raw, "")
            .map_err(|_| DENIED)?;
        self.check()?;
        let stream = stream::open(
            url,
            range,
            subtitle.is_some(),
            self.quality.format.as_deref(),
            self.quality.audio_only,
            self.quality.live && !self.quality.seekable && subtitle.is_none(),
        )?;
        // Recheck before releasing any bytes. No install lock spans network I/O.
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

/// Expand one explicitly selected server at a time. Return public labels only.
pub fn options(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    choice_id: &str,
    page: u32,
) -> Result<VideoQualityPage, String> {
    if choice_id.len() != 64 || !choice_id.bytes().all(|b| b.is_ascii_hexdigit()) || page >= 8 {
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
    if !matches!(choice_id.len(), 64 | 128)
        || !choice_id.bytes().all(|byte| byte.is_ascii_hexdigit())
    {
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
    check_linked_origin(clean, origins).map_err(|_| DENIED)?;
    let url = validate_public_https_url(clean).map_err(|_| DENIED)?;
    let key = url.path().strip_prefix('/').ok_or(INVALID)?;
    if url.as_str() != clean
        || key.is_empty()
        || key.len() > 256
        || key.starts_with('/')
        || key.contains("//")
        || key.contains(':')
        || key.split('%').skip(1).any(|s| {
            s.get(..2)
                .and_then(|hex| u8::from_str_radix(hex, 16).ok())
                .is_none_or(|b| b.is_ascii() && b != b' ')
        })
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
            .any(|e| e.id == nextreader_source_host::broadcast::ID);
        match content::resolve(content::Query {
            dir,
            grant: &grant,
            wasm: &wasm,
            ctx: &ctx,
            key,
            selected: choice_id,
            previews,
            metadata_only,
            lookup,
            network: features
                .enabled
                .iter()
                .any(|e| e.id == nextreader_source_host::content::RESOLVE_ID),
        }) {
            Ok((episodes, chosen)) if !episodes.is_empty() => {
                grant.current()?;
                return Ok((
                    episodes,
                    chosen.map(|((track, extractor), episode)| {
                        let content::Selected {
                            choice,
                            quality,
                            timeline,
                            storyboard,
                            subtitle_expiry,
                        } = track;
                        let content::Episode {
                            progress,
                            part_key,
                            segment_key,
                        } = episode;
                        let caption_scope = (!quality.live && !quality.replay).then(|| {
                            let clean = book_url.split(['?', '#']).next().unwrap_or_default();
                            CaptionScope::new(
                                selected.clone(),
                                clean.to_owned(),
                                part_key,
                                segment_key,
                                format!("https://{}", quality.host),
                            )
                        });
                        VideoAsset {
                            grant,
                            choice,
                            quality,
                            timeline,
                            storyboard,
                            extractor,
                            progress,
                            caption_scope,
                            subtitle_expiry,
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
                    progress,
                    quality,
                    timeline: VideoTimeline::default(),
                    storyboard: None,
                    extractor: None,
                    caption_scope: None,
                    subtitle_expiry: vec![None; choice.subtitles.len()],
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
                    sub.origin() == url.origin()
                        && matches!(extension(&sub).as_str(), "vtt" | "srt" | "ass" | "ssa")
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
