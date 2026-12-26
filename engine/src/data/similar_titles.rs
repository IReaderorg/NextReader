//! Offline similarity across the current library. No provider requests or cover loads.
use super::{
    local::details::{MAX_GENRES_JSON, legacy_genres},
    restore::table_exists,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::similar_titles::{SimilarQuery, Similarity, valid_genres};
use rusqlite::{Connection, OptionalExtension, params};
use std::cmp::Reverse;
use std::collections::{BTreeSet, HashSet};

pub(super) fn upgrade(conn: &Connection) -> Result<(), String> {
    for table in ["linked_books", "migration_undo"] {
        let present = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM pragma_table_info(?1)
             WHERE name='genres_json' AND upper(type)='TEXT'
             AND [notnull]=0 AND dflt_value IS NULL)",
                [table],
                |r| r.get::<_, bool>(0),
            )
            .map_err(db_error)?;
        if !present {
            conn.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN genres_json TEXT;"))
                .map_err(db_error)?;
        }
    }
    Ok(())
}

pub(super) fn save_genres(
    conn: &Connection,
    id: u32,
    values: Option<&[String]>,
) -> Result<(), String> {
    let Some(genres) = values else { return Ok(()) };
    if !valid_genres(genres) {
        return Err("similar.invalid".into());
    }
    let encoded = serde_json::to_string(genres).map_err(|_| "similar.invalid")?;
    conn.execute(
        "UPDATE linked_books SET genres_json=?1 WHERE book_id=?2 AND genres_json IS NOT ?1",
        params![encoded, id],
    )
    .map_err(db_error)?;
    Ok(())
}

pub(super) fn decode(raw: Option<String>) -> rusqlite::Result<Option<Vec<String>>> {
    let Some(value) = raw else { return Ok(None) };
    if value.len() <= 800_000
        && let Ok(genres) = serde_json::from_str::<Vec<String>>(&value)
        && valid_genres(&genres)
    {
        return Ok(Some(genres));
    }
    Err(rusqlite::Error::InvalidQuery)
}

// Match the import owner's 48 KiB record and 32 subject limits. SQLite
// evaluates this lookup only for unlinked books in a genre search. Entire
// descriptions never cross into the ranking loop. An empty local list still
// takes precedence over legacy metadata. Only a missing row returns NULL.
const IMPORTED_GENRES: &str = "(
    SELECT coalesce(CASE WHEN typeof(d.data)='text' AND octet_length(d.data) BETWEEN 1 AND 49152
           THEN CASE WHEN json_valid(d.data)
           THEN CASE WHEN json_array_length(d.data,'$.genres') BETWEEN 1 AND 32
           THEN json_extract(d.data,'$.genres') END END END, '[]')
    FROM imported_book_details d WHERE d.book_id=b.id
)";

pub(super) fn imported_genres_sql(conn: &Connection) -> Result<String, String> {
    if table_exists(conn, "legacy_books").map_err(db_error)? {
        Ok(format!(
            "coalesce({IMPORTED_GENRES}, (
                SELECT legacy_genres FROM legacy_books WHERE book_id=b.id
                AND typeof(legacy_genres)='text'
                AND octet_length(legacy_genres) BETWEEN 1 AND {MAX_GENRES_JSON}
            ))"
        ))
    } else {
        Ok(IMPORTED_GENRES.to_owned())
    }
}

fn imported_genres(raw: Option<String>) -> Option<Vec<String>> {
    legacy_genres(raw.as_deref()?).ok()
}

pub fn find(db: &str, mut query: SimilarQuery) -> Result<Vec<u32>, String> {
    query.validate()?;
    let visible: HashSet<_> = query.visible_sources.iter().map(String::as_str).collect();
    if query
        .source_id
        .as_deref()
        .is_some_and(|id| !visible.contains(id))
    {
        return Ok(Vec::new());
    }
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection().transaction().map_err(db_error)?;
    let imported = if query.mode == "genre" {
        imported_genres_sql(&conn)?
    } else {
        "NULL".to_owned()
    };
    if query.mode == "genre" && query.genres.is_empty() {
        let Some(id) = query.book_id.filter(|_| query.source_id.is_none()) else {
            return Ok(Vec::new());
        };
        let raw = conn
            .query_row(
                &format!(
                    "SELECT {imported} FROM books b WHERE b.id=?1
                     AND NOT EXISTS(SELECT 1 FROM linked_books WHERE book_id=b.id)"
                ),
                [id],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()
            .map_err(db_error)?;
        let Some(genres) = imported_genres(raw.flatten()) else {
            return Ok(Vec::new());
        };
        query.genres = genres;
    }
    let score = Similarity::new(&query);
    let mut statement = conn
        .prepare(&format!(
            "SELECT b.id, l.source_id, CASE WHEN ?1='name' THEN b.title END,
            CASE WHEN ?1<>'genre' THEN NULL
                 WHEN l.book_id IS NULL THEN {imported}
                 WHEN octet_length(l.genres_json)<=800000 THEN l.genres_json END,
            CASE WHEN ?1='category' THEN (
                SELECT count(*) FROM membership a JOIN membership c USING(category_id)
                WHERE a.book_id=?2 AND c.book_id=b.id
            ) ELSE 0 END
         FROM books b LEFT JOIN linked_books l ON l.book_id=b.id
         WHERE b.id IS NOT ?2 AND octet_length(b.title)<=4096
           AND (?3='all' OR (?3='same' AND l.source_id IS ?4)
                 OR (?3='other' AND l.source_id IS NOT ?4))
           AND (?1<>'genre' OR l.book_id IS NULL OR l.genres_json IS NOT NULL)"
        ))
        .map_err(db_error)?;
    let mut rows = statement
        .query(params![
            query.mode,
            query.book_id,
            query.scope,
            query.source_id
        ])
        .map_err(db_error)?;
    let mut top = BTreeSet::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        let source: Option<String> = row.get(1).map_err(db_error)?;
        if source.as_deref().is_some_and(|id| !visible.contains(id)) {
            continue;
        }
        let matched: usize = match query.mode.as_str() {
            "category" => {
                let count = row.get::<_, i64>(4).map_err(db_error)?;
                usize::try_from(count)
                    .map_err(|_| db_error(rusqlite::Error::IntegralValueOutOfRange(4, count)))?
            }
            "genre" => {
                let raw = row.get(3).map_err(db_error)?;
                let genres = if source.is_some() {
                    decode(raw).map_err(db_error)?
                } else {
                    imported_genres(raw)
                };
                let Some(genres) = genres else { continue };
                score.genre(&genres)
            }
            _ => score.name(&row.get::<_, String>(2).map_err(db_error)?),
        };
        if matched != 0 {
            top.insert((Reverse(matched), row.get::<_, u32>(0).map_err(db_error)?));
            if top.len() > query.limit as usize {
                top.pop_last();
            }
        }
    }
    Ok(top.into_iter().map(|(_, id)| id).collect())
}
