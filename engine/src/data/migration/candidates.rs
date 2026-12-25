//! Local source grouping. A listing never grants migration or network access.
use super::{MigrationStore, db_error};
use crate::domain::{
    linked::validate_source_id,
    migration::{MigrationCandidates, MigrationGroup},
};
use rusqlite::params;

const PAGE: usize = 64;
const MAX_GROUPS: usize = 2048;
const INVALID: &str = "migration.invalid";
const LIMIT: &str = "migration.limit";

pub fn candidates(
    db: &str,
    source: Option<&str>,
    after: u32,
    query: &str,
) -> Result<MigrationCandidates, String> {
    if db.is_empty() || query.len() > 512 || query.chars().any(char::is_control) {
        return Err(INVALID.into());
    }
    let search = query.trim().to_lowercase();
    if let Some(id) = source {
        validate_source_id(id).map_err(|_| INVALID)?;
    } else if after != 0 || !search.is_empty() {
        return Err(INVALID.into());
    }
    MigrationStore(db.to_owned()).read(|conn| {
        let mut result = MigrationCandidates::default();
        let Some(id) = source else {
            let mut list = conn
                .prepare(
                    "SELECT source_id,count(*) FROM linked_books GROUP BY source_id
                 ORDER BY source_id LIMIT ?1",
                )
                .map_err(db_error)?;
            let rows = list
                .query_map([(MAX_GROUPS + 1) as u32], |r| {
                    Ok(MigrationGroup {
                        source_id: r.get(0)?,
                        count: r.get(1)?,
                    })
                })
                .map_err(db_error)?;
            for row in rows {
                if result.groups.len() >= MAX_GROUPS {
                    return Err(LIMIT.into());
                }
                let group = row.map_err(db_error)?;
                validate_source_id(&group.source_id).map_err(|_| INVALID)?;
                result.groups.push(group);
            }
            return Ok(result);
        };
        // SQLite's built-in lower() only folds ASCII. Fetch titles lazily
        // for explicit searches and stop after the first page-sized window.
        let mut list = conn
            .prepare(
                "SELECT l.book_id, CASE WHEN ?3 THEN b.title END, CASE WHEN ?3 THEN b.author END
             FROM linked_books l JOIN books b ON b.id=l.book_id
             WHERE l.source_id=?1 AND l.book_id>?2 ORDER BY l.book_id",
            )
            .map_err(db_error)?;
        let mut rows = list
            .query(params![id, after, !search.is_empty()])
            .map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            if !search.is_empty()
                && !row
                    .get::<_, String>(1)
                    .map_err(db_error)?
                    .to_lowercase()
                    .contains(&search)
                && !row
                    .get::<_, String>(2)
                    .map_err(db_error)?
                    .to_lowercase()
                    .contains(&search)
            {
                continue;
            }
            if result.ids.len() == PAGE {
                result.more = true;
                break;
            }
            result.ids.push(row.get(0).map_err(db_error)?);
        }
        Ok(result)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::sqlite::SqliteLibrary;

    #[test]
    fn groups_are_local_and_search_preserves_source_boundaries() {
        let root = tempfile::tempdir().expect("temporary library directory");
        let db = root.path().join("library.db").display().to_string();
        let mut store = SqliteLibrary::open(&db).expect("open fixture library");
        let tx = store.connection().transaction().expect("begin transaction");
        for index in 1..=68 {
            let source = if index == 2 { "other" } else { "first" };
            tx.execute(
                "INSERT INTO books(digest,title,author,chapter_count) VALUES(?3,?1,?2,1)",
                params![format!("Çiçek {index}"), "Émile", [index as u8; 32]],
            )
            .expect("change fixture rows");
            tx.execute(
                "INSERT INTO linked_books(book_id,source_id,book_url,synopsis) VALUES(?1,?2,?3,'')",
                params![index, source, format!("https://example.org/{index}")],
            )
            .expect("change fixture rows");
        }
        tx.commit().expect("commit fixture transaction");
        let count = candidates(&db, None, 0, "").expect("find migration candidates");
        assert_eq!(count.groups.len(), 2);
        assert_eq!(count.groups[0].count, 67);
        let first = candidates(&db, Some("first"), 0, "çiçek").expect("find migration candidates");
        assert!(first.more && first.ids.len() == PAGE && !first.ids.contains(&2));
        let next = candidates(
            &db,
            Some("first"),
            *first.ids.last().expect("last candidate"),
            "ÉMILE",
        )
        .expect("find migration candidates");
        assert_eq!(next.ids, vec![66, 67, 68]);
        assert!(!next.more);
        assert!(
            candidates(&db, Some("first"), 0, "%")
                .expect("find migration candidates")
                .ids
                .is_empty()
        );
        assert!(candidates(&db, None, 2, "").is_err());
    }
}
