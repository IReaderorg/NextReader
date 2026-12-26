//! One authenticated TLS hop with no ambient credentials or response forwarding.
use super::{DENIED, INVALID, LIMIT, UNSUPPORTED, extension};
use crate::data::service_http::PublicResolver;
use reqwest::{
    StatusCode,
    blocking::{Client, Response},
    header::{
        ACCEPT, ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE,
        ETAG, HeaderMap, HeaderName, RANGE, TRANSFER_ENCODING,
    },
};
use std::io::{self, Cursor, Read};
use std::sync::Arc;
use std::time::{Duration, Instant};
use url::Url;

const NETWORK: &str = "video.network";
const BAD_RANGE: &str = "video.range";
const VIDEO_BYTES: u64 = 16 * 1024 * 1024 * 1024;
const CAPTION_BYTES: u64 = 2 * 1024 * 1024;
const FRAGMENT_BYTES: u64 = 32 * 1024 * 1024;
const BUFFERED_BYTES: usize = 2 * 1024 * 1024;
pub(super) const MANIFEST_BYTES: usize = 512 * 1024;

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
        "m3u8" | "hls" | "application/vnd.apple.mpegurl" | "application/x-mpegurl" => Some("hls"),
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

pub(super) fn open(
    url: Url,
    range: Option<&str>,
    subtitle: bool,
    hint: Option<&str>,
    audio: bool,
    live: bool,
) -> Result<VideoStream, String> {
    let suffix = extension(&url);
    let kind = if subtitle {
        suffix.as_str()
    } else {
        format(&url, hint, audio).ok_or(UNSUPPORTED)?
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
    if live && !subtitle {
        return broadcast(url, mime, range);
    }
    let accept = if subtitle {
        "text/vtt, application/x-subrip, text/x-ssa, text/x-ass, text/plain, application/octet-stream"
    } else {
        mime
    };
    if let Some(value) = range {
        Requested::parse(value, limit)?;
    }
    let client = client()?;
    // Progressive playback and downloads can keep a single response open
    // for hours. The blocking client still bounds connection and idle reads.
    let deadline = subtitle.then_some(Duration::from_secs(45));
    let response = get(&client, url, accept, range, deadline)?;
    let headers = response.headers();
    let supplied = content_type(headers)?;
    if headers.contains_key(TRANSFER_ENCODING)
        || !(supplied == mime
            || (subtitle
                && matches!(
                    supplied.as_str(),
                    "text/plain" | "text/x-ass" | "text/x-ssa" | "application/octet-stream"
                )))
    {
        return Err(UNSUPPORTED.into());
    }
    bounded_stream(response, mime, limit, range, None)
}

fn broadcast(url: Url, mime: &str, range: Option<&str>) -> Result<VideoStream, String> {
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
    let client = transport(Duration::from_secs(12))?;
    let response = get(&client, url, accept, None, None)?;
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
        .https_only(true)
        .no_proxy()
        .no_gzip()
        .no_deflate()
        .no_brotli()
        .no_zstd()
        .redirect(reqwest::redirect::Policy::none())
        .retry(reqwest::retry::never())
        .dns_resolver(Arc::new(PublicResolver))
        .pool_max_idle_per_host(3)
        .pool_idle_timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        .timeout(timeout)
        .build()
        .map_err(|_| NETWORK.into())
}

fn get(
    client: &Client,
    url: Url,
    accept: &str,
    range: Option<&str>,
    timeout: Option<Duration>,
) -> Result<Response, String> {
    if let Some(value) = range {
        Requested::parse(value, VIDEO_BYTES)?;
    }
    let mut request = client
        .get(url)
        .header(ACCEPT, accept)
        .header(ACCEPT_ENCODING, "identity");
    if let Some(timeout) = timeout {
        request = request.timeout(timeout);
    }
    if let Some(value) = range {
        request = request.header(RANGE, value);
    }
    let response = request.send().map_err(|_| NETWORK)?;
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
    client: &Client,
    url: Url,
    limit: usize,
    timeout: Duration,
    active: &dyn Fn() -> bool,
) -> Result<String, String> {
    if !active() {
        return Err(super::STALE.into());
    }
    if limit == 0 || timeout.is_zero() {
        return Err(LIMIT.into());
    }
    let response = get(client, url, "text/vtt, text/plain", None, Some(timeout))?;
    if !matches!(
        content_type(response.headers())?.as_str(),
        "text/vtt" | "text/plain" | "application/octet-stream"
    ) {
        return Err(UNSUPPORTED.into());
    }
    let bytes = collect(response, limit.min(CAPTION_BYTES as usize), active)?;
    String::from_utf8(bytes).map_err(|_| INVALID.into())
}

pub(super) fn manifest(
    client: &Client,
    url: Url,
    hls: bool,
    timeout: Duration,
    active: &dyn Fn() -> bool,
) -> Result<String, String> {
    let accept = if hls {
        "application/vnd.apple.mpegurl, application/x-mpegURL, audio/mpegurl, text/plain"
    } else {
        "application/dash+xml, application/xml, text/xml"
    };
    let response = get(client, url, accept, None, Some(timeout))?;
    let mime = content_type(response.headers())?;
    let supported = match mime.as_str() {
        "application/vnd.apple.mpegurl"
        | "application/x-mpegurl"
        | "audio/mpegurl"
        | "audio/x-mpegurl" => hls,
        "application/dash+xml" | "application/xml" | "text/xml" => !hls,
        "text/plain" | "application/octet-stream" => true,
        _ => false,
    };
    if !supported {
        return Err(UNSUPPORTED.into());
    }
    let data = collect(response, MANIFEST_BYTES, active)?;
    String::from_utf8(data).map_err(|_| INVALID.into())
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

/// A playlist byte range is its own virtual file. Even a decoder-generated
/// range can never expand the span authorized by the parent playlist.
pub(super) fn fragment(
    client: &Client,
    url: Url,
    audio: bool,
    window: Option<Window>,
    range: Option<&str>,
    active: &dyn Fn() -> bool,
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
