//! Reviewed filing hashes only the changes proposed by the existing evaluator.
//! Both the preview and the in-transaction replay use the same ordering.
use super::{CONFLICT, FULL, UNASSIGNED, evaluate_rules, list_in, order::MAX_GROUPS};
use crate::{
    data::{
        collection_page::{STORAGE, read, storage},
        sqlite::SqliteLibrary,
    },
    domain::{
        category_rules::{CategoryApplicationReview, CategoryEntry, RuleApplication, RuleSet},
        hex_digest,
    },
};
use rusqlite::{Connection, TransactionBehavior, params_from_iter};
use serde::Serialize;
use sha2::{Digest, Sha256};

pub fn review_application(db: &str) -> Result<CategoryApplicationReview, String> {
    read(db, |conn| evaluate(conn, true))
}

pub fn apply_reviewed(db: &str, preview_id: &str) -> Result<RuleApplication, String> {
    if preview_id.len() != 64
        || !preview_id
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err(CONFLICT.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    // Inserts stay provisional until the exact set, including book identities,
    // has been replayed. A stale review rolls back all batches together.
    let current = evaluate(&tx, false).map_err(|error| {
        if error.starts_with("categoryRule.") || error.starts_with("collection.") {
            error
        } else {
            STORAGE.into()
        }
    })?;
    if current.preview_id != preview_id {
        return Err(CONFLICT.into());
    }
    tx.commit().map_err(storage)?;
    Ok(RuleApplication {
        assigned: current.assigned,
        rules_evaluated: current.rules.len() as u32,
    })
}

fn evaluate(conn: &Connection, preview: bool) -> Result<CategoryApplicationReview, String> {
    let mut records = list_in(conn)?;
    records.retain(|rule| rule.enabled);
    let rules = RuleSet::compile_records(&records)?;
    let categories = if records.is_empty() {
        Vec::new()
    } else {
        targets(conn)?
    };
    let mut hash = Sha256::new();
    hash.update(b"category-application-v1");
    stamp(&mut hash, &records)?;
    stamp(&mut hash, &categories)?;
    let result = evaluate_rules(conn, &rules, preview, Some(&mut hash))?;
    hash.update(result.assigned.to_le_bytes());
    Ok(CategoryApplicationReview {
        preview_id: hex_digest(&hash.finalize()),
        assigned: result.assigned,
        rules: records,
        categories,
    })
}

fn stamp(hash: &mut Sha256, rows: &[impl Serialize]) -> Result<(), String> {
    hash.update((rows.len() as u32).to_le_bytes());
    let mut buffer = Vec::new();
    for row in rows {
        buffer.clear();
        serde_json::to_writer(&mut buffer, row).map_err(|_| FULL)?;
        hash.update((buffer.len() as u32).to_le_bytes());
        hash.update(&buffer);
    }
    Ok(())
}

fn targets(conn: &Connection) -> Result<Vec<CategoryEntry>, String> {
    // Count each target once, including empty groups with several rules.
    let mut statement = conn
        .prepare(
            "SELECT c.id,c.name,t.members
             FROM (
                SELECT r.category_id,count(m.book_id) AS members
                FROM (SELECT DISTINCT category_id FROM category_rules WHERE enabled=1) r
                LEFT JOIN membership m ON m.category_id=r.category_id
                GROUP BY r.category_id
             ) t LEFT JOIN categories c ON c.id=t.category_id
             ORDER BY t.category_id LIMIT ?1",
        )
        .map_err(storage)?;
    let mut rows = statement
        .query([(MAX_GROUPS + 1) as u32])
        .map_err(storage)?;
    let mut result = Vec::new();
    // Same total name budget as a category recovery snapshot.
    let mut remaining = 2 * 1024 * 1024usize;
    while let Some(row) = rows.next().map_err(storage)? {
        if result.len() == MAX_GROUPS {
            return Err(FULL.into());
        }
        let id = row
            .get::<_, Option<u32>>(0)
            .map_err(storage)?
            .ok_or(CONFLICT)?;
        let name = row
            .get_ref(1)
            .map_err(storage)?
            .as_str()
            .map_err(|_| FULL)?;
        remaining = remaining.checked_sub(name.len()).ok_or(FULL)?;
        result.push(CategoryEntry {
            id,
            name: name.to_owned(),
            member_count: row.get(2).map_err(storage)?,
            checked: false,
        });
    }
    Ok(result)
}

pub(super) fn missing(
    conn: &Connection,
    values: &str,
    pairs: &[u32],
    hash: &mut Sha256,
) -> Result<usize, String> {
    // Never materialize the full membership list. Books are visited in ID
    // order and categories in ascending order, even across batch boundaries.
    let mut statement = conn
        .prepare_cached(&format!(
            "WITH candidates(book_id,category_id) AS (VALUES {values})
             SELECT c.book_id,c.category_id,CAST(b.digest AS BLOB)
             FROM candidates c JOIN books b ON b.id=c.book_id
             WHERE {UNASSIGNED} ORDER BY c.book_id,c.category_id"
        ))
        .map_err(storage)?;
    let mut rows = statement.query(params_from_iter(pairs)).map_err(storage)?;
    let mut count = 0;
    while let Some(row) = rows.next().map_err(storage)? {
        let digest = row
            .get_ref(2)
            .map_err(storage)?
            .as_blob()
            .map_err(|_| CONFLICT)?;
        hash.update(row.get::<_, u32>(0).map_err(storage)?.to_le_bytes());
        hash.update(row.get::<_, u32>(1).map_err(storage)?.to_le_bytes());
        hash.update((digest.len() as u32).to_le_bytes());
        hash.update(digest);
        count += 1;
    }
    Ok(count)
}
