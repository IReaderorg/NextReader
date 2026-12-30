//! A single foreground gesture for the exact saved chapter. No document or
//! credential is retained in the receipt, the HTTP cache or the session jar.
use super::super::{WasmSourceSelection, approved, chapter_pages, host, parts};
use super::{BrowserSession, CONFLICT, registry, session_digest, source_guard};
use crate::domain::linked;
use omnira_source_host::{page::Document, policy::NetworkPolicy, repository::SourceInstaller};
use std::time::Instant;
use zeroize::Zeroizing;

const DENIED: &str = "source.permission";
const INVALID: &str = "source.invalid_response";

pub(super) struct Target {
    scope: [u8; 32],
    selection: WasmSourceSelection,
    book: u32,
    revision: u32,
    index: u32,
    url: String,
}

pub(crate) fn check_link(
    db: &str,
    selection: &WasmSourceSelection,
    book: u32,
    revision: u32,
    index: u32,
    url: &str,
) -> Result<(), String> {
    let window = crate::domain::migration::linked_chapter_window(
        &mut crate::data::migration::open(db)?,
        book,
        &[index],
    )?
    .ok_or(CONFLICT)?;
    if window.revision != revision
        || window.source_id != selection.source_id
        || window.ordinals.as_slice() != [index]
        || window.chapters.len() != 1
        || window.chapters[0].url != url
    {
        return Err(CONFLICT.into());
    }
    Ok(())
}

impl Target {
    fn current(&self, db: &str, dir: &str) -> Result<String, String> {
        if self.scope != approved::scope(db, dir) {
            return Err(CONFLICT.into());
        }
        check_link(
            db,
            &self.selection,
            self.book,
            self.revision,
            self.index,
            &self.url,
        )?;
        self.selection.source_public_page_visit(dir, &self.url)?;
        let _guard = source_guard();
        SourceInstaller::new(dir).session_webview_revision(
            &self.selection.source_id,
            &self.url,
            &self.selection.expected_sha256,
        )
    }
}

pub(crate) fn begin(
    db: &str,
    dir: &str,
    selection: WasmSourceSelection,
    book: u32,
    revision: u32,
    index: u32,
    url: String,
) -> Result<Option<String>, String> {
    let target = Target {
        scope: approved::scope(db, dir),
        selection,
        book,
        revision,
        index,
        url,
    };
    let stamp = target.current(db, dir)?;
    // A public visit may still be allowed when the guest needs a credential
    // flow. Never satisfy a login or API verification with document HTML.
    {
        let _guard = source_guard();
        let installer = SourceInstaller::new(dir);
        let id = &target.selection.source_id;
        if target.url.contains('?')
            || session_digest(&installer, id)?.is_some()
            || installer
                .verified_request_origin(id, &target.url)?
                .is_some()
        {
            return Ok(None);
        }
    }
    registry()?
        .issue(
            stamp,
            Some(BrowserSession::Chapter(Box::new(target))),
            None,
            Instant::now(),
        )
        .map(Some)
}

pub(crate) fn finish(
    db: &str,
    dir: &str,
    receipt: &str,
    final_url: &str,
    html: Option<String>,
) -> Result<Option<String>, String> {
    let pending = registry()?.take(receipt, Instant::now())?;
    let Some(BrowserSession::Chapter(target)) = &pending.session else {
        return Err(DENIED.into());
    };
    let Some(html) = html.map(Zeroizing::new) else {
        return Ok(None);
    };
    if final_url != target.url {
        return Err(DENIED.into());
    }
    let check = || {
        if pending.matches(&target.current(db, dir)?, Instant::now()) {
            Ok(())
        } else {
            Err(CONFLICT.to_owned())
        }
    };
    check()?;
    let (document, _) = Document::review_plain(final_url, &html)?;
    drop(html);
    let id = &target.selection.source_id;
    let wasm = {
        let _guard = source_guard();
        let installer = SourceInstaller::new(dir);
        let bytes = installer.read_wasm(id)?;
        if omnira_source_host::runtime::sha256_hex(&bytes) != target.selection.expected_sha256 {
            return Err(CONFLICT.into());
        }
        bytes
    };
    let origin = super::session::origin(final_url)?;
    let pages = host()
        .for_source(id)?
        .parse_chapter_page(&wasm, document, NetworkPolicy::strict(vec![origin]))
        .map_err(|error| match error.as_str() {
            "source.unsupported" | "source.permission" | "source.limit" => error,
            _ => INVALID.into(),
        })?;
    let text = parts::captured_text(final_url, chapter_pages(pages))?;
    linked::validate_text(&text).map_err(|_| INVALID)?;
    check()?;
    Ok(Some(text))
}
