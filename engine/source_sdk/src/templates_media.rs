//! Content v1 builders. The caller supplies stable identities separately
//! from temporary locations. Playback, seeking, casting and offline rights
//! remain opt-in on each returned Track.
#[path = "templates_media/illustrated.rs"]
pub mod illustrated;

use super::{INVALID, LIMIT};
use crate::capabilities::Failure;
use crate::content::{Collection, Page, Part, Request, Segment, Track, Work};
use crate::host::utilities::PlaylistEntry;
use crate::protocol::ChapterPageContent;

#[derive(Clone, Copy)]
pub struct Edition<'a> {
    pub work_kind: &'a str,
    pub part_kind: &'a str,
    pub primary: &'a str,
    pub direction: Option<&'a str>,
    pub language: Option<&'a str>,
}

impl Edition<'_> {
    pub fn manga() -> Self {
        Self {
            work_kind: "manga",
            part_kind: "chapter",
            primary: "image",
            direction: Some("rtl"),
            language: None,
        }
    }

    pub fn manhwa() -> Self {
        Self {
            work_kind: "manhwa",
            direction: Some("vertical"),
            ..Self::manga()
        }
    }

    pub fn manhua() -> Self {
        Self {
            work_kind: "manhua",
            direction: Some("ltr"),
            ..Self::manga()
        }
    }

    pub fn video() -> Self {
        Self {
            work_kind: "series",
            part_kind: "episode",
            primary: "video",
            direction: None,
            language: None,
        }
    }

    pub fn series() -> Self {
        Self::video()
    }

    pub fn anime() -> Self {
        Self {
            work_kind: "anime",
            ..Self::series()
        }
    }

    /// Attach a broadcast::Programme to every part before returning it.
    pub fn television() -> Self {
        Self {
            work_kind: "tv",
            part_kind: "programme",
            ..Self::video()
        }
    }

    pub fn radio() -> Self {
        Self {
            work_kind: "radio",
            primary: "audio",
            ..Self::television()
        }
    }

    pub fn movie() -> Self {
        Self {
            work_kind: "movie",
            part_kind: "movie",
            ..Self::video()
        }
    }

    pub fn audio() -> Self {
        Self {
            work_kind: "audiobook",
            part_kind: "chapter",
            primary: "audio",
            ..Self::video()
        }
    }

    pub fn audiobook() -> Self {
        Self::audio()
    }

    pub fn podcast() -> Self {
        Self {
            work_kind: "podcast",
            part_kind: "episode",
            ..Self::audio()
        }
    }

    pub fn work(&self, key: &str, title: &str, parts: Vec<Part>) -> Work {
        Work {
            key: key.into(),
            title: title.into(),
            kind: self.work_kind.into(),
            language: self.language.map(str::to_owned),
            parts,
            ..Work::default()
        }
    }

    pub fn part(&self, key: &str, title: &str, segments: Vec<Segment>) -> Part {
        Part {
            key: key.into(),
            title: title.into(),
            kind: self.part_kind.into(),
            language: self.language.map(str::to_owned),
            direction: self.direction.map(str::to_owned),
            segments,
            ..Part::default()
        }
    }

    /// Include the collection in work.collections on every page referencing it.
    /// Renumbering an episode or chapter leaves both source keys unchanged.
    pub fn part_in(
        &self,
        group: &Collection,
        key: &str,
        title: &str,
        number: Option<&str>,
        segments: Vec<Segment>,
    ) -> Part {
        Part {
            collection_key: Some(group.key.clone()),
            number: number.map(str::to_owned),
            ..self.part(key, title, segments)
        }
    }

    pub fn segment(&self, key: &str, tracks: Vec<Track>) -> Segment {
        Segment {
            key: key.into(),
            kind: self.primary.into(),
            tracks,
            ..Segment::default()
        }
    }

    /// Convert one host-parsed playlist variant. A fragment of a media
    /// stream, initialization segment or unrelated rendition is not a choice.
    pub fn rendition(
        &self,
        key: &str,
        label: &str,
        format: &str,
        item: PlaylistEntry,
    ) -> Result<Track, String> {
        if item.kind != "variant" || !matches!(self.primary, "video" | "audio") {
            return Err(INVALID.into());
        }
        // A DASH Representation's BaseURL may point straight to a media
        // file. Mark only an actual manifest as adaptive in that case.
        let adaptive = match format {
            "hls" => true,
            "dash" => {
                let path = item.url.split(['?', '#']).next().unwrap_or_default();
                let mime = item.mime_type.as_deref().unwrap_or_default();
                if (mime.starts_with("audio/") && self.primary != "audio")
                    || (mime.starts_with("video/") && self.primary != "video")
                {
                    return Err(INVALID.into());
                }
                mime.eq_ignore_ascii_case("application/dash+xml")
                    || path
                        .rsplit_once('.')
                        .is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("mpd"))
            }
            _ => return Err(INVALID.into()),
        };
        let mut track = Track::file(key, self.primary, label, item.url);
        track.adaptive = adaptive;
        track.format = if track.adaptive {
            Some(format.into())
        } else {
            item.mime_type
        };
        track.codec = item.codecs;
        track.language = self.language.map(str::to_owned);
        track.bitrate = item
            .bandwidth
            .map(u32::try_from)
            .transpose()
            .map_err(|_| LIMIT)?;
        track.width = item.width;
        track.height = item.height;
        track.duration_ms = item.duration_ms;
        Ok(track)
    }
}

pub fn season(key: &str, title: &str, number: Option<u32>) -> Collection {
    Collection {
        key: key.into(),
        kind: "season".into(),
        title: title.into(),
        number,
    }
}

pub fn volume(key: &str, title: &str, number: Option<u32>) -> Collection {
    Collection {
        key: key.into(),
        kind: "volume".into(),
        title: title.into(),
        number,
    }
}

/// Keep source-supplied page IDs in document order, including mixed chapters.
/// The image track uses a separate key so either level can be selected.
pub fn pages(
    rows: impl IntoIterator<Item = (String, ChapterPageContent)>,
) -> Result<Vec<Segment>, String> {
    let mut segments = Vec::new();
    for (key, page) in rows {
        if segments.len() >= 2048 || key.len() > 250 {
            return Err(LIMIT.into());
        }
        segments.push(match page {
            ChapterPageContent::Text { text } => Segment::text(&key, "plain", text),
            ChapterPageContent::Html { html } => Segment::text(&key, "html", html),
            ChapterPageContent::ImageUrl { url, alt } => Segment {
                tracks: vec![Track::file(&format!("{key}.image"), "image", &key, url)],
                key,
                kind: "image".into(),
                alt: alt.filter(|s| !s.trim().is_empty()),
                ..Segment::default()
            },
        });
    }
    if segments.is_empty() {
        return Err(INVALID.into());
    }
    Ok(segments)
}

pub fn subtitle(key: &str, language: &str, format: &str, url: String) -> Track {
    let mut track = Track::file(key, "subtitle", language, url);
    track.language = Some(language.into());
    track.format = Some(format.into());
    track
}

/// Apply the selection to an already prepared, single-page work. Resolution
/// is offline. Only the selected track or a selected segment's primary track
/// is materialized. Other handles, including subtitles, remain deferred.
pub fn select(
    request: &Request,
    work: Work,
    resolve: impl FnOnce(&str) -> Result<(String, Option<u64>), Failure>,
) -> Result<Page, Failure> {
    if request.work_key != work.key {
        return Err(Failure::Removed);
    }
    if request.cursor.is_some() {
        return Err(Failure::Unsupported);
    }
    select_page(request, work.into(), resolve)
}

/// Use in an approved illustrated resolve. Supply the page for the requested
/// cursor. A catalog page exposes headers only. A selected chapter retains its
/// ordered pages and its own continuation.
pub fn select_illustrated(
    request: &Request,
    mut page: Page,
    resolve: impl FnOnce(&str) -> Result<(String, Option<u64>), Failure>,
) -> Result<Page, Failure> {
    if !matches!(
        page.work.kind.as_str(),
        "manga" | "manhwa" | "manhua" | "comic" | "mixed" | "cbz"
    ) {
        return Err(Failure::Unsupported);
    }
    if request.part_key.is_none() {
        for part in &mut page.work.parts {
            part.segments.clear();
        }
    }
    select_page(request, page, resolve)
}

/// Select within a page the source has already prepared for request.cursor.
pub fn select_page(
    request: &Request,
    mut page: Page,
    resolve: impl FnOnce(&str) -> Result<(String, Option<u64>), Failure>,
) -> Result<Page, Failure> {
    let work = &mut page.work;
    if request.work_key != work.key {
        return Err(Failure::Removed);
    }
    if let Some(part_key) = &request.part_key {
        work.parts.retain(|p| p.key == *part_key);
        if work.parts.is_empty() {
            return Err(Failure::Removed);
        }
        if work.parts.len() != 1 {
            return Err(Failure::InvalidResponse);
        }
    }
    if let Some(asset) = &request.asset_key {
        if request.part_key.is_none() {
            return Err(Failure::InvalidResponse);
        }
        let part = work.parts.first_mut().ok_or(Failure::Removed)?;
        let segment = unique(
            part.segments
                .iter_mut()
                .filter(|s| s.key == *asset || s.tracks.iter().any(|t| t.key == *asset)),
        )?;
        let primary = segment.key == *asset;
        if primary && segment.tracks.iter().any(|t| t.key == *asset) {
            return Err(Failure::InvalidResponse);
        }
        if primary
            && (segment.text.is_some()
                || segment.kind == "subtitle" && !segment.transcript.is_empty())
        {
            return Ok(page);
        }
        let track = unique(segment.tracks.iter_mut().filter(|t| {
            if primary {
                t.kind == segment.kind
            } else {
                t.key == *asset
            }
        }))?;
        if let Some(handle) = track.deferred_key.take() {
            if track.url.is_some() || handle.is_empty() {
                return Err(Failure::InvalidResponse);
            }
            // References to another installation belong to the host.
            if handle.starts_with("extract/") {
                return Err(Failure::Unsupported);
            }
            let (url, expiry) = resolve(&handle)?;
            track.url = Some(url);
            track.expires_at = expiry;
        }
        if track.url.as_deref().is_none_or(|url| url.trim().is_empty()) {
            return Err(Failure::InvalidResponse);
        }
    }
    Ok(page)
}

fn unique<T>(mut matches: impl Iterator<Item = T>) -> Result<T, Failure> {
    let item = matches.next().ok_or(Failure::Removed)?;
    if matches.next().is_some() {
        return Err(Failure::InvalidResponse);
    }
    Ok(item)
}
