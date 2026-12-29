//! One selected origin, reviewed media redirects and a private resource table.
//! Decoder requests contain only an opaque ticket and a local resource ID.
//! Rebuild playlists from typed fields, never proxy upstream markup.
mod dash;
mod hls;

use super::{
    DENIED, INVALID, LIMIT, STALE, UNSUPPORTED, VideoAsset, VideoStream, sha256_hex, stream,
};
use crate::domain::{attachments::AttachmentItem, video::VideoCue};
use omnira_source_host::policy::validate_public_https_url;
use serde::Serialize;
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use stream::MediaClient;
use stream::Window;
use url::Url;

const MAX_FILES: usize = 4096;
const MAX_URL_BYTES: usize = 2 * 1024 * 1024;
const MAX_OUTPUT: usize = 2 * 1024 * 1024;
const MAX_TRACKS: usize = 16;
const MAX_SEGMENTS: usize = 2048;
const MAX_DEPTH: u8 = 3;
const HLS_MIME: &str = "application/vnd.apple.mpegurl";
const DASH_MIME: &str = "application/dash+xml";

#[derive(Clone, Copy)]
enum Kind {
    Playlist(u8),
    Fragment(Option<Window>),
    Identity,
    Transport,
}

#[derive(Clone)]
struct Resource {
    url: Url,
    audio: bool,
    kind: Kind,
    expires: Option<Instant>,
}

impl Resource {
    fn valid(&self, now: Instant) -> bool {
        self.expires.is_none_or(|deadline| deadline > now)
    }
}

pub(crate) struct Session {
    root: Url,
    hls: bool,
    ticket: String,
    client: OnceLock<Result<MediaClient, String>>,
    context: Option<omnira_source_host::runtime::PlaybackSession>,
    files: Mutex<HashMap<String, Resource>>,
    clocks: Mutex<HashMap<String, hls::Clock>>,
    captions: Mutex<Vec<hls::Caption>>,
    caption_reader: Mutex<()>,
}

impl Session {
    pub(crate) fn new(asset: &VideoAsset, ticket: &str) -> Result<Option<Self>, String> {
        let root = validate_public_https_url(&asset.choice.url).map_err(|_| DENIED)?;
        let hls = match stream::format(
            &root,
            asset.quality.format.as_deref(),
            asset.quality.audio_only,
        ) {
            Some("hls") => true,
            Some("dash") => false,
            _ => return Ok(None),
        };
        asset.check()?;
        asset
            .policy()
            .validate_cached_response(root.as_str(), "")
            .map_err(|_| DENIED)?;
        Ok(Some(Self {
            root,
            hls,
            ticket: ticket.into(),
            client: OnceLock::new(),
            context: asset.playback_session().cloned(),
            files: Mutex::new(HashMap::new()),
            clocks: Mutex::new(HashMap::new()),
            captions: Mutex::new(Vec::new()),
            caption_reader: Mutex::new(()),
        }))
    }

    fn client(&self) -> Result<&MediaClient, String> {
        self.client
            .get_or_init(|| {
                stream::client().map(|client| MediaClient::new(client, self.context.as_ref()))
            })
            .as_ref()
            .map_err(Clone::clone)
    }

    /// Follow only resource IDs the normal player already registered. No
    /// response, ticket, upstream URL or key leaves this temporary session.
    #[cfg(feature = "cli-dev")]
    pub(super) fn probe(
        &self,
        asset: &VideoAsset,
        out: &mut serde_json::Value,
    ) -> Result<(), String> {
        use std::io::Read;
        let mut path = if self.hls {
            "/video.m3u8"
        } else {
            "/stream.json"
        }
        .to_owned();
        out["stage"] = if self.hls {
            "hlsMaster"
        } else {
            "dashManifest"
        }
        .into();
        for level in 0..=MAX_DEPTH {
            self.open(asset, &path, None, &|| true)?;
            let (playlist, fragment) = {
                let files = self.files.lock().map_err(|_| STALE)?;
                if level == 0 {
                    out["variants"] = files
                        .values()
                        .filter(|r| matches!(r.kind, Kind::Playlist(_)) && !r.audio)
                        .count()
                        .into();
                    out["alternateAudio"] = files
                        .values()
                        .filter(|r| matches!(r.kind, Kind::Playlist(_)) && r.audio)
                        .count()
                        .into();
                    out["manifestCaptions"] = self.captions.lock().map_err(|_| STALE)?.len().into();
                }
                let mut ordered = files
                    .iter()
                    .filter(|(_, r)| r.audio == asset.quality.audio_only)
                    .collect::<Vec<_>>();
                ordered.sort_by_key(|(key, _)| *key);
                let playlist = ordered
                    .iter()
                    .find(|(_, r)| matches!(r.kind,Kind::Playlist(depth) if depth==level+1))
                    .map(|(key, _)| (*key).clone());
                let fragment = ordered
                    .iter()
                    .find(|(_, r)| matches!(r.kind, Kind::Fragment(_)))
                    .map(|(key, _)| (*key).clone());
                (playlist, fragment)
            };
            if let Some(key) = fragment {
                out["stage"] = "segment".into();
                let mut block = [0; 16];
                self.open(asset, &key, None, &|| true)?
                    .body
                    .read_exact(&mut block)
                    .map_err(|_| INVALID)?;
                return Ok(());
            }
            out["stage"] = "variant".into();
            path = playlist.ok_or(UNSUPPORTED)?;
        }
        Err(LIMIT.into())
    }

    pub(crate) fn accepts(&self, path: &str) -> bool {
        matches!(path, "/video" | "/stream.json")
            || (self.hls && hls::selection(path).is_some())
            || (self.hls && path == "/video.m3u8")
            || (!self.hls && path == "/video.mpd")
            || path
                .strip_prefix("/r/")
                .and_then(|s| s.split_once('.'))
                .is_some_and(|(key, ext)| {
                    key.len() == 64
                        && key.bytes().all(|c| c.is_ascii_hexdigit())
                        && (matches!(ext, "m3u8" | "m4s" | "ts" | "aac" | "mp3")
                            || (self.hls && ext == "bin"))
                })
    }

    /// Only manifests already opened for playback can contribute choices.
    /// Subtitle locations are never registered with the decoder listener.
    pub(crate) fn caption_tracks(&self, asset: &VideoAsset) -> Result<Vec<AttachmentItem>, String> {
        if !self.hls || asset.quality.live || asset.quality.replay {
            return Ok(Vec::new());
        }
        asset.check()?;
        asset.media_origin(&self.root, false)?;
        let rows = self.captions.lock().map_err(|_| STALE)?;
        Ok(rows.iter().map(|caption| caption.item.clone()).collect())
    }

    pub(crate) fn caption_cues(
        &self,
        asset: &VideoAsset,
        id: &str,
        origins: &[String],
        active: &dyn Fn() -> bool,
    ) -> Result<Vec<VideoCue>, String> {
        if !self.hls
            || asset.quality.live
            || asset.quality.replay
            || id.len() != 68
            || !id.starts_with("hls.")
            || origins.len() != 1
            || origins[0].len() > 4096
        {
            return Err(DENIED.into());
        }
        let _reader = self.caption_reader.try_lock().map_err(|_| "video.busy")?;
        let row = self
            .captions
            .lock()
            .map_err(|_| STALE)?
            .iter()
            .find(|row| row.item.id == id)
            .cloned()
            .ok_or(STALE)?;
        if !active() {
            return Err(STALE.into());
        }
        if row.item.origins.as_slice() != origins {
            return Err(DENIED.into());
        }
        let current = || {
            active()
                && self
                    .captions
                    .lock()
                    .is_ok_and(|rows| rows.iter().any(|entry| entry.item.id == id))
        };
        let mut build = Build::new(self, asset, &current);
        let cues = hls::caption_cues(&mut build, &row)?;
        if !current() {
            return Err(STALE.into());
        }
        asset.check()?;
        Ok(cues)
    }

    pub(crate) fn open(
        &self,
        asset: &VideoAsset,
        path: &str,
        range: Option<&str>,
        active: &dyn Fn() -> bool,
    ) -> Result<VideoStream, String> {
        if !active() || !self.accepts(path) {
            return Err(STALE.into());
        }
        asset.check()?;
        let (url, audio, depth) = if path.starts_with("/r/") {
            let resource = {
                let mut files = self.files.lock().map_err(|_| STALE)?;
                let now = Instant::now();
                let row = files.get_mut(path).filter(|r| r.valid(now)).ok_or(STALE)?;
                if matches!(row.kind, Kind::Playlist(_)) && row.expires.is_some() {
                    row.expires = Some(now + Duration::from_secs(300));
                }
                row.clone()
            };
            asset.media_origin(&resource.url, false)?;
            match resource.kind {
                Kind::Playlist(depth) => (resource.url, resource.audio, depth),
                Kind::Identity | Kind::Transport => {
                    if !self.hls {
                        return Err(UNSUPPORTED.into());
                    }
                    let result = stream::hls_transport(
                        self.client()?,
                        resource.url,
                        matches!(resource.kind, Kind::Identity),
                        range,
                        active,
                        &|target| asset.redirect(target, active),
                    )?;
                    if !active() {
                        return Err(STALE.into());
                    }
                    asset.check()?;
                    return Ok(result);
                }
                Kind::Fragment(window) => {
                    let result = stream::fragment(
                        self.client()?,
                        resource.url,
                        resource.audio,
                        window,
                        range,
                        active,
                        &|target| asset.redirect(target, active),
                    )?;
                    if !active() {
                        return Err(STALE.into());
                    }
                    asset.check()?;
                    return Ok(result);
                }
            }
        } else {
            (self.root.clone(), asset.quality.audio_only, 0)
        };
        let mut build = Build::new(self, asset, active);
        let selected = hls::selection(path);
        if selected.is_some() && !asset.quality.live {
            return Err(DENIED.into());
        }
        let index = path == "/stream.json" || selected.is_some();
        let (url, source) = build.load(&url)?;
        let output = if self.hls {
            hls::render(&mut build, &url, &source, audio, depth, index, selected)?
        } else {
            dash::render(&mut build, &url, &source, index)?
        };
        if output.live && !asset.quality.live {
            return Err(DENIED.into());
        }
        if output.data.len() > MAX_OUTPUT {
            return Err(LIMIT.into());
        }
        if !active() {
            return Err(STALE.into());
        }
        asset.check()?;
        build.publish(output.live)?;
        stream::memory(output.data, output.mime, range)
    }
}

// Resolve relative to the final document. A playlist may not grant itself
// an extra origin, replay a signed query to another host, or inherit a
// different source's approved destinations.
fn scoped_reference(base: &Url, reference: &str, media: &[String]) -> Result<Url, String> {
    let target = super::redirect::destination(base, reference)?;
    if base.origin() != target.origin() {
        let site = target.origin().ascii_serialization();
        if !media.contains(&site) || base.query().is_some() && base.query() == target.query() {
            return Err(DENIED.into());
        }
    }
    Ok(target)
}

fn playlist_reference(base: &Url, reference: &str) -> Result<Url, String> {
    scoped_reference(base, reference, &[])
}

#[test]
fn an_explicit_service_cdn_can_host_media_without_inheriting_signed_queries() {
    let base = Url::parse("https://media.example.org/index.m3u8?opaque=synthetic").expect("base");
    let cdn = ["https://cdn.example.org".to_owned()];
    let variant =
        scoped_reference(&base, "https://cdn.example.org/a.m3u8", &cdn).expect("reviewed playlist");
    assert_eq!(variant.host_str(), Some("cdn.example.org"));
    for path in [
        "https://cdn.example.org/stream?opaque=synthetic",
        "https://alt.cdn.example.org/stream",
        "https://cdn.example.org:8443/stream",
        "http://cdn.example.org/stream",
    ] {
        assert!(scoped_reference(&base, path, &cdn).is_err());
    }
    assert!(playlist_reference(&base, variant.as_str()).is_err());
}

#[test]
fn redirected_manifest_keeps_its_directory_without_authorizing_foreign_segments() {
    let base =
        Url::parse("https://media.example.org/v2/live/list.m3u8?session=fixture").expect("fixture");
    let segment = playlist_reference(&base, "../video/001.ts").expect("relative segment");
    assert_eq!(
        segment.as_str(),
        "https://media.example.org/v2/video/001.ts"
    );
    assert!(playlist_reference(&base, "//foreign.example.org/001.ts").is_err());
    assert!(playlist_reference(&base, "http://media.example.org/001.ts").is_err());
    assert!(playlist_reference(&base, "//guest@media.example.org/001.ts").is_err());
}

// Reuse the compiled metadata and extractor fixture's real grant. Do not
// contact the origin. Every resource must come from the rebuilt playlist.
#[cfg(test)]
pub(super) fn assert_hls_ticket(asset: &VideoAsset) -> Session {
    let ticket = format!("http://127.0.0.1:1234/{}", "a".repeat(64));
    let session = Session::new(asset, &ticket)
        .expect("valid grant")
        .expect("HLS");
    let mut build = Build::new(&session, asset, &|| true);
    let list = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n\
        #EXT-X-KEY:METHOD=AES-128,URI=\"fixture.bin\",IV=0x1\n\
        #EXTINF:5.5,\nfirst.ts\n#EXT-X-KEY:METHOD=NONE\n\
        #EXTINF:4.5,\nsecond.ts\n#EXT-X-ENDLIST\n";
    let output =
        hls::render(&mut build, &session.root, list, false, 0, false, None).expect("playlist");
    let body = String::from_utf8(output.data).expect("local text");
    assert_eq!(body.matches(&format!("{ticket}/r/")).count(), 3);
    assert!(body.contains("IV=0x00000000000000000000000000000001"));
    assert!(body.contains("#EXT-X-KEY:METHOD=NONE"));
    assert!(
        !body.contains("fixture.bin") && !body.contains("first.ts") && !body.contains("second.ts")
    );
    assert_eq!(build.files.len(), 3);
    for (path, item) in &build.files {
        assert!(session.accepts(path) && body.contains(path));
        assert!(matches!(
            (item.url.path(), item.kind),
            ("/fixture.bin", Kind::Identity)
                | ("/first.ts", Kind::Transport)
                | ("/second.ts", Kind::Fragment(None))
        ));
    }
    build.publish(false).expect("ticket resources");
    for invalid in [
        list.replace("fixture.bin", "https://other.example.test/file"),
        list.replace("first.ts", "https://other.example.test/video.ts"),
        list.replace("first.ts", "#EXT-X-BYTERANGE:16@0\nfirst.ts"),
        list.replace("#EXTINF:5.5,", "#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:5.5,"),
    ] {
        let mut build = Build::new(&session, asset, &|| true);
        assert!(hls::render(&mut build, &session.root, &invalid, false, 0, false, None).is_err());
    }
    session
}

struct Build<'a> {
    session: &'a Session,
    asset: &'a VideoAsset,
    active: &'a dyn Fn() -> bool,
    effective_root: Option<Url>,
    files: HashMap<String, Resource>,
    bytes: usize,
    deadline: Instant,
    documents: usize,
    input_bytes: usize,
    captions: Option<Vec<hls::Caption>>,
}

impl<'a> Build<'a> {
    fn new(session: &'a Session, asset: &'a VideoAsset, active: &'a dyn Fn() -> bool) -> Self {
        Self {
            session,
            asset,
            active,
            effective_root: None,
            files: HashMap::new(),
            bytes: 0,
            deadline: Instant::now() + Duration::from_secs(20),
            documents: 0,
            input_bytes: 0,
            captions: None,
        }
    }

    fn load(&mut self, url: &Url) -> Result<(Url, String), String> {
        let kind = if self.session.hls {
            stream::Document::Hls
        } else {
            stream::Document::Dash
        };
        self.document(url, kind)
    }

    fn document(&mut self, url: &Url, kind: stream::Document) -> Result<(Url, String), String> {
        if !(self.active)() {
            return Err(STALE.into());
        }
        if self.documents > MAX_TRACKS {
            return Err(LIMIT.into());
        }
        self.documents += 1;
        self.asset.check()?;
        self.asset.media_origin(url, false)?;
        let timeout = self.deadline.saturating_duration_since(Instant::now());
        if timeout.is_zero() {
            return Err("video.network".into());
        }
        let (effective, text) = stream::manifest(
            self.session.client()?,
            url.clone(),
            kind,
            timeout.min(Duration::from_secs(10)),
            self.active,
            &|target| self.asset.redirect(target, self.active),
        )?;
        if url == &self.session.root {
            self.effective_root = Some(effective.clone());
        }
        self.input_bytes += text.len();
        if self.input_bytes > MAX_OUTPUT {
            return Err(LIMIT.into());
        }
        if text
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
        {
            return Err(INVALID.into());
        }
        Ok((effective, text))
    }

    fn resolve(&self, base: &Url, reference: &str) -> Result<Url, String> {
        if self.deadline <= Instant::now() {
            return Err("video.network".into());
        }
        // The document was approved at load. Recheck grants when opening
        // each resource, without re-parsing the original URL per segment.
        let destinations = self
            .asset
            .extractor
            .as_ref()
            .map_or(&[][..], |service| service.reviewed_media_sites());
        scoped_reference(base, reference, destinations)
    }

    fn register(&mut self, url: Url, audio: bool, kind: Kind) -> Result<String, String> {
        if !(self.active)() {
            return Err(STALE.into());
        }
        let (tag, start, length, suffix) = match kind {
            Kind::Playlist(depth) if depth <= MAX_DEPTH => (depth, 0, 0, "m3u8"),
            Kind::Playlist(_) => return Err(LIMIT.into()),
            Kind::Identity => (MAX_DEPTH + 1, 0, 0, "bin"),
            Kind::Transport => (MAX_DEPTH + 2, 0, 0, "ts"),
            Kind::Fragment(window) => {
                let suffix = match super::extension(&url).as_str() {
                    "ts" => "ts",
                    "aac" => "aac",
                    "mp3" => "mp3",
                    _ => "m4s",
                };
                let (offset, len) = window.map_or((0, 0), |w| (w.offset, w.length));
                (0, offset, len, suffix)
            }
        };
        let binding = format!(
            "{}|{tag}|{audio}|{start}|{length}|{url}",
            self.session.ticket
        );
        let path = format!("/r/{}.{suffix}", sha256_hex(binding.as_bytes()));
        if !self.files.contains_key(&path) {
            self.bytes += url.as_str().len();
            if self.files.len() >= MAX_FILES || self.bytes > MAX_URL_BYTES {
                return Err(LIMIT.into());
            }
            self.files.insert(
                path.clone(),
                Resource {
                    url,
                    audio,
                    kind,
                    expires: None,
                },
            );
        }
        Ok(format!("{}{path}", self.session.ticket))
    }

    fn publish(self, live: bool) -> Result<(), String> {
        let now = Instant::now();
        let mut active = self.session.files.lock().map_err(|_| STALE)?;
        active.retain(|_, entry| entry.valid(now));
        let (mut count, mut bytes) = (self.files.len(), self.bytes);
        for (path, entry) in active.iter() {
            if !self.files.contains_key(path) {
                count += 1;
                bytes += entry.url.as_str().len();
            }
        }
        // A live provider may rotate signatures on every refresh. Keep the
        // new window and discard the oldest unreferenced live spans first.
        if live && (count > MAX_FILES || bytes > MAX_URL_BYTES) {
            let mut older: Vec<_> = active
                .iter()
                .filter_map(|(path, entry)| {
                    let expires = entry.expires?;
                    (!self.files.contains_key(path))
                        .then(|| (expires, path.clone(), entry.url.as_str().len()))
                })
                .collect();
            older.sort_unstable_by_key(|(expires, _, _)| *expires);
            let mut retired = 0;
            for (_, _, size) in &older {
                if count <= MAX_FILES && bytes <= MAX_URL_BYTES {
                    break;
                }
                count -= 1;
                bytes -= size;
                retired += 1;
            }
            if count > MAX_FILES || bytes > MAX_URL_BYTES {
                return Err(LIMIT.into());
            }
            for (_, path, _) in older.into_iter().take(retired) {
                active.remove(&path);
            }
        }
        if count > MAX_FILES || bytes > MAX_URL_BYTES {
            return Err(LIMIT.into());
        }
        for (path, mut resource) in self.files {
            if live {
                let seconds = match resource.kind {
                    Kind::Fragment(_) | Kind::Transport | Kind::Identity => 90,
                    Kind::Playlist(_) => 300,
                };
                resource.expires = Some(now + Duration::from_secs(seconds));
            }
            active.insert(path, resource);
        }
        if let Some(rows) = self.captions
            && let Ok(mut captions) = self.session.captions.lock()
        {
            *captions = rows;
        }
        Ok(())
    }
}

struct Output {
    data: Vec<u8>,
    mime: &'static str,
    live: bool,
}

#[derive(Default, Clone, Serialize)]
struct Info {
    language: Option<String>,
    width: Option<u32>,
    height: Option<u32>,
    bandwidth: Option<u32>,
    #[serde(skip)]
    codecs: String,
}

fn token(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 128
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}

#[derive(Serialize)]
struct Track {
    id: String,
    kind: &'static str,
    label: String,
    mime: String,
    init: String,
    timestamp_offset_ms: i64,
    #[serde(flatten)]
    info: Info,
    segments: Vec<Piece>,
}

impl Track {
    fn new(
        id: String,
        audio: bool,
        info: Info,
        init: String,
        segments: Vec<Piece>,
    ) -> Result<Self, String> {
        if info.language.as_deref().is_some_and(|s| !token(s))
            || !info.codecs.is_empty()
                && (info.codecs.len() > 128 || !info.codecs.split(',').all(|c| token(c.trim())))
            || segments.is_empty()
            || init.is_empty()
        {
            return Err(INVALID.into());
        }
        let kind = if audio { "audio" } else { "video" };
        let mut mime = format!("{kind}/mp4");
        if !info.codecs.is_empty() {
            mime.push_str(&format!("; codecs=\"{}\"", info.codecs));
        }
        let label = info
            .height
            .map(|n| format!("{n}p"))
            .or_else(|| info.language.clone())
            .or_else(|| info.bandwidth.map(|n| format!("{} kbps", n / 1000)))
            .unwrap_or_else(|| id.clone());
        Ok(Self {
            id,
            kind,
            label,
            mime,
            init,
            timestamp_offset_ms: 0,
            info,
            segments,
        })
    }
}

#[derive(Serialize)]
struct Piece {
    id: String,
    url: String,
    start_ms: u64,
    duration_ms: u64,
}

fn index(
    tracks: Vec<Track>,
    live: bool,
    refresh_ms: u32,
    selective_hls: bool,
    seekable: bool,
) -> Result<Output, String> {
    #[derive(Serialize)]
    struct Index {
        live: bool,
        refresh_ms: u32,
        selective_hls: bool,
        seekable: bool,
        tracks: Vec<Track>,
    }
    if tracks.is_empty() {
        return Err(UNSUPPORTED.into());
    }
    let refresh_ms = if live {
        refresh_ms.clamp(1_000, 30_000)
    } else {
        0
    };
    let data = serde_json::to_vec(&Index {
        live,
        refresh_ms,
        selective_hls,
        seekable,
        tracks,
    })
    .map_err(|_| INVALID)?;
    Ok(Output {
        data,
        mime: "application/json",
        live,
    })
}
