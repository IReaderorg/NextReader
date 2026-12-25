use super::{
    Asset, AttachmentItem, DENIED, Extraction, Grant, HashSet, INVALID, Job, LIMIT,
    MAX_FILE, MAX_PAGES, NetworkPolicy, Part, Request, STALE, Segment, Source, Track,
    UNSUPPORTED, origin, render, validate_public_https_url,
};
use nextreader_source_host::http::{ControlledRequest, HttpTransport};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const EXPIRED: &str = "source.expired";

#[derive(Clone, Copy, PartialEq)]
pub(super) enum Format {
    Plain,
    Html,
    Pdf,
    Epub,
    Timed,
}

impl Format {
    pub(super) fn extension(self) -> &'static str {
        if self == Format::Timed { "vtt" } else { "txt" }
    }

    fn accepts(self, mime: &str) -> bool {
        match self {
            Self::Plain => matches!(mime, "text/plain" | "text/markdown"),
            Self::Html => matches!(mime, "text/html" | "application/xhtml+xml"),
            Self::Pdf => matches!(mime, "application/pdf" | "application/octet-stream"),
            Self::Epub => matches!(mime, "application/epub+zip" | "application/zip" | "application/octet-stream"),
            Self::Timed => matches!(mime, "text/vtt" | "text/plain" | "application/x-subrip"
                | "application/srt" | "text/srt" | "text/x-ass" | "text/x-ssa" | "application/octet-stream"),
        }
    }
}

pub(super) fn format(track: &Track, segment: &Segment) -> Option<Format> {
    if !track.download || track.adaptive || track.size.is_some_and(|s| s > MAX_FILE as u64)
        || !matches!(track.kind.as_str(), "subtitle" | "document")
    {
        return None;
    }
    let declared = track.format.as_ref().or_else(|| {
        if track.kind == segment.kind { segment.format.as_ref() } else { None }
    });
    let label = match declared {
        Some(s) => s.to_ascii_lowercase(),
        None => track.url.as_deref().and_then(|raw| validate_public_https_url(raw).ok())
            .and_then(|url| url.path().rsplit_once('.').map(|(_, ext)| ext.to_ascii_lowercase()))
            .unwrap_or_default(),
    };
    match (track.kind.as_str(), label.as_str()) {
        (_, "plain" | "text" | "txt" | "text/plain") => Some(Format::Plain),
        ("document", "markdown" | "md" | "text/markdown") => Some(Format::Plain),
        ("document", "html" | "htm" | "text/html" | "xhtml" | "application/xhtml+xml") => Some(Format::Html),
        ("document", "pdf" | "application/pdf") => Some(Format::Pdf),
        ("document", "epub" | "application/epub+zip") => Some(Format::Epub),
        ("subtitle", "" | "srt" | "vtt" | "webvtt" | "ass" | "ssa" | "text/vtt" | "application/x-subrip") => {
            Some(Format::Timed)
        }
        _ => None,
    }
}

fn current(source: &Source, grant: &Grant, job: &Job, expires: Option<u64>) -> Result<(), String> {
    job.current()?;
    if let Some(expiry) = expires {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_err(|_| EXPIRED)?;
        if now.as_secs() >= expiry {
            return Err(EXPIRED.into());
        }
    }
    source.grant.current()?;
    if grant.source_id != source.grant.source_id {
        grant.current()?;
    }
    Ok(())
}

pub(super) fn export(
    source: &Source, item: &AttachmentItem, asset: Asset<'_>, grant: &Grant, job: &Job, book_url: &str,
) -> Result<Vec<u8>, String> {
    match asset {
        Asset::Metadata(work) => render::metadata(work),
        Asset::Chapter(part) => chapter(source, part, book_url, job),
        Asset::Captions(_, segment) => render::captions(segment, &item.extension),
        Asset::Track(part, segment, track) => {
            let access = Access { source, item, grant, job, track };
            current(source, grant, job, track.expires_at)?;
            let bytes = if track.url.is_some() {
                access.download(track, segment)?
            } else if item.extractor.is_some() {
                access.extracted()?
            } else {
                access.resolved(part, segment)?
            };
            current(source, grant, job, track.expires_at)?;
            Ok(bytes)
        }
    }
}

fn chapter(source: &Source, part: &Part, url: &str, job: &Job) -> Result<Vec<u8>, String> {
    let mut out = String::new();
    if !part.segments.is_empty() {
        render::chapter(part, url, &mut out, &job.0)?;
        return Ok(out.into_bytes());
    }
    let mut request = Request {
        work_key: source.key.clone(), part_key: Some(part.key.clone()), ..Default::default()
    };
    let mut cursors = HashSet::new();
    let mut keys = HashSet::new();
    for _ in 0..MAX_PAGES {
        let reply = source.grant.selected_page(&source.wasm, &request, Arc::clone(&job.0))?;
        let resolved = reply.work.parts.first().ok_or(STALE)?;
        if resolved.kind != part.kind || resolved.key != part.key || resolved.title != part.title
            || resolved.language != part.language || resolved.collection_key != part.collection_key
            || resolved.segments.iter().any(|segment| !keys.insert(segment.key.clone()))
        {
            return Err(STALE.into());
        }
        render::chapter(resolved, url, &mut out, &job.0)?;
        let Some(cursor) = reply.next_cursor else {
            return if out.is_empty() { Err(UNSUPPORTED.into()) } else { Ok(out.into_bytes()) };
        };
        if !cursors.insert(cursor.clone()) {
            return Err(INVALID.into());
        }
        request.cursor = Some(cursor);
    }
    Err(LIMIT.into())
}

struct Access<'a> {
    source: &'a Source,
    item: &'a AttachmentItem,
    grant: &'a Grant,
    job: &'a Job,
    track: &'a Track,
}

impl Access<'_> {
    fn resolved(&self, part: &Part, segment: &Segment) -> Result<Vec<u8>, String> {
        let request = Request {
            work_key: self.source.key.clone(),
            part_key: Some(part.key.clone()),
            asset_key: Some(self.track.key.clone()),
            cursor: None,
        };
        let reply = self.grant.selected_page(&self.source.wasm, &request, Arc::clone(&self.job.0))?;
        if reply.next_cursor.is_some() {
            return Err(UNSUPPORTED.into());
        }
        let resolved = reply.work.parts.first().filter(|p| p.kind == part.kind && p.key == part.key)
            .and_then(|p| p.segments.iter().find(|s| s.kind == segment.kind && s.key == segment.key))
            .ok_or(STALE)?;
        let track = resolved.tracks.iter().find(|track| {
            track.key == self.track.key && track.kind == self.track.kind && track.label == self.track.label
                && track.language == self.track.language && track.edition == self.track.edition
                && track.server == self.track.server
        }).ok_or(STALE)?;
        self.download(track, resolved)
    }

    fn extracted(&self) -> Result<Vec<u8>, String> {
        let source = &self.source.grant;
        let extractor = Extraction::from_reference(
            &source.profile, source, self.track.deferred_key.as_deref(),
        )?.ok_or(STALE)?;
        if extractor.grant.revision != self.grant.revision || extractor.grant.source_id != self.grant.source_id {
            return Err(STALE.into());
        }
        current(self.source, self.grant, self.job, self.track.expires_at)?;
        let reply = extractor.selected_page(None, Arc::clone(&self.job.0))?;
        if reply.next_cursor.is_some() || reply.work.parts.len() != 1 {
            return Err(UNSUPPORTED.into());
        }
        let part = &reply.work.parts[0];
        if part.kind == "programme" {
            return Err(DENIED.into());
        }
        // External references are opaque. A single compatible choice is
        // required rather than guessing between multiple editions or tracks.
        let mut tracks = part.segments.iter().flat_map(|segment| {
            segment.tracks.iter().map(move |track| (segment, track))
        }).filter(|(_, track)| track.kind == self.track.kind);
        if let Some((segment, track)) = tracks.next() {
            if tracks.next().is_some() || self.track.language.as_ref().is_some_and(|expected| {
                track.language.as_ref().or(part.language.as_ref()) != Some(expected)
            }) || self.track.edition.as_ref().is_some_and(|expected| track.edition.as_ref() != Some(expected)) {
                return Err(INVALID.into());
            }
            return self.download(track, segment);
        }
        if self.track.edition.is_some() || self.track.language.as_ref().is_some_and(|lang| part.language.as_ref() != Some(lang)) {
            return Err(STALE.into());
        }
        if self.track.kind == "subtitle" {
            let mut subtitles = part.segments.iter().filter(|s| s.kind == "subtitle");
            if let Some(segment) = subtitles.next() && subtitles.next().is_none() {
                return render::captions(segment, &self.item.extension);
            }
        }
        if self.track.kind == "document" && !part.segments.is_empty()
            && part.segments.iter().all(|s| s.kind == "text")
        {
            let mut text = String::new();
            // The extractor must supply its real public work URL to project
            // any HTML. Plain-text segments do not need a base URL.
            let page = reply.work.share_url.as_deref().unwrap_or_default();
            render::chapter(part, page, &mut text, &self.job.0)?;
            return Ok(text.into_bytes());
        }
        Err(UNSUPPORTED.into())
    }

    fn download(&self, track: &Track, segment: &Segment) -> Result<Vec<u8>, String> {
        let format = format(track, segment).ok_or(UNSUPPORTED)?;
        if self.item.extension != format.extension() || track.deferred_key.is_some() {
            return Err(STALE.into());
        }
        let expires = self.track.expires_at.into_iter().chain(track.expires_at).min();
        let raw = track.url.as_deref().ok_or(INVALID)?;
        let destination = origin(raw, self.grant)?;
        if !self.item.origins.contains(&destination) {
            return Err(DENIED.into());
        }
        current(self.source, self.grant, self.job, expires)?;
        let policy = NetworkPolicy::strict(vec![destination]);
        let url = policy.validate_request_url(raw, false).map_err(|_| DENIED)?;
        current(self.source, self.grant, self.job, expires)?;
        // One checked GET, no redirects, stored cookies, credentials or
        // external application handoff. Never forward a signed path.
        let response = super::super::transport().send_controlled(&ControlledRequest {
            url: &url, method: "GET", headers: &[], body: None,
            timeout: Duration::from_secs(12), max_bytes: MAX_FILE, cancelled: &self.job.0,
        }).map_err(|code| match code.as_str() {
            "source.cancelled" | "source.limit" | "source.unsupported" => code,
            _ => "source.network".to_owned(),
        })?;
        current(self.source, self.grant, self.job, expires)?;
        match response.status {
            200 => {}
            301..=308 => return Err(DENIED.into()),
            401 | 403 => return Err("source.authentication".into()),
            404 | 410 => return Err("source.removed".into()),
            429 => return Err("source.rate_limited".into()),
            _ => return Err("source.network".into()),
        }
        let mut types = response.headers.iter().filter(|(k, _)| k.eq_ignore_ascii_case("content-type"));
        let mime = types.next().and_then(|(_, v)| v.split(';').next()).ok_or(INVALID)?;
        if types.next().is_some() || !format.accepts(&mime.trim().to_ascii_lowercase())
            || response.headers.iter().any(|(name, _)| name.eq_ignore_ascii_case("content-range"))
            || response.body.is_empty() || response.body.len() > MAX_FILE
        {
            return Err(INVALID.into());
        }
        let bytes = match format {
            Format::Plain => render::plain(&response.body)?,
            Format::Html => render::html(raw, std::str::from_utf8(&response.body).map_err(|_| INVALID)?)?.into_bytes(),
            Format::Pdf | Format::Epub => render::document(response.body, format == Format::Pdf, Arc::clone(&self.job.0))?,
            Format::Timed => render::timed(&response.body)?,
        };
        current(self.source, self.grant, self.job, expires)?;
        Ok(bytes)
    }
}
