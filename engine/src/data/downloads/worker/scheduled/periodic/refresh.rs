use super::{STORAGE, Stop, Target, fingerprint, mature_genres, wasm_sources};
use crate::{
    data::{downloads::queue, linked, migration},
    domain::{
        linked::{LinkedDetails, canonical_book},
        similar_titles::valid_genres,
    },
};
use nextreader_source_host::{
    policy::NetworkPolicy,
    repository::{CatalogSession, SourceInstaller},
    runtime::{SourceContext, WasmSourceHost},
};
use rusqlite::Connection;
use std::sync::Arc;

const STALE: &str = "downloads.stale";

pub(super) fn load(
    dir: &str,
    target: &Target,
    host: &WasmSourceHost,
    stop: &Stop,
    current: &mut impl FnMut() -> bool,
) -> Result<(CatalogSession, LinkedDetails), String> {
    let installer = SourceInstaller::new(dir);
    let (session, bytes, expected) = {
        let _guard = wasm_sources::source_guard();
        let installed = wasm_sources::list_sources(dir)?;
        let mut sources = installed.iter().filter(|row| row.id == target.source);
        let source = sources.next().ok_or(STALE)?;
        if sources.next().is_some() || fingerprint(source).as_ref() != Some(&target.token) {
            return Err(STALE.into());
        }
        wasm_sources::check_linked_origin(&target.url, &source.approved_origins)?;
        // Ignore the interactive context entirely. Read-only verification checks
        // the module and installation again at publication without saving state.
        let (session, bytes, _) =
            installer.catalog_session(&target.source, Some(&source.sha256), false)?;
        if session.origins() != source.approved_origins.as_slice() {
            return Err(STALE.into());
        }
        (session, bytes, source.sha256.clone())
    };
    let host = host.for_source(&target.source)?;
    let module = host.prepare(&bytes)?;
    let digest = module.sha256();
    drop(bytes);
    if digest != expected {
        return Err(STALE.into());
    }
    let catalog = wasm_sources::catalog::fetch(&target.url, |request| {
        if !current() {
            return Err(STALE.into());
        }
        {
            let _guard = wasm_sources::source_guard();
            session.verify(&installer, false)?;
        }
        // Never import stored cookies, cache entries or settings into background calls.
        let mut context = SourceContext::new(NetworkPolicy::strict(session.origins().to_vec()));
        context.cancelled = Arc::clone(&stop.cancelled);
        host.execute_prepared(&module, &request, &mut context)
    })?;
    let info = catalog.info;
    if !valid_genres(&info.genres) || mature_genres(&info.genres) {
        return Err(STALE.into());
    }
    let details = canonical_book(LinkedDetails {
        source_id: target.source.clone(),
        book_url: target.url.clone(),
        title: if info.title.is_empty() {
            target.title.clone()
        } else {
            info.title
        },
        author: info.author.unwrap_or_else(|| target.author.clone()),
        synopsis: info.description.unwrap_or_else(|| target.synopsis.clone()),
        publication_status: catalog.publication_status,
        genres: (!info.genres.is_empty()).then_some(info.genres),
        chapters: catalog.chapters,
    })?;
    if details.book_url != target.url {
        return Err(STALE.into());
    }
    Ok((session, details))
}

pub(super) fn commit(
    conn: &Connection,
    target: &Target,
    details: &LinkedDetails,
) -> Result<(), String> {
    migration::require_revision(conn, target.id, target.revision)?;
    let saved = linked::save_link(conn, details, Some(target.id))?;
    if !target.queue || saved.added == 0 {
        return Ok(());
    }
    // Preserve job generation, state, failures and exact approved selections.
    // Adding to a running/armed job would authorize unreviewed traffic.
    let busy: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=?1)",
            [target.id],
            |r| r.get(0),
        )
        .map_err(|_| STORAGE)?;
    if busy {
        return Ok(());
    }
    if let Err(error) = queue::check_capacity(conn, 1, saved.added as usize) {
        return if error == "downloads.limit" {
            Ok(())
        } else {
            Err(error)
        };
    }
    let end = saved.book.chapter_count;
    let start = end.checked_sub(saved.added).ok_or(STORAGE)?;
    queue::restore_pending(conn, target.id, &(start..end).collect::<Vec<_>>())
}
