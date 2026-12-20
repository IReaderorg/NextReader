//! The reviewed state is a comparison token, never a permission grant.
//! Re-read that state under the same write lock as the existing filing code.
use crate::{
    data::{
        backup::MAX_MEMBERSHIPS,
        collection_page::{STORAGE, read, storage},
        shelf_query::{STALE, placeholders, selection_in},
        sqlite::SqliteLibrary,
    },
    domain::{
        collection_page::{INVALID, LIMIT, MAX_BOOK_METADATA_BYTES},
        hex_digest,
        shelf::{Filing, FilingPurpose, FilingReview, has_changes, validate},
    },
};
use rusqlite::{Connection, TransactionBehavior, params_from_iter};
use sha2::{Digest, Sha256};

// Match the portable library envelope for each list. Also cap the total
// metadata processed while the writer holds the selection for comparison.
const MAX_IDS: usize = 10_000;
const MAX_LABEL_BYTES: usize = 64 * 1024;
const MAX_METADATA: usize = 16 * 1024 * 1024;

fn selection(ids: &[u32]) -> Result<Vec<u32>, String> {
    if ids.len() > MAX_IDS {
        return Err(LIMIT.into());
    }
    validate(ids).map_err(|_| INVALID)?;
    let mut sorted = ids.to_vec();
    sorted.sort_unstable();
    Ok(sorted)
}

fn field(digest: &mut Sha256, value: &[u8]) {
    digest.update((value.len() as u64).to_be_bytes());
    digest.update(value);
}

fn inspect(
    conn: &Connection,
    db: &str,
    books: &[u32],
    purpose: FilingPurpose,
) -> Result<FilingReview, String> {
    let unfile = purpose == FilingPurpose::Unfile;
    let mut digest = Sha256::new()
        .chain_update(b"nextreader/shelf/filing/v1\0")
        .chain_update([u8::from(unfile)]);
    let path = std::path::absolute(db).map_err(|_| STORAGE)?;
    field(&mut digest, path.as_os_str().as_encoded_bytes());

    // Bound the existing category-list query before it sorts and collects.
    let (n, largest, total): (i64, i64, i64) = conn
        .query_row(
            "SELECT count(*),coalesce(max(bytes),0),coalesce(sum(bytes),0) FROM
         (SELECT octet_length(name) AS bytes FROM categories LIMIT ?)",
            [MAX_IDS as i64 + 1],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .map_err(storage)?;
    if n > MAX_IDS as i64 || largest > MAX_LABEL_BYTES as i64 || total > MAX_METADATA as i64 {
        return Err(LIMIT.into());
    }
    let mut remaining = MAX_METADATA - usize::try_from(total).map_err(|_| STORAGE)?;
    // Identity and visible labels change on substitution. Activity, chapter
    // flags and downloads are independent and are never overwritten here.
    for chunk in books.chunks(400) {
        let sql = format!(
            "SELECT id,CASE WHEN octet_length(digest)=32 THEN digest END,link_revision,
             CASE WHEN octet_length(title)+octet_length(author)<={MAX_BOOK_METADATA_BYTES} THEN title END,
             CASE WHEN octet_length(title)+octet_length(author)<={MAX_BOOK_METADATA_BYTES} THEN author END,
             favorite FROM books WHERE id IN ({}) ORDER BY id", placeholders(chunk.len()));
        let mut statement = conn.prepare_cached(&sql).map_err(storage)?;
        let mut rows = statement.query(params_from_iter(chunk)).map_err(storage)?;
        for &id in chunk {
            let row = rows.next().map_err(storage)?.ok_or(STALE)?;
            if row.get::<_, u32>(0).map_err(storage)? != id {
                return Err(STALE.into());
            }
            digest.update(b"B");
            digest.update(id.to_be_bytes());
            digest.update(
                row.get_ref(1)
                    .map_err(storage)?
                    .as_blob()
                    .map_err(|_| STORAGE)?,
            );
            digest.update(row.get::<_, u32>(2).map_err(storage)?.to_be_bytes());
            for col in [3, 4] {
                let value = row
                    .get_ref(col)
                    .map_err(storage)?
                    .as_str()
                    .map_err(|_| LIMIT)?;
                remaining = remaining.checked_sub(value.len()).ok_or(LIMIT)?;
                field(&mut digest, value.as_bytes());
            }
            if unfile {
                digest.update([row.get::<_, u8>(5).map_err(storage)?]);
            }
        }
    }
    let mut pairs = 0;
    let mut categories = selection_in(conn, books, |book, category| {
        if pairs == MAX_MEMBERSHIPS {
            return Err(LIMIT.into());
        }
        pairs += 1;
        digest.update(b"M");
        digest.update(book.to_be_bytes());
        digest.update(category.to_be_bytes());
        Ok(())
    })
    .map_err(|error| match error.as_str() {
        STALE | LIMIT => error,
        _ => STORAGE.into(),
    })?;
    // A category editor includes unchecked labels. Unfile concerns only
    // membership that will be cleared, never other books in those categories.
    if unfile {
        categories.retain(|entry| entry.member_count != 0);
    }
    if categories
        .iter()
        .map(|entry| entry.member_count as usize)
        .sum::<usize>()
        != pairs
    {
        return Err(STORAGE.into());
    }
    for category in &categories {
        digest.update(b"C");
        digest.update(category.id.to_be_bytes());
        field(&mut digest, category.name.as_bytes());
    }
    Ok(FilingReview {
        categories,
        revision: hex_digest(&digest.finalize()),
    })
}

pub fn review_filing(
    db: &str,
    ids: &[u32],
    purpose: FilingPurpose,
) -> Result<FilingReview, String> {
    let books = selection(ids)?;
    read(db, |conn| inspect(conn, db, &books, purpose))
}

pub fn file_checked(db: &str, ids: &[u32], edit: Filing<'_>, expected: &str) -> Result<(), String> {
    if expected.len() != 64
        || !expected
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err(INVALID.into());
    }
    let books = selection(ids)?;
    let purpose = match &edit {
        Filing::Change { added, removed } => {
            let n = added.len().saturating_add(removed.len());
            if n > MAX_IDS || n * books.len() > MAX_MEMBERSHIPS {
                return Err(LIMIT.into());
            }
            FilingPurpose::Change
        }
        Filing::Unfile => FilingPurpose::Unfile,
    };
    let changed = has_changes(&edit).map_err(|_| INVALID)?;
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    if inspect(&tx, db, &books, purpose)?.revision != expected {
        return Err(STALE.into());
    }
    if changed && !super::file_in(&tx, &books, edit).map_err(storage)? {
        return Err(INVALID.into());
    }
    tx.commit().map_err(storage)
}
