//! Cloudstream-style loadLinks through the public ABI 1 dispatcher.
//! Only synthetic descriptors are returned. The reader owns consent and playback.
use omnira_source_sdk::{
    ExtendedSource, Source,
    capabilities::{CONTENT, Capability, Failure, PLAYBACK_INDEX, PLAYBACK_LINKS, RESOLVE},
    content::{Page, Request, Track, Work},
    dispatch_extended,
    protocol::{
        BookDetails, BookItem, BookPage, ChapterPage, ChapterPageContent, FilterValue,
        SourceManifest,
    },
    templates::{
        media::{Edition, season, subtitle},
        playback::load_links,
    },
};
use serde_json::{Value, json};
use std::cell::RefCell;

const ROOT: &str = "https://media.example.test";
const WORK: &str = "series/7";
const TITLE: &str = "Harbor";
const AUDIO: &str = "ep42.studio.audio";

// Test observer only. Each dispatch creates a fresh guest.
thread_local! {
    static LOOKUPS: RefCell<Vec<&'static str>> = const { RefCell::new(Vec::new()) };
}

#[derive(Default)]
struct Fixture<const ONLINE_INDEX: bool>;

fn index(request: &Request) -> bool {
    request.work_key == WORK
        && request.part_key.is_none()
        && request.asset_key.is_none()
        && request.cursor.is_none()
}

// Stable provider keys survive renumbering. Audio has its own selectable
// descriptor because the reader matches renditions by the chosen media kind.
fn episode() -> Result<Page, Failure> {
    let edition = Edition::series();
    let group = season("arc-a", "Season 1", Some(1));
    let servers = vec![
        Track::playback_server("alternate", "video", "Alternate", "ep42.alternate")?,
        Track::playback_server("studio", "video", "Studio", "ep42.studio")?,
        Track::playback_server("sound", "audio", "Studio audio", AUDIO)?,
    ];
    let main = edition.segment("main", servers);
    let part = edition.part_in(&group, "ep42", "Crossing", Some("3"), vec![main]);
    let mut work = edition.work(WORK, TITLE, vec![part]);
    work.collections.push(group);
    Ok(work.into())
}

impl<const ONLINE_INDEX: bool> ExtendedSource for Fixture<ONLINE_INDEX> {
    fn capabilities(&self) -> Vec<Capability> {
        let mut features = vec![
            CONTENT.required(),
            RESOLVE.required(),
            PLAYBACK_LINKS.required(),
        ];
        if ONLINE_INDEX {
            features.push(PLAYBACK_INDEX.required());
        }
        features
    }

    fn content(&self, request: &Request) -> Result<Page, Failure> {
        if !index(request) {
            return Err(Failure::Unsupported);
        }
        if ONLINE_INDEX {
            Ok(Work::playback_catalog(WORK, "series", TITLE).into())
        } else {
            episode()
        }
    }

    fn resolve(&self, request: &Request) -> Result<Page, Failure> {
        if ONLINE_INDEX && index(request) {
            return episode();
        }
        // A separate approval selects one server. Bind its cursor to that handle.
        let mut edition = Edition::series();
        if request.playback_links()? == Some(AUDIO) {
            edition.primary = "audio";
        }
        load_links(request, edition, "Crossing", |server, cursor, links| {
            let (key, label, file, next) = match (server, cursor) {
                ("ep42.alternate", None) => ("alt", "720p", "alt.mp4", None),
                ("ep42.studio", None) => ("sd", "480p", "sd.mp4", Some("studio-hd")),
                ("ep42.studio", Some("studio-hd")) => ("hd", "1080p", "hd.mp4", None),
                (AUDIO, None) => ("en", "English", "en.mp3", None),
                _ => return Err(Failure::Removed),
            };
            LOOKUPS.with_borrow_mut(|seen| seen.push(file));
            let mut track = Track::file(key, edition.primary, label, format!("{ROOT}/42/{file}"));
            track.language = Some("en".into());
            links.add(track)?;
            if edition.primary == "video" {
                links.add(subtitle("cc-en", "en", "vtt", format!("{ROOT}/42/en.vtt")))?;
            }
            Ok(next.map(str::to_owned))
        })
    }
}

fn call<const ONLINE_INDEX: bool>(op: &str, key: &str, cursor: Option<&str>) -> Value {
    let command = json!({"op": op, "version": 1, "work_key": key, "cursor": cursor});
    let bytes = dispatch_extended::<Fixture<ONLINE_INDEX>>(command.to_string().as_bytes());
    let reply: Value = serde_json::from_slice(&bytes).expect("ABI reply");
    assert_eq!(reply["kind"], "content");
    assert_eq!(reply["work"]["key"], key);
    reply
}

fn tracks(page: &Value) -> &[Value] {
    page["work"]["parts"][0]["segments"][0]["tracks"]
        .as_array()
        .expect("tracks")
}

fn selected<'a>(page: &'a Value, id: &str) -> &'a str {
    let choice = tracks(page)
        .iter()
        .find(|s| s["key"] == id)
        .expect("choice");
    choice["deferred_key"].as_str().expect("opaque server key")
}

#[test]
fn approved_episode_resolves_only_selected_choices() {
    LOOKUPS.with_borrow_mut(Vec::clear);
    let listing = Fixture::<true>
        .get_book_list("popular", 1, &[])
        .expect("listing");
    let path = listing.books[0]
        .key
        .strip_prefix(ROOT)
        .expect("source origin");
    let key = path.strip_prefix('/').expect("relative work key");
    let offer = call::<true>("content", key, None);
    let marker = &offer["work"]["metadata"]["omnira.playback"];
    assert_eq!(marker["values"]["catalog"], "online");

    let approved = call::<true>("resolve", key, None);
    let work = &approved["work"];
    assert_eq!(work["collections"][0]["key"], "arc-a");
    assert_eq!(work["parts"][0]["collection_key"], "arc-a");
    assert_eq!(work["parts"][0]["key"], "ep42");
    assert_eq!(tracks(&approved).len(), 3);
    assert!(
        tracks(&approved)
            .iter()
            .all(|t| t["url"].is_null() && t["deferred_key"].is_string())
    );
    assert!(LOOKUPS.with_borrow(Vec::is_empty));

    let studio = selected(&approved, "studio");
    let first = call::<true>("resolve", studio, None);
    let more = first["next_cursor"].as_str().expect("next quality page");
    let last = call::<true>("resolve", studio, Some(more));
    assert!(last["next_cursor"].is_null());
    for (reply, label) in [(&first, "480p"), (&last, "1080p")] {
        let rows = tracks(reply);
        assert_eq!(rows[0]["kind"], "video");
        assert_eq!(rows[0]["label"], label);
        assert_eq!(rows[1]["kind"], "subtitle");
        assert_eq!(rows[1]["language"], "en");
        assert_eq!(rows[1]["url"], format!("{ROOT}/42/en.vtt"));
    }
    let audio = call::<true>("resolve", selected(&approved, "sound"), None);
    assert_eq!(tracks(&audio)[0]["kind"], "audio");
    LOOKUPS.with_borrow(|seen| assert_eq!(seen.as_slice(), ["sd.mp4", "hd.mp4", "en.mp3"]));
}

#[test]
fn offline_index_can_dispatch_links_without_playback_index() {
    LOOKUPS.with_borrow_mut(Vec::clear);
    let features = Fixture::<false>.capabilities();
    assert!(features.iter().any(|c| PLAYBACK_LINKS.matches(c)));
    assert!(!features.iter().any(|c| PLAYBACK_INDEX.matches(c)));
    let local = call::<false>("content", WORK, None);
    assert!(LOOKUPS.with_borrow(Vec::is_empty));
    // No part or asset key. The deferred server handle is the whole work key.
    let resolved = call::<false>("resolve", selected(&local, "alternate"), None);
    assert_eq!(tracks(&resolved)[0]["url"], format!("{ROOT}/42/alt.mp4"));
    LOOKUPS.with_borrow(|seen| assert_eq!(seen.as_slice(), ["alt.mp4"]));
}

// Minimal ABI 1 listing fixture. No exported module or real service.
impl<const ONLINE_INDEX: bool> Source for Fixture<ONLINE_INDEX> {
    fn manifest(&self) -> SourceManifest {
        SourceManifest {
            id: "test.fixture.playback".into(),
            name: "Fixture".into(),
            lang: "en".into(),
            version: 1,
            base_urls: vec![ROOT.into()],
            nsfw: false,
            supports_latest: false,
            description: String::new(),
        }
    }

    fn get_book_list(
        &self,
        listing: &str,
        page: u32,
        _: &[FilterValue],
    ) -> Result<BookPage, String> {
        let mut books = Vec::new();
        if listing == "popular" && page == 1 {
            books.push(BookItem {
                key: format!("{ROOT}/{WORK}"),
                title: TITLE.into(),
                author: None,
                cover_url: None,
            });
        }
        Ok(BookPage {
            books,
            has_next_page: false,
        })
    }

    fn search(&self, _: &str, _: u32, _: &[FilterValue]) -> Result<BookPage, String> {
        Err(Failure::Unsupported.into())
    }

    fn get_book_details(&self, _: &str) -> Result<BookDetails, String> {
        Err(Failure::Unsupported.into())
    }

    fn get_chapters(&self, _: &str, _: Option<u32>) -> Result<ChapterPage, String> {
        Err(Failure::Unsupported.into())
    }

    fn get_chapter_content(&self, _: &str) -> Result<Vec<ChapterPageContent>, String> {
        Err(Failure::Unsupported.into())
    }
}
