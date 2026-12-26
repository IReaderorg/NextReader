//! Fill reviewed gaps from one stored edition. The catalog and update owner
//! stay unchanged. A remote identifier may only resolve a book already here.
pub(super) mod content;

use super::{
    by_digest, db_error, linked_digest, origin,
    provider_links::{identity, store, stored},
    table_exists,
};
use crate::{
    data::restore::legacy_digest,
    domain::{
        BookSummary,
        linked::MAX_CHAPTERS,
        migration::{
            MigrationOrigin, ProviderEdition, ProviderRecoveryDraft, ProviderRecoveryPlan,
            provider_links::{INVALID, LIMIT, STALE, fingerprint, valid_key},
            recovery::{Heading, candidates, same_kind},
        },
    },
};
use rusqlite::{Connection, OptionalExtension, params};

const DAMAGED: &str = "profile.damaged";

pub fn preview_recovery(
    db: &str,
    draft: ProviderRecoveryDraft,
) -> Result<ProviderRecoveryPlan, String> {
    store(db)?.read(|conn| Ok(prepare(conn, &draft, false)?.plan))
}

pub fn apply_recovery(
    db: &str,
    draft: ProviderRecoveryDraft,
    token: &str,
) -> Result<BookSummary, String> {
    if !valid_key(token) {
        return Err(INVALID.into());
    }
    store(db)?.write(|conn| {
        let batch = prepare(conn, &draft, true)?;
        if batch.plan.token != token {
            return Err(STALE.into());
        }
        if batch.copies.is_empty() || batch.copies.len() != batch.plan.matched as usize {
            return Err(INVALID.into());
        }
        invalidate(conn, draft.book_id, batch.revision, &batch.digest)?;
        for chapter in batch.copies {
            chapter.save(conn, draft.book_id)?;
        }
        by_digest(conn, &batch.digest).map_err(db_error)
    })
}

// Invalidate outstanding fetches. The mixed-edition marker also excludes
// these chapters from global replaceable-file cleanup.
pub(super) fn invalidate(
    conn: &Connection,
    id: u32,
    revision: u32,
    digest: &[u8],
) -> Result<(), String> {
    let changed = conn
        .execute(
            "UPDATE books SET link_revision=link_revision+1
         WHERE id=? AND link_revision=? AND digest=?",
            params![id, revision, digest],
        )
        .map_err(db_error)?;
    if changed != 1 {
        return Err(STALE.into());
    }
    Ok(())
}

struct Batch {
    plan: ProviderRecoveryPlan,
    digest: Vec<u8>,
    revision: u32,
    copies: Vec<content::CopyChapter>,
}

pub(super) fn provider_id(
    conn: &Connection,
    edition: &ProviderEdition,
) -> Result<Option<u32>, String> {
    let mut resolved = edition.local_book_id;
    if let Some(source) = &edition.source_id {
        let mut lookup = conn
            .prepare_cached("SELECT book_id FROM linked_books WHERE source_id=? AND book_url=?")
            .map_err(db_error)?;
        for url in edition.book_url.iter().chain(&edition.aliases) {
            let id: Option<u32> = lookup
                .query_row(params![source, url], |r| r.get(0))
                .optional()
                .map_err(db_error)?;
            if let Some(id) = id {
                if resolved.is_some_and(|prior| prior != id) {
                    return Err(INVALID.into());
                }
                resolved = Some(id);
            }
        }
    }
    Ok(resolved)
}

// Only a linked or historical identity survives a content change. A local
// import binds all chapter bytes into its digest and cannot be a recipient.
pub(super) fn recipient_digest(active: &MigrationOrigin) -> Result<[u8; 32], String> {
    if let (Some(source), Some(url)) = (&active.source_id, &active.book_url) {
        return Ok(linked_digest(source, url));
    }
    let source = active
        .legacy_source_id
        .as_deref()
        .ok_or(INVALID)?
        .parse::<i64>()
        .map_err(|_| DAMAGED)?;
    Ok(legacy_digest(
        source,
        active.legacy_book_key.as_deref().ok_or(DAMAGED)?,
    ))
}

pub(super) fn headings(
    conn: &Connection,
    id: u32,
    same_source: bool,
    budget: &mut usize,
) -> Result<(String, Vec<Heading>), String> {
    let (title, stored_count): (String, i64) = conn
        .query_row(
            "SELECT CASE WHEN octet_length(title)<=4096 THEN title END,chapter_count
         FROM books WHERE id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .map_err(db_error)?;
    let count = usize::try_from(stored_count).map_err(|_| DAMAGED)?;
    if !(1..=MAX_CHAPTERS).contains(&count) {
        return Err(LIMIT.into());
    }
    let mut query = conn
        .prepare_cached(
            "SELECT c.ordinal,CASE WHEN octet_length(c.title)<=4096 THEN c.title END,c.available,
                CASE WHEN ?2 AND octet_length(l.chapter_url)<=4096 THEN l.chapter_url END
         FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal)
         WHERE c.book_id=?1 ORDER BY c.ordinal LIMIT ?3",
        )
        .map_err(db_error)?;
    let mut rows = query
        .query(params![id, same_source, stored_count + 1])
        .map_err(db_error)?;
    let mut headings = Vec::with_capacity(count);
    while let Some(row) = rows.next().map_err(db_error)? {
        let ordinal: i64 = row.get(0).map_err(db_error)?;
        if usize::try_from(ordinal).map_err(|_| DAMAGED)? != headings.len() {
            return Err(DAMAGED.into());
        }
        let title: String = row.get::<_, Option<_>>(1).map_err(db_error)?.ok_or(LIMIT)?;
        let key: Option<String> = row.get(3).map_err(db_error)?;
        *budget = budget
            .checked_sub(title.len() + key.as_ref().map_or(0, String::len))
            .ok_or(LIMIT)?;
        headings.push(Heading {
            title,
            available: row.get(2).map_err(db_error)?,
            key,
        });
    }
    if headings.len() != count {
        return Err(DAMAGED.into());
    }
    Ok((title, headings))
}

pub(super) fn protect_missing(
    conn: &Connection,
    id: u32,
    rows: &mut [crate::domain::migration::MigrationRow],
) -> Result<(), String> {
    // Paused jobs also depend on this link revision. Never invalidate them.
    let pending: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM download_pending WHERE book_id=?)",
            [id],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    for row in rows {
        if content::metadata(conn, id, row)? || pending {
            content::protect(row);
        }
    }
    Ok(())
}

fn prepare(
    conn: &Connection,
    draft: &ProviderRecoveryDraft,
    retain: bool,
) -> Result<Batch, String> {
    let id = draft.book_id;
    if id == 0 || !valid_key(&draft.edition_key) {
        return Err(INVALID.into());
    }
    if !table_exists(conn, "provider_works").map_err(db_error)? {
        return Err(STALE.into());
    }
    let owner = origin(conn, id)?.ok_or(INVALID)?;
    let (digest, revision) = identity(conn, id)?;
    if digest.as_slice() != recipient_digest(&owner)?.as_slice() {
        return Err(DAMAGED.into());
    }
    if revision == u32::MAX {
        return Err(LIMIT.into());
    }
    let state = stored(conn, id)?.ok_or(STALE)?;
    let edition = state
        .editions
        .iter()
        .find(|e| e.key == draft.edition_key)
        .ok_or(STALE)?;
    let provider_book_id = provider_id(conn, edition)?.ok_or(STALE)?;
    if id == provider_book_id || !same_kind(&state, Some(&owner), &edition.kind) {
        return Err(INVALID.into());
    }
    let donor = identity(conn, provider_book_id)?;
    let other = origin(conn, provider_book_id)?;
    let other_state = stored(conn, provider_book_id)?;
    if other_state
        .as_ref()
        .is_some_and(|s| !same_kind(s, other.as_ref(), &edition.kind))
    {
        return Err(INVALID.into());
    }
    let same_source = owner.source_id.is_some()
        && other
            .as_ref()
            .is_some_and(|o| o.source_id == owner.source_id);
    let mut budget = 8 * 1024 * 1024;
    let (local_title, local) = headings(conn, id, same_source, &mut budget)?;
    let (provider_title, provider) = headings(conn, provider_book_id, same_source, &mut budget)?;
    let (mut rows, mut next_start) = candidates(draft, &local, &provider)?;
    drop(local);

    protect_missing(conn, id, &mut rows)?;
    let mut remaining = content::BUDGET;
    let mut evidence = Vec::new();
    let mut copies = Vec::new();
    let mut included = 0;
    for row in &mut rows {
        if let Some(index) = row.target_index {
            match content::load(
                conn,
                id,
                row.index,
                provider_book_id,
                index,
                &mut remaining,
                revision == 0 && owner.legacy_source_id.is_some(),
            )? {
                content::Candidate::PageFull => {
                    // This bounded page is full. Resume at the unconsumed row.
                    next_start = Some(row.index);
                    break;
                }
                content::Candidate::Protected => content::protect(row),
                content::Candidate::Copy(copy) => {
                    let heading = &provider[index as usize];
                    evidence.push((row.index, &heading.title, &heading.key, copy.hash()));
                    if retain {
                        copies.push(copy);
                    }
                }
            }
        }
        included += 1;
    }
    rows.truncate(included);
    let matched = evidence.len() as u32;
    let token = fingerprint(
        b"nextreader/provider-recovery/v1\0",
        &(
            draft,
            (&digest, revision, &owner, &state, &local_title),
            (
                provider_book_id,
                donor,
                &other,
                &other_state,
                &provider_title,
            ),
            &rows,
            &evidence,
            next_start,
        ),
    )?;
    Ok(Batch {
        plan: ProviderRecoveryPlan {
            provider_book_id,
            provider_title,
            token,
            matched,
            unmatched: rows.len() as u32 - matched,
            rows,
            next_start,
        },
        digest,
        revision,
        copies,
    })
}
