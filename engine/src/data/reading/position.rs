//! Optimistic updates to one book's resume position. Reading never creates
//! history. An unsuccessful comparison returns the winner without writing.
use super::super::{
    collection_page::{MISSING, STORAGE, read, storage},
    sqlite::{SqliteLibrary, write_position},
};
use crate::domain::{
    PositionUpdate, ReaderPosition, collection_page::INVALID, hex_digest, valid_position_revision,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use sha2::{Digest, Sha256};

pub(super) fn current(conn: &Connection, id: u32) -> Result<ReaderPosition, String> {
    // Bind to identity, source replacement, current position, and the visit
    // affected by clearing history. Do not copy headings, content or URLs.
    let position = conn
        .prepare_cached(
            "SELECT b.digest,b.link_revision,b.chapter_count,b.chapter,b.progress,b.last_read,
                c.visited_at,c.was_read
         FROM books b JOIN chapters c ON c.book_id=b.id AND c.ordinal=b.chapter
         WHERE b.id=? AND length(b.digest)=32",
        )
        .map_err(storage)?
        .query_row(
            [id],
            |row| {
                let digest = row.get_ref(0)?.as_blob()?;
                let link_revision: u32 = row.get(1)?;
                let chapter_count = row.get(2)?;
                let chapter: u32 = row.get(3)?;
                let progress: f64 = row.get(4)?;
                let last_read: f64 = row.get(5)?;
                let visited_at: f64 = row.get(6)?;
                let was_read: bool = row.get(7)?;
                let stamp = Sha256::new()
                    .chain_update(b"nextreader/position/v1\0")
                    .chain_update(id.to_be_bytes())
                    .chain_update(digest)
                    .chain_update(link_revision.to_be_bytes())
                    .chain_update(chapter.to_be_bytes())
                    .chain_update(progress.to_be_bytes())
                    .chain_update(last_read.to_be_bytes())
                    .chain_update(visited_at.to_be_bytes())
                    .chain_update([u8::from(was_read)])
                    .finalize();
                Ok(ReaderPosition {
                    chapter,
                    chapter_count,
                    progress,
                    last_read,
                    revision: hex_digest(&stamp),
                })
            },
        )
        .optional()
        .map_err(storage)?
        .ok_or(MISSING)?;
    if position.chapter >= position.chapter_count
        || !position.last_read.is_finite()
        || !(0.0..=1.0).contains(&position.progress)
    {
        return Err(STORAGE.into());
    }
    Ok(position)
}

pub(crate) fn load(db: &str, id: u32) -> Result<ReaderPosition, String> {
    if id == 0 {
        return Err(INVALID.into());
    }
    read(db, |conn| current(conn, id))
}

pub(crate) fn save(
    db: &str,
    id: u32,
    index: u32,
    progress: f64,
    expected_revision: &str,
) -> Result<PositionUpdate, String> {
    if id == 0 || !valid_position_revision(expected_revision) || !(0.0..=1.0).contains(&progress) {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    let before = current(&tx, id)?;
    if before.revision != expected_revision {
        return Ok(PositionUpdate {
            saved: false,
            current: before,
        });
    }
    if index >= before.chapter_count {
        return Err(INVALID.into());
    }
    if write_position(&tx, id, index, progress).map_err(storage)? != 1 {
        return Err("collection.unavailable".into());
    }
    // Read back trigger-generated activity and the exact database timestamp.
    let after = current(&tx, id)?;
    tx.commit().map_err(storage)?;
    Ok(PositionUpdate {
        saved: true,
        current: after,
    })
}

#[test]
fn revisiting_the_same_fraction_does_not_restore_an_old_revision() {
    let mut library = SqliteLibrary::open(":memory:").expect("memory");
    let conn = library.connection();
    conn.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count)
         VALUES(1,zeroblob(32),'T','A',1);
         INSERT INTO chapters(book_id,ordinal,title,body) VALUES(1,0,'One','Text');",
    )
    .expect("one readable chapter");
    let visit = |fraction| {
        assert_eq!(write_position(conn, 1, 0, fraction).expect("save"), 1);
        current(conn, 1).expect("read")
    };
    let mut revisions = std::collections::HashSet::new();
    for _ in 0..32 {
        // Multiple visits can fit inside SQLite's single millisecond clock tick.
        for fraction in [0.25, 0.75, 0.25] {
            let saved = visit(fraction);
            assert!(revisions.insert(saved.revision), "reused position revision");
            let stamp: f64 = conn
                .query_row("SELECT visited_at FROM chapters", [], |row| row.get(0))
                .expect("history");
            assert_eq!(stamp, saved.last_read);
        }
    }
}
