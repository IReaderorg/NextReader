//! Foreground gap recovery from an explicitly linked, non-local edition.
//! Never register the donor or persist its chapter URLs in the recipient.
mod source;

use super::{
    MigrationStore, by_digest, db_error, origin,
    provider_links::{identity, store, stored},
    recovery::{
        self, content::save_online, headings, protect_missing, provider_id, recipient_digest,
    },
    table_exists,
};
use crate::{
    data::wasm_sources::{WasmSourceSelection, jobs, source_guard},
    domain::{
        BookSummary,
        migration::{
            ProviderOnlineApproval, ProviderOnlinePlan, ProviderRecoveryDraft,
            provider_links::{INVALID, LIMIT, STALE, fingerprint, valid_key},
            recovery::{candidates, same_kind},
        },
    },
};
use rusqlite::Connection;
use source::Source;
use std::collections::HashSet;

const DENIED: &str = "source.permission";
const MAX_SELECTED: usize = 8;

#[derive(PartialEq, Eq)]
struct Recipient {
    digest: Vec<u8>,
    revision: u32,
    binding: String,
    book_url: String,
    same_source: bool,
}

fn recipient(
    conn: &Connection,
    draft: &ProviderRecoveryDraft,
    selection: &WasmSourceSelection,
) -> Result<Recipient, String> {
    let id = draft.book_id;
    if id == 0 || !valid_key(&draft.edition_key) || draft.choices.len() > 32 {
        return Err(INVALID.into());
    }
    if !table_exists(conn, "provider_works").map_err(db_error)? {
        return Err(STALE.into());
    }
    let owner = origin(conn, id)?.ok_or(INVALID)?;
    let primary = owner.source_id.as_deref().ok_or(INVALID)?;
    let (digest, revision) = identity(conn, id)?;
    if digest.as_slice() != recipient_digest(&owner)?.as_slice() {
        return Err("profile.damaged".into());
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
    if edition.source_id.as_ref() != Some(&selection.source_id)
        || !same_kind(&state, Some(&owner), &edition.kind)
        || provider_id(conn, edition)?.is_some()
    {
        return Err(DENIED.into());
    }
    Ok(Recipient {
        binding: fingerprint(
            b"nextreader/provider-online/recipient/v1\0",
            &(id, &digest, revision, &owner, &state),
        )?,
        digest,
        revision,
        book_url: edition.book_url.clone().ok_or(INVALID)?,
        same_source: primary == selection.source_id,
    })
}

struct Review<'a> {
    store: MigrationStore,
    draft: ProviderRecoveryDraft,
    recipient: Recipient,
    target: String,
    source: Source<'a>,
}

impl<'a> Review<'a> {
    fn open(
        db: &str,
        dir: &'a str,
        selection: &'a WasmSourceSelection,
        draft: ProviderRecoveryDraft,
        operation_id: &str,
        consent: bool,
        expected: Option<&str>,
    ) -> Result<Self, String> {
        if !consent {
            return Err(DENIED.into());
        }
        source::validate(dir, selection)?;
        let store = store(db)?;
        let recipient = store.read(|conn| recipient(conn, &draft, selection))?;
        // A provider can retain its edition key after an address change.
        // Check the reviewed target before contacting it, then check the
        // catalog fingerprint again before fetching any chapter.
        let target = fingerprint(
            b"nextreader/provider-online/target/v1\0",
            &(db, dir, selection, &draft, &recipient.binding),
        )?;
        if expected.is_some_and(|token| !token.starts_with(&target)) {
            return Err(STALE.into());
        }
        let source = Source::open(dir, selection, operation_id, &recipient.book_url)?;
        Ok(Self {
            store,
            draft,
            recipient,
            target,
            source,
        })
    }

    fn check_recipient(&self, conn: &Connection) -> Result<(), String> {
        if self.recipient != recipient(conn, &self.draft, self.source.selection)? {
            return Err(STALE.into());
        }
        Ok(())
    }

    fn plan(&self, conn: &Connection) -> Result<ProviderOnlinePlan, String> {
        self.source.check(false)?;
        self.check_recipient(conn)?;
        let id = self.draft.book_id;
        let mut budget = 8 * 1024 * 1024;
        let (title, local) = headings(conn, id, self.recipient.same_source, &mut budget)?;
        let remote = &self.source.headings;
        let (mut rows, next_start) = candidates(&self.draft, &local, remote)?;
        protect_missing(conn, id, &mut rows)?;
        let snapshot = fingerprint(
            b"nextreader/provider-online/review/v1\0",
            &(&self.target, &self.source.binding, title, &rows, next_start),
        )?;
        let target_titles = rows
            .iter()
            .map(|row| {
                row.target_index
                    .map(|i| remote[i as usize].title.clone())
                    .unwrap_or_default()
            })
            .collect();
        let matched = rows.iter().filter(|row| row.target_index.is_some()).count() as u32;
        self.source.check(false)?;
        Ok(ProviderOnlinePlan {
            provider_title: self.source.title.clone(),
            token: format!("{}{snapshot}", self.target),
            target_titles,
            target_count: remote.len() as u32,
            matched,
            unmatched: rows.len() as u32 - matched,
            rows,
            next_start,
        })
    }

    fn preview(&self) -> Result<ProviderOnlinePlan, String> {
        let _guard = source_guard();
        self.store.read(|conn| self.plan(conn))
    }
}

pub fn preview(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    draft: ProviderRecoveryDraft,
    operation_id: &str,
    consent: bool,
) -> Result<ProviderOnlinePlan, String> {
    Review::open(db, dir, selection, draft, operation_id, consent, None)?.preview()
}

pub fn apply(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    draft: ProviderRecoveryDraft,
    operation_id: &str,
    approval: ProviderOnlineApproval,
) -> Result<BookSummary, String> {
    if approval.indices.is_empty()
        || approval
            .token
            .split_at_checked(64)
            .is_none_or(|(target, snapshot)| !valid_key(target) || !valid_key(snapshot))
    {
        return Err(INVALID.into());
    }
    if approval.indices.len() > MAX_SELECTED {
        return Err(LIMIT.into());
    }
    let selected: HashSet<_> = approval.indices.iter().copied().collect();
    if selected.len() != approval.indices.len() {
        return Err(INVALID.into());
    }
    let review = Review::open(
        db,
        dir,
        selection,
        draft,
        operation_id,
        approval.consent,
        Some(&approval.token),
    )?;
    let plan = review.preview()?;
    if plan.token != approval.token {
        return Err(STALE.into());
    }
    // Validate the entire selection before requesting even the first body.
    let targets: Vec<_> = plan
        .rows
        .iter()
        .filter(|row| selected.contains(&row.index))
        .filter_map(|row| Some((row.index, row.target_index?)))
        .collect();
    if targets.len() != selected.len() {
        return Err(INVALID.into());
    }
    let copies = review.source.fetch(targets, || {
        review.store.read(|conn| review.check_recipient(conn))
    })?;
    let _guard = source_guard();
    review.source.check(true)?;
    review.store.write(|conn| {
        if review.plan(conn)?.token != approval.token {
            return Err(STALE.into());
        }
        let id = review.draft.book_id;
        let snapshot = &review.recipient;
        recovery::invalidate(conn, id, snapshot.revision, &snapshot.digest)?;
        for (index, chapter) in copies {
            review.source.job.current()?;
            save_online(conn, id, index, chapter)?;
        }
        let book = by_digest(conn, &snapshot.digest).map_err(db_error)?;
        review.source.check(false)?;
        Ok(book)
    })
}

pub fn cancel(
    dir: &str,
    selection: &WasmSourceSelection,
    operation_id: &str,
) -> Result<(), String> {
    source::validate(dir, selection)?;
    jobs::cancel(dir, selection, operation_id)
}
