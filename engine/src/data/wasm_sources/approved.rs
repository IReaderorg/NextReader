//! An anonymous request for a linked book, followed by two explicit reader
//! actions. Only short-lived opaque handles cross the UI boundary. The guest
//! gets the reviewed document once selected, with all I/O disabled.
use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmBookPageReview, WasmBookPageSnapshot, host,
    source_guard, validate_public_https_url,
};
use crate::data::migration::page;
use crate::domain::{
    linked::{self, LinkedChapter, LinkedDetails},
    migration::RefreshTarget,
};
use omnira_source_host::{
    http::RawHttpResponse,
    page::{Document, MAX_BYTES, REVIEW_LIFETIME as TTL},
};
use omnira_source_sdk::{page::Action, protocol::SourceResponse};
use sha2::{Digest, Sha256};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Instant;
use url::Url;
use zeroize::Zeroizing;

#[cfg(test)]
mod tests;

const DENIED: &str = "page.permission";
const INVALID: &str = "page.invalid";
const STALE: &str = "page.stale";
const UNSUPPORTED: &str = "page.unsupported";
const CAPACITY: usize = 4;

pub(crate) struct Selection<'a> {
    book_id: u32,
    revision: u32,
    source_id: &'a str,
    book_url: &'a str,
}
impl<'a> Selection<'a> {
    pub(crate) fn new(book_id: u32, revision: u32, source_id: &'a str, book_url: &'a str) -> Self {
        Self {
            book_id,
            revision,
            source_id,
            book_url,
        }
    }
}

fn action_name(action: Action) -> &'static str {
    match action {
        Action::BookDetails => "book_details",
        Action::Chapters => "chapters",
    }
}

fn token() -> Result<String, String> {
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(|_| STALE)?;
    Ok(format!("{:032x}", u128::from_be_bytes(bytes)))
}

pub(super) fn scope(db: &str, dir: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update((db.len() as u64).to_le_bytes())
        .chain_update(db)
        .chain_update(dir)
        .finalize()
        .into()
}

struct Session {
    session_id: String,
    page_id: String,
    scope: [u8; 32],
    issued: Instant,
    target: RefreshTarget,
    digest: [u8; 32],
    installation: String,
    origin: String,
    actions: Vec<Action>,
    document: OnceLock<Document>,
    state: Mutex<State>,
}

enum State {
    AwaitingCapture,
    Idle,
    Parsing,
    Prepared { receipt: String, change: Change },
    Closed,
}

enum Change {
    Details {
        title: String,
        author: Option<String>,
        synopsis: Option<String>,
        genres: Vec<String>,
        publication_status: Option<u32>,
    },
    Chapters(Vec<LinkedChapter>),
}

impl Session {
    fn state(&self) -> Result<MutexGuard<'_, State>, String> {
        self.state.lock().map_err(|_| STALE.to_owned())
    }
    fn check(&self, db: &str) -> Result<(), String> {
        if self.issued.elapsed() >= TTL || page::snapshot(db, self.target.book_id)?.1 != self.digest
        {
            return Err(STALE.into());
        }
        Ok(())
    }
    // Always under the source guard, never during network or guest work.
    fn authorized(&self, dir: &str) -> Result<(), String> {
        if self.issued.elapsed() >= TTL || revision(dir, &self.target)? != self.installation {
            return Err(STALE.into());
        }
        Ok(())
    }
    fn parse(
        &self,
        db: &str,
        dir: &str,
        action: Action,
    ) -> Result<(Change, WasmBookPageReview), String> {
        self.check(db)?;
        let wasm = {
            let _guard = source_guard();
            self.authorized(dir)?;
            read(dir, &self.target)?
        };
        let target = &self.target;
        let ctx = SourceContext::new(NetworkPolicy::strict(vec![self.origin.clone()]));
        let result = host()
            .for_source(&target.source_id)?
            .parse_book_page(
                &wasm,
                &target.book_url,
                self.document.get().ok_or(STALE)?,
                action,
                &ctx,
            )
            .map_err(|e| match e.as_str() {
                "page.unsupported" | "page.permission" | "page.limit" => e,
                _ => INVALID.into(),
            })?;
        let mut review = WasmBookPageReview {
            receipt: token()?,
            title: target.title.clone(),
            author: target.author.clone(),
            chapter_count: 0,
            publication_status: None,
        };
        let change = match result {
            SourceResponse::BookDetails { details } => {
                let author = details.author.filter(|a| !a.trim().is_empty());
                let synopsis = details.description.filter(|s| !s.trim().is_empty());
                linked::validate_book(
                    &target.source_id,
                    &target.book_url,
                    &details.title,
                    author.as_deref().unwrap_or(&target.author),
                    synopsis.as_deref().unwrap_or_default(),
                    1,
                )
                .map_err(|_| INVALID)?;
                review.title = details.title.clone();
                review.publication_status =
                    super::catalog::publication_status(details.status.as_deref());
                if let Some(name) = &author {
                    review.author.clone_from(name);
                }
                Change::Details {
                    title: details.title,
                    author,
                    synopsis,
                    genres: details.genres,
                    publication_status: review.publication_status,
                }
            }
            SourceResponse::ChapterPage { page } => {
                let book = linked::canonical_book(LinkedDetails {
                    genres: None,
                    publication_status: None,
                    source_id: target.source_id.clone(),
                    book_url: target.book_url.clone(),
                    title: target.title.clone(),
                    author: target.author.clone(),
                    synopsis: String::new(),
                    chapters: page
                        .chapters
                        .into_iter()
                        .map(|row| LinkedChapter {
                            uploaded_at_ms: row.date_upload.filter(|date| *date > 0),
                            title: row.title,
                            url: row.key,
                        })
                        .collect(),
                })
                .map_err(|_| INVALID)?;
                review.chapter_count = book.chapters.len() as u32;
                Change::Chapters(book.chapters)
            }
            _ => return Err(INVALID.into()),
        };
        self.check(db)?;
        let _guard = source_guard();
        self.authorized(dir)?;
        Ok((change, review))
    }
}

fn registry() -> Result<MutexGuard<'static, VecDeque<Arc<Session>>>, String> {
    static ALL: Mutex<VecDeque<Arc<Session>>> = Mutex::new(VecDeque::new());
    let mut sessions = ALL.lock().map_err(|_| STALE)?;
    sessions.retain(|s| s.issued.elapsed() < TTL);
    Ok(sessions)
}

fn lookup(db: &str, dir: &str, session_id: &str) -> Result<Arc<Session>, String> {
    let profile = scope(db, dir);
    registry()?
        .iter()
        .find(|s| s.session_id == session_id && s.scope == profile)
        .cloned()
        .ok_or_else(|| STALE.to_owned())
}

fn revision(dir: &str, target: &RefreshTarget) -> Result<String, String> {
    SourceInstaller::new(dir)
        .webview_revision(&target.source_id, &target.book_url)
        .map_err(|_| DENIED.to_owned())
}
fn read(dir: &str, target: &RefreshTarget) -> Result<Vec<u8>, String> {
    SourceInstaller::new(dir)
        .read_wasm(&target.source_id)
        .map_err(|_| DENIED.to_owned())
}

fn public_html(response: RawHttpResponse) -> Result<String, String> {
    if response.status != 200 {
        return Err(DENIED.into());
    }
    if response.body.len() > MAX_BYTES {
        return Err("page.limit".into());
    }
    let mut html = false;
    for (name, value) in response.headers {
        match name.to_ascii_lowercase().as_str() {
            "www-authenticate" | "content-range" | "content-disposition" | "proxy-authenticate" => {
                return Err(DENIED.into());
            }
            "cache-control"
                if value.split(',').any(|directive| {
                    directive
                        .trim()
                        .split('=')
                        .next()
                        .is_some_and(|s| s.trim().eq_ignore_ascii_case("private"))
                }) =>
            {
                return Err(DENIED.into());
            }
            "content-type" => {
                let mut fields = value.split(';').map(str::trim);
                if html
                    || !fields
                        .next()
                        .is_some_and(|v| v.eq_ignore_ascii_case("text/html"))
                {
                    return Err(INVALID.into());
                }
                html = true;
                for field in fields {
                    if let Some((key, value)) = field.split_once('=')
                        && key.trim().eq_ignore_ascii_case("charset")
                        && !value.trim().trim_matches('"').eq_ignore_ascii_case("utf-8")
                    {
                        return Err(INVALID.into());
                    }
                }
            }
            _ => {}
        }
    }
    if !html {
        return Err(INVALID.into());
    }
    String::from_utf8(response.body).map_err(|_| INVALID.to_owned())
}

pub(crate) fn open(
    db: &str,
    dir: &str,
    selection: Selection<'_>,
    plain: bool,
) -> Result<WasmBookPageSnapshot, String> {
    begin(db, dir, selection, plain, |url| {
        crate::data::service_http::public_document(url.as_str(), MAX_BYTES).map_err(|error| {
            match error.as_str() {
                "service.invalid" => DENIED.into(),
                "service.limit" => "page.limit".into(),
                _ => "page.network".into(),
            }
        })
    })
}

fn begin(
    db: &str,
    dir: &str,
    selected: Selection<'_>,
    plain: bool,
    fetch: impl FnOnce(&Url) -> Result<RawHttpResponse, String>,
) -> Result<WasmBookPageSnapshot, String> {
    start(db, dir, selected, plain, None, |url| fetch(url).map(Some))
}

/// Capture has no network fallback. A source without the optional page
/// parser still gets an ordinary visit, with no opportunity to submit HTML.
pub(crate) fn begin_capture(
    db: &str,
    dir: &str,
    selected: &super::WasmSourceSelection,
    book_id: u32,
    revision: u32,
    book_url: &str,
) -> Result<Option<WasmBookPageSnapshot>, String> {
    selected.source_book_site_visit(db, dir, book_id, revision, book_url)?;
    if book_url.contains('?') {
        return Ok(None);
    }
    let link = Selection::new(book_id, revision, &selected.source_id, book_url);
    match start(db, dir, link, true, Some(selected), |_| Ok(None)) {
        Ok(page) => Ok(Some(page)),
        Err(error) if error == UNSUPPORTED => Ok(None),
        Err(error) => Err(error),
    }
}

fn start(
    db: &str,
    dir: &str,
    selected: Selection<'_>,
    plain: bool,
    live: Option<&super::WasmSourceSelection>,
    fetch: impl FnOnce(&Url) -> Result<Option<RawHttpResponse>, String>,
) -> Result<WasmBookPageSnapshot, String> {
    let (target, digest) = page::snapshot(db, selected.book_id)?;
    if target.revision != selected.revision
        || target.source_id != selected.source_id
        || target.book_url != selected.book_url
    {
        return Err(STALE.into());
    }
    let url = validate_public_https_url(&target.book_url).map_err(|_| DENIED)?;
    if url.query().is_some() || url.as_str() != target.book_url {
        return Err(DENIED.into());
    }
    let origin = url.origin().ascii_serialization();
    let (installation, wasm) = {
        let _guard = source_guard();
        if let Some(selection) = live {
            let row = super::selected_install(&SourceInstaller::new(dir), selection)?;
            if !row.enabled || row.nsfw || row.id != target.source_id {
                return Err(DENIED.into());
            }
        }
        (revision(dir, &target)?, read(dir, &target)?)
    };
    let ctx = SourceContext::new(NetworkPolicy::strict(vec![origin.clone()]));
    let declared = host()
        .for_source(&target.source_id)?
        .inspect_media(&wasm, &ctx)
        .map_err(|_| INVALID)?;
    if declared.page_actions.is_empty() {
        return Err(UNSUPPORTED.into());
    }
    if declared.manifest.id != target.source_id
        || !declared.manifest.base_urls.iter().any(|base| {
            validate_public_https_url(base).is_ok_and(|base| base.origin() == url.origin())
        })
    {
        return Err(DENIED.into());
    }
    {
        let _guard = source_guard();
        if revision(dir, &target)? != installation {
            return Err(STALE.into());
        }
    }
    let (document, display, paragraphs, state) = match fetch(&url)? {
        Some(response) if plain => {
            let (doc, lines) = Document::review_plain(url.as_str(), &public_html(response)?)?;
            (OnceLock::from(doc), Vec::new(), lines, State::Idle)
        }
        Some(response) => {
            let (doc, bytes) = Document::review(url.as_str(), &public_html(response)?)?;
            (OnceLock::from(doc), bytes, Vec::new(), State::Idle)
        }
        None if live.is_some() => (
            OnceLock::new(),
            Vec::new(),
            Vec::new(),
            State::AwaitingCapture,
        ),
        None => return Err(INVALID.into()),
    };
    let snapshot = WasmBookPageSnapshot {
        session_id: token()?,
        page_id: token()?,
        origin: origin.clone(),
        actions: declared
            .page_actions
            .iter()
            .map(|&a| action_name(a).into())
            .collect(),
        display,
        paragraphs,
    };
    let session = Arc::new(Session {
        scope: scope(db, dir),
        session_id: snapshot.session_id.clone(),
        page_id: snapshot.page_id.clone(),
        issued: Instant::now(),
        target,
        digest,
        installation,
        origin,
        actions: declared.page_actions,
        document,
        state: Mutex::new(state),
    });
    session.check(db)?;
    let _guard = source_guard();
    session.authorized(dir)?;
    let mut sessions = registry()?;
    if sessions.len() >= CAPACITY
        && let Some(old) = sessions.pop_front()
    {
        *old.state()? = State::Closed;
    }
    sessions.push_back(session);
    Ok(snapshot)
}

/// Consume one exact visible-page submission, never credentials or cookies.
/// A failed attempt retires the capture. Navigation must start a fresh one.
pub(crate) fn finish_capture(
    db: &str,
    dir: &str,
    session_id: &str,
    page_id: &str,
    final_url: &str,
    html: String,
) -> Result<WasmBookPageSnapshot, String> {
    let body = Zeroizing::new(html);
    let session = lookup(db, dir, session_id)?;
    {
        let mut state = session.state()?;
        if !matches!(*state, State::AwaitingCapture) || session.page_id != page_id {
            return Err(STALE.into());
        }
        *state = State::Parsing;
    }
    let capture = || {
        if final_url != session.target.book_url || body.is_empty() {
            return Err(DENIED.into());
        }
        session.check(db)?;
        {
            let _guard = source_guard();
            session.authorized(dir)?;
        }
        let (document, paragraphs) = Document::review_plain(final_url, &body)?;
        session.check(db)?;
        let _guard = source_guard();
        session.authorized(dir)?;
        let mut state = session.state()?;
        if !matches!(*state, State::Parsing) {
            return Err(STALE.into());
        }
        session.document.set(document).map_err(|_| STALE)?;
        *state = State::Idle;
        Ok(WasmBookPageSnapshot {
            session_id: session.session_id.clone(),
            page_id: session.page_id.clone(),
            origin: session.origin.clone(),
            actions: session
                .actions
                .iter()
                .map(|&action| action_name(action).into())
                .collect(),
            display: Vec::new(),
            paragraphs,
        })
    };
    let result = capture();
    if result.is_err() {
        let _ = close(db, dir, session_id);
    }
    result
}

pub fn prepare(
    db: &str,
    dir: &str,
    session_id: &str,
    page_id: &str,
    action: &str,
) -> Result<WasmBookPageReview, String> {
    let session = lookup(db, dir, session_id)?;
    if session.page_id != page_id {
        return Err(STALE.into());
    }
    let action = session
        .actions
        .iter()
        .copied()
        .find(|a| action_name(*a) == action)
        .ok_or(UNSUPPORTED)?;
    {
        let mut state = session.state()?;
        if !matches!(*state, State::Idle) {
            return Err(STALE.into());
        }
        *state = State::Parsing;
    }
    let parsed = session.parse(db, dir, action);
    let mut state = session.state()?;
    if !matches!(*state, State::Parsing) || session.issued.elapsed() >= TTL {
        return Err(STALE.into());
    }
    *state = State::Idle;
    let (change, review) = parsed?;
    *state = State::Prepared {
        receipt: review.receipt.clone(),
        change,
    };
    Ok(review)
}

pub fn apply(
    db: &str,
    dir: &str,
    session_id: &str,
    page_id: &str,
    action: &str,
    receipt: &str,
) -> Result<(), String> {
    let session = lookup(db, dir, session_id)?;
    // A replay of an old receipt cannot consume its replacement. Once matched,
    // an attempt consumes its own receipt even if the action or storage fails.
    let _guard = source_guard();
    let mut state = session.state()?;
    if session.page_id != page_id
        || !matches!(&*state, State::Prepared {receipt:current, .. } if current==receipt)
    {
        return Err(STALE.into());
    }
    let State::Prepared { change, .. } = std::mem::replace(&mut *state, State::Idle) else {
        return Err(STALE.into());
    };
    session.authorized(dir)?;
    match change {
        Change::Details {
            title,
            author,
            synopsis,
            genres,
            publication_status,
        } if action == action_name(Action::BookDetails) => {
            page::apply_details(
                db,
                &session.target,
                &session.digest,
                page::ReviewedMetadata {
                    title: &title,
                    author: author.as_deref(),
                    synopsis: synopsis.as_deref(),
                    publication_status,
                    genres: &genres,
                },
            )?;
        }
        Change::Chapters(rows) if action == action_name(Action::Chapters) => {
            page::chapters(db, &session.target, &session.digest, rows)?;
        }
        _ => return Err(STALE.into()),
    }
    *state = State::Closed;
    Ok(())
}

pub fn discard(db: &str, dir: &str, session_id: &str, receipt: &str) -> Result<(), String> {
    if let Ok(session) = lookup(db, dir, session_id) {
        let mut state = session.state()?;
        if matches!(&*state,State::Prepared{receipt:current,..} if current==receipt) {
            *state = State::Idle;
        }
    }
    Ok(())
}

pub fn close(db: &str, dir: &str, session_id: &str) -> Result<(), String> {
    let profile = scope(db, dir);
    let session = {
        let mut sessions = registry()?;
        sessions
            .iter()
            .position(|s| s.session_id == session_id && s.scope == profile)
            .and_then(|i| sessions.remove(i))
    };
    if let Some(session) = session {
        *session.state()? = State::Closed;
    }
    Ok(())
}
