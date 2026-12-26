//! One short-lived parsed publication. Only the book id crosses the bridge.
//! A separate approval checkpoint keeps a sign-out, source replacement or
//! closed sheet during a slow download from creating a local book.
use super::{
    DENIED, INVALID, LIMIT, MAX_FILE, MAX_PUBLICATION, STALE, UNSUPPORTED, WasmSourceSelection,
    files, hash, jobs, render, selected, sha256_hex,
};
use crate::{
    data::{
        cbz, epub, local, pdf,
        wasm_sources::{illustrated, source_guard},
    },
    domain::{Chapter, Manuscript, attachments::AttachmentImportRequest},
};
use std::sync::{
    Arc, Condvar, Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

const BUSY: &str = "source.rate_limited";
const TIME: Duration = Duration::from_secs(30);
static PREPARING: Mutex<()> = Mutex::new(());
static PENDING: Mutex<Option<Pending>> = Mutex::new(None);
static RELEASED: Condvar = Condvar::new();

struct Pending {
    key: String,
    receipt: String,
    binding: String,
    profile: String,
    source: String,
    extractor: Option<String>,
    cancelled: Arc<AtomicBool>,
    created: Instant,
    book: local::Import,
}

impl Pending {
    fn stale(&self) -> bool {
        self.cancelled.load(Ordering::Acquire) || self.created.elapsed() >= TIME
    }
}

fn expire(receipt: String) {
    let Ok(slot) = PENDING.lock() else { return };
    let matches = |slot: &mut Option<Pending>| slot.as_ref().is_some_and(|p| p.receipt == receipt);
    if let Ok((mut slot, _)) = RELEASED.wait_timeout_while(slot, TIME, matches)
        && matches(&mut slot)
    {
        *slot = None;
    }
}

fn discard_if(matches: impl FnOnce(&Pending) -> bool) -> Result<(), String> {
    let mut slot = PENDING.lock().map_err(|_| STALE)?;
    if slot.as_ref().is_some_and(matches) {
        let removed = slot.take();
        RELEASED.notify_all();
        drop(slot);
        drop(removed);
    }
    Ok(())
}

pub(super) fn discard(
    dir: &str,
    selection: &WasmSourceSelection,
    operation_id: &str,
) -> Result<(), String> {
    let key = jobs::operation(dir, selection, operation_id)?;
    discard_if(|entry| entry.key == key)
}

pub(in crate::data::wasm_sources) fn revoke(dir: &str, id: Option<&str>) {
    let profile = sha256_hex(dir.as_bytes());
    // An illustrated plan also signals this flag when any of its extractors
    // is revoked. No page descriptors need to survive in the receipt.
    let _ = discard_if(|entry| {
        entry.profile == profile
            && (entry.stale()
                || id.is_none_or(|id| entry.source == id || entry.extractor.as_deref() == Some(id)))
    });
}

fn parse(bytes: Vec<u8>, format: &str, title: String) -> Result<local::Import, String> {
    let limit = if format == "txt" {
        MAX_FILE
    } else {
        MAX_PUBLICATION
    };
    if bytes.is_empty() || bytes.len() > limit {
        return Err(LIMIT.into());
    }
    let (book, pages) = match format {
        "cbz" => cbz::parse_import(&bytes, title).map_err(|code| {
            if code == "import.cbzLimit" {
                LIMIT
            } else {
                UNSUPPORTED
            }
        })?,
        "epub" => epub::parse_import(&bytes).map_err(|_| UNSUPPORTED)?,
        "pdf" if bytes.starts_with(b"%PDF-") => (
            pdf::parse(&bytes, title).map_err(|_| UNSUPPORTED)?,
            epub::ImportedPages::new(),
        ),
        "txt" => {
            let text = String::from_utf8(bytes).map_err(|_| INVALID)?;
            if text.trim().is_empty() || text.contains('\0') {
                return Err(INVALID.into());
            }
            let chapter = Chapter {
                title: title.clone(),
                text,
            };
            (
                Manuscript {
                    title,
                    author: String::new(),
                    chapters: vec![chapter],
                    cover: None,
                },
                epub::ImportedPages::new(),
            )
        }
        _ => return Err(UNSUPPORTED.into()),
    };
    local::prepare_import(book, pages).map_err(|_| INVALID.into())
}

const PAGES: &str = "pages.";

pub(in crate::data) fn illustrated_copy(
    chapter: &str,
    page: &str,
    title: &str,
    origins: &[String],
    has_text: bool,
    mut extractors: Vec<String>,
) -> super::AttachmentItem {
    extractors.sort_unstable();
    let mut ids = extractors.into_iter();
    let first = ids.next();
    super::AttachmentItem {
        // The two hashes bind a chapter to a particular random viewer plan.
        // Neither the preview nor an ordinary file export accepts this id.
        id: format!("{PAGES}{chapter}.{page}"),
        kind: if has_text { "illustrated" } else { "images" }.into(),
        extension: String::new(),
        library_format: Some("images".into()),
        title: title.to_owned(),
        language: None,
        size: 0,
        origins: origins.to_vec(),
        extractor: first,
        additional_extractors: (ids.len() > 0).then(|| ids.collect()),
    }
}

fn pages(id: &str) -> Result<Option<(&str, &str)>, String> {
    let Some(pair) = id.strip_prefix(PAGES) else {
        return Ok(None);
    };
    let (chapter, page) = pair.split_once('.').ok_or(INVALID)?;
    for key in [chapter, page] {
        if key.len() != 64 || !key.bytes().all(|c| c.is_ascii_hexdigit()) {
            return Err(INVALID.into());
        }
    }
    Ok(Some((chapter, page)))
}

fn stage(
    key: String,
    binding: String,
    dir: &str,
    source: &str,
    extractor: Option<String>,
    book: local::Import,
    job: &jobs::Job,
) -> Result<String, String> {
    let mut secret = [0; 32];
    getrandom::fill(&mut secret).map_err(|_| STALE)?;
    let receipt = sha256_hex(&secret);
    let mut slot = PENDING.lock().map_err(|_| STALE)?;
    job.current()?;
    let timer = receipt.clone();
    // The thread waits on the slot, so a commit or cancellation
    // releases it immediately. Only one import can be staged at once.
    std::thread::Builder::new()
        .name("publication-expiry".into())
        .spawn(move || expire(timer))
        .map_err(|_| "source.unavailable")?;
    *slot = Some(Pending {
        profile: sha256_hex(dir.as_bytes()),
        source: source.to_owned(),
        extractor,
        cancelled: Arc::clone(&job.0),
        key,
        receipt: receipt.clone(),
        binding,
        created: Instant::now(),
        book,
    });
    Ok(receipt)
}

pub fn prepare_import(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    request: &AttachmentImportRequest,
    consent: bool,
) -> Result<String, String> {
    let AttachmentImportRequest {
        book_url,
        id,
        approved_origins,
        operation_id,
    } = request;
    if !consent {
        return Err(DENIED.into());
    }
    if id.len() > 144 || book_url.len() > 4096 {
        return Err(LIMIT.into());
    }
    let _worker = PREPARING.try_lock().map_err(|_| BUSY)?;
    discard_if(Pending::stale)?;
    if PENDING.lock().map_err(|_| STALE)?.is_some() {
        return Err(BUSY.into());
    }
    let key = jobs::operation(dir, selection, operation_id)?;
    let binding = hash(&("publication/v1", db, &key, id, book_url))?;
    let job = jobs::Job::start(dir, selection, operation_id)?;
    if let Some((chapter, page)) = pages(id)? {
        let plan = illustrated::approved_download(
            dir,
            selection,
            book_url,
            chapter,
            page,
            approved_origins,
            consent,
        )?;
        let book = plan.prepare(dir, selection, &job)?;
        return stage(key, binding, dir, &selection.source_id, None, book, &job);
    }
    selected(
        dir,
        selection,
        book_url,
        id,
        approved_origins,
        &job,
        |source, item, asset, grant, job| {
            let format = item.library_format.clone().ok_or(DENIED)?;
            let title = item.title.clone();
            let bytes = files::publication(source, item, asset, grant, job, book_url)?;
            let cancelled = Arc::clone(&job.0);
            let book = render::parse(move || {
                if cancelled.load(Ordering::Acquire) {
                    return Err("source.cancelled".into());
                }
                parse(bytes, &format, title)
            })?;
            source.grant.current()?;
            if grant.source_id != source.grant.source_id {
                grant.current()?;
            }
            stage(
                key,
                binding,
                dir,
                &selection.source_id,
                item.extractor.clone(),
                book,
                job,
            )
        },
    )
}

pub fn finish_import(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    request: &AttachmentImportRequest,
    receipt: &str,
    consent: bool,
) -> Result<u32, String> {
    let AttachmentImportRequest {
        book_url,
        id,
        approved_origins,
        operation_id,
    } = request;
    if !consent || receipt.len() != 64 {
        return Err(DENIED.into());
    }
    if id.len() > 144 || book_url.len() > 4096 {
        return Err(LIMIT.into());
    }
    let key = jobs::operation(dir, selection, operation_id)?;
    let binding = hash(&("publication/v1", db, &key, id, book_url))?;
    // Keep the receipt revocable until the new job covers both installations.
    // Never enter the job registry while holding the pending slot.
    let job = jobs::Job::start(dir, selection, operation_id)?;
    let matches =
        |entry: &Pending| entry.key == key && entry.receipt == receipt && entry.binding == binding;
    let extractor = {
        let slot = PENDING.lock().map_err(|_| STALE)?;
        slot.as_ref()
            .filter(|entry| matches(entry))
            .ok_or(STALE)?
            .extractor
            .clone()
    };
    if let Some(id) = extractor {
        jobs::using_extractor(&job.0, &id)?;
    }
    let pending = {
        let mut slot = PENDING.lock().map_err(|_| STALE)?;
        if !slot.as_ref().is_some_and(matches) {
            return Err(STALE.into());
        }
        let entry = slot.take().ok_or(STALE)?;
        RELEASED.notify_all();
        entry
    };
    job.current()?;
    if pending.stale() {
        return Err(STALE.into());
    }
    if let Some((chapter, page)) = pages(id)? {
        let plan = illustrated::approved_download(
            dir,
            selection,
            book_url,
            chapter,
            page,
            approved_origins,
            consent,
        )?;
        return plan.commit(db, pending.book, &job);
    }
    // Rebuild the offline descriptor only. Its id binds both installation
    // revisions, the exact declaration and every approved destination.
    selected(
        dir,
        selection,
        book_url,
        id,
        approved_origins,
        &job,
        |source, item, _, grant, job| {
            if item.library_format.is_none() || pending.stale() {
                return Err(STALE.into());
            }
            let held = source_guard();
            source.grant.current_guarded(&held)?;
            if grant.source_id != source.grant.source_id {
                grant.current_guarded(&held)?;
            }
            let saved = local::save_checked_import(db, pending.book, || job.current())?;
            Ok(saved.id)
        },
    )
}
