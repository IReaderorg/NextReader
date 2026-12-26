//! Optional v17 footer. Numeric SQLite IDs are meaningful only in the source
//! archive. Bind each retained ID to its verified book frame before remapping.
use super::{
    BackupBook, Entry, Frames, INVALID, LIMIT, MIB, Record, RestoreNotice, RestoreNoticeKind,
    RestoreReport, db_error, existing_book, table_exists,
};
use crate::data::migration::provider_links as store;
use crate::domain::migration::{
    ProviderState,
    provider_links::{MAX_PROFILE_BYTES, validate_stored},
};
use prost::Message;
use rusqlite::{Connection, params};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};

const MAX_PROFILES: usize = 8 * MIB;

#[derive(Message)]
struct Reference {
    #[prost(uint32, tag = "1")]
    original_id: u32,
    #[prost(bytes = "vec", tag = "2")]
    digest: Vec<u8>,
    #[prost(bytes = "vec", tag = "3")]
    profile: Vec<u8>,
}

impl Record for Reference {
    const MAX_BYTES: usize = MAX_PROFILE_BYTES + 64;
}

pub(super) fn present(conn: &Connection) -> Result<bool, String> {
    if !table_exists(conn, "provider_editions").map_err(db_error)? {
        return Ok(false);
    }
    conn.query_row("SELECT EXISTS(SELECT 1 FROM provider_editions)", [], |r| {
        r.get(0)
    })
    .map_err(db_error)
}

pub(super) fn write(conn: &Connection, out: &mut Frames<impl Write>) -> Result<(), String> {
    // Match write_snapshot's book order. A target with no profile of its own
    // still needs an original-ID record to support forward references.
    let mut list = conn
        .prepare(
            "SELECT id,digest,EXISTS(SELECT 1 FROM provider_editions e WHERE e.book_id=b.id)
         FROM books b ORDER BY id",
        )
        .map_err(db_error)?;
    let mut rows = list.query([]).map_err(db_error)?;
    let mut remaining = MAX_PROFILES;
    let mut ids = HashSet::new();
    let mut targets = HashSet::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        let id = row.get::<_, u32>(0).map_err(db_error)?;
        if id == 0 || !ids.insert(id) {
            return Err(INVALID.into());
        }
        let profile = if row.get::<_, bool>(2).map_err(db_error)? {
            let state = store::stored(conn, id)?.ok_or(INVALID)?;
            targets.extend(state.editions.iter().filter_map(|e| e.local_book_id));
            let bytes = serde_json::to_vec(&state).map_err(|_| INVALID)?;
            remaining = remaining.checked_sub(bytes.len()).ok_or(LIMIT)?;
            bytes
        } else {
            Vec::new()
        };
        out.put(&Reference {
            original_id: id,
            digest: row.get(1).map_err(db_error)?,
            profile,
        })?;
    }
    if !targets.is_subset(&ids) {
        return Err(INVALID.into());
    }
    Ok(())
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    books: &[Entry],
) -> Result<Vec<ProviderState>, String> {
    let mut indexes = HashMap::new();
    let mut keys = HashSet::new();
    let mut profiles = Vec::new();
    let mut remaining = MAX_PROFILES;
    let mut previous = 0;
    for (index, entry) in books.iter().enumerate() {
        let item: Reference = frames.get()?;
        if item.original_id <= previous || item.digest != entry.book.digest {
            return Err(INVALID.into());
        }
        previous = item.original_id;
        indexes.insert(item.original_id, index as u32 + 1);
        if item.profile.is_empty() {
            continue;
        }
        if item.profile.len() > MAX_PROFILE_BYTES {
            return Err(LIMIT.into());
        }
        remaining = remaining.checked_sub(item.profile.len()).ok_or(LIMIT)?;
        let state: ProviderState = serde_json::from_slice(&item.profile).map_err(|_| INVALID)?;
        if state.book_id != item.original_id
            || state.editions.is_empty()
            || !keys.insert(state.work_key.clone())
        {
            return Err(INVALID.into());
        }
        validate_stored(&state).map_err(|_| INVALID)?;
        profiles.push(state);
    }
    if profiles.is_empty() {
        return Err(INVALID.into());
    }

    // From here on every ID is a one-based archive position, never a row ID.
    let position = |id| indexes.get(&id).copied().ok_or(INVALID);
    for state in &mut profiles {
        state.book_id = position(state.book_id)?;
        for edition in &mut state.editions {
            edition.local_book_id = edition.local_book_id.map(position).transpose()?;
        }
    }
    Ok(profiles)
}

fn entry(books: &[Entry], position: u32) -> Result<&BackupBook, String> {
    let index = position.checked_sub(1).ok_or(INVALID)? as usize;
    Ok(&books.get(index).ok_or(INVALID)?.book)
}

pub(super) fn plan(
    conn: &Connection,
    books: &[Entry],
    profiles: Vec<ProviderState>,
) -> Result<Vec<ProviderState>, String> {
    if profiles.is_empty() {
        return Ok(profiles);
    }
    let has_books = table_exists(conn, "books").map_err(db_error)?;
    let legacy = table_exists(conn, "legacy_books").map_err(db_error)?;
    let links = table_exists(conn, "provider_works").map_err(db_error)?;
    let mut accepted = Vec::new();
    let mut checked = HashSet::new();
    for state in profiles {
        let owner = entry(books, state.book_id)?;
        if existing_book(conn, owner, legacy, has_books)
            .map_err(db_error)?
            .is_some()
        {
            // A duplicate keeps all local choices, including an empty set.
            continue;
        }
        if links
            && conn
                .prepare_cached("SELECT EXISTS(SELECT 1 FROM provider_works WHERE work_key=?)")
                .map_err(db_error)?
                .query_row([&state.work_key], |r| r.get::<_, bool>(0))
                .map_err(db_error)?
        {
            return Err(INVALID.into());
        }
        for position in state.editions.iter().filter_map(|e| e.local_book_id) {
            if !checked.insert(position) {
                continue;
            }
            // A legacy key may already point at a replaced provider. Do not
            // silently reinterpret that row as the file named in the backup.
            let target = entry(books, position)?;
            if let Some(id) = existing_book(conn, target, legacy, has_books).map_err(db_error)?
                && !conn
                    .prepare_cached("SELECT EXISTS(SELECT 1 FROM books WHERE id=? AND digest=?)")
                    .map_err(db_error)?
                    .query_row(params![id, target.digest], |r| r.get::<_, bool>(0))
                    .map_err(db_error)?
            {
                return Err(INVALID.into());
            }
        }
        accepted.push(state);
    }
    Ok(accepted)
}

pub(super) fn merge(
    conn: &Connection,
    profiles: Vec<ProviderState>,
    resolved: &[Option<u32>],
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    let count = profiles
        .iter()
        .map(|state| state.editions.len() as u32)
        .sum::<u32>();
    if count > 0 {
        report
            .warnings
            .push(RestoreNotice::new(RestoreNoticeKind::ProviderLinks, count));
    }
    if !apply {
        return Ok(());
    }
    let destination = |position: u32| {
        let index = position.checked_sub(1).ok_or(INVALID)? as usize;
        resolved.get(index).copied().flatten().ok_or(INVALID)
    };
    for mut state in profiles {
        state.book_id = destination(state.book_id)?;
        // A receiving library owns its review sequence. A carried revision
        // must never authorize a stale pending edit on this device.
        state.revision = 1;
        for edition in &mut state.editions {
            edition.local_book_id = edition.local_book_id.map(destination).transpose()?;
        }
        store::write(conn, &state)?;
    }
    Ok(())
}
