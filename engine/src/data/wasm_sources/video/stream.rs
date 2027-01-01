//! Explicitly authorized HTTPS hops. No ambient credentials or header forwarding.
use super::{DENIED, INVALID, LIMIT, UNSUPPORTED, extension};
use omnira_source_host::{http::DEFAULT_MAX_REDIRECTS, runtime::PlaybackSession};
use reqwest::{
    StatusCode,
    blocking::{Client, Request, Response},
    header::{
        ACCEPT, ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE,
        ETAG, HeaderMap, HeaderName, LOCATION, RANGE, REFERER, TRANSFER_ENCODING, USER_AGENT,
    },
};
use std::io::{self, Cursor, Read};
use std::time::{Duration, Instant};
use url::Url;

const NETWORK: &str = "video.network";
const BAD_RANGE: &str = "video.range";
const VIDEO_BYTES: u64 = 16 * 1024 * 1024 * 1024;
const CAPTION_BYTES: u64 = 2 * 1024 * 1024;
const FRAGMENT_BYTES: u64 = 32 * 1024 * 1024;
const BUFFERED_BYTES: usize = 2 * 1024 * 1024;
pub(super) const MANIFEST_BYTES: usize = 512 * 1024;
type Redirect<'a> = dyn Fn(&Url) -> Result<(), String> + 'a;

/// One ticket owns its pooled client. Rebuild headers for every destination
/// and keep all provider state out of decoder URLs and response headers.
pub(super) struct MediaClient {
    inner: Client,
    scope: Option<PlaybackSession>,
    /// Public origin of the source that produced this media, sent as the
    /// browser-style cross-origin Referer. None in synthetic tests.
    referer: Option<String>,
}

impl MediaClient {
    pub(super) fn new(inner: Client, session: Option<&PlaybackSession>) -> Self {
        Self {
            inner,
            scope: session.cloned(),
            referer: None,
        }
    }

    pub(super) fn with_referer(mut self, referer: Option<String>) -> Self {
        self.referer = referer;
        self
    }
}

#[cfg(test)]
impl From<Client> for MediaClient {
    fn from(client: Client) -> Self {
        Self::new(client, None)
    }
}

#[cfg(test)]
mod redirect_tests;

pub struct VideoStream {
    pub body: Box<dyn Read + Send>,
    pub mime: String,
    pub length: u64,
    pub content_range: Option<String>,
    /// For an unseekable broadcast length is only a safety ceiling. Never
    /// advertise it to a decoder as the actual size of a seekable file.
    pub(crate) live: bool,
    /// Opaque equality check for the same selected resource. A weak ETag or
    /// timestamp alone cannot authorize an append to a partial local copy.
    pub(crate) validator: Option<String>,
}

// Sanitize transport errors as well as status failures. A reqwest error can
// contain the full signed URL even after the response headers have arrived.
struct Body(io::Take<Response>);

impl Read for Body {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        if self.0.limit() == 0 || bytes.is_empty() {
            return Ok(0);
        }
        match self.0.read(bytes) {
            Ok(0) => Err(io::Error::new(io::ErrorKind::UnexpectedEof, NETWORK)),
            Ok(count) => Ok(count),
            Err(error) => Err(io::Error::new(error.kind(), NETWORK)),
        }
    }
}

// Unlike a file transfer, a live endpoint may finish without a declared
// length. Bound the total transfer and each short interval independently.
struct Broadcast {
    body: io::Take<Response>,
    started: Instant,
    budget: usize,
    received: usize,
}

impl Read for Broadcast {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        if bytes.is_empty() || self.body.limit() == 0 {
            return Ok(0);
        }
        if self.started.elapsed() >= Duration::from_secs(10) {
            self.started = Instant::now();
            self.received = 0;
        }
        let count = bytes.len().min(self.budget - self.received);
        if count == 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidData, LIMIT));
        }
        let n = self
            .body
            .read(&mut bytes[..count])
            .map_err(|e| io::Error::new(e.kind(), NETWORK))?;
        self.received += n;
        Ok(n)
    }
}

fn number(value: &str) -> Result<u64, &'static str> {
    if !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(BAD_RANGE);
    }
    value.parse().map_err(|_| BAD_RANGE)
}

enum Requested {
    From(u64, Option<u64>),
    Suffix(u64),
}

impl Requested {
    fn parse(value: &str, limit: u64) -> Result<Self, &'static str> {
        if value.len() > 48 {
            return Err(BAD_RANGE);
        }
        let (first, last) = value
            .strip_prefix("bytes=")
            .and_then(|spec| spec.split_once('-'))
            .ok_or(BAD_RANGE)?;
        if first.is_empty() {
            let count = number(last)?;
            if count == 0 || count > limit {
                return Err(BAD_RANGE);
            }
            return Ok(Self::Suffix(count));
        }
        let start = number(first)?;
        let end = (!last.is_empty()).then(|| number(last)).transpose()?;
        if start >= limit || end.is_some_and(|end| end < start || end >= limit) {
            return Err(BAD_RANGE);
        }
        Ok(Self::From(start, end))
    }

    fn checked_reply(
        &self,
        value: &str,
        length: u64,
        limit: u64,
        window: Option<Window>,
    ) -> Result<String, &'static str> {
        let (bounds, size) = value
            .strip_prefix("bytes ")
            .and_then(|s| s.split_once('/'))
            .ok_or(BAD_RANGE)?;
        let total = number(size)?;
        if total == 0 || total > limit {
            return Err(LIMIT);
        }
        // A server can clip a file request at EOF, but a playlist advertises
        // an exact virtual file. Even a decoder probe must fit that full span.
        if window.is_some_and(|span| span.offset + span.length > total) {
            return Err(BAD_RANGE);
        }
        let (first, last) = self.bounds(total)?;
        if last - first + 1 != length || bounds != format!("{first}-{last}") {
            return Err(BAD_RANGE);
        }
        Ok(format!("bytes {first}-{last}/{total}"))
    }

    fn bounds(&self, total: u64) -> Result<(u64, u64), &'static str> {
        let tail = total.checked_sub(1).ok_or(BAD_RANGE)?;
        let (first, last) = match *self {
            Self::From(start, end) => (start, end.unwrap_or(tail).min(tail)),
            Self::Suffix(count) => (total.saturating_sub(count), tail),
        };
        (first <= last).then_some((first, last)).ok_or(BAD_RANGE)
    }
}

fn single(headers: &HeaderMap, name: HeaderName) -> Result<&str, &'static str> {
    let values = headers.get_all(name);
    let mut fields = values.iter();
    let value = fields.next().ok_or(INVALID)?;
    if fields.next().is_some() {
        return Err(INVALID);
    }
    value.to_str().map_err(|_| INVALID)
}

pub(super) fn format(url: &Url, hint: Option<&str>, audio: bool) -> Option<&'static str> {
    let normalize = |value: &str| match value {
        "m3u8"
        | "hls"
        | "application/vnd.apple.mpegurl"
        | "application/x-mpegurl"
        | "application/mpegurl"
        | "audio/mpegurl"
        | "audio/x-mpegurl" => Some("hls"),
        "mpd" | "dash" | "application/dash+xml" => Some("dash"),
        "mp4" if audio => Some("m4a"),
        "mp4" | "video/mp4" if !audio => Some("mp4"),
        "m4v" if !audio => Some("m4v"),
        "webm" | "video/webm" if !audio => Some("webm"),
        "mp3" | "audio/mpeg" | "audio/mp3" if audio => Some("mp3"),
        "m4a" | "audio/mp4" if audio => Some("m4a"),
        "aac" | "audio/aac" | "audio/aacp" if audio => Some("aac"),
        "ogg" | "audio/ogg" if audio => Some("ogg"),
        "opus" if audio => Some("opus"),
        "wav" | "audio/wav" if audio => Some("wav"),
        "flac" | "audio/flac" if audio => Some("flac"),
        _ => None,
    };
    normalize(&extension(url)).or_else(|| {
        let kind = hint?.split(';').next()?.trim().to_ascii_lowercase();
        normalize(&kind)
    })
}

/// A resolver may return an opaque delivery URL. Only a recognized suffix
/// or an explicit timed-text format may select a decoder. Never infer a
/// format from query parameters or from the parent movie.
pub(in crate::data::wasm_sources) fn caption_format(
    url: &Url,
    hint: Option<&str>,
) -> Option<&'static str> {
    let normalize = |value: &str| match value {
        "vtt" | "webvtt" | "text/vtt" => Some("vtt"),
        "srt" | "application/x-subrip" | "application/srt" | "text/srt" => Some("srt"),
        "ass" | "text/x-ass" => Some("ass"),
        "ssa" | "text/x-ssa" => Some("ssa"),
        _ => None,
    };
    normalize(&extension(url)).or_else(|| {
        let hint = hint?.split(';').next()?.trim().to_ascii_lowercase();
        normalize(&hint)
    })
}

pub(super) fn open(
    url: &Url,
    range: Option<&str>,
    subtitle: bool,
    hint: Option<&str>,
    audio: bool,
    live: bool,
    route: &super::redirect::FileRoute<'_>,
) -> Result<VideoStream, String> {
    let kind = if subtitle {
        caption_format(url, hint).ok_or(UNSUPPORTED)?
    } else {
        format(url, hint, audio).ok_or(UNSUPPORTED)?
    };
    let (mime, limit) = if subtitle {
        let mime = match kind {
            "vtt" => "text/vtt",
            "srt" => "application/x-subrip",
            "ass" | "ssa" => "text/x-ssa",
            _ => return Err(UNSUPPORTED.into()),
        };
        (mime, CAPTION_BYTES)
    } else {
        (
            VideoStream::progressive_mime(kind).ok_or(UNSUPPORTED)?,
            VIDEO_BYTES,
        )
    };
    let redirect = |target: &Url| route.follow(target);
    let referer = route.referer();
    if live && !subtitle {
        return broadcast(
            url.clone(),
            mime,
            range,
            &redirect,
            route.playback_session(),
            referer.as_deref(),
        );
    }
    let accept = if subtitle {
        "text/vtt, application/x-subrip, application/srt, text/srt, text/x-ssa, text/x-ass, text/plain, application/octet-stream"
    } else {
        mime
    };
    if let Some(value) = range {
        Requested::parse(value, limit)?;
    }
    let client = MediaClient::new(client()?, route.playback_session()).with_referer(referer);
    // Progressive playback and downloads can keep a single response open
    // for hours. The blocking client still bounds connection and idle reads.
    let deadline = subtitle.then_some(Duration::from_secs(45));
    let response = get(&client, url.clone(), accept, range, deadline, &redirect)?;
    let headers = response.headers();
    let supplied = content_type(headers)?;
    if headers.contains_key(TRANSFER_ENCODING)
        || !(supplied == mime
            || (subtitle
                && kind == "srt"
                && matches!(supplied.as_str(), "text/srt" | "application/srt"))
            || (subtitle
                && matches!(
                    supplied.as_str(),
                    "text/plain" | "text/x-ass" | "text/x-ssa" | "application/octet-stream"
                )))
    {
        return Err(UNSUPPORTED.into());
    }
    // A strong validator is scoped to its resource. Two servers may use the
    // same ETag for different bytes. An uninterrupted Archive replica chain
    // stays bound to the original selected file in the download identity.
    let final_url = response.url();
    let moved = (!route.follows_original_file()
        && (final_url.origin() != url.origin() || final_url.path() != url.path()))
    .then(|| {
        (
            final_url.origin().ascii_serialization(),
            final_url.path().to_owned(),
        )
    });
    let mut stream = bounded_stream(response, mime, limit, range, None)?;
    if let (Some((origin, path)), Some(tag)) = (moved, &stream.validator) {
        stream.validator = Some(super::sha256_hex(
            format!("media-redirect/v1\0{origin}\0{path}\0{tag}").as_bytes(),
        ));
    }
    Ok(stream)
}

fn broadcast(
    url: Url,
    mime: &str,
    range: Option<&str>,
    redirect: &Redirect<'_>,
    scope: Option<&PlaybackSession>,
    referer: Option<&str>,
) -> Result<VideoStream, String> {
    // Some HTML media decoders probe a stream with bytes=0-. A 200 reply
    // without Accept-Ranges never expands this into arbitrary upstream seeks.
    if !matches!(range, None | Some("bytes=0-")) {
        return Err(BAD_RANGE.into());
    }
    let accept = match mime {
        "audio/mpeg" => "audio/mpeg, audio/mp3",
        "audio/aac" => "audio/aac, audio/aacp",
        "audio/ogg" | "video/webm" | "video/mp4" => mime,
        _ => return Err(UNSUPPORTED.into()),
    };
    // The blocking transport's timeout bounds connection and individual
    // reads. A whole-request deadline would cut every healthy station short.
    let client = MediaClient::new(transport(Duration::from_secs(12))?, scope)
        .with_referer(referer.map(str::to_owned));
    let response = get(&client, url, accept, None, None, redirect)?;
    let headers = response.headers();
    let supplied = content_type(headers)?;
    if !accept.split(", ").any(|s| s == supplied)
        || headers.contains_key("icy-metaint")
        || (headers.contains_key(TRANSFER_ENCODING)
            && (headers.contains_key(CONTENT_LENGTH)
                || !single(headers, TRANSFER_ENCODING)?.eq_ignore_ascii_case("chunked")))
    {
        return Err(UNSUPPORTED.into());
    }
    let length = if headers.contains_key(CONTENT_LENGTH) {
        number(single(headers, CONTENT_LENGTH)?).map_err(|_| INVALID)?
    } else {
        VIDEO_BYTES
    };
    if length == 0 || length > VIDEO_BYTES {
        return Err(LIMIT.into());
    }
    let budget = if mime.starts_with("audio/") { 4 } else { 48 } * 1024 * 1024;
    Ok(VideoStream {
        body: Box::new(Broadcast {
            body: response.take(length),
            started: Instant::now(),
            budget,
            received: 0,
        }),
        mime: mime.into(),
        length,
        content_range: None,
        live: true,
        validator: None,
    })
}

// Keep one pool per adaptive session. The connector checks the actual
// addresses it uses, including after a reconnect or DNS change.
pub(super) fn client() -> Result<Client, String> {
    transport(Duration::from_secs(45))
}

fn transport(timeout: Duration) -> Result<Client, String> {
    Client::builder()
        .no_gzip()
        .no_deflate()
        .no_brotli()
        .no_zstd()
        .redirect(reqwest::redirect::Policy::none())
        .retry(reqwest::retry::never())
        .pool_max_idle_per_host(3)
        .pool_idle_timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        .timeout(timeout)
        .build()
        .map_err(|_| NETWORK.into())
}

fn redirect_target(from: &Url, headers: &HeaderMap) -> Result<Url, String> {
    let location = single(headers, LOCATION).map_err(|_| DENIED)?;
    super::redirect::destination(from, location)
}

fn request_chain(
    client: &MediaClient,
    mut url: Url,
    accept: &str,
    range: Option<&str>,
    timeout: Option<Duration>,
    redirect: &Redirect<'_>,
    mut send: impl FnMut(Request) -> reqwest::Result<Response>,
) -> Result<Response, String> {
    if let Some(value) = range {
        Requested::parse(value, VIDEO_BYTES)?;
    }
    let started = Instant::now();
    let mut seen = vec![url.clone()];
    let mut scope = client.scope.as_ref();
    loop {
        // Crossing a site strips the headers but never removes the original
        // consent requirement. A revoked session stops before another GET.
        if scope.is_none() && client.scope.as_ref().is_some_and(|s| !s.active()) {
            return Err(super::EXPIRED.into());
        }
        // Always construct a fresh GET. Once a redirect leaves the original
        // site, even a redirect back cannot restore the request's context.
        let mut request = client
            .inner
            .get(url.clone())
            .header(
                USER_AGENT,
                "Omnira/1.0 (+https://github.com/IReaderorg/Omnira)",
            )
            .header(ACCEPT, accept)
            .header(ACCEPT_ENCODING, "identity");
        if let Some(timeout) = timeout {
            let remaining = timeout.saturating_sub(started.elapsed());
            if remaining.is_zero() {
                return Err(NETWORK.into());
            }
            request = request.timeout(remaining);
        } else if started.elapsed() >= Duration::from_secs(45) {
            return Err(NETWORK.into());
        }
        if let Some(value) = range {
            request = request.header(RANGE, value);
        }
        let mut scoped_referer = false;
        if let Some(context) = scope {
            for (name, value) in context.media_headers(&url).map_err(|_| super::EXPIRED)? {
                if name.eq_ignore_ascii_case("referer") {
                    scoped_referer = true;
                }
                request = request.header(name, value);
            }
        }
        // Browsers send the page origin as Referer on cross-origin media
        // requests. Some CDNs refuse hotlinked playback without it, so a
        // direct ticket sends the source's public origin unless an approved
        // session already supplied its own referrer.
        if !scoped_referer && let Some(referer) = client.referer.as_deref() {
            request = request.header(REFERER, referer);
        }
        let response = send(request.build().map_err(|_| NETWORK)?).map_err(|_| NETWORK)?;
        #[cfg(feature = "cli-dev")]
        omnira_source_host::http::record_http_status(response.status().as_u16());
        if scope.is_none() && client.scope.as_ref().is_some_and(|s| !s.active()) {
            return Err(super::EXPIRED.into());
        }
        if response.status().is_success()
            && let Some(context) = scope
        {
            context
                .received(
                    &url,
                    response
                        .headers()
                        .get_all(reqwest::header::SET_COOKIE)
                        .iter()
                        .filter_map(|h| h.to_str().ok()),
                )
                .map_err(|_| super::EXPIRED)?;
        }
        if !matches!(
            response.status(),
            StatusCode::MOVED_PERMANENTLY
                | StatusCode::FOUND
                | StatusCode::SEE_OTHER
                | StatusCode::TEMPORARY_REDIRECT
                | StatusCode::PERMANENT_REDIRECT
        ) {
            return Ok(response);
        }
        if seen.len() > DEFAULT_MAX_REDIRECTS {
            return Err(LIMIT.into());
        }
        let next = redirect_target(&url, response.headers())?;
        drop(response);
        if seen.iter().any(|prior| {
            prior == &next
                || (prior.origin() != next.origin()
                    && prior.query().is_some()
                    && prior.query() == next.query())
        }) {
            return Err(DENIED.into());
        }
        redirect(&next)?;
        if url.origin() != next.origin() {
            scope = None;
        }
        seen.push(next.clone());
        url = next;
    }
}

fn get(
    client: &MediaClient,
    url: Url,
    accept: &str,
    range: Option<&str>,
    timeout: Option<Duration>,
    redirect: &Redirect<'_>,
) -> Result<Response, String> {
    let response = request_chain(client, url, accept, range, timeout, redirect, |request| {
        client.inner.execute(request)
    })?;
    let headers = response.headers();
    match response.status() {
        StatusCode::OK if range.is_none() && !headers.contains_key(CONTENT_RANGE) => {}
        StatusCode::PARTIAL_CONTENT if range.is_some() => {}
        StatusCode::OK | StatusCode::PARTIAL_CONTENT | StatusCode::RANGE_NOT_SATISFIABLE => {
            return Err(BAD_RANGE.into());
        }
        status if status.is_redirection() => return Err(DENIED.into()),
        StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN | StatusCode::GONE => {
            return Err(super::EXPIRED.into());
        }
        _ => return Err(NETWORK.into()),
    }
    if headers.contains_key(CONTENT_ENCODING)
        && !single(headers, CONTENT_ENCODING)?.eq_ignore_ascii_case("identity")
    {
        return Err(UNSUPPORTED.into());
    }
    Ok(response)
}

fn content_type(headers: &HeaderMap) -> Result<String, String> {
    Ok(single(headers, CONTENT_TYPE)?
        .split(';')
        .next()
        .ok_or(INVALID)?
        .trim()
        .to_ascii_lowercase())
}

fn bounded_stream(
    response: Response,
    mime: &str,
    limit: u64,
    range: Option<&str>,
    window: Option<Window>,
) -> Result<VideoStream, String> {
    let requested = range
        .map(|value| Requested::parse(value, limit))
        .transpose()?;
    let headers = response.headers();
    let length = number(single(headers, CONTENT_LENGTH)?).map_err(|_| INVALID)?;
    if length == 0 || length > limit {
        return Err(LIMIT.into());
    }
    let content_range = requested
        .map(|r| r.checked_reply(single(headers, CONTENT_RANGE)?, length, limit, window))
        .transpose()?;
    let validator = single(headers, ETAG)
        .ok()
        .filter(|value| {
            (3..=1024).contains(&value.len())
                && value.starts_with('"')
                && value.ends_with('"')
                && value.as_bytes()[1..value.len() - 1]
                    .iter()
                    .all(|b| b.is_ascii_graphic() && *b != b'"')
        })
        .map(|value| super::sha256_hex(value.as_bytes()));
    Ok(VideoStream {
        body: Box::new(Body(response.take(length))),
        mime: mime.into(),
        length,
        content_range,
        live: false,
        validator,
    })
}

fn collect(
    mut response: Response,
    limit: usize,
    active: &dyn Fn() -> bool,
) -> Result<Vec<u8>, String> {
    let length = response.content_length();
    if length.is_some_and(|n| n > limit as u64) {
        return Err(LIMIT.into());
    }
    let mut bytes = Vec::with_capacity(length.unwrap_or_default() as usize);
    let mut buffer = [0; 16 * 1024];
    loop {
        if !active() {
            return Err(super::STALE.into());
        }
        let n = response.read(&mut buffer).map_err(|_| NETWORK)?;
        if n == 0 {
            break;
        }
        if n > limit.saturating_sub(bytes.len()) {
            return Err(LIMIT.into());
        }
        bytes.extend_from_slice(&buffer[..n]);
    }
    if bytes.is_empty() || length.is_some_and(|n| n != bytes.len() as u64) {
        return Err(INVALID.into());
    }
    Ok(bytes)
}

pub(super) fn webvtt(
    client: &MediaClient,
    url: Url,
    limit: usize,
    timeout: Duration,
    active: &dyn Fn() -> bool,
    redirect: &Redirect<'_>,
) -> Result<String, String> {
    if !active() {
        return Err(super::STALE.into());
    }
    if limit == 0 || timeout.is_zero() {
        return Err(LIMIT.into());
    }
    let response = get(
        client,
        url,
        "text/vtt, text/plain",
        None,
        Some(timeout),
        redirect,
    )?;
    if !matches!(
        content_type(response.headers())?.as_str(),
        "text/vtt" | "text/plain" | "application/octet-stream"
    ) {
        return Err(UNSUPPORTED.into());
    }
    let bytes = collect(response, limit.min(CAPTION_BYTES as usize), active)?;
    String::from_utf8(bytes).map_err(|_| INVALID.into())
}

#[derive(Clone, Copy, Eq, PartialEq)]
pub(super) enum Document {
    Hls,
    Dash,
    // EXT-X-MEDIA can point directly at a WebVTT file or at a VTT playlist.
    Captions,
}

impl Document {
    fn accepted(self) -> &'static str {
        match self {
            Self::Hls => {
                "application/vnd.apple.mpegurl, application/x-mpegURL, audio/mpegurl, text/plain"
            }
            Self::Dash => "application/dash+xml, application/xml, text/xml",
            Self::Captions => {
                "application/vnd.apple.mpegurl, application/x-mpegURL, audio/mpegurl, text/vtt, text/plain"
            }
        }
    }

    fn limit(self, mime: &str) -> Result<usize, String> {
        let supported = match mime {
            "application/vnd.apple.mpegurl"
            | "application/x-mpegurl"
            | "application/mpegurl"
            | "audio/mpegurl"
            | "audio/x-mpegurl"
            | "binary/octet-stream" => self != Self::Dash,
            "application/dash+xml" | "application/xml" | "text/xml" => self == Self::Dash,
            "text/vtt" if self == Self::Captions => return Ok(CAPTION_BYTES as usize),
            "text/plain" | "application/octet-stream" => true,
            _ => false,
        };
        supported
            .then_some(MANIFEST_BYTES)
            .ok_or_else(|| UNSUPPORTED.into())
    }

    fn validate(self, mime: &str, text: &str) -> Result<(), String> {
        let line = text
            .trim_start_matches('\u{feff}')
            .lines()
            .next()
            .unwrap_or_default()
            .trim();
        if self == Self::Dash || (line == "#EXTM3U" && mime != "text/vtt") {
            return Ok(());
        }
        if self == Self::Captions
            && matches!(mime, "text/vtt" | "text/plain" | "application/octet-stream")
            && line
                .strip_prefix("WEBVTT")
                .is_some_and(|s| s.is_empty() || s.starts_with([' ', '\t']))
        {
            return Ok(());
        }
        Err(INVALID.into())
    }
}

pub(super) fn manifest(
    client: &MediaClient,
    url: Url,
    kind: Document,
    timeout: Duration,
    active: &dyn Fn() -> bool,
    redirect: &Redirect<'_>,
) -> Result<(Url, String), String> {
    let response = get(client, url, kind.accepted(), None, Some(timeout), redirect)?;
    let effective = response.url().clone();
    let mime = content_type(response.headers())?;
    let data = collect(response, kind.limit(&mime)?, active)?;
    let text = String::from_utf8(data).map_err(|_| INVALID)?;
    kind.validate(&mime, &text)?;
    Ok((effective, text))
}

fn portion(range: Option<&str>, total: u64) -> Result<(u64, u64, Option<String>), String> {
    if let Some(spec) = range {
        let (first, last) = Requested::parse(spec, VIDEO_BYTES)?.bounds(total)?;
        Ok((first, last, Some(format!("bytes {first}-{last}/{total}"))))
    } else {
        Ok((0, total.checked_sub(1).ok_or(BAD_RANGE)?, None))
    }
}

pub(super) fn memory(
    data: Vec<u8>,
    mime: &str,
    range: Option<&str>,
) -> Result<VideoStream, String> {
    let (first, last, content_range) = portion(range, data.len() as u64)?;
    let mut cursor = Cursor::new(data);
    cursor.set_position(first);
    let length = last - first + 1;
    Ok(VideoStream {
        body: Box::new(cursor.take(length)),
        length,
        mime: mime.to_owned(),
        content_range,
        live: false,
        validator: None,
    })
}

impl VideoStream {
    pub(crate) const MAX_BYTES: u64 = VIDEO_BYTES;

    pub(crate) fn progressive_mime(kind: &str) -> Option<&'static str> {
        Some(match kind {
            "mp4" | "m4v" => "video/mp4",
            "mp3" => "audio/mpeg",
            "m4a" => "audio/mp4",
            "aac" => "audio/aac",
            "ogg" | "opus" => "audio/ogg",
            "wav" => "audio/wav",
            "flac" => "audio/flac",
            "webm" => "video/webm",
            _ => return None,
        })
    }

    pub(crate) fn saved(
        mut file: std::fs::File,
        total: u64,
        mime: &str,
        range: Option<&str>,
    ) -> Result<Self, String> {
        use std::io::{Seek, SeekFrom};
        if total == 0
            || total > VIDEO_BYTES
            || file.metadata().map_err(|_| "video.storage")?.len() != total
        {
            return Err(super::STALE.into());
        }
        let (first, last, content_range) = portion(range, total)?;
        file.seek(SeekFrom::Start(first))
            .map_err(|_| "video.storage")?;
        let length = last - first + 1;
        Ok(Self {
            body: Box::new(file.take(length)),
            length,
            mime: mime.into(),
            content_range,
            live: false,
            validator: None,
        })
    }
}

#[derive(Clone, Copy)]
pub(super) struct Window {
    pub offset: u64,
    pub length: u64,
}

impl Window {
    pub fn new(offset: u64, length: u64) -> Result<Self, String> {
        if length == 0 || length > FRAGMENT_BYTES || offset > VIDEO_BYTES - length {
            return Err(LIMIT.into());
        }
        Ok(Self { offset, length })
    }
}

/// Serve only whole resources from the reviewed HLS session. The media
/// decoder handles the standard identity transport. No data is persisted,
/// returned to a guest or exposed to another ticket. Keys cannot redirect.
pub(super) fn hls_transport(
    client: &MediaClient,
    url: Url,
    identity: bool,
    range: Option<&str>,
    active: &dyn Fn() -> bool,
    redirect: &Redirect<'_>,
) -> Result<VideoStream, String> {
    // Native Chromium probes an entire HLS resource with bytes=0-.
    // Satisfy that request locally after validating the complete upstream
    // response. Never forward partial ranges for this transport.
    if !matches!(range, None | Some("bytes=0-")) {
        return Err(BAD_RANGE.into());
    }
    if !active() {
        return Err(super::STALE.into());
    }
    let response = get(
        client,
        url,
        "*/*",
        None,
        Some(Duration::from_secs(if identity { 10 } else { 30 })),
        &|url| {
            if identity {
                Err(DENIED.into())
            } else {
                redirect(url)
            }
        },
    )?;
    let media = content_type(response.headers())?;
    if identity {
        if !matches!(
            media.as_str(),
            "application/octet-stream" | "binary/octet-stream"
        ) {
            return Err(UNSUPPORTED.into());
        }
        let data = collect(response, 16, active)?;
        if data.len() != 16 {
            return Err(INVALID.into());
        }
        return memory(data, "application/octet-stream", range);
    }
    if !matches!(
        media.as_str(),
        "video/mp2t" | "application/octet-stream" | "binary/octet-stream"
    ) {
        return Err(UNSUPPORTED.into());
    }
    // Ciphertext cannot be identified by a clear TS sync byte. Only this
    // playlist role accepts block-aligned bodies. Clear fragments keep
    // their ordinary signature checks and size limits below.
    let mut stream = if response.content_length().is_none() {
        memory(
            collect(response, BUFFERED_BYTES, active)?,
            "video/mp2t",
            None,
        )?
    } else {
        bounded_stream(response, "video/mp2t", FRAGMENT_BYTES, None, None)?
    };
    if stream.length < 16 || !stream.length.is_multiple_of(16) {
        return Err(INVALID.into());
    }
    let mut prefix = [0u8; 16];
    stream.body.read_exact(&mut prefix).map_err(|_| NETWORK)?;
    let head = prefix.trim_ascii_start();
    if head.starts_with(b"#EXTM3U")
        || head.starts_with(b"<!")
        || head.starts_with(b"<?")
        || head
            .get(..5)
            .is_some_and(|s| s.eq_ignore_ascii_case(b"<html"))
    {
        return Err(UNSUPPORTED.into());
    }
    stream.body = Box::new(Cursor::new(prefix).chain(stream.body));
    stream.content_range = portion(range, stream.length)?.2;
    Ok(stream)
}

/// A playlist byte range is its own virtual file. Even a decoder-generated
/// range can never expand the span authorized by the parent playlist.
pub(super) fn fragment(
    client: &MediaClient,
    url: Url,
    audio: bool,
    window: Option<Window>,
    range: Option<&str>,
    active: &dyn Fn() -> bool,
    redirect: &Redirect<'_>,
) -> Result<VideoStream, String> {
    let (upstream, local_range) = if let Some(span) = window {
        let (first, last, local) = portion(range, span.length)?;
        (
            Some(format!(
                "bytes={}-{}",
                span.offset + first,
                span.offset + last
            )),
            local,
        )
    } else {
        if let Some(spec) = range {
            Requested::parse(spec, FRAGMENT_BYTES)?;
        }
        (range.map(str::to_owned), None)
    };
    let extension = extension(&url);
    if !active() {
        return Err(super::STALE.into());
    }
    let response = get(
        client,
        url,
        "*/*",
        upstream.as_deref(),
        Some(Duration::from_secs(30)),
        redirect,
    )?;
    let mime = match content_type(response.headers())?.as_str() {
        "video/mp2t" => "video/mp2t",
        "audio/aac" | "audio/aacp" => "audio/aac",
        "audio/mpeg" => "audio/mpeg",
        "video/mp4" | "video/iso.segment" => "video/mp4",
        "audio/mp4" | "audio/iso.segment" => "audio/mp4",
        "application/mp4" | "application/octet-stream" => match extension.as_str() {
            "ts" => "video/mp2t",
            "aac" => "audio/aac",
            "mp3" => "audio/mpeg",
            "m4s" | "mp4" | "m4a" | "cmfv" | "cmfa" if audio => "audio/mp4",
            "m4s" | "mp4" | "cmfv" | "cmfa" => "video/mp4",
            _ => return Err(UNSUPPORTED.into()),
        },
        _ => return Err(UNSUPPORTED.into()),
    };
    let mut result = if response.content_length().is_none() {
        if upstream.is_some() {
            return Err(BAD_RANGE.into());
        }
        memory(collect(response, BUFFERED_BYTES, active)?, mime, None)?
    } else {
        let limit = if window.is_some() {
            VIDEO_BYTES
        } else {
            FRAGMENT_BYTES
        };
        bounded_stream(response, mime, limit, upstream.as_deref(), window)?
    };
    if window.is_some() {
        result.content_range = local_range;
    }
    // A login page or another playlist mislabeled as binary media must not
    // escape the manifest rewriter. Preserve the prefix for the decoder.
    if result.length >= 8
        && result
            .content_range
            .as_deref()
            .is_none_or(|s| s.starts_with("bytes 0-"))
    {
        let mut prefix = [0; 8];
        result.body.read_exact(&mut prefix).map_err(|_| NETWORK)?;
        let valid = match mime {
            "video/mp2t" => prefix[0] == 0x47 || prefix.starts_with(b"ID3"),
            "audio/aac" | "audio/mpeg" => prefix[0] == 0xff || prefix.starts_with(b"ID3"),
            _ => matches!(
                &prefix[4..],
                b"ftyp"
                    | b"styp"
                    | b"moov"
                    | b"moof"
                    | b"sidx"
                    | b"free"
                    | b"skip"
                    | b"emsg"
                    | b"prft"
                    | b"mdat"
            ),
        };
        if !valid {
            return Err(UNSUPPORTED.into());
        }
        result.body = Box::new(Cursor::new(prefix).chain(result.body));
    }
    Ok(result)
}

#[cfg(test)]
fn loopback_reply(reply: &str) -> (Url, std::thread::JoinHandle<Vec<String>>) {
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    let listener = TcpListener::bind("127.0.0.1:0").expect("loopback");
    let address = listener.local_addr().expect("address");
    let timeout = Duration::from_secs(5);
    let reply = reply.to_owned();
    let server = std::thread::spawn(move || {
        let (mut socket, _) = listener.accept().expect("media request");
        socket.set_read_timeout(Some(timeout)).expect("timeout");
        let headers: Vec<_> = BufReader::new(&socket)
            .lines()
            .map(|line| line.expect("request line"))
            .take_while(|line| !line.is_empty())
            .collect();
        socket.write_all(reply.as_bytes()).expect("reply");
        headers
    });
    let url = Url::parse(&format!("http://{address}/episode.webm")).expect("url");
    (url, server)
}

#[cfg(test)]
fn range_reply(reply: &str) -> (Result<Response, String>, Vec<String>) {
    let (url, server) = loopback_reply(reply);
    let local = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(5))
        .build()
        .expect("loopback client");
    let response = get(
        &local.into(),
        url,
        "video/webm",
        Some("bytes=1-2"),
        None,
        &|_| Err(DENIED.into()),
    );
    (response, server.join().expect("loopback server"))
}

#[cfg(test)]
fn whole_resource(
    mime: &str,
    data: &str,
    identity: bool,
    range: Option<&str>,
) -> Result<VideoStream, String> {
    let reply = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: {mime}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{data}",
        data.len()
    );
    let (url, server) = loopback_reply(&reply);
    let local = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(5))
        .build()
        .expect("loopback client");
    let response = hls_transport(&local.into(), url, identity, range, &|| true, &|_| {
        Err(DENIED.into())
    });
    if response.is_ok() || range.is_none() {
        let headers = server.join().expect("loopback reply");
        assert!(
            !headers
                .iter()
                .any(|s| s.to_ascii_lowercase().starts_with("range:"))
        );
    }
    response
}

#[test]
fn hls_whole_file_probes_stay_local_to_the_ticket() {
    for (identity, mime, body) in [
        (false, "video/mp2t", "synthetic media synthetic media "),
        (true, "application/octet-stream", "sixteen-byte-tag"),
    ] {
        for range in [None, Some("bytes=0-")] {
            let mut result = whole_resource(mime, body, identity, range).expect("whole resource");
            assert_eq!(result.length, body.len() as u64);
            assert_eq!(
                result.content_range,
                range.map(|_| format!("bytes 0-{}/{}", body.len() - 1, body.len()))
            );
            let mut received = Vec::new();
            result.body.read_to_end(&mut received).expect("body");
            assert_eq!(received, body.as_bytes());
        }
    }
}

#[test]
fn hls_transport_enforces_whole_resources_and_roles() {
    let label = "sixteen-byte-tag";
    for (mime, data, identity) in [
        ("video/mp2t", label, true),
        ("application/octet-stream", "short", true),
        (
            "application/octet-stream",
            "too many bytes in this response",
            true,
        ),
        ("video/mp2t", "short", false),
        ("text/html", label, false),
        ("application/octet-stream", "<html>fake</html", false),
    ] {
        assert!(whole_resource(mime, data, identity, None).is_err());
    }
    let local = MediaClient::from(Client::builder().no_proxy().build().expect("client"));
    let url = Url::parse("http://127.0.0.1:1/unused").expect("test");
    for range in ["bytes=2-", "bytes=0-1", "bytes=0-1,5-7", "bytes=-7"] {
        assert!(
            matches!(hls_transport(&local,url.clone(),true,Some(range), &|| true, &|_|Err(DENIED.into())),Err(e) if e == BAD_RANGE)
        );
    }
    assert!(
        matches!(hls_transport(&local,url,true,None,&|| false, &|_|Err(DENIED.into())),Err(e) if e == super::STALE)
    );
}

#[test]
fn media_range_request_identifies_omnira() {
    let (response, headers) = range_reply(
        "HTTP/1.1 206 Partial Content\r\nContent-Type: video/webm\r\n\
          Content-Range: bytes 1-2/4\r\nContent-Length: 2\r\nConnection: close\r\n\r\nbc",
    );
    let response = response.expect("range response");
    let mut stream = bounded_stream(response, "video/webm", VIDEO_BYTES, Some("bytes=1-2"), None)
        .expect("validated partial response");
    assert_eq!(stream.content_range.as_deref(), Some("bytes 1-2/4"));
    assert_eq!(stream.length, 2);
    let mut body = Vec::new();
    stream.body.read_to_end(&mut body).expect("range bytes");
    assert_eq!(body, b"bc");

    let values = |key: &str| {
        headers
            .iter()
            .filter_map(|line| line.split_once(':'))
            .filter(|(name, _)| name.eq_ignore_ascii_case(key))
            .map(|(_, value)| value.trim())
            .collect::<Vec<_>>()
    };
    assert_eq!(values("range"), ["bytes=1-2"]);
    assert_eq!(values("accept-encoding"), ["identity"]);
    assert_eq!(
        values("user-agent"),
        ["Omnira/1.0 (+https://github.com/IReaderorg/Omnira)"]
    );
}

#[test]
fn media_range_failures_keep_distinct_recovery_codes() {
    for (status, expected) in [
        ("401 Unauthorized", super::EXPIRED),
        ("403 Forbidden", super::EXPIRED),
        ("410 Gone", super::EXPIRED),
        ("416 Range Not Satisfiable", BAD_RANGE),
        ("200 OK", BAD_RANGE),
        ("302 Found", DENIED),
        ("503 Service Unavailable", NETWORK),
    ] {
        let reply = format!("HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        let (response, _) = range_reply(&reply);
        assert_eq!(response.err().as_deref(), Some(expected), "{status}");
    }
}

