//! Offline similarity across the current library. No provider requests or cover loads.
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::similar_titles::{SimilarQuery, Similarity, valid_genres};
use rusqlite::{Connection, params};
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

pub fn find(db: &str, query: SimilarQuery) -> Result<Vec<u32>, String> {
    query.validate()?;
    let visible: HashSet<_> = query.visible_sources.iter().map(String::as_str).collect();
    if query
        .source_id
        .as_deref()
        .is_some_and(|id| !visible.contains(id))
    {
        return Ok(Vec::new());
    }
    let score = Similarity::new(&query);
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection();
    let mut statement = conn
        .prepare(
            "SELECT b.id, l.source_id, b.title,
            CASE WHEN ?1='genre' AND octet_length(l.genres_json)<=800000 THEN l.genres_json END,
            CASE WHEN ?1='category' THEN (
                SELECT count(*) FROM membership a JOIN membership c USING(category_id)
                WHERE a.book_id=?2 AND c.book_id=b.id
            ) ELSE 0 END
         FROM books b LEFT JOIN linked_books l ON l.book_id=b.id
         WHERE b.id IS NOT ?2 AND octet_length(b.title)<=4096
           AND (?3='all' OR (?3='same' AND l.source_id IS ?4)
                 OR (?3='other' AND l.source_id IS NOT ?4))
           AND (?1<>'genre' OR l.genres_json IS NOT NULL)",
        )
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
            "genre" => match decode(row.get(3).map_err(db_error)?).map_err(db_error)? {
                Some(genres) => score.genre(&genres),
                None => continue,
            },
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
