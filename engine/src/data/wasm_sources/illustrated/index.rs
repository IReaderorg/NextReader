//! A reviewed catalog stores chapter headers only. A single chapter's page
//! descriptors live in the regular reader session, with separate image grants.
use super::super::{
    attachments::public_label,
    jobs::{self, Job},
};
use super::{
    DENIED, EXPIRED, INVALID, IllustratedPlan, LIMIT, MAX_CHAPTERS, MAX_ORIGINS, Part, Request,
    STALE, Source, UNSUPPORTED, WasmSourceSelection, binding, cache, check_selection, content,
    describe, id,
};
use crate::domain::illustrated::IllustratedIndex;
use std::{
    cell::Cell,
    collections::{HashSet, VecDeque},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const IDLE: Duration = Duration::from_secs(30 * 60);
const TIMEOUT: &str = "source.timeout";
const MAX_REFERENCES: usize = 128 * 1024 * 1024;

/// This is the page on which the approved index actually returned this
/// chapter. The source must still find it in the current public listing.
struct ChapterRef {
    key: String,
    part: Part,
    page: Option<Arc<str>>,
}

struct Catalog {
    token: String,
    owner: String,
    profile: String,
    source_id: String,
    revision: String,
    kind: String,
    title: String,
    parts: Vec<ChapterRef>,
    last_used: Instant,
    pending: Vec<Weak<AtomicBool>>,
}

impl Drop for Catalog {
    fn drop(&mut self) {
        for flag in self.pending.iter().filter_map(Weak::upgrade) {
            flag.store(true, Ordering::Release);
        }
    }
}

static OPEN: Mutex<VecDeque<Catalog>> = Mutex::new(VecDeque::new());

pub(super) fn revoke(dir: &str, id: Option<&str>) {
    let mut open = OPEN.lock().unwrap_or_else(|e| e.into_inner());
    open.retain(|catalog| catalog.profile != dir || id.is_some_and(|id| catalog.source_id != id));
}

fn owner(dir: &str, selection: &WasmSourceSelection, book: &str) -> Result<String, String> {
    check_selection(selection, book)?;
    id(&("illustrated-index/v1", dir, selection, book))
}

pub(super) fn allowed(source: &Source) -> Result<Vec<String>, String> {
    let origins = &source.grant.policy.approved_origins;
    if origins.is_empty() || origins.len() > MAX_ORIGINS {
        return Err(DENIED.into());
    }
    let mut list = origins.clone();
    list.sort_unstable();
    list.dedup();
    Ok(list)
}

fn fingerprint(owner: &str, source: &Source, kind: &str) -> Result<String, String> {
    id(&(
        "illustrated-review/v1",
        owner,
        &source.grant.revision,
        &source.work,
        kind,
    ))
}

pub fn review(
    dir: &str,
    selection: &WasmSourceSelection,
    book: &str,
) -> Result<IllustratedIndex, String> {
    let owner = owner(dir, selection, book)?;
    let mut result = IllustratedIndex {
        chapters: Vec::new(),
        origins: Vec::new(),
        token: None,
    };
    let request = cache::Metadata::start(dir, &selection.source_id, Arc::default())?;
    let Some(source) = Source::open(dir, selection, book)? else {
        return Ok(result);
    };
    let online = source.chapters(&request, |_, chapter, _, _| {
        result.chapters.push(chapter);
        Ok(false)
    })?;
    if let Some(kind) = online {
        result.origins = allowed(&source)?;
        result.token = Some(fingerprint(&owner, &source, &kind)?);
    }
    source.grant.current()?;
    request.current()?;
    Ok(result)
}

pub(super) struct Lookup<'a> {
    job: &'a Job,
    kind: &'a str,
    started: Instant,
    count: Cell<u32>,
    pub(super) index_hint: Option<Arc<str>>,
}

impl<'a> Lookup<'a> {
    pub(super) fn new(job: &'a Job, kind: &'a str) -> Self {
        Self {
            job,
            kind,
            started: Instant::now(),
            count: Cell::new(0),
            index_hint: None,
        }
    }

    pub(super) fn current(&self) -> Result<(), String> {
        self.job.current()?;
        if self.started.elapsed() > Duration::from_secs(600) {
            return Err(TIMEOUT.into());
        }
        Ok(())
    }

    pub(super) fn page(
        &self,
        source: &Source,
        request: &Request,
    ) -> Result<content::Response, String> {
        self.current()?;
        if self.count.get() >= 10_000 {
            return Err(LIMIT.into());
        }
        // Keep enough of the operation budget for one bounded host invocation.
        if self.started.elapsed() > Duration::from_secs(600) {
            return Err(TIMEOUT.into());
        }
        self.count.set(self.count.get() + 1);
        let response = source.grant.selected_illustrated_page(
            &source.wasm,
            request,
            Arc::clone(&self.job.0),
            self.index_hint.as_deref(),
        )?;
        self.current()?;
        if response.work.kind != self.kind || response.work.key != source.work {
            return Err(STALE.into());
        }
        Ok(response)
    }
}

pub struct Approval<'a> {
    pub dir: &'a str,
    pub selection: &'a WasmSourceSelection,
    pub book: &'a str,
    pub token: &'a str,
    pub origins: &'a [String],
    pub operation: &'a str,
    pub consent: bool,
}

impl Approval<'_> {
    fn begin(&self) -> Result<(Job, Source, String, cache::Metadata), String> {
        if !self.consent
            || self.token.len() != 64
            || self.origins.is_empty()
            || self.origins.len() > MAX_ORIGINS
            || self.origins.iter().any(|o| o.len() > 4096)
        {
            return Err(DENIED.into());
        }
        let owner = owner(self.dir, self.selection, self.book)?;
        let job = Job::start(self.dir, self.selection, self.operation)?;
        let slot = cache::Metadata::start(self.dir, &self.selection.source_id, Arc::clone(&job.0))?;
        let source = Source::open(self.dir, self.selection, self.book)?.ok_or(UNSUPPORTED)?;
        if allowed(&source)?.as_slice() != self.origins {
            return Err(DENIED.into());
        }
        job.current()?;
        Ok((job, source, owner, slot))
    }

    pub fn chapters(&self) -> Result<IllustratedIndex, String> {
        let (job, source, owner, request) = self.begin()?;
        let kind = source
            .chapters(&request, |_, _, _, _| Ok(true))?
            .ok_or(STALE)?;
        if fingerprint(&owner, &source, &kind)? != self.token {
            return Err(STALE.into());
        }
        let lookup = Lookup::new(&job, &kind);
        let mut query = Request {
            work_key: source.work.clone(),
            ..Default::default()
        };
        let mut seen = HashSet::new();
        let mut chapters = Vec::new();
        let mut parts = Vec::new();
        let mut keys = HashSet::new();
        let mut budget = MAX_REFERENCES;
        let mut title = None;
        let mut language = None;
        loop {
            let response = lookup.page(&source, &query)?;
            if !parts.is_empty() && content::illustrated_index_end(&query, &response) {
                if title.as_ref() != Some(&response.work.title)
                    || language != response.work.language
                {
                    return Err(STALE.into());
                }
                break;
            }
            let work = response.work;
            if !public_label(&work.title) || work.parts.is_empty() {
                return Err(INVALID.into());
            }
            if title
                .as_ref()
                .is_some_and(|previous| previous != &work.title)
            {
                return Err(STALE.into());
            }
            title = Some(work.title);
            language = work.language;
            let page = query
                .cursor
                .as_deref()
                .filter(|v| omnira_source_host::capabilities::illustrated_index_hint(v))
                .map(Arc::<str>::from);
            for mut part in work.parts {
                if !matches!(
                    part.kind.as_str(),
                    "chapter" | "special" | "episode" | "volume"
                ) || !part.segments.is_empty()
                    || !public_label(&part.title)
                {
                    return Err(INVALID.into());
                }
                if parts.len() >= MAX_CHAPTERS {
                    return Err(LIMIT.into());
                }
                // Omit all metadata and grouping labels from the session.
                part.metadata = Default::default();
                part.collection_key = None;
                part.number = None;
                part.scanlator = None;
                part.publisher = None;
                part.uploader = None;
                let chapter = source.chapter(&part)?;
                budget = budget
                    .checked_sub(serde_json::to_vec(&part).map_err(|_| INVALID)?.len())
                    .ok_or(LIMIT)?;
                if !keys.insert(chapter.key.clone()) {
                    return Err(INVALID.into());
                }
                parts.push(ChapterRef {
                    key: chapter.key.clone(),
                    part,
                    page: page.clone(),
                });
                chapters.push(chapter);
            }
            let Some(cursor) = response.next_cursor else {
                break;
            };
            if !seen.insert(cursor.clone()) {
                return Err(INVALID.into());
            }
            query.cursor = Some(cursor);
        }
        source.grant.current()?;
        let mut nonce = [0u8; 32];
        getrandom::fill(&mut nonce).map_err(|_| STALE)?;
        let token = id(&("illustrated-session/v1", &owner, nonce))?;
        let mut open = OPEN.lock().map_err(|_| STALE)?;
        lookup.current()?;
        open.retain(|c| c.last_used.elapsed() < IDLE);
        if open.len() >= 3 {
            open.pop_front();
        }
        open.push_back(Catalog {
            profile: self.dir.to_owned(),
            source_id: self.selection.source_id.clone(),
            token: token.clone(),
            owner,
            revision: source.grant.revision,
            kind,
            title: title.ok_or(INVALID)?,
            parts,
            last_used: Instant::now(),
            pending: Vec::new(),
        });
        Ok(IllustratedIndex {
            chapters,
            origins: self.origins.to_vec(),
            token: Some(token),
        })
    }

    pub fn plan(&self, chapter: &str) -> Result<IllustratedPlan, String> {
        let binding = binding(self.dir, self.selection, self.book, chapter)?;
        let (job, source, owner, request) = self.begin()?;
        let (kind, title, part, next, page) = {
            let mut open = OPEN.lock().map_err(|_| STALE)?;
            open.retain(|c| c.last_used.elapsed() < IDLE);
            let session = open
                .iter_mut()
                .find(|c| c.token == self.token && c.owner == owner)
                .ok_or(EXPIRED)?;
            if session.revision != source.grant.revision {
                return Err(STALE.into());
            }
            let index = session
                .parts
                .iter()
                .position(|item| item.key == chapter)
                .ok_or(STALE)?;
            let part = session.parts[index].part.clone();
            let page = session.parts[index].page.clone();
            let next = session
                .parts
                .get(index + 1)
                .map(|item| item.part.title.clone());
            session.pending.retain(|weak| weak.strong_count() > 0);
            session.pending.push(Arc::downgrade(&job.0));
            session.last_used = Instant::now();
            (
                session.kind.clone(),
                session.title.clone(),
                part,
                next,
                page,
            )
        };
        let selected = (title, source.chapter(&part)?, part, next);
        let mut lookup = Lookup::new(&job, &kind);
        lookup.index_hint = page;
        let plan = describe(
            self.dir,
            self.book,
            binding.clone(),
            source,
            selected,
            &request,
            Some(&lookup),
        )?;
        if let Err(error) = lookup.current() {
            if let Some(first) = plan.pages.first() {
                let _ = cache::close(&binding, &first.id);
            }
            return Err(error);
        }
        Ok(plan)
    }
}

pub fn close(
    dir: &str,
    selection: &WasmSourceSelection,
    book: &str,
    token: &str,
) -> Result<(), String> {
    let owner = owner(dir, selection, book)?;
    if token.len() != 64 {
        return Err(INVALID.into());
    }
    OPEN.lock()
        .map_err(|_| STALE)?
        .retain(|c| c.last_used.elapsed() < IDLE && !(c.token == token && c.owner == owner));
    Ok(())
}

pub fn cancel(dir: &str, selection: &WasmSourceSelection, operation: &str) -> Result<(), String> {
    jobs::cancel(dir, selection, operation)
}

#[test]
fn reviewed_page_rechecks_consent_and_installed_grant_on_cached_reads() {
    use super::{Grant, image, revoke};
    use crate::data::wasm_sources::install_from_bytes;
    use omnira_source_host::repository::SourceInstaller;

    const SITE: &str = "https://fixture.example.test";
    const BOOK: &str = "https://fixture.example.test/title/1";
    const CDN: &str = "https://pages.example.test";

    let root = tempfile::tempdir().expect("private profile");
    let sources = root.path().join("wasm_sources");
    let dir = sources.to_str().expect("path");
    let module = std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
    ))
    .expect("compiled fixture");
    let installed = install_from_bytes(dir, &module, vec![SITE.into()], vec![]).expect("install");
    let selection = WasmSourceSelection::from(&installed);

    // Use the fixture for its real grant. Supply the already resolved chapter
    // at the plan boundary so neither guest resolution nor HTTP is needed.
    let source = Source {
        grant: Grant::authority(dir, &selection).expect("grant"),
        wasm: module,
        work: "title/1".into(),
        metadata_only: false,
    };
    let part = Part {
        key: "chapter/1".into(),
        kind: "chapter".into(),
        title: "Chapter 1".into(),
        segments: vec![content::Segment {
            key: "page/1".into(),
            kind: "image".into(),
            metadata: content::Metadata::from([(
                "omnira.illustrated".into(),
                content::MetadataValue {
                    version: 1,
                    values: [("origin".into(), "review".into())].into(),
                },
            )]),
            tracks: vec![content::Track {
                key: "image/1".into(),
                kind: "image".into(),
                label: "Page 1".into(),
                url: Some(format!("{CDN}/page.png")),
                ..Default::default()
            }],
            ..Default::default()
        }],
        ..Default::default()
    };
    let chapter = source.chapter(&part).expect("chapter");
    let key = binding(dir, &selection, BOOK, &chapter.key).expect("binding");
    let plan = {
        let job = Job::start(dir, &selection, "reviewed-page").expect("lookup job");
        let slot = cache::Metadata::start(dir, &installed.id, Arc::clone(&job.0)).expect("slot");
        describe(
            dir,
            BOOK,
            key.clone(),
            source,
            ("Book".into(), chapter, part, None),
            &slot,
            Some(&Lookup::new(&job, "manga")),
        )
        .expect("reviewable plan")
    };
    assert_eq!(plan.origins, [CDN]);
    let page = &plan.pages[0].id;
    let session = cache::find(&key, page).expect("active plan");
    assert_eq!(session.pages[page].review_origin.as_deref(), Some(CDN));
    assert_eq!(session.grant.policy.approved_origins, [SITE]);
    session.images.put(page, b"cached preview", None);

    let read = |chapter: &str, id: &str, origin: &str, consent| {
        image(
            dir,
            &selection,
            BOOK,
            chapter,
            id,
            vec![origin.into()],
            consent,
        )
    };
    let chapter = &plan.chapter.key;
    assert_eq!(read(chapter, page, CDN, false).expect_err("denied"), DENIED);
    // Consent and valid chapter/page binding are still enforced, while
    // arbitrary image-origin allowlist mismatches no longer block reads.
    assert_eq!(
        read(chapter, page, SITE, true).expect("allowed"),
        b"cached preview"
    );
    assert_eq!(
        read(chapter, page, "https://other.example.test", true).expect("other host allowed"),
        b"cached preview"
    );
    assert_eq!(
        read(chapter, &"a".repeat(64), CDN, true).expect_err("denied"),
        STALE
    );
    assert_eq!(
        read(&"b".repeat(64), page, CDN, true).expect_err("denied"),
        STALE
    );
    assert_eq!(
        read(chapter, page, CDN, true).expect("approved"),
        b"cached preview"
    );

    // Change only the installation first, before the in-memory revocation sweep.
    SourceInstaller::new(dir)
        .set_enabled(&installed.id, false)
        .expect("disable");
    assert_eq!(read(chapter, page, CDN, true).expect_err("disabled"), STALE);
    revoke(dir, Some(&installed.id));
    assert!(session.cancelled.load(Ordering::Acquire));
    assert_eq!(read(chapter, page, CDN, true).expect_err("revoked"), STALE);
}

#[test]
fn direct_manhwa_pages_allow_public_cdn_origins_and_upgrade_http_while_blocking_private_ips() {
    use super::Grant;
    use crate::data::wasm_sources::install_from_bytes;

    const SITE: &str = "https://asuracomic.test";
    const BOOK: &str = "https://asuracomic.test/series/demo";
    const CDN: &str = "https://gg.asuracomic.net";

    let root = tempfile::tempdir().expect("private profile");
    let sources = root.path().join("wasm_sources");
    let dir = sources.to_str().expect("path");
    let module = std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
    ))
    .expect("compiled fixture");
    let installed = install_from_bytes(dir, &module, vec![SITE.into()], vec![]).expect("install");
    let selection = WasmSourceSelection::from(&installed);

    let make_source = || Source {
        grant: Grant::authority(dir, &selection).expect("grant"),
        wasm: module.clone(),
        work: "series/demo".into(),
        metadata_only: false,
    };

    // Standard ABI 1 manhwa chapter pointing to an external image CDN (including http://).
    let part = Part {
        key: "chapter/1".into(),
        kind: "chapter".into(),
        title: "Chapter 1".into(),
        segments: vec![
            content::Segment {
                key: "legacy/page/1".into(),
                kind: "image".into(),
                tracks: vec![content::Track {
                    key: "legacy/page/1/image".into(),
                    kind: "image".into(),
                    label: "1".into(),
                    url: Some(format!("{CDN}/storage/media/01.webp")),
                    ..Default::default()
                }],
                ..Default::default()
            },
            content::Segment {
                key: "legacy/page/2".into(),
                kind: "image".into(),
                tracks: vec![content::Track {
                    key: "legacy/page/2/image".into(),
                    kind: "image".into(),
                    label: "2".into(),
                    url: Some("http://img.cdn-manhwa.org/ch1/02.jpg".into()),
                    ..Default::default()
                }],
                ..Default::default()
            },
        ],
        ..Default::default()
    };
    let source = make_source();
    let chapter = source.chapter(&part).expect("chapter");
    let key = binding(dir, &selection, BOOK, &chapter.key).expect("binding");
    let job = Job::start(dir, &selection, "manhwa-cdn").expect("job");
    let slot = cache::Metadata::start(dir, &installed.id, Arc::clone(&job.0)).expect("slot");
    let plan = describe(
        dir,
        BOOK,
        key,
        source,
        ("Demo Manhwa".into(), chapter, part, None),
        &slot,
        None,
    )
    .expect("CDN manhwa chapter should open without source.permission");
    assert_eq!(plan.pages.len(), 2);
    assert_eq!(
        plan.origins,
        vec![CDN.to_owned(), "https://img.cdn-manhwa.org".to_owned()]
    );

    // Private/loopback image URLs must still be blocked.
    let bad_part = Part {
        key: "chapter/2".into(),
        kind: "chapter".into(),
        title: "Chapter 2".into(),
        segments: vec![content::Segment {
            key: "legacy/page/1".into(),
            kind: "image".into(),
            tracks: vec![content::Track {
                key: "legacy/page/1/image".into(),
                kind: "image".into(),
                label: "1".into(),
                url: Some("https://127.0.0.1/secret.png".into()),
                ..Default::default()
            }],
            ..Default::default()
        }],
        ..Default::default()
    };
    let bad_source = make_source();
    let bad_chapter = bad_source.chapter(&bad_part).expect("chapter");
    let bad_key = binding(dir, &selection, BOOK, &bad_chapter.key).expect("binding");
    let bad_job = Job::start(dir, &selection, "manhwa-ssrf").expect("job");
    let bad_slot =
        cache::Metadata::start(dir, &installed.id, Arc::clone(&bad_job.0)).expect("slot");
    assert_eq!(
        describe(
            dir,
            BOOK,
            bad_key,
            bad_source,
            ("Demo Manhwa".into(), bad_chapter, bad_part, None),
            &bad_slot,
            None,
        )
        .expect_err("loopback image must still be blocked"),
        DENIED
    );
}
