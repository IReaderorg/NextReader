//! Save only an entire reviewed chapter. The in-memory plan keeps the original
//! order, without retaining guest replies, markup or additional media URLs.
use super::{
    DENIED, INVALID, LIMIT, Part, STALE, Segment, Session, Track, UNSUPPORTED, WasmSourceSelection,
    approved_session, fetch, id,
};
use crate::data::{
    cbz::PictureBook,
    local,
    wasm_sources::{
        attachments,
        jobs::Job,
        parts::{MAX_ALT, MAX_IMAGES},
        source_guard,
    },
};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex, RwLockReadGuard, atomic::Ordering},
    time::{Duration, Instant},
};

const MAX_BYTES: usize = 48 * 1024 * 1024;
pub(super) const MAX_TEXT: usize = 2 * 1024 * 1024;
const MAX_STEPS: usize = 2048;
const MAX_DEFERRED: usize = 16;
const MAX_TIME: Duration = Duration::from_secs(90);
static PREPARING: Mutex<()> = Mutex::new(());

enum Step {
    Text(String),
    Image { id: String, alt: Option<String> },
}

pub(super) struct Recipe {
    title: String,
    part_kind: String,
    part_title: String,
    steps: Vec<Step>,
    keys: HashMap<String, &'static str>,
    pages: usize,
    deferred: usize,
    declared: u64,
    text_bytes: usize,
    expires: Option<u64>,
}

impl Recipe {
    pub(super) fn new(work: &str, part: &Part) -> Option<Self> {
        let chapter = part.title.as_str();
        if !attachments::public_label(work) || !attachments::public_label(chapter) {
            return None;
        }
        let title = if work == chapter {
            work.to_owned()
        } else {
            format!("{work} · {chapter}")
        };
        Some(Self {
            title,
            part_kind: part.kind.clone(),
            part_title: part.title.clone(),
            steps: Vec::new(),
            keys: HashMap::new(),
            pages: 0,
            deferred: 0,
            declared: 0,
            text_bytes: 0,
            expires: None,
        })
    }

    fn accepts(&mut self, segment: &Segment, kind: &'static str) -> bool {
        segment.kind == kind
            && self.steps.len() < MAX_STEPS
            && segment.markers.is_empty()
            && segment.transcript.is_empty()
            && self.keys.insert(segment.key.clone(), kind).is_none()
    }

    pub(super) fn matches(&self, resolved: &Part) -> bool {
        resolved.kind == self.part_kind
            && resolved.title == self.part_title
            && resolved.segments.iter().all(|segment| {
                self.keys.get(&segment.key).copied() == Some(segment.kind.as_str())
                    && segment.markers.is_empty()
                    && segment.transcript.is_empty()
            })
    }

    pub(super) fn text(&mut self, segment: &Segment, text: &str) -> bool {
        if !self.accepts(segment, "text") || !segment.tracks.is_empty() {
            return false;
        }
        let Some(raw) = segment.text.as_ref() else {
            return false;
        };
        let separator = if self.has_text() { 2 } else { 0 };
        let available = MAX_TEXT.saturating_sub(self.text_bytes + separator);
        if raw.len() > available {
            return false;
        }
        if text.trim().is_empty() || text.len() > available {
            return false;
        }
        self.text_bytes += raw.len().max(text.len()) + separator;
        self.steps.push(Step::Text(text.to_owned()));
        true
    }

    pub(super) fn page(&mut self, segment: &Segment, track: &Track, page_id: &str) -> bool {
        if !track.download
            || self.pages >= MAX_IMAGES
            || !self.accepts(segment, "image")
            || segment.text.is_some()
            || segment
                .alt
                .as_ref()
                .is_some_and(|s| s.len() > MAX_ALT || !attachments::public_label(s))
            || matches!((track.width, track.height), (Some(w), Some(h))
                if w > 4096 || h > 4096 || u64::from(w) * u64::from(h) > 4 * 1024 * 1024)
        {
            return false;
        }
        if track.url.is_none() {
            self.deferred += 1;
            if self.deferred > MAX_DEFERRED {
                return false;
            }
        }
        self.declared += track.size.unwrap_or_default();
        if self.declared > MAX_BYTES as u64 {
            return false;
        }
        self.expires = self.expires.into_iter().chain(track.expires_at).min();
        self.steps.push(Step::Image {
            id: page_id.to_owned(),
            alt: segment.alt.clone(),
        });
        self.pages += 1;
        true
    }

    pub(super) fn has_text(&self) -> bool {
        self.text_bytes > 0
    }

    fn valid(&self) -> Result<(), String> {
        if let Some(expires) = self.expires
            && expires <= fetch::now()?
        {
            return Err(super::EXPIRED.into());
        }
        Ok(())
    }
}

/// A reference to this exact active plan. The caller retains its one-use
/// staged import receipt separately, across the prepare/commit boundary.
pub(in crate::data) struct SavePlan {
    session: Arc<Session>,
    selection: String,
}

pub(in crate::data) fn approved_download(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
    page_id: &str,
    approved_origins: &[String],
    consent: bool,
) -> Result<SavePlan, String> {
    let session = approved_session(
        dir,
        selection,
        book_url,
        chapter_key,
        page_id,
        approved_origins,
        consent,
    )?;
    if session
        .pages
        .get(page_id)
        .is_none_or(|page| page.ordinal != 0)
    {
        return Err(DENIED.into());
    }
    let approved = SavePlan {
        session,
        selection: id(&(dir, selection))?,
    };
    approved.check_grants(&source_guard())?;
    Ok(approved)
}

fn import_error(error: String) -> String {
    match error.as_str() {
        "import.cbzLimit" => LIMIT,
        "import.cbzUnsupported" => UNSUPPORTED,
        _ => INVALID,
    }
    .into()
}

impl SavePlan {
    fn recipe(&self) -> Result<&Recipe, String> {
        if self.session.cancelled.load(Ordering::Acquire) {
            return Err(STALE.into());
        }
        let recipe = self.session.download.as_ref().ok_or(DENIED)?;
        if recipe.pages == 0 || recipe.pages != self.session.pages.len() {
            return Err(STALE.into());
        }
        recipe.valid()?;
        Ok(recipe)
    }

    fn check_grants(&self, held: &RwLockReadGuard<'_, ()>) -> Result<(), String> {
        self.recipe()?;
        self.session.grant.current_guarded(held)?;
        for grant in self.session.extractors.values() {
            grant.current_guarded(held)?;
        }
        Ok(())
    }

    pub(in crate::data) fn prepare(
        &self,
        dir: &str,
        selection: &WasmSourceSelection,
        job: &Job,
    ) -> Result<local::Import, String> {
        if self.session.grant.profile != dir || id(&(dir, selection))? != self.selection {
            return Err(STALE.into());
        }
        job.current()?;
        // Never block a viewer request on a background chapter. Only this
        // single worker holds the chapter's decoded, normalized page set.
        let _slot = PREPARING.try_lock().map_err(|_| "source.rate_limited")?;
        // The resolver and transport observe the job flag, not the viewer's.
        // Closing or evicting this plan must also interrupt its in-flight copy.
        self.session.reads.watch(&self.session.cancelled, &job.0)?;
        self.check_grants(&source_guard())?;
        let recipe = self.recipe()?;
        let mut batch = fetch::Batch {
            job,
            deadline: Instant::now() + MAX_TIME,
            remaining: MAX_BYTES,
        };
        let deadline = batch.deadline;
        let checkpoint = || -> Result<(), String> {
            job.current()?;
            if Instant::now() >= deadline {
                return Err(LIMIT.into());
            }
            self.recipe().map(|_| ())
        };
        let mut book = PictureBook::new(recipe.title.clone(), String::new(), MAX_BYTES)
            .map_err(import_error)?;
        let mut images = 0;
        let mut expires = recipe.expires;
        for step in &recipe.steps {
            checkpoint()?;
            match step {
                Step::Text(text) => book.text(text).map_err(import_error)?,
                Step::Image { id, alt } => {
                    let page = self.session.pages.get(id).ok_or(STALE)?;
                    if page.ordinal as usize != images {
                        return Err(STALE.into());
                    }
                    let (raw, until) = batch.page(&self.session, dir, selection, page)?;
                    expires = expires.into_iter().chain(until).min();
                    checkpoint()?;
                    book.page(&raw, alt.clone(), false, images == 0)
                        .map_err(import_error)?;
                    images += 1;
                }
            }
        }
        checkpoint()?;
        if images != recipe.pages {
            return Err(INVALID.into());
        }
        let (manuscript, pages) = book.finish().map_err(import_error)?;
        let import = local::prepare_import(manuscript, pages).map_err(import_error)?;
        checkpoint()?;
        if let Some(until) = expires
            && until <= fetch::now()?
        {
            return Err(super::EXPIRED.into());
        }
        self.check_grants(&source_guard())?;
        Ok(import)
    }

    pub(in crate::data) fn commit(
        &self,
        db: &str,
        book: local::Import,
        job: &Job,
    ) -> Result<u32, String> {
        job.current()?;
        // Hold the source read lock through SQLite's final checkpoint. No
        // source can change grants between validation and durable insertion.
        let held = source_guard();
        self.check_grants(&held)?;
        local::save_checked_import(db, book, || {
            job.current()?;
            self.recipe().map(|_| ())
        })
        .map(|saved| saved.id)
    }
}
