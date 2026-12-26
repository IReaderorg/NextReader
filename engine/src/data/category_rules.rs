//! Category-rule persistence and explicit membership updates.
use super::{
    feature_preferences,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::category_rules::{
    BookFacts, CategoryEntry, CategoryOverview, CategoryRuleKind, CategoryRuleRecord, MAX_RULES,
    MAX_TIMESTAMP, RuleApplication, RuleSet, SmartCounts, trim, validate_id,
};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Deserializer};
use sha2::Sha256;
use std::time::{SystemTime, UNIX_EPOCH};

mod application;
pub use application::{apply_reviewed, review_application};
pub mod order;
pub mod reset;

pub(super) const FEATURE_KEY: &str = "categoryRules.v1";
const CONFLICT: &str = "categoryRule.conflict";
const FULL: &str = "categoryRule.full";

fn record(row: &Row<'_>) -> rusqlite::Result<CategoryRuleRecord> {
    let key: String = row.get(2)?;
    let kind = CategoryRuleKind::from_key(&key).ok_or_else(|| {
        rusqlite::Error::FromSqlConversionFailure(
            2,
            rusqlite::types::Type::Text,
            "Unsupported category rule.".into(),
        )
    })?;
    Ok(CategoryRuleRecord {
        id: row.get(0)?,
        category_id: row.get(1)?,
        kind,
        value: row.get(3)?,
        enabled: row.get(4)?,
        updated_at_ms: row.get(5)?,
    })
}

pub(crate) fn list_in(conn: &Connection) -> Result<Vec<CategoryRuleRecord>, String> {
    rules_in(conn, 0, (MAX_RULES + 1) as u32)
}

pub(super) fn rules_in(
    conn: &Connection,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryRuleRecord>, String> {
    let mut statement = conn
        .prepare(
            "SELECT id,category_id,kind,value,enabled,updated_at_ms FROM category_rules
         ORDER BY ordinal LIMIT ?1 OFFSET ?2",
        )
        .map_err(db_error)?;
    let rows = statement
        .query_map([limit, offset], record)
        .map_err(db_error)?;
    let mut records = Vec::new();
    for row in rows {
        if records.len() == MAX_RULES {
            return Err(FULL.into());
        }
        records.push(row.map_err(db_error)?);
    }
    Ok(records)
}

pub(super) fn categories_in(
    conn: &Connection,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryEntry>, String> {
    let sort = order::sort(conn)?;
    conn.prepare(&format!(
        "SELECT c.id,c.name,count(m.book_id),count(*) FILTER (WHERE m.book_id=?1)
         FROM categories c LEFT JOIN membership m ON m.category_id=c.id
         GROUP BY c.id ORDER BY {sort} LIMIT ?2 OFFSET ?3"
    ))
    .map_err(db_error)?
    .query_map(params![book_id, limit, offset], |row| {
        Ok(CategoryEntry {
            id: row.get(0)?,
            name: row.get(1)?,
            member_count: row.get(2)?,
            checked: row.get(3)?,
        })
    })
    .map_err(db_error)?
    .collect::<rusqlite::Result<_>>()
    .map_err(db_error)
}

/// Counts, membership of the selected book, and rule order must agree even
/// when another client is filing books while the sheet opens.
pub fn overview(db: &str, book_id: Option<u32>) -> Result<CategoryOverview, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let categories = categories_in(&tx, book_id, 0, u32::MAX)?;
    let rules = list_in(&tx)?;
    let smart = tx
        .query_row(
            "WITH flags AS MATERIALIZED (
             SELECT b.chapter_count,b.favorite,
               (SELECT count(*) FROM chapters WHERE book_id=b.id AND was_read=0) AS unread,
               EXISTS(SELECT 1 FROM chapters WHERE book_id=b.id AND available=1) AS offline,
               NOT EXISTS(SELECT 1 FROM membership WHERE book_id=b.id) AS uncategorized
             FROM books b
         )
         SELECT count(*) FILTER (WHERE unread>0 AND unread<chapter_count),
                count(*) FILTER (WHERE unread>0),
                count(*) FILTER (WHERE offline),
                count(*) FILTER (WHERE chapter_count>0 AND unread=0),
                count(*) FILTER (WHERE favorite),
                count(*) FILTER (WHERE uncategorized)
         FROM flags",
            [],
            |r| {
                Ok(SmartCounts {
                    in_progress: r.get(0)?,
                    unread: r.get(1)?,
                    downloaded: r.get(2)?,
                    finished: r.get(3)?,
                    favorites: r.get(4)?,
                    uncategorized: r.get(5)?,
                })
            },
        )
        .map_err(db_error)?;
    tx.commit().map_err(db_error)?;
    Ok(CategoryOverview {
        categories,
        rules,
        smart,
    })
}

pub(crate) fn count_in(conn: &Connection) -> Result<u32, String> {
    conn.prepare_cached("SELECT count(*) FROM category_rules")
        .map_err(db_error)?
        .query_row([], |row| row.get(0))
        .map_err(db_error)
}

fn insert(conn: &Connection, entry: &CategoryRuleRecord) -> Result<(), String> {
    conn.prepare_cached(
        "INSERT INTO category_rules(id,category_id,kind,value,enabled,updated_at_ms)
         VALUES(?1,?2,?3,?4,?5,?6)",
    )
    .map_err(db_error)?
    .execute(params![
        entry.id,
        entry.category_id,
        entry.kind.key(),
        entry.value,
        entry.enabled,
        entry.updated_at_ms
    ])
    .map_err(db_error)?;
    Ok(())
}

fn update(conn: &Connection, entry: &CategoryRuleRecord, prior: i64) -> Result<(), String> {
    let changed = conn
        .prepare_cached(
            "UPDATE category_rules SET kind=?3,value=?4,enabled=?5,updated_at_ms=?6
         WHERE id=?1 AND category_id=?2 AND updated_at_ms=?7",
        )
        .map_err(db_error)?
        .execute(params![
            entry.id,
            entry.category_id,
            entry.kind.key(),
            entry.value,
            entry.enabled,
            entry.updated_at_ms,
            prior
        ])
        .map_err(db_error)?;
    if changed != 1 {
        return Err(CONFLICT.into());
    }
    Ok(())
}

pub fn save(db: &str, mut entry: CategoryRuleRecord) -> Result<CategoryRuleRecord, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let prior = entry.updated_at_ms;
    let create = entry.id.is_empty();
    if create {
        if prior != 0 {
            return Err(CONFLICT.into());
        }
        if count_in(&tx)? >= MAX_RULES as u32 {
            return Err(FULL.into());
        }
        entry.id = tx
            .query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))
            .map_err(db_error)?;
    }
    if !(0..MAX_TIMESTAMP).contains(&prior) {
        return Err(CONFLICT.into());
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "Invalid system time.")?;
    entry.updated_at_ms = i64::try_from(now.as_millis())
        .map_err(|_| "Invalid system time.")?
        .max(prior + 1);
    entry.value = trim(&entry.value).to_owned();
    entry.validate()?;
    if create {
        insert(&tx, &entry)?;
    } else {
        update(&tx, &entry, prior)?;
    }
    feature_preferences::mark_active(&tx, FEATURE_KEY)?;
    tx.commit().map_err(db_error)?;
    Ok(entry)
}

pub fn delete(db: &str, id: &str, updated_at_ms: i64) -> Result<(), String> {
    validate_id(id)?;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let changed = tx
        .execute(
            "DELETE FROM category_rules WHERE id=?1 AND updated_at_ms=?2",
            params![id, updated_at_ms],
        )
        .map_err(db_error)?;
    if changed != 1 {
        return Err(CONFLICT.into());
    }
    feature_preferences::mark_active(&tx, FEATURE_KEY)?;
    tx.commit().map_err(db_error)
}

/// The restore caller owns the transaction and marks the collection active.
/// An ID collision with a different category cannot move a local rule.
pub(crate) fn upsert_if_newer(
    conn: &Connection,
    entry: &CategoryRuleRecord,
) -> Result<bool, String> {
    entry.validate()?;
    let prior = conn
        .prepare_cached("SELECT category_id,updated_at_ms FROM category_rules WHERE id=?")
        .map_err(db_error)?
        .query_row([&entry.id], |row| {
            Ok((row.get::<_, u32>(0)?, row.get::<_, i64>(1)?))
        })
        .optional()
        .map_err(db_error)?;
    if let Some((category, revision)) = prior {
        if entry.category_id != category || entry.updated_at_ms <= revision {
            return Ok(false);
        }
        update(conn, entry, revision)?;
    } else {
        if count_in(conn)? >= MAX_RULES as u32 {
            return Err(FULL.into());
        }
        insert(conn, entry)?;
    }
    Ok(true)
}

// 400 pairs stay within SQLite's historical 999-parameter default. Only the
// placeholders vary, and all values are bound. Full chunks reuse a statement.
const PAIRS_PER_BATCH: usize = 400;
const UNASSIGNED: &str = "NOT EXISTS(
    SELECT 1 FROM membership WHERE book_id=c.book_id AND category_id=c.category_id)";

fn assign_matches(
    conn: &Connection,
    pairs: &mut Vec<u32>,
    remaining: &mut usize,
    preview: bool,
    revision: Option<&mut Sha256>,
) -> Result<(), String> {
    if pairs.is_empty() {
        return Ok(());
    }
    let values = std::iter::repeat_n("(?,?)", pairs.len() / 2)
        .collect::<Vec<_>>()
        .join(",");
    let reviewed = revision
        .map(|hash| application::missing(conn, &values, pairs, hash))
        .transpose()?;
    // A prior successful preview could only have fit within the available
    // capacity. A replay exceeding it means the snapshot has changed.
    if !preview && reviewed.is_some_and(|missing| missing > *remaining) {
        return Err(CONFLICT.into());
    }
    let params = rusqlite::params_from_iter(pairs.iter());
    let added = match (preview, reviewed) {
        (true, Some(missing)) => missing,
        (false, Some(0)) => 0,
        // RuleSet yields each (book, category) once. A read-only count
        // therefore matches INSERT ... ON CONFLICT even across batches.
        (true, None) => conn
            .prepare_cached(&format!(
                "WITH candidates(book_id,category_id) AS (VALUES {values})
             SELECT count(*) FROM candidates c WHERE {UNASSIGNED}"
            ))
            .map_err(db_error)?
            .query_row(params, |r| r.get::<_, u32>(0))
            .map_err(db_error)? as usize,
        (false, _) => conn
            .prepare_cached(&format!(
                "INSERT INTO membership(book_id,category_id) VALUES {values}
             ON CONFLICT(book_id,category_id) DO NOTHING"
            ))
            .map_err(db_error)?
            .execute(params)
            .map_err(db_error)?,
    };
    if reviewed.is_some_and(|missing| missing != added) {
        return Err(CONFLICT.into());
    }
    *remaining = remaining
        .checked_sub(added)
        .ok_or("categoryRule.membershipLimit")?;
    pairs.clear();
    Ok(())
}

pub fn apply(db: &str) -> Result<RuleApplication, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let result = evaluate_in(&tx, false)?;
    tx.commit().map_err(db_error)?;
    Ok(result)
}

pub(super) fn evaluate_in(tx: &Connection, preview: bool) -> Result<RuleApplication, String> {
    let rules = RuleSet::compile(list_in(tx)?)?;
    evaluate_rules(tx, &rules, preview, None)
}

fn evaluate_rules(
    tx: &Connection,
    rules: &RuleSet,
    preview: bool,
    mut revision: Option<&mut Sha256>,
) -> Result<RuleApplication, String> {
    if rules.count() == 0 {
        return Ok(RuleApplication::default());
    }
    let existing: u32 = tx
        .query_row("SELECT count(*) FROM membership", [], |r| r.get(0))
        .map_err(db_error)?;
    let capacity = super::backup::MAX_MEMBERSHIPS.saturating_sub(existing as usize);
    let mut remaining = capacity;
    // The explicit finished rule follows the saved progress, unlike the
    // built-in Finished category which uses individual chapter read flags.
    {
        let mut statement=tx.prepare(
            "SELECT id,CASE WHEN ?1 THEN title ELSE '' END,CASE WHEN ?2 THEN author ELSE '' END,
                    chapter_count,chapter+progress>=chapter_count,favorite,
                    CASE WHEN ?3 THEN EXISTS(
                      SELECT 1 FROM chapters WHERE book_id=books.id AND available=1
                    ) ELSE 0 END
             FROM books ORDER BY id"
        ).map_err(db_error)?;
        let rows = statement
            .query_map(
                params![rules.titles, rules.authors, rules.downloads],
                |row| {
                    Ok((
                        row.get::<_, u32>(0)?,
                        BookFacts {
                            title: row.get::<_, String>(1)?.to_lowercase(),
                            author: row.get::<_, String>(2)?.to_lowercase(),
                            chapter_count: row.get(3)?,
                            finished: row.get(4)?,
                            favorite: row.get(5)?,
                            downloaded: row.get(6)?,
                        },
                    ))
                },
            )
            .map_err(db_error)?;
        let mut pairs = Vec::with_capacity(PAIRS_PER_BATCH * 2);
        for row in rows {
            let (book_id, book) = row.map_err(db_error)?;
            for category_id in rules.categories(&book) {
                pairs.extend([book_id, category_id]);
                if pairs.len() == PAIRS_PER_BATCH * 2 {
                    assign_matches(
                        tx,
                        &mut pairs,
                        &mut remaining,
                        preview,
                        revision.as_deref_mut(),
                    )?;
                }
            }
        }
        assign_matches(tx, &mut pairs, &mut remaining, preview, revision)?;
    }
    Ok(RuleApplication {
        assigned: (capacity - remaining) as u32,
        rules_evaluated: rules.count(),
    })
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LegacyRule {
    id: String,
    category_id: u32,
    kind: CategoryRuleKind,
    #[serde(default)]
    value: String,
    enabled: Option<bool>,
}

/// Called inside the same transaction that retires the list preference.
/// Keep readable siblings in order. Never retarget an orphan or a duplicate.
pub(super) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    if raw.len() > super::kv::MAX_LEGACY_BYTES {
        return Ok(false);
    }
    let mut parser = serde_json::Deserializer::from_str(raw);
    let Ok(rows) = parser.deserialize_seq(feature_preferences::LegacyRows) else {
        return Ok(false);
    };
    if parser.end().is_err() {
        return Ok(false);
    }
    let mut known = conn
        .prepare("SELECT 1 FROM categories WHERE id=?")
        .map_err(db_error)?;
    let mut exists = conn
        .prepare("SELECT 1 FROM category_rules WHERE id=?")
        .map_err(db_error)?;
    let mut count = count_in(conn)? as usize;
    let mut complete = true;
    for raw in rows {
        // Allow all 1,152 UTF-16 units to use six-byte JSON escapes.
        if raw.get().len() > 8 * 1024 || count >= MAX_RULES {
            complete = false;
            continue;
        }
        let Ok(old) = serde_json::from_str::<LegacyRule>(raw.get()) else {
            complete = false;
            continue;
        };
        let rule = CategoryRuleRecord {
            id: old.id,
            category_id: old.category_id,
            kind: old.kind,
            value: old.value,
            enabled: old.enabled.unwrap_or(true),
            updated_at_ms: 0,
        };
        if rule.validate().is_err()
            || !known.exists([rule.category_id]).map_err(db_error)?
            || exists.exists([&rule.id]).map_err(db_error)?
        {
            complete = false;
            continue;
        }
        insert(conn, &rule)?;
        count += 1;
    }
    Ok(complete)
}

use crate::domain::category_rules::DefaultCategory;

fn default_in(conn: &Connection) -> Result<DefaultCategory, String> {
    Ok(conn
        .query_row(
            "SELECT coalesce(d.category_id,-1), coalesce(c.name,'') FROM default_category d
         LEFT JOIN categories c ON c.id=d.category_id WHERE d.singleton=1",
            [],
            |row| {
                Ok(DefaultCategory {
                    id: row.get(0)?,
                    name: row.get(1)?,
                })
            },
        )
        .optional()
        .map_err(db_error)?
        .unwrap_or(DefaultCategory {
            id: 0,
            name: String::new(),
        }))
}

pub fn default_category(db: &str) -> Result<DefaultCategory, String> {
    default_in(SqliteLibrary::open(db)?.connection())
}

pub fn choose_default(db: &str, expected: i64, choice: i64) -> Result<DefaultCategory, String> {
    if !(-1..=i64::from(u32::MAX)).contains(&choice) {
        return Err(CONFLICT.into());
    }
    let mut store = SqliteLibrary::open(db)?;
    let tx = store
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let current = default_in(&tx)?;
    if current.id != expected {
        return Err(CONFLICT.into());
    }
    if current.id == choice {
        return Ok(current);
    }
    tx.execute("DELETE FROM default_category WHERE singleton=1", [])
        .map_err(db_error)?;
    if choice != 0 {
        tx.execute(
            "INSERT INTO default_category(singleton, category_id) VALUES(1,?1)",
            [(choice > 0).then_some(choice)],
        )
        .map_err(|_| CONFLICT)?;
    }
    let next = default_in(&tx)?;
    tx.commit().map_err(db_error)?;
    Ok(next)
}

fn file_new(conn: &Connection, book: i64, category: i64) -> Result<(), String> {
    let count: i64 = conn
        .query_row("SELECT count(*) FROM membership", [], |row| row.get(0))
        .map_err(db_error)?;
    if count >= super::backup::MAX_MEMBERSHIPS as i64 {
        return Err("categoryRule.membershipLimit".into());
    }
    conn.execute(
        "INSERT INTO membership(book_id,category_id) VALUES(?1,?2) ON CONFLICT DO NOTHING",
        params![book, category],
    )
    .map_err(|_| CONFLICT)?;
    Ok(())
}

/// Only fresh imports and explicit additions enter here, in the caller's
/// transaction. A restore or duplicate keeps its existing memberships.
pub(super) fn file_on_add(conn: &Connection, book: i64) -> Result<(), String> {
    match default_in(conn)?.id {
        0 => Ok(()),
        -1 => {
            conn.execute(
                "INSERT INTO category_prompts(book_id) SELECT ?1 WHERE EXISTS(SELECT 1 FROM categories)",
                [book],
            ).map_err(db_error)?;
            Ok(())
        }
        id => file_new(conn, book, id),
    }
}

pub fn pending_choice(db: &str, book: u32) -> Result<bool, String> {
    SqliteLibrary::open(db)?
        .connection()
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM category_prompts WHERE book_id=?1)",
            [book],
            |row| row.get(0),
        )
        .map_err(db_error)
}

fn check_batch(books: &[u32]) -> Result<(), String> {
    if books.len() > 50 || crate::domain::shelf::validate(books).is_err() {
        return Err(CONFLICT.into());
    }
    Ok(())
}

/// Keep the import order. Duplicates already in the library and books filed
/// by a default category do not normally have a prompt.
pub fn pending_batch(db: &str, books: Vec<u32>) -> Result<Vec<u32>, String> {
    check_batch(&books)?;
    let mut store = SqliteLibrary::open_existing(db)?;
    let tx = store.connection().transaction().map_err(db_error)?;
    let mut pending = Vec::new();
    {
        let mut prompt = tx
            .prepare("SELECT 1 FROM category_prompts WHERE book_id=?1")
            .map_err(db_error)?;
        for book in books {
            if prompt.exists([book]).map_err(db_error)? {
                pending.push(book);
            }
        }
    }
    tx.commit().map_err(db_error)?;
    Ok(pending)
}

fn finish_in(conn: &Connection, books: &[u32], category: Option<u32>) -> Result<(), String> {
    let mut dismiss = conn
        .prepare("DELETE FROM category_prompts WHERE book_id=?1")
        .map_err(db_error)?;
    for &book in books {
        if dismiss.execute([book]).map_err(db_error)? != 1 {
            return Err(CONFLICT.into());
        }
        if let Some(id) = category {
            file_new(conn, i64::from(book), i64::from(id))?;
        }
    }
    Ok(())
}

pub fn finish_choice(db: &str, book: u32, category: Option<u32>) -> Result<(), String> {
    let mut store = SqliteLibrary::open(db)?;
    let tx = store
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    finish_in(&tx, &[book], category)?;
    tx.commit().map_err(db_error)
}

/// File or dismiss exactly the reviewed prompts. A changed destination or
/// a missing prompt rolls back the entire choice, leaving the imports intact.
pub fn finish_batch(
    db: &str,
    books: Vec<u32>,
    category: Option<u32>,
    expected_name: Option<String>,
) -> Result<(), String> {
    check_batch(&books)?;
    let mut store = SqliteLibrary::open_existing(db)?;
    let tx = store
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    match (category, expected_name) {
        (None, None) => {}
        // Imported categories can have longer names than newly created ones.
        (Some(id), Some(name)) if id != 0 && name.len() <= 64 * 1024 && !name.trim().is_empty() => {
            let matches = tx
                .prepare("SELECT 1 FROM categories WHERE id=?1 AND name=?2 COLLATE BINARY")
                .map_err(db_error)?
                .exists(params![id, name])
                .map_err(db_error)?;
            if !matches {
                return Err(CONFLICT.into());
            }
        }
        _ => return Err(CONFLICT.into()),
    }
    finish_in(&tx, &books, category)?;
    tx.commit().map_err(db_error)
}
