//! An explicit category reset never touches books or reading state. The undo
//! record is local and is superseded by a new category or filing preference.
use super::{CONFLICT, FULL, default_in, insert, list_in, order::MAX_GROUPS};
use crate::{
    data::{
        backup::MAX_MEMBERSHIPS,
        sqlite::{SqliteLibrary, db_error},
    },
    domain::{
        category_rules::{CategoryResetReview, CategoryRuleRecord},
        hex_digest,
    },
};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

const MAX_BYTES: usize = 16 * 1024 * 1024;

#[derive(Serialize, Deserialize)]
struct Snapshot {
    names: Vec<(u32, String)>,
    assignments: Vec<(u32, u32)>,
    rules: Vec<CategoryRuleRecord>,
    default: i64,
    prompts: Vec<u32>,
    // IDs may get reused. A replacement book must never inherit an old filing.
    books: Vec<(u32, String)>,
    // Omit defaults so an existing v38 snapshot still hashes identically.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    positions: Vec<(u32, i64)>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    show_empty: Option<bool>,
}

fn read<T>(
    conn: &Connection,
    sql: &str,
    max: usize,
    map: fn(&Row<'_>) -> rusqlite::Result<T>,
) -> Result<Vec<T>, String> {
    let mut statement = conn.prepare(sql).map_err(db_error)?;
    let mut output = Vec::new();
    for row in statement.query_map([], map).map_err(db_error)? {
        if output.len() == max {
            return Err(FULL.into());
        }
        output.push(row.map_err(db_error)?);
    }
    Ok(output)
}

fn snapshot(conn: &Connection) -> Result<Snapshot, String> {
    let bytes: i64 = conn
        .query_row(
            "SELECT coalesce(sum(octet_length(name)),0) FROM categories",
            [],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    if bytes > 2 * 1024 * 1024 {
        return Err(FULL.into());
    }
    Ok(Snapshot {
        positions: read(
            conn,
            "SELECT category_id,position FROM category_order ORDER BY position",
            MAX_GROUPS,
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?,
        show_empty: conn
            .query_row(
                "SELECT show_empty FROM category_display WHERE singleton=1",
                [],
                |row| row.get(0),
            )
            .optional()
            .map_err(db_error)?,
        names: read(
            conn,
            "SELECT id,name FROM categories ORDER BY id",
            MAX_GROUPS,
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?,
        assignments: read(
            conn,
            "SELECT book_id,category_id FROM membership ORDER BY book_id,category_id",
            MAX_MEMBERSHIPS,
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?,
        rules: list_in(conn)?,
        default: default_in(conn)?.id,
        prompts: read(
            conn,
            "SELECT book_id FROM category_prompts ORDER BY book_id",
            MAX_GROUPS,
            |r| r.get(0),
        )?,
        books: read(
            conn,
            "SELECT id,hex(digest) FROM books WHERE id IN
             (SELECT book_id FROM membership UNION SELECT book_id FROM category_prompts)
             ORDER BY id",
            MAX_GROUPS,
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?,
    })
}

fn encode(saved: &Snapshot) -> Result<Vec<u8>, String> {
    let bytes = serde_json::to_vec(saved).map_err(|_| FULL)?;
    if bytes.len() > MAX_BYTES {
        return Err(FULL.into());
    }
    Ok(bytes)
}

fn revision(bytes: &[u8], undo: bool) -> String {
    let mut hash = Sha256::new();
    hash.update(b"category-reset-v1");
    hash.update([u8::from(undo)]);
    hash.update(bytes);
    hex_digest(&hash.finalize())
}

fn recovery(conn: &Connection) -> Result<Option<Vec<u8>>, String> {
    let saved: Option<(Vec<u8>, String)> = conn
        .query_row(
            "SELECT snapshot,revision FROM category_recovery WHERE singleton=1
         AND length(snapshot) BETWEEN 1 AND ?1",
            [MAX_BYTES as i64],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(db_error)?;
    match saved {
        Some((data, hash)) if revision(&data, false) == hash => Ok(Some(data)),
        Some(_) => Err(CONFLICT.into()),
        None => Ok(None),
    }
}

pub fn preview(db: &str) -> Result<CategoryResetReview, String> {
    let mut library = SqliteLibrary::open_existing(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let (saved, bytes, undo) = if let Some(data) = recovery(&tx)? {
        (
            serde_json::from_slice::<Snapshot>(&data).map_err(|_| CONFLICT)?,
            data,
            true,
        )
    } else {
        let saved = snapshot(&tx)?;
        let bytes = encode(&saved)?;
        (saved, bytes, false)
    };
    Ok(CategoryResetReview {
        categories: saved.names.len() as u32,
        assignments: saved.assignments.len() as u32,
        rules: saved.rules.len() as u32,
        has_default: saved.default != 0,
        undo,
        preview_id: revision(&bytes, undo),
    })
}

fn restore(conn: &Connection, bytes: &[u8]) -> Result<(), String> {
    let occupied: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM categories) OR EXISTS(SELECT 1 FROM default_category)",
            [],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    if occupied {
        return Err(CONFLICT.into());
    }
    let saved = serde_json::from_slice::<Snapshot>(bytes).map_err(|_| CONFLICT)?;
    let mut categories = conn
        .prepare("INSERT INTO categories(id,name) VALUES(?1,?2)")
        .map_err(db_error)?;
    for (id, name) in saved.names {
        categories.execute(params![id, name]).map_err(db_error)?;
    }
    for (id, position) in saved.positions {
        conn.prepare_cached("INSERT INTO category_order(category_id,position) VALUES(?1,?2)")
            .map_err(db_error)?
            .execute(params![id, position])
            .map_err(|_| CONFLICT)?;
    }
    if let Some(show) = saved.show_empty {
        conn.execute(
            "INSERT INTO category_display(singleton,show_empty) VALUES(1,?1)",
            [show],
        )
        .map_err(|_| CONFLICT)?;
    }
    let mut file = conn
        .prepare("INSERT INTO membership(book_id,category_id) VALUES(?1,?2)")
        .map_err(db_error)?;
    for (book, category) in saved.assignments {
        file.execute([book, category]).map_err(|_| CONFLICT)?;
    }
    for entry in saved.rules {
        insert(conn, &entry)?;
    }
    if saved.default != 0 {
        conn.execute(
            "INSERT INTO default_category(singleton,category_id) VALUES(1,?1)",
            [(saved.default > 0).then_some(saved.default)],
        )
        .map_err(db_error)?;
        for book in saved.prompts {
            conn.prepare_cached("INSERT INTO category_prompts(book_id) VALUES(?1)")
                .map_err(db_error)?
                .execute([book])
                .map_err(|_| CONFLICT)?;
        }
    }
    // Check the exact linkage, including book digests, before allowing the
    // transaction to commit. A failed undo keeps the recovery record.
    if encode(&snapshot(conn)?)? != bytes {
        return Err(CONFLICT.into());
    }
    Ok(())
}

pub fn apply(db: &str, preview_id: &str, undo: bool) -> Result<(), String> {
    if preview_id.len() != 64 {
        return Err(CONFLICT.into());
    }
    let mut library = SqliteLibrary::open_existing(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    if undo {
        let bytes = recovery(&tx)?.ok_or(CONFLICT)?;
        if revision(&bytes, true) != preview_id {
            return Err(CONFLICT.into());
        }
        restore(&tx, &bytes)?;
        tx.execute("DELETE FROM category_recovery", [])
            .map_err(db_error)?;
    } else {
        let saved = snapshot(&tx)?;
        if saved.names.is_empty() && saved.default == 0 {
            return Err(CONFLICT.into());
        }
        let bytes = encode(&saved)?;
        if revision(&bytes, false) != preview_id {
            return Err(CONFLICT.into());
        }
        tx.execute(
            "INSERT INTO category_recovery(singleton,snapshot,revision) VALUES(1,?1,?2)",
            params![bytes, preview_id],
        )
        .map_err(db_error)?;
        tx.execute("DELETE FROM default_category", [])
            .map_err(db_error)?;
        tx.execute("DELETE FROM category_display", [])
            .map_err(db_error)?;
        tx.execute("DELETE FROM categories", []).map_err(db_error)?;
    }
    tx.commit().map_err(db_error)
}
