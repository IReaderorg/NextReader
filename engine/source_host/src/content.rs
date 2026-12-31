//! Content v1 describes one bounded page of a work. Keep signed URLs and
//! untrusted content out of Debug output and out of durable identity fields.
mod validation;
mod wire;
pub use validation::image_origin_for_review;
pub(crate) use validation::share_path;
pub(crate) use wire::{rows, strings};

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const ID: &str = "source.content";
pub const RESOLVE_ID: &str = "source.resolve";
pub const ILLUSTRATED_ID: &str = "source.illustrated";
pub const PLAYBACK_INDEX_ID: &str = "source.playback_index";
pub const PLAYBACK_LINKS_ID: &str = "source.playback_links";
pub const EXTRACTOR_ONLY_ID: &str = "source.extractor_only";
pub const VERSION: u32 = 1;
pub(crate) const MAX_REPLY_BYTES: usize = 64 * 1024 * 1024;
pub(crate) const LIMIT: &str = "source.limit";
const INVALID: &str = "source.invalid_response";
const EXPIRED: &str = "source.expired";
const PERMISSION: &str = "source.permission";

pub type Metadata = BTreeMap<String, MetadataValue>;

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Request {
    pub work_key: String,
    pub cursor: Option<String>,
    pub part_key: Option<String>,
    pub asset_key: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct Command<'a> {
    op: &'static str,
    version: u32,
    #[serde(flatten)]
    request: &'a Request,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Response {
    pub kind: String,
    pub version: u32,
    #[serde(deserialize_with = "crate::media::object")]
    pub work: Work,
    pub next_cursor: Option<String>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Work {
    pub key: String,
    pub kind: String,
    pub title: String,
    pub share_url: Option<String>,
    pub language: Option<String>,
    #[serde(default, deserialize_with = "wire::strings")]
    pub aliases: Vec<String>,
    #[serde(default, deserialize_with = "wire::strings")]
    pub titles: Vec<String>,
    #[serde(default, deserialize_with = "wire::entries")]
    pub external_ids: BTreeMap<String, String>,
    #[serde(default, deserialize_with = "wire::metadata")]
    pub metadata: Metadata,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 128>")]
    pub collections: Vec<Collection>,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 256>")]
    pub parts: Vec<Part>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Collection {
    pub key: String,
    pub kind: String,
    pub title: String,
    pub number: Option<u32>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Part {
    pub key: String,
    pub kind: String,
    pub title: String,
    pub collection_key: Option<String>,
    pub number: Option<String>,
    pub language: Option<String>,
    pub scanlator: Option<String>,
    pub publisher: Option<String>,
    pub uploader: Option<String>,
    pub direction: Option<String>,
    #[serde(default, deserialize_with = "wire::metadata")]
    pub metadata: Metadata,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 2048>")]
    pub segments: Vec<Segment>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Segment {
    pub key: String,
    pub kind: String,
    pub text: Option<String>,
    pub format: Option<String>,
    pub alt: Option<String>,
    pub narrator: Option<String>,
    pub start_ms: Option<u64>,
    pub end_ms: Option<u64>,
    #[serde(default, deserialize_with = "wire::metadata")]
    pub metadata: Metadata,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 64>")]
    pub tracks: Vec<Track>,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 6000>")]
    pub transcript: Vec<Cue>,
    #[serde(default, deserialize_with = "wire::rows::<_, _, 256>")]
    pub markers: Vec<Marker>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Track {
    pub key: String,
    pub kind: String,
    pub label: String,
    pub url: Option<String>,
    pub deferred_key: Option<String>,
    pub language: Option<String>,
    pub edition: Option<String>,
    pub server: Option<String>,
    pub format: Option<String>,
    pub codec: Option<String>,
    pub dynamic_range: Option<String>,
    pub region: Option<String>,
    pub bitrate: Option<u32>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub frame_rate_milli: Option<u32>,
    pub channels: Option<u32>,
    pub size: Option<u64>,
    pub duration_ms: Option<u64>,
    /// Unix time in seconds.
    pub expires_at: Option<u64>,
    #[serde(default)]
    pub seekable: bool,
    #[serde(default)]
    pub adaptive: bool,
    #[serde(default)]
    pub cast: bool,
    #[serde(default)]
    pub download: bool,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Cue {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Marker {
    pub kind: String,
    pub start_ms: u64,
    pub end_ms: u64,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct MetadataValue {
    pub version: u32,
    #[serde(default, deserialize_with = "wire::entries")]
    pub values: BTreeMap<String, String>,
}

fn illustrated_kind(work: &Work) -> bool {
    matches!(
        work.kind.as_str(),
        "manga" | "manhwa" | "manhua" | "comic" | "mixed" | "cbz"
    )
}

fn playback_kind(work: &Work) -> bool {
    matches!(
        work.kind.as_str(),
        "movie" | "series" | "anime" | "serial" | "audiobook" | "podcast" | "mixed"
    )
}

const ILLUSTRATED: &str = "omnira.illustrated";
const PLAYBACK: &str = "omnira.playback";

fn online(metadata: &Metadata, name: &str) -> bool {
    metadata.get(name).is_some_and(|entry| {
        entry.version == VERSION
            && entry
                .values
                .get("catalog")
                .is_some_and(|value| value == "online")
    })
}

/// An offline advertisement only. The caller still needs a reviewed
/// installation and explicit permission before resolving the catalog.
pub fn illustrated_index(work: &Work) -> bool {
    work.parts.is_empty()
        && illustrated_kind(work)
        && online(&work.metadata, ILLUSTRATED)
        && !online(&work.metadata, PLAYBACK)
}

/// A reviewed continuation can exhaust the catalog on a window containing
/// only restricted releases. It cannot stand in for a first page or a chapter.
pub fn illustrated_index_end(request: &Request, response: &Response) -> bool {
    let work = &response.work;
    request.cursor.is_some()
        && request.part_key.is_none()
        && request.asset_key.is_none()
        && response.next_cursor.is_none()
        && work.key == request.work_key
        && illustrated_kind(work)
        && work.parts.is_empty()
        && work.collections.is_empty()
        && work.aliases.is_empty()
        && work.titles.is_empty()
        && work.external_ids.is_empty()
        && work.share_url.is_none()
        && work.metadata.len() == 1
        && work.metadata.get(ILLUSTRATED).is_some_and(|entry| {
            entry.version == VERSION
                && entry.values.len() == 1
                && entry.values.get("catalog").is_some_and(|v| v == "end")
        })
}

/// A work may request one catalog review. Its marker never approves a stream.
pub fn playback_index(work: &Work) -> bool {
    work.parts.is_empty()
        && playback_kind(work)
        && online(&work.metadata, PLAYBACK)
        && !online(&work.metadata, ILLUSTRATED)
}

/// Chosen by the host after negotiation. Never accept a lookup mode from a
/// guest response or let an online operation return an offline stub.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Lookup {
    Standard,
    Extractor,
    // Selected explicitly by the runtime after reviewing the provider scope.
    // A handle alone cannot change the authority of an ordinary extractor.
    Provider,
    // Selected, negotiated multi-step provider. No extra network privileges.
    Editions,
    ExtractorChoices,
    // A dedicated, anonymous online resolver may return public stream
    // destinations. Its HTTP broker still has only the installed origins.
    OnlineExtractor { choices: bool },
    ProviderChoices { editions: bool },
    Offline { illustrated: bool, playback: bool },
    ResolveIllustrated,
    ResolvePlayback,
    // Opt-in episode listings can include real titles without a player.
    // These parts have no tracks, destinations or playback rights.
    ResolvePlaybackServices,
    // A service approved only to find captions for the selected episode.
    SubtitleProvider,
}

/// Private references are opaque identifiers, never URLs, paths or credentials.
pub fn valid_extractor_key(key: &str) -> bool {
    !matches!(key, "" | "." | "..")
        && key.len() <= 246
        && key
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
}

/// The namespace is reserved only for sources negotiating playback links v1.
/// A server handle never carries the URL, request headers or another source.
pub fn playback_handle(key: &str) -> bool {
    valid_extractor_key(key)
        && key
            .strip_prefix("links.v1.")
            .is_some_and(valid_extractor_key)
}

/// Identify the selected built-in resolver without granting network access.
pub fn playback_provider_key(handle: &str) -> Option<&str> {
    let (key, opaque) = handle.strip_prefix("links.v1.builtin.")?.split_once('.')?;
    (playback_handle(handle)
        && (1..=32).contains(&key.len())
        && key
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'-' | b'_'))
        && valid_extractor_key(opaque))
    .then_some(key)
}

impl Lookup {
    pub(crate) fn provider(self) -> bool {
        matches!(
            self,
            Self::Provider | Self::Editions | Self::ProviderChoices { .. }
        )
    }

    pub(crate) fn selected_extractor(self) -> bool {
        matches!(
            self,
            Self::Extractor | Self::ExtractorChoices | Self::OnlineExtractor { .. }
        )
    }

    pub(crate) fn with_choices(self, negotiated: bool) -> Self {
        match self {
            Self::Extractor if negotiated => Self::ExtractorChoices,
            Self::Provider | Self::Editions if negotiated => Self::ProviderChoices {
                editions: self == Self::Editions,
            },
            _ => self,
        }
    }

    pub(crate) fn extractor(request: &Request) -> Result<Self, String> {
        if request.part_key.is_some()
            || request.asset_key.is_some()
            || !valid_extractor_key(&request.work_key)
        {
            return Err(PERMISSION.into());
        }
        Ok(Self::Extractor)
    }
}

pub(crate) fn command(request: &Request) -> Result<Command<'_>, String> {
    validation::request(request)?;
    Ok(Command {
        op: "content",
        version: VERSION,
        request,
    })
}

pub(crate) fn resolve_command(request: &Request) -> Result<Command<'_>, String> {
    validation::request(request)?;
    Ok(Command {
        op: "resolve",
        version: VERSION,
        request,
    })
}

pub(crate) fn checked_response(
    bytes: &[u8],
    request: &Request,
    policy: &crate::policy::NetworkPolicy,
    lookup: Lookup,
) -> Result<Response, String> {
    if bytes.len() > MAX_REPLY_BYTES {
        return Err(LIMIT.into());
    }
    let mut response = wire::decode(bytes)?;
    validation::response(&mut response, request, policy, lookup)?;
    Ok(response)
}

#[cfg(test)]
#[test]
fn provider_handles_have_a_bounded_key_and_a_separate_opaque_selection() {
    let parse = playback_provider_key;
    assert_eq!(parse("links.v1.builtin.a-b_2.s1.e2"), Some("a-b_2"));
    for handle in [
        "links.v1.a-b_2.s1",
        "links.v1.builtin..s1",
        "links.v1.builtin.UPPER.s1",
        "links.v1.builtin.a.",
        "links.v1.builtin.a...",
        "links.v1.builtin.a.https://other.test",
        "links.v1.builtin.012345678901234567890123456789012.s1",
    ] {
        assert_eq!(parse(handle), None);
    }
}

#[cfg(test)]
#[test]
fn independent_subtitles_must_be_terminal_and_stay_on_reviewed_origins() {
    use serde_json::{Value, json};

    let req = Request {
        work_key: "links.v1.svc.1.subtitles.movie.tt123".into(),
        ..Request::default()
    };
    let policy = crate::policy::NetworkPolicy::strict(vec!["https://service.test".into()]);
    let page = json!({
        "kind":"content", "version":VERSION,
        "work":{"key":req.work_key, "kind":"movie", "title":"Subtitles", "parts":[
            {"key":"subtitles", "kind":"movie", "title":"Subtitles", "segments":[
                {"key":"subtitles", "kind":"subtitle", "tracks":[
                    {"key":"en", "kind":"subtitle", "label":"English", "language":"en",
                     "url":"https://service.test/en.vtt"}
                ]}
            ]}
        ]}
    });
    let allowed = |page: &Value| {
        checked_response(
            page.to_string().as_bytes(),
            &req,
            &policy,
            Lookup::SubtitleProvider,
        )
        .is_ok()
    };
    assert!(allowed(&page));
    let mut changed = page.clone();
    changed["next_cursor"] = json!("next");
    assert!(!allowed(&changed));
    for (field, value) in [
        ("kind", json!("video")),
        ("url", json!("https://other.test/en.vtt")),
        ("download", json!(true)),
        ("cast", json!(true)),
        ("expires_at", json!(1)),
        ("deferred_key", json!("extract/another/track")),
    ] {
        let mut changed = page.clone();
        changed["work"]["parts"][0]["segments"][0]["tracks"][0][field] = value;
        assert!(!allowed(&changed), "{field}");
    }
}

#[cfg(test)]
#[test]
fn grouped_renditions_require_negotiation_and_keep_the_original_track_budget() {
    use serde_json::{Value, json};

    let req = Request {
        work_key: "links.v1.builtin.example.steps.anime.many.kitsu.42.2".into(),
        ..Request::default()
    };
    let policy = crate::policy::NetworkPolicy::strict(Vec::new());
    let check = |segments: Vec<Value>, lookup| {
        let page = json!({
            "kind":"content", "version":VERSION,
            "work":{"key":req.work_key,"kind":"anime","title":"Title","parts":[{
                "key":"selection","kind":"episode","title":"Episode","segments":segments
            }]}
        });
        checked_response(page.to_string().as_bytes(), &req, &policy, lookup)
    };
    let named = |prefix: &str| {
        json!({
            "key":prefix, "kind":"video","tracks":[
                {"key":format!("{prefix}.video"),"kind":"video","label":"HD","url":"https://cdn.test/v.m3u8"},
                {"key":format!("{prefix}.caption"),"kind":"subtitle","label":"EN","url":"https://cc.test/v.vtt"}
            ]
        })
    };
    let groups = || vec![named("sub"), named("dub")];
    assert!(check(groups(), Lookup::Provider).is_err());
    assert!(check(groups(), Lookup::Editions).is_ok());
    let mut four = groups();
    four.extend([named("east"), named("west")]);
    assert!(check(four, Lookup::Editions).is_err());
    let mut too_many = groups();
    let tracks = too_many[1]["tracks"].as_array_mut().expect("track array");
    for n in 0..61 {
        tracks.push(json!({"key":format!("m{n}"),"kind":"video","label":"HD","url":"https://cdn.test/v.mp4"}));
    }
    assert!(check(too_many, Lookup::Editions).is_err());
    for (field, value) in [
        ("url", json!("https://127.0.0.1/hidden.mp4")),
        ("key", json!("sub.video")),
        ("download", json!(true)),
        ("cast", json!(true)),
    ] {
        let mut wrong = groups();
        wrong[1]["tracks"][0][field] = value;
        assert!(check(wrong, Lookup::Editions).is_err());
    }
    let mut expired = groups();
    expired[0]["tracks"][0]["expires_at"] = json!(1);
    let result = check(expired, Lookup::Editions).expect("unexpired dub");
    assert_eq!(result.work.parts[0].segments.len(), 1);
    assert_eq!(result.work.parts[0].segments[0].key, "dub");
}

#[cfg(test)]
#[test]
fn online_movie_extractor_keeps_public_streams_out_of_its_http_grants() {
    use serde_json::json;
    let req = Request {
        work_key: "film-1".into(),
        ..Default::default()
    };
    let policy = crate::policy::NetworkPolicy::strict(vec!["https://file.example.test".into()]);
    let movie = json!({"kind":"content","version":1,"work":{"key":"film-1","kind":"movie","title":"Film",
    "parts":[{"key":"p","kind":"movie","title":"Film","segments":[{"key":"s","kind":"video","tracks":[
        {"key":"a","kind":"video","label":"720p","url":"https://cdn.example.test/movie.mp4"},
        {"key":"b","kind":"subtitle","label":"English","url":"https://cc.example.test/caption.vtt"}
    ]}]}]}});
    let check = |v: &serde_json::Value, scope| {
        checked_response(v.to_string().as_bytes(), &req, &policy, scope)
    };
    let scope = Lookup::OnlineExtractor { choices: true };
    assert!(check(&movie, scope).is_ok());
    assert!(
        policy
            .validate_cached_response("https://cdn.example.test/movie.mp4", "")
            .is_err()
    );
    for other in [
        Lookup::Standard,
        Lookup::Extractor,
        Lookup::ExtractorChoices,
    ] {
        assert!(check(&movie, other).is_err());
    }
    for (field, value) in [
        ("download", json!(true)),
        ("cast", json!(true)),
        ("url", json!("http://cdn.example.test/movie.mp4")),
        ("url", json!("https://127.0.0.1/movie.mp4")),
        ("url", json!("https://user@cdn.example.test/movie.mp4")),
        ("url", json!("https://cdn.example.test:8000/movie.mp4")),
    ] {
        let mut bad = movie.clone();
        bad["work"]["parts"][0]["segments"][0]["tracks"][0][field] = value;
        assert!(check(&bad, scope).is_err());
    }
}

#[cfg(test)]
#[test]
fn only_a_scoped_provider_can_nominate_ungranted_video_and_caption_hosts() {
    use serde_json::{Value, json};

    let req = Request {
        work_key: "links.v1.builtin.sample.s1.e2".into(),
        ..Request::default()
    };
    let policy = crate::policy::NetworkPolicy::strict(Vec::new());
    let check =
        |page: &Value, lookup| checked_response(page.to_string().as_bytes(), &req, &policy, lookup);
    let video = json!({"key":"v","kind":"video","label":"HD","url":"https://cdn.test/v.m3u8"});
    let caption = json!({"key":"c","kind":"subtitle","label":"EN","url":"https://cc.test/v.vtt"});
    let page = json!({
        "kind":"content", "version":VERSION,
        "work":{"key":req.work_key,"kind":"series","title":"Title","parts":[{
            "key":"selection","kind":"episode","title":"Episode","segments":[{
                "key":"renditions","kind":"video","tracks":[video,caption]
            }]
        }]}
    });
    assert!(check(&page, Lookup::Provider).is_ok());
    assert!(check(&page, Lookup::Extractor).is_err());
    assert!(check(&page, Lookup::Standard).is_err());
    let reject = |pointer: &str, value| {
        let mut bad = page.clone();
        *bad.pointer_mut(pointer).expect("existing test field") = value;
        assert!(check(&bad, Lookup::Provider).is_err());
    };
    for url in [
        "http://cdn.test/v",
        "https://name@cdn.test/v",
        "https://cdn.test:443/v",
        "https://cdn.test:8443/v",
        "https://127.0.0.1/v",
        "https://cdn.local/v",
        "https://cdn.test/v%0A",
    ] {
        reject("/work/parts/0/segments/0/tracks/0/url", json!(url));
    }
    let tracks = "/work/parts/0/segments/0/tracks";
    reject(tracks, json!([caption]));
    // Validate every URL and key, but one expired mirror or caption must
    // not invalidate a sibling. Never return a stale URL to the caller.
    let mut mixed = page.clone();
    let mut old = video.clone();
    old["key"] = json!("old");
    old["expires_at"] = json!(1);
    let mut old_cc = caption.clone();
    old_cc["expires_at"] = json!(1);
    *mixed.pointer_mut(tracks).expect("tracks") = json!([old, video, old_cc]);
    let live = check(&mixed, Lookup::Provider).expect("one fresh rendition");
    let kept = &live.work.parts[0].segments[0].tracks;
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].key, "v");
    reject(tracks, json!([old, caption]));
    old["url"] = json!("https://localhost/expired");
    reject(tracks, json!([old, video]));
    for (field, value) in [
        ("cast", json!(true)),
        ("download", json!(true)),
        ("deferred_key", json!("second")),
        ("kind", json!("audio")),
    ] {
        let mut other = caption.clone();
        other[field] = value;
        reject(tracks, json!([video, other]));
    }
    let mut extra = page.clone();
    extra["work"]["aliases"] = json!(["other"]);
    assert!(check(&extra, Lookup::Provider).is_err());
    let mut extra = page.clone();
    extra["next_cursor"] = json!("next");
    assert!(check(&extra, Lookup::Provider).is_err());
    let mut extra = page;
    extra["work"]["metadata"] = json!({"a.b":{"version":1,"values":{"thumbnail":"other"}}});
    assert!(check(&extra, Lookup::Provider).is_err());
}

#[cfg(test)]
#[test]
fn only_negotiated_service_catalogs_can_list_films_and_episodes_without_a_stream() {
    let request = Request {
        work_key: "work".into(),
        ..Request::default()
    };
    let policy = crate::policy::NetworkPolicy::strict(Vec::new());
    let check = |part: &str, segments: serde_json::Value, lookup| {
        let data = serde_json::json!({
            "kind": "content",
            "version": VERSION,
            "work": {
                "key": "work", "kind": "series", "title": "Show",
                "parts": [{"key":"s1-e1","kind":part,"title":"First","segments":segments}]
            }
        });
        checked_response(data.to_string().as_bytes(), &request, &policy, lookup)
    };
    for kind in ["movie", "episode"] {
        assert!(check(kind, serde_json::json!([]), Lookup::ResolvePlaybackServices).is_ok());
        assert!(check(kind, serde_json::json!([]), Lookup::ResolvePlayback).is_err());
    }
    assert!(
        check(
            "track",
            serde_json::json!([]),
            Lookup::ResolvePlaybackServices
        )
        .is_err()
    );
    let invalid = serde_json::json!([{"key":"v", "kind":"video","tracks":[]}]);
    assert!(check("episode", invalid, Lookup::ResolvePlaybackServices).is_err());
}
