//! Exact chapter evidence for visits retained while a duplicate book lacks a chapter.
//! Deleting the book drops this evidence, leaving only numeric reading activity.
use crate::data::{
    linked::linked_digest,
    restore::{legacy_digest, table_exists},
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

pub(in crate::data) type Token = [u8; 32];

pub(in crate::data) fn find(
    conn: &Connection,
    session: &str,
) -> rusqlite::Result<Option<(u32, Token)>> {
    conn.prepare_cached("SELECT book_id,identity FROM reading_pending_chapters WHERE session_id=?")?
        .query_row([session], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()
}

/// The parent digest already separates legacy and linked source namespaces.
pub(in crate::data) fn token(parent: Token, chapter: &str) -> Token {
    Sha256::new()
        .chain_update(b"nextreader/reading-chapter/v1\0")
        .chain_update(parent)
        .chain_update((chapter.len() as u64).to_be_bytes())
        .chain_update(chapter.as_bytes())
        .finalize()
        .into()
}

// Build one lookup per affected book, never one full scan per session.
pub(in crate::data) fn index(conn: &Connection, id: u32) -> rusqlite::Result<HashMap<Token, u32>> {
    let mut keys = HashMap::new();
    let mut add = |parent: Token, sql: &str| -> rusqlite::Result<()> {
        let mut query = conn.prepare_cached(sql)?;
        let mut rows = query.query([id])?;
        while let Some(row) = rows.next()? {
            let ordinal: u32 = row.get(0)?;
            let chapter = row.get_ref(1)?.as_str()?;
            if ordinal >= 100_000 || keys.insert(token(parent, chapter), ordinal).is_some() {
                return Err(rusqlite::Error::InvalidQuery);
            }
        }
        Ok(())
    };
    if let Some(parent) = conn
        .prepare_cached("SELECT source_id,book_url FROM linked_books WHERE book_id=?")?
        .query_row([id], |row| {
            Ok(linked_digest(
                &row.get::<_, String>(0)?,
                &row.get::<_, String>(1)?,
            ))
        })
        .optional()?
    {
        add(
            parent,
            "SELECT ordinal,chapter_url FROM linked_chapters WHERE book_id=?",
        )?;
    }
    if table_exists(conn, "legacy_books")?
        && let Some(parent) = conn
            .prepare_cached("SELECT source_id,book_key FROM legacy_books WHERE book_id=?")?
            .query_row([id], |row| {
                Ok(legacy_digest(row.get(0)?, &row.get::<_, String>(1)?))
            })
            .optional()?
    {
        add(
            parent,
            "SELECT ordinal,chapter_key FROM legacy_chapters WHERE book_id=?",
        )?;
    }
    Ok(keys)
}

/// Run inside the catalog writer's transaction. No elapsed time or completion
/// credit changes on attachment, including on an equal-time replay.
pub(in crate::data) fn attach(conn: &Connection, id: u32) -> rusqlite::Result<()> {
    let pending: bool = conn
        .prepare_cached("SELECT EXISTS(SELECT 1 FROM reading_pending_chapters WHERE book_id=?)")?
        .query_row([id], |row| row.get(0))?;
    if !pending {
        return Ok(());
    }
    let keys = index(conn, id)?;
    let mut query = conn
        .prepare_cached("SELECT DISTINCT identity FROM reading_pending_chapters WHERE book_id=?")?;
    let mut rows = query.query([id])?;
    let mut matched = Vec::new();
    while let Some(row) = rows.next()? {
        let identity: Token = row.get(0)?;
        if let Some(&ordinal) = keys.get(&identity) {
            matched.push((identity, ordinal));
        }
    }
    drop(rows);
    for (identity, ordinal) in matched {
        conn.prepare_cached(
            "UPDATE reading_sessions SET book_id=?1, ordinal=?2 WHERE book_id IS NULL AND session_id IN
             (SELECT session_id FROM reading_pending_chapters WHERE book_id=?1 AND identity=?3)",
        )?.execute(params![id,ordinal,identity])?;
        conn.prepare_cached("DELETE FROM reading_pending_chapters WHERE book_id=? AND identity=?")?
            .execute(params![id, identity])?;
    }
    Ok(())
}
