//! Projection from the optional work graph to the decoder's small catalog.
//! Selection is by stable keys. Only the selected deferred track is resolved.
use super::super::playback_services;
use super::{
    CaptionAccess, Grant, INVALID, LIMIT, STALE, UNSUPPORTED,
    broadcast::{self, Guide},
    caption_format, host,
    resolver::{INDEX_CHOICES, INDEX_EPISODES, INDEX_PAGES},
};
use crate::domain::video::{
    VideoCue, VideoEpisode, VideoMarker, VideoQuality, VideoQualityPage, VideoTimeline,
};
use omnira_source_host::{
    content::{Part, Request, Response, Segment, Track, Work},
    dependencies::{ExtractorTarget, extractor_reference},
    policy::{NetworkPolicy, validate_public_https_url},
    repository::InstalledWasmSource,
    runtime::SourceContext,
};
use omnira_source_sdk::media::{Subtitle, VideoChoice};
use std::collections::{HashMap, HashSet};
use url::{Position, Url};

mod extractor;

pub(super) struct Selected {
    pub choice: VideoChoice,
    pub quality: VideoQuality,
    pub timeline: VideoTimeline,
    pub storyboard: Option<super::storyboard::Storyboard>,
    pub(super) captions: Vec<CaptionAccess>,
}
const MAX_EPISODES: usize = 512;
const MAX_CHOICES: usize = 1024;
const MAX_MATCHES: usize = 16;

/// Keep the common short, single-page menu flat. Above this threshold
/// projecting all eligible installations inline could exceed the host limit.
pub(super) fn group_extractor_hosts(work: &Work) -> bool {
    work.parts
        .iter()
        .flat_map(|part| &part.segments)
        .flat_map(|segment| &segment.tracks)
        .filter(|track| matches!(track.kind.as_str(), "audio" | "video"))
        .nth(MAX_CHOICES / MAX_MATCHES)
        .is_some()
}

/// The player and the offline author replay must bind exactly the same row.
pub(super) fn choice_key(
    grant: &Grant,
    work: &Work,
    part: &Part,
    segment: &Segment,
    track: &Track,
    guide: Option<&Guide>,
    installation: Option<&InstalledWasmSource>,
) -> Result<String, String> {
    let binding = (
        &grant.selection_revision,
        &work.key,
        &part.key,
        &segment.key,
        &track.key,
        &track.deferred_key,
        &track.kind,
        &track.label,
        &track.language,
        &track.edition,
        &track.server,
    );
    if let Some(row) = installation {
        return broadcast::selection(
            &(
                "extract/root/v1",
                binding,
                &row.id,
                &row.sha256,
                &row.approved_origins,
            ),
            guide,
            track,
        );
    }
    broadcast::selection(&binding, guide, track)
}

fn direct(track: &Track) -> Result<Option<Url>, String> {
    let Some(value) = &track.url else {
        return Ok(None);
    };
    let url = validate_public_https_url(value).map_err(|_| super::DENIED)?;
    if super::stream::format(&url, track.format.as_deref(), track.kind == "audio").is_none() {
        return Err(UNSUPPORTED.into());
    }
    Ok(Some(url))
}

fn timeline(segment: &Segment) -> Result<VideoTimeline, String> {
    let ms = |time| u32::try_from(time).map_err(|_| LIMIT.to_owned());
    let mut result = VideoTimeline::default();
    for cue in &segment.transcript {
        result.transcript.push(VideoCue {
            start_ms: ms(cue.start_ms)?,
            end_ms: ms(cue.end_ms)?,
            text: cue.text.clone(),
        });
    }
    for marker in &segment.markers {
        result.markers.push(VideoMarker {
            kind: marker.kind.clone(),
            start_ms: ms(marker.start_ms)?,
            end_ms: ms(marker.end_ms)?,
        });
    }
    Ok(result)
}

struct Caption<'a> {
    track: Subtitle,
    title: Option<&'a str>,
    access: CaptionAccess,
    downloadable: bool,
}

fn caption_title(value: &str) -> Option<&str> {
    ((1..=64).contains(&value.len())
        && value == value.trim()
        && value.chars().any(char::is_alphanumeric)
        && value
            .chars()
            .all(|c| c.is_alphanumeric() || " -_()[]".contains(c)))
    .then_some(value)
}

// Keep ordinary language labels exactly as before. Disambiguate only
// same-language siblings, without exposing a URL, a filename or a track key.
fn caption_labels(captions: &[Caption<'_>]) -> Vec<String> {
    captions
        .iter()
        .map(|caption| {
            let language = &caption.track.language;
            if let Some(title) = caption.title
                && captions.iter().any(|other| {
                    other.title != Some(title)
                        && other.track.language.eq_ignore_ascii_case(language)
                })
            {
                return title.to_owned();
            }
            language.clone()
        })
        .collect()
}

// A direct track may name a caption host already reviewed for this source.
// Extractors never borrow the catalog's grants. A public resolver can propose
// another origin, but the playback ticket must still authorize its request.
#[derive(Clone, Copy)]
enum CaptionScope<'a> {
    Source(&'a NetworkPolicy),
    Resolver(Option<&'a Grant>, Option<&'a str>),
}

impl CaptionScope<'_> {
    fn permits(self, url: &str) -> bool {
        match self {
            Self::Source(policy) => policy.validate_cached_response(url, "").is_ok(),
            Self::Resolver(service, _) => service.is_some_and(|grant| {
                grant.can_propose_media() || grant.policy.validate_cached_response(url, "").is_ok()
            }),
        }
    }
}

fn subtitles<'a>(
    segment: &'a Segment,
    video: &Track,
    origin: &Url,
    owner: Option<&Segment>,
    scope: CaptionScope<'_>,
) -> Vec<Caption<'a>> {
    // Match the effective edition used by OriginalTrack::restrict. Untagged
    // captions remain shared, even when two editions have the same language.
    let edition = video.edition.as_deref().or(match scope {
        CaptionScope::Resolver(_, inherited) => inherited,
        CaptionScope::Source(_) => None,
    });
    let matches_edition =
        |caption: &Track| caption.edition.is_none() || caption.edition.as_deref() == edition;
    segment
        .tracks
        .iter()
        .filter_map(|track| {
            if track.kind != "subtitle" || !matches_edition(track) {
                return None;
            }
            let value = track.url.as_ref()?;
            let url = validate_public_https_url(value).ok()?;
            if url.origin() != origin.origin() && !scope.permits(value) {
                return None;
            }
            let format = caption_format(&url, track.format.as_deref())?;
            let original = owner.and_then(|source| {
                source.tracks.iter().find(|it| {
                    it.kind == "subtitle" && it.key == track.key && it.language == track.language
                })
            });
            if original.is_some_and(|caption| !matches_edition(caption)) {
                return None;
            }
            let expires_at = track
                .expires_at
                .into_iter()
                .chain(original.and_then(|it| it.expires_at))
                .min();
            if expires_at.is_some_and(|until| {
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map_or(true, |now| now.as_secs() >= until)
            }) {
                return None;
            }
            let title = caption_title(&track.label);
            Some(Caption {
                title,
                track: Subtitle {
                    language: track
                        .language
                        .as_deref()
                        .or(title)
                        .unwrap_or("und")
                        .to_owned(),
                    url: value.clone(),
                },
                access: CaptionAccess {
                    expires_at,
                    format: Some(format),
                },
                // A resolver cannot silently upgrade a streaming-only permission.
                downloadable: !matches!(scope, CaptionScope::Resolver(Some(_), _))
                    && track.download
                    && (owner.is_none() || original.is_some_and(|it| it.download)),
            })
        })
        .collect()
}

fn describe(
    id: String,
    captions: &[Caption<'_>],
    track: &Track,
    url: Option<&Url>,
    guide: Option<&Guide>,
) -> Result<VideoQuality, String> {
    let format = url
        .and_then(|url| super::stream::format(url, track.format.as_deref(), track.kind == "audio"));
    let adaptive = matches!(format, Some("hls" | "dash")) || track.adaptive;
    let mut quality = VideoQuality {
        id,
        format: format.map(String::from),
        label: track.label.clone(),
        host: url
            .map(|u| u[Position::BeforeHost..Position::AfterPort].to_owned())
            .unwrap_or_default(),
        subtitles: caption_labels(captions),
        subtitle_downloads: captions
            .iter()
            .enumerate()
            .filter(|(_, c)| c.downloadable)
            .map(|(index, _)| index as u32)
            .collect(),
        expires_at: track.expires_at.and_then(|v| i64::try_from(v).ok()),
        server: track.server.clone(),
        language: track.language.clone(),
        edition: track.edition.clone(),
        codec: track.codec.clone(),
        resolution: track.height,
        audio_only: track.kind == "audio",
        deferred: url.is_none(),
        adaptive,
        seekable: track.seekable,
        live: false,
        replay: false,
        cast_allowed: track.cast
            && !adaptive
            && url.is_some_and(|u| u.query().is_none() && u.fragment().is_none()),
        download_allowed: track.download,
    };
    if let Some(guide) = guide {
        guide.restrict(&mut quality)?;
    }
    if !quality.download_allowed || quality.adaptive {
        quality.subtitle_downloads.clear();
    }
    Ok(quality)
}

fn playable(
    id: String,
    segment: &Segment,
    track: &Track,
    guide: Option<&Guide>,
    owner: Option<&Segment>,
    scope: CaptionScope<'_>,
) -> Result<Selected, String> {
    let url = direct(track)?.ok_or(UNSUPPORTED)?;
    let captions = subtitles(segment, track, &url, owner, scope);
    let quality = describe(id, &captions, track, Some(&url), guide)?;
    let access = captions.iter().map(|c| c.access).collect();
    let mut choice = VideoChoice {
        quality: track.label.clone(),
        url: url.as_str().to_owned(),
        expires_at: track.expires_at,
        subtitles: captions.into_iter().map(|c| c.track).collect(),
    };
    broadcast::apply(&mut choice, &quality)?;
    Ok(Selected {
        choice,
        quality,
        timeline: timeline(segment)?,
        captions: access,
        storyboard: super::storyboard::select(segment, track),
    })
}

#[test]
fn direct_caption_scope_uses_reviewed_origins_without_lending_them_to_an_extractor() {
    let media = Url::parse("https://video.example.test/movie.mp4").expect("valid video origin");
    let caption = "https://voices.example.test";
    let segment = Segment {
        tracks: vec![Track {
            key: "cc".into(),
            kind: "subtitle".into(),
            label: "English".into(),
            language: Some("en".into()),
            url: Some(format!("{caption}/movie.srt")),
            ..Default::default()
        }],
        ..Default::default()
    };
    let reviewed = NetworkPolicy::strict(vec![caption.into()]);
    let other = NetworkPolicy::strict(vec!["https://other.example.test".into()]);
    let video = Track::default();
    let visible = |scope| subtitles(&segment, &video, &media, None, scope).len();
    assert_eq!(visible(CaptionScope::Source(&reviewed)), 1);
    assert_eq!(visible(CaptionScope::Source(&other)), 0);
    assert_eq!(visible(CaptionScope::Resolver(None, None)), 0);
    assert!(
        !subtitles(
            &segment,
            &video,
            &media,
            None,
            CaptionScope::Source(&reviewed)
        )[0]
        .downloadable
    );
}

#[test]
fn mixed_editions_keep_shared_captions_and_reindex_downloads_for_the_selected_video() {
    let source = NetworkPolicy::strict(vec!["https://media.test".into()]);
    let segment: Segment = serde_json::from_value(serde_json::json!({
        "key":"main","kind":"video","tracks":[
            {"key":"a","kind":"video","label":"HD","edition":"sub","url":"https://media.test/a.mp4","download":true},
            {"key":"b","kind":"video","label":"HD","edition":"dub","url":"https://media.test/b.mp4","download":true},
            {"key":"c","kind":"video","label":"HD","url":"https://media.test/c.mp4","download":true},
            {"key":"sub","kind":"subtitle","label":"English","language":"en","edition":"sub","url":"https://media.test/sub.vtt","download":true},
            {"key":"common","kind":"subtitle","label":"French","language":"fr","url":"https://media.test/shared.vtt"},
            {"key":"dub","kind":"subtitle","label":"English","language":"en","edition":"dub","url":"https://media.test/dub.vtt","download":true}
        ]
    })).expect("mixed segment");
    let select = |index: usize| {
        let video = &segment.tracks[index];
        playable(
            video.key.clone(),
            &segment,
            video,
            None,
            None,
            CaptionScope::Source(&source),
        )
        .expect("playable")
    };
    let sub = select(0);
    assert_eq!(sub.quality.subtitles, ["en", "fr"]);
    assert_eq!(sub.quality.subtitle_downloads, [0]);
    assert_eq!(sub.choice.subtitles[0].url, "https://media.test/sub.vtt");
    let dub = select(1);
    assert_eq!(dub.quality.subtitles, ["fr", "en"]);
    assert_eq!(dub.quality.subtitle_downloads, [1]);
    assert_eq!(dub.choice.subtitles[1].url, "https://media.test/dub.vtt");
    assert_eq!(dub.captions.len(), 2);
    let untagged = select(2);
    assert_eq!(untagged.quality.subtitles, ["fr"]);
    assert!(untagged.quality.subtitle_downloads.is_empty());

    // A refreshed caption with the same identity cannot shed its original binding.
    let mut refreshed = segment.clone();
    refreshed.tracks[3].edition = None;
    let resolved = playable(
        "b".into(),
        &refreshed,
        &refreshed.tracks[1],
        None,
        Some(&segment),
        CaptionScope::Source(&source),
    )
    .expect("refreshed dub");
    assert_eq!(resolved.quality.subtitles, ["fr", "en"]);
    assert_eq!(resolved.quality.subtitle_downloads, [1]);
    assert_eq!(
        resolved.choice.subtitles[1].url,
        "https://media.test/dub.vtt"
    );
}

#[test]
fn caption_variants_have_safe_display_titles_and_stable_languages_and_indices() {
    let video = Track {
        key: "hd".into(),
        kind: "video".into(),
        url: Some("https://media.test/film.mp4".into()),
        label: "HD".into(),
        download: true,
        ..Default::default()
    };
    let mut segment = Segment {
        key: "main".into(),
        kind: "video".into(),
        tracks: vec![video.clone()],
        ..Default::default()
    };
    for (key, language, label) in [
        ("cc", "en", "English [CC]"),
        ("full", "en", "English - Full [CR]"),
        ("lat", "es-419", "Español"),
        ("unsafe", "en", "https://private.test/c.vtt?key=private"),
        ("bidi", "en", "English\u{202e}spoof"),
    ] {
        segment.tracks.push(Track {
            key: key.into(),
            kind: "subtitle".into(),
            url: Some(format!("https://media.test/{key}.vtt")),
            label: label.into(),
            language: Some(language.into()),
            download: key == "full",
            ..Default::default()
        });
    }
    let selected = playable(
        "choice".into(),
        &segment,
        &video,
        None,
        None,
        CaptionScope::Resolver(None, None),
    )
    .expect("playable fixture");
    assert_eq!(
        selected.quality.subtitles,
        ["English [CC]", "English - Full [CR]", "es-419", "en", "en"]
    );
    assert_eq!(selected.quality.subtitle_downloads, [1]);
    assert_eq!(selected.choice.subtitles[1].language, "en");
    assert_eq!(
        selected.choice.subtitles[1].url,
        "https://media.test/full.vtt"
    );
    assert_eq!(selected.choice.subtitles[2].language, "es-419");
    assert!(caption_title(&"x".repeat(65)).is_none());
}

pub(super) struct Query<'a> {
    pub dir: &'a str,
    pub grant: &'a Grant,
    pub wasm: &'a [u8],
    pub ctx: &'a SourceContext,
    pub key: String,
    pub selected: Option<&'a str>,
    pub previews: Option<(u32, &'a mut VideoQualityPage)>,
    pub metadata_only: bool,
    pub playback_links: bool,
    pub extractor_choices: bool,
    pub network: bool,
    pub lookup: &'a mut super::Lookup,
}

type Picked = (Selected, Option<Grant>);

/// The original work owns progress and any separately declared subtitle
/// tracks, including when a different provider resolves the video bytes.
pub(super) struct Episode {
    pub work_title: String,
    pub work_kind: String,
    pub subtitle_handles: Vec<String>,
    pub progress: String,
    pub part_key: String,
    pub segment_key: String,
}

fn restrict(quality: &mut VideoQuality, original: &VideoQuality) -> Result<(), String> {
    quality.download_allowed &= original.download_allowed;
    if !quality.download_allowed {
        quality.subtitle_downloads.clear();
    }
    quality.cast_allowed &= original.cast_allowed;
    quality.seekable &= original.seekable;
    quality.expires_at = quality
        .expires_at
        .into_iter()
        .chain(original.expires_at)
        .min();
    broadcast::valid(quality)
}

struct OriginalTrack<'a> {
    rights: &'a VideoQuality,
    segment: &'a Segment,
    guide: Option<&'a Guide>,
    service: Option<&'a Grant>,
    forwarded: bool,
}

impl OriginalTrack<'_> {
    fn restrict(&self, quality: &mut VideoQuality) -> Result<(), String> {
        // A single handoff track cannot grant a separate subtitle download.
        if self.forwarded {
            quality.subtitle_downloads.clear();
            // A file host can know the resolution but not which release
            // or language the user picked on the provider's episode menu.
            if quality.server.is_none() {
                quality.server.clone_from(&self.rights.server);
            }
            if quality.language.is_none() {
                quality.language.clone_from(&self.rights.language);
            }
            if quality.edition.is_none() {
                quality.edition.clone_from(&self.rights.edition);
            }
        }
        restrict(quality, self.rights)
    }
}

fn extract_choice(
    revision: &str,
    original: OriginalTrack<'_>,
    selected: &str,
    mut previews: Option<(u32, &mut VideoQualityPage)>,
    mut load: impl FnMut(u32, Option<String>) -> Result<Response, String>,
) -> Result<Option<Selected>, String> {
    let entry = original.rights;
    let scope = CaptionScope::Resolver(
        original.service,
        entry.edition.as_deref().filter(|_| original.forwarded),
    );
    let mut cursor = None;
    let mut seen = HashSet::new();
    let mut keys = HashSet::new();
    let mut count = 0;
    for page in 0..8 {
        let response = load(page, cursor)?;
        let mut first = None;
        let addressed = previews
            .as_ref()
            .is_none_or(|(requested, _)| *requested == page);
        // Selection searches from page zero. Check earlier IDs and the same
        // cumulative limit before offering a rendition on a later page.
        for part in &response.work.parts {
            let guide = Guide::read(&response.work, part)?;
            if !broadcast::same(original.guide, guide.as_ref()) {
                continue;
            }
            for segment in &part.segments {
                if !matches!(segment.kind.as_str(), "audio" | "video") {
                    continue;
                }
                for track in &segment.tracks {
                    count += 1;
                    if count > MAX_CHOICES {
                        return Err(LIMIT.into());
                    }
                    if track.deferred_key.is_some()
                        || (entry.audio_only && track.kind != "audio")
                        || (!entry.audio_only && track.kind != "video")
                    {
                        continue;
                    }
                    let binding = (
                        revision,
                        &part.key,
                        &segment.key,
                        &track.key,
                        &track.kind,
                        &track.label,
                        &track.language,
                        &track.edition,
                        &track.server,
                    );
                    let suffix = broadcast::selection(&binding, guide.as_ref(), track)?;
                    let id = format!("{}{suffix}", entry.id);
                    if !keys.insert(id.clone()) {
                        return Err(INVALID.into());
                    }
                    if !addressed || (selected != entry.id && selected != id) {
                        continue;
                    }
                    // Cached pages can outlive one mirror. Preserve a pinned
                    // selection's expiry instead of switching it silently.
                    if track.expires_at.is_some_and(extractor::expired) {
                        if selected == id {
                            return Err(super::EXPIRED.into());
                        }
                        continue;
                    }
                    let Some(url) = direct(track).ok().flatten() else {
                        continue;
                    };
                    if let Some((_, out)) = &mut previews {
                        if out.choices.len() >= 128 {
                            return Err(LIMIT.into());
                        }
                        let captions =
                            subtitles(segment, track, &url, Some(original.segment), scope);
                        let mut value =
                            describe(id.clone(), &captions, track, Some(&url), guide.as_ref())?;
                        original.restrict(&mut value)?;
                        out.choices.push(value);
                    }
                    if first.is_none() {
                        let mut value = playable(
                            id,
                            segment,
                            track,
                            guide.as_ref(),
                            Some(original.segment),
                            scope,
                        )?;
                        original.restrict(&mut value.quality)?;
                        broadcast::apply(&mut value.choice, &value.quality)?;
                        first = Some(value);
                    }
                }
            }
        }
        if addressed && let Some((_, out)) = &mut previews {
            // An extractor receives only the handle and cursor. A page may
            // contain another media kind. Leave the next lookup to the caller.
            out.has_next_page = response.next_cursor.is_some() && page < 7;
            if first.is_none()
                && out.choices.is_empty()
                && (!out.has_next_page || selected != entry.id)
            {
                return Err(UNSUPPORTED.into());
            }
            return Ok(first);
        }
        if first.is_some() {
            return Ok(first);
        }
        let Some(next) = response.next_cursor else {
            break;
        };
        if !seen.insert(next.clone()) {
            return Err(INVALID.into());
        }
        cursor = Some(next);
    }
    Err(STALE.into())
}

pub(super) fn resolve(query: Query<'_>) -> Result<super::Projection<(Picked, Episode)>, String> {
    let Query {
        dir,
        grant,
        wasm,
        ctx,
        key,
        selected,
        mut previews,
        metadata_only,
        playback_links,
        extractor_choices,
        network,
        lookup,
    } = query;
    if grant.profile != dir {
        return Err(STALE.into());
    }
    let runtime = host().for_source(&grant.source_id)?;
    let mut query = Request {
        work_key: key,
        part_key: None,
        asset_key: None,
        cursor: None,
    };
    let mut episodes = Vec::new();
    let mut seen_parts = HashSet::new();
    let mut seen_pages = HashSet::new();
    let mut count = 0;
    let mut picked = None;
    let mut progress = None;
    let mut extractor_origins = None;
    let mut directory = None;
    let first = runtime.content(wasm, &query, ctx)?;
    let (mut local, mut online) = if omnira_source_host::content::playback_index(&first.work) {
        if selected.is_none() && matches!(lookup, super::Lookup::Passive) {
            // The old videos operation cannot approve a catalog request.
            return Ok((episodes, None));
        }
        let Some(pages) = lookup.catalog_pages(grant, wasm, &first.work, selected)? else {
            return Ok((episodes, None));
        };
        (None, Some(pages))
    } else {
        if matches!(lookup, super::Lookup::CatalogFetch { .. }) {
            return Err(STALE.into());
        }
        (Some(first), None)
    };
    let (page_limit, episode_limit, choice_limit) = if online.is_some() {
        (INDEX_PAGES, INDEX_EPISODES, INDEX_CHOICES)
    } else {
        (4, MAX_EPISODES, MAX_CHOICES)
    };
    for page in 0..page_limit {
        let first_episode = episodes.len();
        let first_choice = count;
        let response = match &mut online {
            Some(index) => index.next()?,
            None => match local.take() {
                Some(first) => first,
                None => runtime.content(wasm, &query, ctx)?,
            },
        };
        let work = response.work;
        let group_hosts = extractor_choices
            && (query.cursor.is_some()
                || response.next_cursor.is_some()
                || online.as_ref().is_some_and(|index| index.paged())
                || group_extractor_hosts(&work));
        // Validate each proposed resolver once per catalog page. The server
        // row shows its exact domain before a tap can approve that lookup.
        let mut sites = HashMap::new();
        for part in &work.parts {
            if !seen_parts.insert(part.key.as_str().to_owned()) {
                return Err(INVALID.into());
            }
            let guide = Guide::read(&work, part)?;
            let mut choices = Vec::new();
            let mut missing_service = false;
            for segment in part
                .segments
                .iter()
                .filter(|_| guide.as_ref().is_none_or(Guide::playable))
            {
                if !matches!(segment.kind.as_str(), "video" | "audio") {
                    continue;
                }
                for track in &segment.tracks {
                    if !matches!(track.kind.as_str(), "video" | "audio") {
                        continue;
                    }
                    if metadata_only
                        && !track
                            .deferred_key
                            .as_deref()
                            .is_some_and(|s| s.starts_with("extract/"))
                    {
                        continue;
                    }
                    let url = match direct(track) {
                        Ok(url) => url,
                        Err(error) if error == UNSUPPORTED => continue,
                        Err(error) => return Err(error),
                    };
                    let links = track
                        .deferred_key
                        .as_deref()
                        .filter(|key| playback_links && key.starts_with("links.v1."));
                    if links.is_some_and(|key| !omnira_source_host::content::playback_handle(key)) {
                        return Err(INVALID.into());
                    }
                    count += 1;
                    if count > choice_limit || count - first_choice > MAX_CHOICES {
                        return Err(LIMIT.into());
                    }
                    let target = match track.deferred_key.as_deref() {
                        Some(handle) if handle.starts_with("extract/") => {
                            let Ok((target, _)) = extractor_reference(handle) else {
                                continue;
                            };
                            Some(target)
                        }
                        _ => None,
                    };
                    // Load the registry at most once across all seasons. A tap
                    // after replacement or revocation must not run a different
                    // module, even if its published hostname is unchanged.
                    let candidates = if let Some(destination) = target.as_ref()
                        && extractor_choices
                    {
                        let rows = directory
                            .get_or_insert_with(|| grant.extractor_directory())
                            .as_ref()
                            .map(|routes| routes.candidates(destination))
                            .unwrap_or_default();
                        if rows.is_empty() || rows.len() > MAX_MATCHES {
                            missing_service = true;
                            continue;
                        }
                        rows
                    } else {
                        Vec::new()
                    };
                    let key = |installation: Option<&InstalledWasmSource>| {
                        choice_key(
                            grant,
                            &work,
                            part,
                            segment,
                            track,
                            guide.as_ref(),
                            installation,
                        )
                    };
                    // A crowded index must still have room for every direct
                    // sibling. One deferred row can expose a complete set of
                    // approved installations on demand, without executing one.
                    let scope = |id: String| match &online {
                        Some(index) => {
                            super::sha256_hex(format!("{}{id}", index.fingerprint).as_bytes())
                        }
                        None => id,
                    };
                    let mut group = None;
                    if group_hosts
                        && matches!(&target, Some(ExtractorTarget::Origin(_)))
                        && !candidates.is_empty()
                    {
                        let parent = scope(key(None)?);
                        // A prior child remains addressable after a sibling
                        // disappears. Its own digest and grant must still match.
                        if candidates.len() > 1 || selected.is_some_and(|s| s.starts_with(&parent))
                        {
                            group = Some(parent);
                        }
                    }
                    let rows = match &group {
                        Some(parent)
                            if !selected.is_some_and(|s| {
                                s.len() > parent.len() && s.starts_with(parent)
                            }) =>
                        {
                            &[][..]
                        }
                        Some(_) => candidates.as_slice(),
                        None => {
                            count += candidates.len().saturating_sub(1);
                            if count > choice_limit || count - first_choice > MAX_CHOICES {
                                return Err(LIMIT.into());
                            }
                            candidates.as_slice()
                        }
                    };
                    let installs = rows
                        .iter()
                        .copied()
                        .map(Some)
                        .chain(rows.is_empty().then_some(None));
                    for installation in installs {
                        let id = match (&group, installation) {
                            (Some(parent), Some(row)) => format!("{parent}{}", key(Some(row))?),
                            (Some(parent), None) => parent.clone(),
                            (None, row) => scope(key(row)?),
                        };
                        let captions = url
                            .as_ref()
                            .map(|u| {
                                subtitles(
                                    segment,
                                    track,
                                    u,
                                    None,
                                    CaptionScope::Source(&grant.policy),
                                )
                            })
                            .unwrap_or_default();
                        let mut entry =
                            describe(id.clone(), &captions, track, url.as_ref(), guide.as_ref())?;
                        match &target {
                            Some(ExtractorTarget::Origin(site)) => {
                                if let Some(row) = installation
                                    && candidates.len() > 1
                                {
                                    entry.server = Some(row.id.clone());
                                }
                                if group.is_none() && installation.is_none() && selected.is_none() {
                                    let origins = extractor_origins
                                        .get_or_insert_with(|| grant.extractor_origins());
                                    if !origins.as_ref().is_ok_and(|set| set.contains(site)) {
                                        continue;
                                    }
                                }
                                entry.host =
                                    site.strip_prefix("https://").ok_or(INVALID)?.to_owned();
                            }
                            Some(ExtractorTarget::Id(_)) => {
                                if let Some(row) = installation {
                                    entry.host = row
                                        .approved_origins
                                        .first()
                                        .and_then(|site| site.strip_prefix("https://"))
                                        .ok_or(INVALID)?
                                        .to_owned();
                                }
                            }
                            None => {}
                        }
                        if online.is_some()
                            && grant.allows_playback_providers()
                            && let Some(handle) = links
                            && let Some(key) =
                                omnira_source_host::content::playback_provider_key(handle)
                        {
                            let site = sites.entry(key).or_insert_with(|| {
                                playback_services::provider(&work, handle).ok().and_then(
                                    |(site, _)| site.strip_prefix("https://").map(str::to_owned),
                                )
                            });
                            let Some(domain) = site else {
                                // Ignore an unusable option without losing other servers.
                                continue;
                            };
                            entry.host.clone_from(domain);
                        }
                        if let Some(target) = selected.filter(|s| s.starts_with(&id)) {
                            if progress.is_some() {
                                return Err(INVALID.into());
                            }
                            progress = Some(Episode {
                                work_title: work.title.clone(),
                                work_kind: work.kind.clone(),
                                subtitle_handles: super::super::attachments::subtitle_handles(part),
                                progress: super::position_key(
                                    &grant.source_id,
                                    &work.key,
                                    &part.key,
                                    &segment.key,
                                    &track.kind,
                                )?,
                                part_key: part.key.clone(),
                                segment_key: segment.key.clone(),
                            });
                            if group.as_deref() == Some(target) {
                                if !lookup.inspect(grant, grant, &id, false)? {
                                    let Some((0, out)) = previews.take() else {
                                        return Err(STALE.into());
                                    };
                                    broadcast::valid(&entry)?;
                                    for row in &candidates {
                                        let mut child = entry.clone();
                                        child.id = format!("{id}{}", key(Some(row))?);
                                        child.server = Some(row.id.clone());
                                        out.choices.push(child);
                                    }
                                }
                                choices.push(entry);
                                continue;
                            }
                            // A deferred locator cannot be handed off. Retain the
                            // original source's upper bound for a reviewed direct
                            // result, separately from the visible placeholder.
                            let mut rights = entry.clone();
                            rights.cast_allowed = track.cast && !track.adaptive;
                            if url.is_some() {
                                if target != id {
                                    return Err(STALE.into());
                                }
                                let selected = playable(
                                    id,
                                    segment,
                                    track,
                                    guide.as_ref(),
                                    None,
                                    CaptionScope::Source(&grant.policy),
                                )?;
                                picked = Some((selected, None));
                            } else if links.is_some()
                                || track
                                    .deferred_key
                                    .as_deref()
                                    .is_some_and(|k| k.starts_with("extract/"))
                            {
                                let step = if let Some(handle) = links {
                                    if !network {
                                        return Err(super::DENIED.into());
                                    }
                                    let service = grant
                                        .playback_service(handle, online.as_ref().map(|_| &work))?;
                                    if service.is_some() {
                                        rights.download_allowed = false;
                                        rights.cast_allowed = false;
                                    }
                                    extractor::Step::Links {
                                        wasm,
                                        handle,
                                        service,
                                        choices: extractor_choices,
                                    }
                                } else {
                                    extractor::Step::registered(
                                        grant,
                                        track.deferred_key.as_deref().ok_or(INVALID)?,
                                        installation,
                                    )?
                                };
                                if installation
                                    .is_some_and(|row| !step.grant(grant).matches_route(row))
                                {
                                    return Err(STALE.into());
                                }
                                picked = extractor::resolve(
                                    grant,
                                    step,
                                    OriginalTrack {
                                        rights: &rights,
                                        segment,
                                        guide: guide.as_ref(),
                                        service: None,
                                        forwarded: false,
                                    },
                                    target,
                                    previews.take(),
                                    lookup,
                                )?;
                            } else {
                                if target != id {
                                    return Err(STALE.into());
                                }
                                if lookup.inspect(grant, grant, &id, network)? {
                                    choices.push(entry);
                                    continue;
                                }
                                let request = Request {
                                    work_key: work.key.clone(),
                                    part_key: Some(part.key.clone()),
                                    asset_key: Some(track.key.clone()),
                                    cursor: None,
                                };
                                let resolved = if network {
                                    lookup.load(grant, grant, &id, 0, None, |cancelled| {
                                        grant.selected_page(wasm, &request, cancelled)
                                    })?
                                } else {
                                    runtime.content(wasm, &request, ctx)?
                                };
                                if resolved.work.kind != work.kind
                                    || resolved.work.language != work.language
                                {
                                    return Err(STALE.into());
                                }
                                let resolved_part = resolved
                                    .work
                                    .parts
                                    .iter()
                                    .find(|it| it.key == part.key)
                                    .ok_or(STALE)?;
                                let resolved_guide = Guide::read(&resolved.work, resolved_part)?;
                                if !broadcast::same(guide.as_ref(), resolved_guide.as_ref()) {
                                    return Err(STALE.into());
                                }
                                let resolved_segment = resolved_part
                                    .segments
                                    .iter()
                                    .find(|it| it.key == segment.key && it.kind == segment.kind)
                                    .ok_or(STALE)?;
                                let actual = resolved_segment
                                    .tracks
                                    .iter()
                                    .find(|it| {
                                        it.key == track.key
                                            && it.kind == track.kind
                                            && it.language == track.language
                                            && it.edition == track.edition
                                            && it.server == track.server
                                            && it.label == track.label
                                    })
                                    .ok_or(STALE)?;
                                let mut value = playable(
                                    id,
                                    resolved_segment,
                                    actual,
                                    resolved_guide.as_ref(),
                                    Some(segment),
                                    CaptionScope::Source(&grant.policy),
                                )?;
                                // A successful resolve cannot add playback destinations.
                                restrict(&mut value.quality, &rights)?;
                                broadcast::apply(&mut value.choice, &value.quality)?;
                                picked = Some((value, None));
                            }
                        }
                        choices.push(entry);
                    }
                }
            }
            let listing_only = online.is_some()
                && grant.allows_playback_listings()
                && (part.segments.is_empty() || missing_service);
            if choices.is_empty() && guide.is_none() && !listing_only {
                continue;
            }
            if episodes.len() == episode_limit {
                return Err(LIMIT.into());
            }
            let season = part
                .collection_key
                .as_ref()
                .and_then(|k| {
                    work.collections
                        .iter()
                        .find(|c| c.key == *k && c.kind == "season")
                })
                .and_then(|c| c.number);
            let mut broadcast = guide.map(Guide::public);
            if choices.is_empty()
                && let Some(info) = &mut broadcast
                && matches!(info.state.as_str(), "live" | "replay")
            {
                info.state = "unavailable".into();
            }
            episodes.push(VideoEpisode {
                key: part.key.clone(),
                title: part.title.clone(),
                season,
                episode: part.number.as_deref().and_then(|v| v.parse().ok()),
                broadcast,
                choices,
            });
        }
        if let Some(index) = &online {
            lookup.record_episodes(page, &episodes[first_episode..])?;
            if index.done() {
                // The locator only narrows the search. The full, freshly
                // computed choice identity and current grants still decide.
                if selected.is_some() && progress.is_none() {
                    return Err(STALE.into());
                }
                return Ok((episodes, picked.zip(progress)));
            }
        }
        let Some(next) = response.next_cursor else {
            return Ok((episodes, picked.zip(progress)));
        };
        if !seen_pages.insert(next.clone()) {
            return Err(INVALID.into());
        }
        query.cursor = Some(next);
    }
    Err(LIMIT.into())
}

#[cfg(test)]
fn offline_profile() -> (tempfile::TempDir, impl Drop) {
    use crate::data::wasm_sources::TEST_HOST;
    use omnira_source_host::{
        http::{HttpTransport, RawHttpResponse},
        runtime::WasmSourceHost,
        webview::UnavailableWebView,
    };
    use std::sync::{Arc, LazyLock};

    struct Offline;
    impl HttpTransport for Offline {
        fn offline_replay(&self) -> bool {
            true
        }

        fn send_once(
            &self,
            url: &Url,
            _: &str,
            _: &[(String, String)],
            _: Option<&[u8]>,
            _: std::time::Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            assert_eq!(url.as_str(), "https://captions.example.test/en.vtt");
            Ok(RawHttpResponse {
                status: 200,
                headers: vec![("content-type".into(), "text/vtt".into())],
                body: b"WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nFirst line\n".to_vec(),
            })
        }
    }

    static OFFLINE: LazyLock<WasmSourceHost> =
        LazyLock::new(|| WasmSourceHost::new(Arc::new(Offline), Arc::new(UnavailableWebView)));
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            TEST_HOST.set(None);
        }
    }
    TEST_HOST.set(Some(&OFFLINE));
    (tempfile::tempdir().expect("isolated installations"), Reset)
}

#[cfg(test)]
fn fixture_installer(
    dir: &str,
    version: u32,
) -> impl Fn(
    &str,
    &str,
    &str,
    &[&str],
    serde_json::Value,
) -> crate::data::wasm_sources::WasmInstalledSource
+ '_ {
    use crate::data::wasm_sources::install_from_bytes;
    let build = fixture_module(version, &[]);
    move |id, origin, work, roles, tracks| {
        let bytes = build(id, origin, work, roles, tracks);
        install_from_bytes(dir, &bytes, vec![origin.into()], vec![])
            .expect("install reviewed fixture")
    }
}

#[cfg(test)]
fn fixture_module(
    version: u32,
    requirements: &[omnira_source_host::dependencies::Requirement],
) -> impl Fn(&str, &str, &str, &[&str], serde_json::Value) -> Vec<u8> + '_ {
    use omnira_source_sdk::protocol::pack_ptr_len;
    use serde_json::json;

    // One import-free ABI 1 binary with two different sets of static replies.
    // Each invocation has fresh memory. alloc returns 8191, after the fixture.
    // Dispatch manifest, listings, dependencies, content and resolve by their initial.
    // call loads the corresponding packed response from the table:
    //   local.get 0; i32.load8_u offset=7; i32.const 3; i32.shl; i64.load
    const MODULE: &[u8] = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x03\x04\x03\0\x01\x02\x05\x04\x01\x01\x01\x01\
        \x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\0\
        \x0comnira_alloc\0\x01\x0bomnira_call\0\x02\
        \x0a\x1a\x03\x04\0\x41\x01\x0b\x05\0\x41\xff\x3f\x0b\
        \x0d\0\x20\0\x2d\0\x07\x41\x03\x74\x29\x03\0\x0b\
        \x0b\x86\x40\x01\0\x41\0\x0b\xff\x3f";

    move |id: &str, origin: &str, work: &str, roles: &[&str], tracks: serde_json::Value| {
        let capabilities = roles
            .iter()
            .copied()
            .chain((!requirements.is_empty()).then_some("source.dependencies"))
            .map(|role| json!({"id":role,"version":1,"required":true}))
            .collect::<Vec<_>>();
        let manifest = json!({
            "kind":"manifest",
            "manifest":{"id":id,"name":"Fixture","lang":"en","version":version,"base_urls":[origin]},
            "extensions":{"capabilities":capabilities}
        });
        let segments = tracks
            .as_array()
            .expect("track fixture")
            .chunks(64)
            .enumerate()
            .map(|(index, chunk)| {
                let key = if index == 0 {
                    "media".to_owned()
                } else {
                    format!("media{index}")
                };
                json!({"key":key,"kind":"video","tracks":chunk})
            })
            .collect::<Vec<_>>();
        let mut content = json!({
            "kind":"content","version":1,
            "work":{"key":work,"kind":"mixed","title":"Edition","parts":[{
                "key":"episode","kind":"episode","title":"First","segments":segments
            }]}
        });
        let subtitles = roles.contains(&"source.subtitle_providers");
        if subtitles {
            content["work"]["parts"][0]["metadata"] = json!({
                "omnira.subtitles":{"version":1,"values":{"slot1":"series.tt123.1.4","slot2":"series.tt123.1.4"}}
            });
        }
        let mut data = [0u8; 8191];
        let mut offset = 1024;
        let mut commands = vec![
            (b'm', manifest),
            (b'l', json!({"kind":"listings","listings":[]})),
            (b'c', content.clone()),
        ];
        if !requirements.is_empty() {
            commands.push((
                b'd',
                json!({
                    "kind":"dependencies","version":1,"requirements":requirements
                }),
            ));
        }
        if subtitles {
            commands.push((
                b'p',
                json!({"kind":"preferences","version":1,"schema":{"version":1,"items":[]}}),
            ));
            let key = "links.v1.svc.1.subtitles.series.tt123.1.4";
            let tracks = ["en", "duplicate"]
                .into_iter()
                .map(|key| {
                    let mut track = omnira_source_sdk::content::Track::file(
                        key,
                        "subtitle",
                        "English",
                        "https://captions.example.test/en.vtt".into(),
                    );
                    track.language = Some("en".into());
                    track
                })
                .collect();
            let reply = omnira_source_sdk::content::subtitles::respond(
                &omnira_source_sdk::content::Request {
                    work_key: key.into(),
                    ..Default::default()
                },
                tracks,
            )
            .expect("direct tracks");
            commands.push((
                b'r',
                json!({"kind":"content","version":1,"work":reply.work}),
            ));
        } else if roles.contains(&"source.playback_links") {
            commands.push((b'r', json!({
                    "kind":"content","version":1,
                    "work":{"key":"links.v1.episode.a","kind":"series","title":"Series","parts":[{
                        "key":"selected","kind":"episode","title":"First","segments":[{
                            "key":"renditions","kind":"video","tracks":[
                                {"key":"low","kind":"video","label":"360p","seekable":true,"download":true,
                                 "url":format!("{origin}/low.mp4")},
                                {"key":"high","kind":"video","label":"720p","seekable":true,"cast":true,
                                 "url":format!("{origin}/high.mp4")},
                                {"key":"captions","kind":"subtitle","label":"English","language":"en",
                                 "url":format!("{origin}/one.vtt")}
                            ]
                        }]
                    }]}
                })));
        } else if roles.contains(&"source.resolve") {
            commands.push((b'r', content));
        }
        for (op, reply) in commands {
            let bytes = serde_json::to_vec(&reply).expect("static reply");
            let end = offset + bytes.len();
            assert!(end <= data.len());
            data[offset..end].copy_from_slice(&bytes);
            let slot = usize::from(op) * 8;
            let packed = pack_ptr_len(offset as i32, bytes.len() as i32);
            data[slot..slot + 8].copy_from_slice(&packed.to_le_bytes());
            offset = end;
        }
        [MODULE, &data].concat()
    }
}

#[test]
fn explicit_save_keeps_the_exact_unsaved_film_position_without_a_new_visit() {
    use crate::data::{
        sqlite::{SqliteLibrary, evict_path},
        video_playback::{self, progress},
        wasm_sources::{WasmSourceSelection, identity, saved, saved::visits::history},
    };
    use crate::domain::activity::ActivityRepository;
    use crate::domain::video::VideoPosition;
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("UTF-8 source profile");
    let path = root.path().join("library.sqlite");
    let db = path.to_str().expect("UTF-8 history path");
    let origin = "https://cinema.example.test";
    let book = format!("{origin}/movie");
    let tracks = serde_json::json!([
        {"key":"low","kind":"video","label":"480p","seekable":true,"url":format!("{origin}/l.mp4")},
        {"key":"high","kind":"video","label":"720p","seekable":true,"url":format!("{origin}/h.mp4")}
    ]);
    let install = fixture_installer(dir, 1);
    let source = install(
        "test.fixture.first",
        origin,
        "movie",
        &["source.content"],
        tracks.clone(),
    );
    let other = install(
        "test.fixture.second",
        origin,
        "movie",
        &["source.content"],
        tracks,
    );
    let selection = WasmSourceSelection::from(&source);
    let rows = super::catalog(dir, &selection, &book).expect("open the unsaved film catalog");
    let asset = super::select(dir, &selection, &book, &rows[0].choices[1].id)
        .expect("select the higher quality");
    let key = asset.progress_key().expect("stable playback key");
    let (grant, mut page) = identity::declaration(dir, &selection, &book)
        .expect("read the declared work")
        .expect("a declared film");
    assert_eq!(
        super::declared_position(&grant, &book, &page).as_ref(),
        Some(&key)
    );
    page.next_cursor = Some("more".into());
    assert!(super::declared_position(&grant, &book, &page).is_none());
    page.next_cursor = None;
    let mut other_part = page.work.parts[0].clone();
    other_part.key = "other".into();
    page.work.parts.push(other_part);
    assert!(super::declared_position(&grant, &book, &page).is_none());

    let ticket = video_playback::open(asset).expect("open the playback ticket");
    let mut sample = VideoPosition {
        duration_ms: 8000,
        position_ms: 3000,
        ..Default::default()
    };
    sample.revision = progress::save(db, dir, &ticket, sample, false, false)
        .expect("save progress before adding to library");
    video_playback::close(&ticket).expect("close initial playback");
    evict_path(db);
    let preview = history::page(db, "", None, 1, true).expect("read the unsaved watch history");
    assert_eq!(preview.items.len(), 1);
    let visit = &preview.items[0];
    assert_eq!(visit.title, "Edition");
    assert_eq!(visit.progress, Some(0.375));
    let keys = ["replacement".into(), "episode".into()];
    let target = history::target(db, dir, &selection, &visit.token, &keys)
        .expect("locate the exact episode");
    assert_eq!(target.book_url, book);
    assert!(target.video && target.saved_id.is_none());
    assert_eq!(target.episode_index, Some(1));
    let duplicate = ["episode".into(), "episode".into()];
    assert!(
        history::target(db, dir, &selection, &visit.token, &duplicate)
            .expect("resolve the film without guessing a duplicate episode")
            .episode_index
            .is_none()
    );
    let second = WasmSourceSelection::from(&other);
    assert!(history::target(db, dir, &second, &visit.token, &[]).is_err());
    let review = saved::review(db, dir, &selection, &book)
        .expect("review the first film")
        .expect("film can be saved");
    assert!(review.saved_id.is_none());
    assert!(saved::save(db, dir, &selection, &book, &review, false).is_err());
    assert!(
        saved::list(db, "", None)
            .expect("list films after declined save")
            .items
            .is_empty()
    );
    SqliteLibrary::open(db)
        .expect("open the existing library")
        .clear_history(None)
        .expect("clear the watch history");
    assert!(history::target(db, dir, &selection, &visit.token, &[]).is_err());
    let first =
        saved::save(db, dir, &selection, &book, &review, true).expect("save the reviewed film");
    let review = saved::review(db, dir, &second, &book)
        .expect("review the other provider")
        .expect("second film can be saved");
    assert_eq!(review.title, first.title);
    saved::save(db, dir, &second, &book, &review, true)
        .expect("save an unrelated film with the same name");
    evict_path(db);
    let shelf = saved::shelf::page(db, "universal", "", None, 8).expect("reopen the shelf");
    assert_eq!(shelf.items.len(), 2);
    assert_eq!(shelf.items[0].progress, None);
    assert_eq!(shelf.items[1].media.id, first.id);
    assert_eq!(shelf.items[1].progress, Some(0.375));
    assert!(shelf.resume.is_none());
    let lower = super::select(dir, &selection, &book, &rows[0].choices[0].id)
        .expect("select the lower quality");
    let reopened = video_playback::open(lower).expect("reopen playback");
    assert_eq!(
        progress::load(db, dir, &reopened, false).expect("read the adopted position"),
        Some(sample)
    );
    video_playback::close(&reopened).expect("close the lower quality");
    assert!(
        saved::shelf::page(db, "history", "", None, 8)
            .expect("read visits after adoption")
            .items
            .is_empty()
    );
    progress::clear(db, true).expect("clear playback positions");
    let shelf =
        saved::shelf::page(db, "universal", "", None, 8).expect("read the shelf after clearing");
    assert!(shelf.items.iter().all(|row| row.progress.is_none()));
    evict_path(db);
}

#[test]
fn short_movie_records_a_visit_without_a_resume_and_reopens_a_later_checkpoint() {
    use crate::data::{
        sqlite::{SqliteLibrary, evict_path},
        video_playback::{self, progress},
        wasm_sources::{WasmSourceSelection, saved},
    };
    use crate::domain::activity::ActivityRepository;
    use crate::domain::video::VideoPosition;
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("UTF-8 profile directory");
    let path = root.path().join("library.sqlite");
    let db = path.to_str().expect("UTF-8 database path");
    let origin = "https://cinema.example.test";
    let book = format!("{origin}/movie");
    let source = fixture_installer(dir, 1)(
        "test.fixture.movie",
        origin,
        "movie",
        &["source.content"],
        serde_json::json!([{
            "key":"direct","kind":"video","label":"Film","seekable":true,
            "url":format!("{origin}/feature.mp4")
        }]),
    );
    let selection = WasmSourceSelection::from(&source);
    let mut library = SqliteLibrary::open(db).expect("open the test library");
    let id = saved::insert_in(library.connection(), &source.id, &book, "Summer", "movie")
        .expect("save the short film");
    drop(library);
    let open = || {
        let catalog = super::catalog(dir, &selection, &book).expect("load film choices");
        let asset = super::select(dir, &selection, &book, &catalog[0].choices[0].id)
            .expect("select the first track");
        video_playback::open(asset).expect("open a fresh ticket")
    };
    let ticket = open();
    let mut sample = VideoPosition {
        duration_ms: 8000,
        ..Default::default()
    };
    assert_eq!(
        progress::save(db, dir, &ticket, sample, false, false).expect("store a non-history sample"),
        0
    );
    assert!(
        saved::shelf::page(db, "history", "", None, 1)
            .expect("inspect disabled history")
            .items
            .is_empty()
    );
    sample.position_ms = sample.duration_ms;
    assert!(progress::save(db, dir, &ticket, sample, true, true).is_err());
    assert_eq!(
        progress::load(db, dir, &ticket, true).expect("read initial progress"),
        None
    );
    sample.revision =
        progress::save(db, dir, &ticket, sample, true, false).expect("mark the film complete");
    assert_eq!(sample.revision, 1);
    assert_eq!(
        progress::save(db, dir, &ticket, sample, true, false).expect("repeat the completion"),
        1
    );
    let history = saved::shelf::page(db, "history", "", None, 1).expect("load film visits");
    assert_eq!(history.items[0].media.id, id);
    assert!(!history.has_more);
    let visits = &saved::visits::history::page(db, "", None, 1, true)
        .expect("read saved playback from History")
        .items;
    let token = &visits[0].token;
    let locate = |keys: &[String]| {
        saved::visits::history::target(db, dir, &selection, token, keys)
            .expect("resolve saved playback from the reviewed episode list")
            .episode_index
    };
    assert_eq!(locate(&["other".into(), "episode".into()]), Some(1));
    assert_eq!(locate(&["episode".into(), "episode".into()]), None);
    assert_eq!(locate(&["other".into()]), None);
    assert!(
        saved::shelf::page(db, "movies", "", None, 1)
            .expect("inspect the completed shelf")
            .resume
            .is_none()
    );
    SqliteLibrary::open(db)
        .expect("reopen the activity database")
        .clear_history(None)
        .expect("clear watch history");
    assert_eq!(
        progress::save(db, dir, &ticket, sample, true, false)
            .expect("repeat an unchanged progress write"),
        1
    );
    assert!(
        saved::shelf::page(db, "history", "", None, 1)
            .expect("check cleared watch history")
            .items
            .is_empty()
    );
    video_playback::close(&ticket).expect("close the first ticket");
    evict_path(db);
    let ticket = open();
    sample.revision =
        progress::save(db, dir, &ticket, sample, true, false).expect("record a new visit");
    assert_eq!(sample.revision, 2);
    assert_eq!(
        saved::shelf::page(db, "history", "", None, 1)
            .expect("reopen film visits")
            .items[0]
            .media
            .id,
        id
    );
    sample.position_ms = 3000;
    let revision =
        progress::save(db, dir, &ticket, sample, false, false).expect("record the new checkpoint");
    assert!(progress::save(db, dir, &ticket, sample, true, false).is_err());
    video_playback::close(&ticket).expect("close the second ticket");
    evict_path(db);
    let reopened = open();
    sample.revision = revision;
    assert_eq!(
        progress::load(db, dir, &reopened, false).expect("load the new checkpoint"),
        Some(sample)
    );
    assert_eq!(
        saved::shelf::page(db, "movies", "", None, 1)
            .expect("inspect the film shelf")
            .resume
            .expect("find the resumed film")
            .progress,
        Some(0.375)
    );
    video_playback::close(&reopened).expect("close the final ticket");
    evict_path(db);
}

#[test]
fn independent_subtitles_use_only_the_selected_ticket_service_and_return_timed_cues() {
    use crate::data::{
        video_playback,
        wasm_sources::{WasmSourceSelection, preferences},
    };
    use video_playback::captions;
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let installed = fixture_installer(dir, 1)(
        "test.fixture.captions",
        "https://subtitle-catalog.example.test",
        "show",
        &[
            "source.content",
            "source.resolve",
            "source.preferences",
            "source.playback_index",
            "source.playback_links",
            "source.playback_services",
            "source.subtitle_providers",
        ],
        serde_json::json!([{"key":"main","kind":"video","label":"720p","url":"https://subtitle-catalog.example.test/movie.mp4"}]),
    );
    let selection = WasmSourceSelection::from(&installed);
    let settings = preferences::read(dir, &selection)
        .expect("read")
        .expect("schema");
    let field = "@reader.playback.1.manifest";
    let settings = preferences::edit(
        dir,
        &selection,
        &settings.revision,
        field,
        vec!["https://captions.example.test/manifest.json".into()],
    )
    .expect("approve");
    let book = "https://subtitle-catalog.example.test/show";
    let rows = super::catalog(dir, &selection, book).expect("catalog");
    let asset = super::select(dir, &selection, book, &rows[0].choices[0].id).expect("select");
    let ticket = video_playback::open(asset).expect("ticket");
    let options = captions::catalog(&ticket, "catalog").expect("services");
    assert_eq!(options.items.len(), 1);
    let provider = &options.items[0];
    assert_eq!(provider.kind, "subtitle_provider");
    let discover = |op, approved| {
        captions::discover(
            &ticket,
            op,
            &provider.id,
            provider.origins.clone(),
            approved,
        )
    };
    assert!(discover("denied", false).is_err());
    assert!(captions::discover(&ticket, "changed", &provider.id, vec![], true).is_err());
    captions::cancel(&ticket, "cancelled").expect("cancel");
    assert!(discover("cancelled", true).is_err());
    let result = discover("search", true).expect("search");
    assert_eq!(result.items.len(), 1);
    let track = &result.items[0];
    assert_eq!(track.language.as_deref(), Some("en"));
    assert_eq!(
        captions::catalog(&ticket, "reopen").expect("catalog").items[1],
        *track
    );
    assert!(
        captions::read(
            &ticket,
            "denied-read",
            &track.id,
            track.origins.clone(),
            false
        )
        .is_err()
    );
    let read = |op| captions::read(&ticket, op, &track.id, track.origins.clone(), true);
    let cues = read("read").expect("decoded");
    assert_eq!(
        (cues[0].start_ms, cues[0].end_ms, cues[0].text.as_str()),
        (1000, 3000, "First line")
    );
    preferences::edit(dir, &selection, &settings.revision, field, vec![]).expect("revoke");
    assert!(read("revoked").is_err());
    video_playback::close(&ticket).expect("close");
    assert!(discover("closed", true).is_err());
}

#[test]
fn compiled_metadata_handoff_requires_both_current_grants() {
    use crate::data::wasm_sources::{WasmSourceSelection, clear_session};
    use serde_json::json;
    const PROVIDER: &str = "https://catalog.example.test";
    const MEDIA: &str = "https://media.example.test";
    const BOOK: &str = "https://catalog.example.test/book/1?ignored=1#fragment";
    const EXTRACTOR: &str = "test.fixture.extractor";
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("fixture directory");
    let install = fixture_installer(dir, 1);

    let provider = install(
        "test.fixture.metadata",
        PROVIDER,
        "book/1",
        &["source.content", "source.metadata"],
        json!([{"key":"server","kind":"video","label":"Original","cast":true,"seekable":true,
            "deferred_key":format!("extract/{EXTRACTOR}/opaque")}]),
    );
    let extractor = install(
        EXTRACTOR,
        MEDIA,
        "opaque",
        &[
            "source.content",
            "source.extractor",
            "source.extractor_only",
        ],
        json!([
            {"key":"main","kind":"video","label":"720p","cast":true,"seekable":true,
                "download":true,"url":format!("{MEDIA}/main.mp4")},
            {"key":"full","kind":"video","label":"1080p","cast":true,"seekable":true,
                "download":true,"url":format!("{MEDIA}/full.mp4")},
            {"key":"adaptive","kind":"video","label":"Adaptive","seekable":true,
                "url":format!("{MEDIA}/list.m3u8")},
            {"key":"captions","kind":"subtitle","label":"English","language":"en",
                "download":true,"url":format!("{MEDIA}/episode.vtt")}
        ]),
    );
    let selected = WasmSourceSelection::from(&provider);
    let catalog = super::catalog(dir, &selected, BOOK).expect("metadata work");
    let server = &catalog[0].choices[0];
    assert!(server.deferred && server.host.is_empty());
    assert!(
        super::resolver::review(dir, &selected, BOOK, &server.id)
            .expect("offline extractor")
            .is_none()
    );
    let options = || super::options(dir, &selected, BOOK, &server.id, 0).expect("resolve handle");
    let page = options();
    let [direct, full, adaptive] = page.choices.as_slice() else {
        panic!("expected three video renditions and no separate caption choice");
    };
    assert_eq!(direct.label, "720p");
    assert_eq!(full.label, "1080p");
    assert_ne!(direct.id, full.id);
    for row in [direct, full] {
        assert_eq!(row.subtitles, ["en"]);
        assert!(row.subtitle_downloads.is_empty());
        assert!(row.seekable && row.cast_allowed && !row.download_allowed);
    }
    assert!(!direct.deferred && !direct.download_allowed);
    assert_eq!(direct.host, "media.example.test");
    assert_eq!(direct.format.as_deref(), Some("mp4"));
    let select = |id: &str| super::select(dir, &selected, BOOK, id);
    let hls = select(&adaptive.id).expect("adaptive handoff");
    assert_eq!(hls.quality().format.as_deref(), Some("hls"));
    let hls_ticket = super::adaptive::assert_hls_ticket(&hls);
    let asset = select(&direct.id).expect("direct handoff");
    assert_eq!(asset.quality().id, direct.id);
    assert!(asset.destination_allowed());
    let hd = select(&full.id).expect("select 1080p by rendition ID");
    assert_eq!(hd.quality().id, full.id);
    assert_eq!(asset.choice.url, format!("{MEDIA}/main.mp4"));
    assert_eq!(hd.choice.url, format!("{MEDIA}/full.mp4"));
    assert_eq!(hd.progress_key(), asset.progress_key());
    for selected in [&asset, &hd] {
        assert!(selected.destination_allowed() && selected.quality().seekable);
        assert!(!selected.quality().download_allowed);
        assert_eq!(selected.subtitles(), 1);
        let caption = &selected.choice.subtitles[0];
        assert_eq!(caption.language, "en");
        assert_eq!(caption.url, format!("{MEDIA}/episode.vtt"));
        assert!(!selected.downloadable_subtitle(0));
    }

    // Rotate only the extractor session. The metadata choice is still valid,
    // but its old rendition and the already selected asset are both stale.
    clear_session(dir, &extractor.id, &extractor.sha256).expect("expire extractor grant");
    assert!(!asset.still_allowed() && !asset.destination_allowed());
    assert!(
        matches!(hls_ticket.open(&hls, "/video.m3u8", None, &|| true), Err(code) if code == STALE)
    );
    assert!(matches!(select(&direct.id), Err(code) if code == STALE));
    assert!(!hd.still_allowed() && !hd.destination_allowed());
    assert!(matches!(select(&full.id), Err(code) if code == STALE));
    let refreshed = options();
    let fresh = &refreshed.choices[0];
    assert_ne!(fresh.id, direct.id);
    let active = select(&fresh.id).expect("fresh extractor grant");
    assert!(active.destination_allowed());
    assert_eq!(active.progress_key(), asset.progress_key());
    let fresh_hd = &refreshed.choices[1];
    let active_hd = select(&fresh_hd.id).expect("renew 1080p");
    assert!(active_hd.destination_allowed());

    clear_session(dir, &provider.id, &provider.sha256).expect("expire metadata grant");
    assert!(!active_hd.still_allowed() && !active_hd.destination_allowed());
    assert!(matches!(select(&fresh_hd.id), Err(code) if code == STALE));
    assert!(!active.still_allowed() && !active.destination_allowed());
    assert!(matches!(select(&fresh.id), Err(code) if code == STALE));

    // One provider can also offer multiple renditions lazily. A catalog
    // read alone grants nothing, even when the same guest resolves the URL.
    let direct_provider = install(
        "test.fixture.playback",
        PROVIDER,
        "book/1",
        &["source.content", "source.resolve", "source.playback_links"],
        json!([{"key":"default","kind":"video","label":"Server","seekable":true,
                "deferred_key":"links.v1.episode.a"}]),
    );
    let selection = WasmSourceSelection::from(&direct_provider);
    let catalog = super::catalog(dir, &selection, BOOK).expect("offline metadata");
    let id = &catalog[0].choices[0].id;
    assert!(super::options(dir, &selection, BOOK, id, 0).is_err());
    let review = super::resolver::review(dir, &selection, BOOK, id)
        .expect("preview")
        .expect("approval required");
    assert_eq!(review.origins, [PROVIDER]);
    let request = crate::domain::video::VideoResolutionRequest {
        book_url: BOOK.into(),
        choice_id: id.clone(),
        page: 0,
        token: review.token,
        operation_id: "fixture.links.one".into(),
    };
    assert!(super::resolver::fetch(dir, &selection, request.clone(), false).is_err());
    let result = super::resolver::fetch(dir, &selection, request, true).expect("approved response");
    assert_eq!(result.choices.len(), 2);
    let selected = |index: usize| {
        let quality = &result.choices[index];
        assert!(quality.seekable && !quality.download_allowed && !quality.cast_allowed);
        assert_eq!(quality.subtitles, ["en"]);
        super::select(dir, &selection, BOOK, &quality.id).expect("reviewed rendition")
    };
    let low = selected(0);
    let high = selected(1);
    assert_eq!(low.quality().label, "360p");
    assert_eq!(high.quality().label, "720p");
    assert_eq!(low.progress_key(), high.progress_key());
    clear_session(dir, &direct_provider.id, &direct_provider.sha256).expect("withdraw decision");
    assert!(!low.still_allowed() && !high.still_allowed());
    assert!(super::select(dir, &selection, BOOK, &result.choices[0].id).is_err());
}

#[test]
fn an_audio_choice_after_a_video_only_extractor_page_stays_selectable() {
    use serde_json::json;

    let load = |page, cursor: Option<String>| {
        let (kind, url, next) = match (page, cursor.as_deref()) {
            (0, None) => (
                "video",
                "https://fixture.example.test/main.mp4",
                Some("more"),
            ),
            (1, Some("more")) => ("audio", "https://fixture.example.test/main.mp3", None),
            _ => panic!("unexpected extractor page"),
        };
        Ok(serde_json::from_value(json!({
            "kind":"content", "version":1, "next_cursor":next,
            "work":{"key":"opaque","kind":"mixed","title":"Edition","parts":[{
                "key":"episode","kind":"episode","title":"First","segments":[{
                    "key":"media","kind":kind,"tracks":[{
                        "key":"main","kind":kind,"label":"Original","url":url,"download":true
                    }]
                }]
            }]}
        }))
        .expect("synthetic extractor response"))
    };
    let track = Track {
        kind: "audio".into(),
        label: "Audio".into(),
        deferred_key: Some("extract/test.fixture.novel/opaque".into()),
        ..Track::default()
    };
    let entry = describe("a".repeat(64), &[], &track, None, None).expect("audio server");
    let segment = Segment::default();
    let original = || OriginalTrack {
        rights: &entry,
        segment: &segment,
        guide: None,
        service: None,
        forwarded: false,
    };
    let mut first = VideoQualityPage::default();
    let choice = extract_choice(
        "r",
        original(),
        &entry.id,
        Some((0, &mut first)),
        |i, key| {
            assert_eq!(i, 0, "the next page needs its own request");
            load(i, key)
        },
    )
    .expect("continue past video");
    assert!(choice.is_none());
    let first = super::finish_options(0, first, None).expect("no direct fallback");
    assert!(first.choices.is_empty() && first.has_next_page);

    let mut second = VideoQualityPage::default();
    extract_choice("r", original(), &entry.id, Some((1, &mut second)), load)
        .expect("second page")
        .expect("audio");
    assert!(!second.has_next_page);
    let [audio] = second.choices.as_slice() else {
        panic!("one audio choice");
    };
    assert!(audio.audio_only && !audio.download_allowed);
    // A refresh is for a particular rendition and page. Do not silently
    // change the selected quality when the extractor moves or removes it.
    assert!(matches!(
        extract_choice("r", original(), &audio.id, Some((0, &mut VideoQualityPage::default())), load),
        Err(issue) if issue == UNSUPPORTED
    ));
    let selected = extract_choice("r", original(), &audio.id, None, load)
        .expect("select by full ID")
        .expect("selected audio");
    assert_eq!(selected.quality.id, audio.id);
    assert!(!selected.quality.download_allowed);
}

#[test]
fn forwarded_edition_scopes_both_preview_and_playback_unless_the_video_specifies_its_own() {
    let track = Track {
        kind: "video".into(),
        label: "Server".into(),
        edition: Some("dub".into()),
        deferred_key: Some("extract/test.fixture.video/a".into()),
        ..Default::default()
    };
    let entry = describe("a".repeat(64), &[], &track, None, None).expect("server");
    let segment = Segment::default();
    let original = || OriginalTrack {
        rights: &entry,
        segment: &segment,
        guide: None,
        service: None,
        forwarded: true,
    };
    let page = |_, _: Option<String>| {
        Ok(serde_json::from_value(serde_json::json!({
            "kind":"content","version":1,
            "work":{"key":"opaque","kind":"anime","title":"Show","parts":[{
                "key":"selection","kind":"episode","title":"Episode","segments":[{
                    "key":"main","kind":"video","tracks":[
                        {"key":"a","kind":"video","label":"HD","url":"https://media.test/a.mp4"},
                        {"key":"b","kind":"video","label":"HD","edition":"sub","url":"https://media.test/b.mp4"},
                        {"key":"dub","kind":"subtitle","label":"French","language":"fr","edition":"dub","url":"https://media.test/dub.vtt"},
                        {"key":"sub","kind":"subtitle","label":"English","language":"en","edition":"sub","url":"https://media.test/sub.vtt"}
                    ]
                }]
            }]}
        })).expect("mixed page"))
    };
    let mut out = VideoQualityPage::default();
    let first = extract_choice("r", original(), &entry.id, Some((0, &mut out)), page)
        .expect("preview")
        .expect("first video");
    assert_eq!(out.choices.len(), 2);
    assert_eq!(out.choices[0].subtitles, ["fr"]);
    assert_eq!(out.choices[1].subtitles, ["en"]);
    assert_eq!(first.choice.subtitles.len(), 1);
    assert_eq!(first.choice.subtitles[0].url, "https://media.test/dub.vtt");
    let second = extract_choice("r", original(), &out.choices[1].id, None, page)
        .expect("resolve")
        .expect("second video");
    assert_eq!(second.choice.subtitles.len(), 1);
    assert_eq!(second.choice.subtitles[0].url, "https://media.test/sub.vtt");
}

#[test]
fn selecting_a_server_edition_keeps_its_video_and_own_captions_after_reordering() {
    let track = Track {
        kind: "video".into(),
        label: "Server".into(),
        deferred_key: Some("links.v1.builtin.example.steps.anime.many.kitsu.42.2".into()),
        ..Track::default()
    };
    let entry = describe("b".repeat(64), &[], &track, None, None).expect("server");
    let segment = Segment::default();
    let original = || OriginalTrack {
        rights: &entry,
        segment: &segment,
        guide: None,
        service: None,
        forwarded: false,
    };
    let page = |reverse: bool| {
        move |_, _: Option<String>| {
            let mut groups = serde_json::json!([
                {"key":"sub","kind":"video","tracks":[
                    {"key":"sub.v","kind":"video","label":"HD","url":"https://media.test/a.mp4"},
                    {"key":"sub.c","kind":"subtitle","label":"English","language":"en","url":"https://media.test/a.vtt"}
                ]},
                {"key":"dub","kind":"video","tracks":[
                    {"key":"dub.v","kind":"video","label":"HD","url":"https://media.test/b.mp4"},
                    {"key":"dub.c","kind":"subtitle","label":"French","language":"fr","url":"https://media.test/b.vtt"}
                ]}
            ]);
            if reverse {
                groups.as_array_mut().expect("two groups").reverse();
            }
            Ok(serde_json::from_value(serde_json::json!({
                "kind":"content","version":1,
                "work":{"key":"opaque","kind":"anime","title":"Show","parts":[{
                    "key":"selection","kind":"episode","title":"Episode","segments":groups
                }]}
            }))
            .expect("edition page"))
        }
    };
    let mut out = VideoQualityPage::default();
    extract_choice("r", original(), &entry.id, Some((0, &mut out)), page(false))
        .expect("preview")
        .expect("sub");
    assert_eq!(out.choices.len(), 2);
    assert_eq!(out.choices[0].subtitles, ["en"]);
    assert_eq!(out.choices[1].subtitles, ["fr"]);
    let selected = extract_choice("r", original(), &out.choices[1].id, None, page(true))
        .expect("resolve")
        .expect("selected dub");
    assert_eq!(selected.choice.url, "https://media.test/b.mp4");
    assert_eq!(selected.choice.subtitles.len(), 1);
    assert_eq!(selected.choice.subtitles[0].url, "https://media.test/b.vtt");
    assert!(!selected.quality.download_allowed);
}

#[test]
fn a_cached_expired_mirror_never_blocks_or_substitutes_another_quality() {
    let track = Track {
        kind: "video".into(),
        label: "Video".into(),
        deferred_key: Some("extract/test.fixture.video/a".into()),
        ..Track::default()
    };
    let entry = describe("a".repeat(64), &[], &track, None, None).expect("server");
    let segment = Segment::default();
    let original = || OriginalTrack {
        rights: &entry,
        segment: &segment,
        guide: None,
        service: None,
        forwarded: false,
    };
    let pages = |until: Option<u64>| {
        move |_, _: Option<String>| {
            Ok(serde_json::from_value(serde_json::json!({
        "kind":"content","version":1,
        "work":{"key":"opaque","kind":"movie","title":"Film","parts":[{
            "key":"film","kind":"movie","title":"Film","segments":[{
                "key":"media","kind":"video","tracks":[
                    {"key":"one","kind":"video","label":"HD","url":"https://media.test/1.mp4","expires_at":until},
                    {"key":"two","kind":"video","label":"SD","url":"https://media.test/2.mp4"}
                ]
            }]
        }]}
    })).expect("quality page"))
        }
    };
    let first = extract_choice("r", original(), &entry.id, None, pages(None))
        .expect("fresh")
        .expect("HD")
        .quality
        .id;
    let mut out = VideoQualityPage::default();
    let chosen = extract_choice(
        "r",
        original(),
        &entry.id,
        Some((0, &mut out)),
        pages(Some(1)),
    )
    .expect("usable mirror")
    .expect("SD");
    assert_eq!(chosen.quality.label, "SD");
    assert_eq!(out.choices.len(), 1);
    assert!(
        matches!(extract_choice("r",original(),&first,None,pages(Some(1))),Err(code) if code==super::EXPIRED)
    );
}

#[test]
fn extractor_preview_rejects_reused_rendition_ids_across_pages() {
    let track = Track {
        kind: "video".into(),
        label: "Video".into(),
        deferred_key: Some("extract/test.fixture.video/opaque".into()),
        ..Track::default()
    };
    let entry = describe("a".repeat(64), &[], &track, None, None).expect("video server");
    let segment = Segment::default();
    let original = || OriginalTrack {
        rights: &entry,
        segment: &segment,
        guide: None,
        service: None,
        forwarded: false,
    };
    let pages = |later: &'static str| {
        move |page: u32, cursor: Option<String>| {
            let (label, next) = match (page, cursor.as_deref()) {
                (0, None) => ("720p", Some("more")),
                (1, Some("more")) => (later, None),
                _ => panic!("unexpected extractor page"),
            };
            Ok(serde_json::from_value(serde_json::json!({
                "kind":"content", "version":1, "next_cursor":next,
                "work":{"key":"opaque","kind":"mixed","title":"Edition","parts":[{
                    "key":"episode","kind":"episode","title":"First","segments":[{
                        "key":"media","kind":"video","tracks":[
                            {"key":"main","kind":"video","label":label,
                             "url":format!("https://fixture.example.test/{page}.mp4")},
                            {"key":"cc","kind":"subtitle","label":"English","language":"en",
                             "url":format!("https://fixture.example.test/{page}.vtt")}
                        ]
                    }]
                }]}
            }))
            .expect("synthetic extractor response"))
        }
    };

    // Different URLs alone cannot distinguish two choices during playback.
    let mut second = VideoQualityPage::default();
    let duplicate = extract_choice(
        "r",
        original(),
        &entry.id,
        Some((1, &mut second)),
        pages("720p"),
    );
    assert!(matches!(duplicate, Err(issue) if issue == INVALID));
    assert!(second.choices.is_empty());

    let distinct = pages("1080p");
    extract_choice("r", original(), &entry.id, Some((1, &mut second)), distinct)
        .expect("distinct second page")
        .expect("video choice");
    let [hd] = second.choices.as_slice() else {
        panic!("only the later rendition should be listed");
    };
    assert_eq!(hd.label, "1080p");
    let selected = extract_choice("r", original(), &hd.id, None, distinct)
        .expect("select by full ID")
        .expect("later rendition");
    assert_eq!(selected.quality.id, hd.id);
    assert_eq!(selected.choice.url, "https://fixture.example.test/1.mp4");
    assert_eq!(
        selected.choice.subtitles[0].url,
        "https://fixture.example.test/1.vtt"
    );
}
