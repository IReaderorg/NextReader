//! Build historical schemas with the original checked-in SQL. Only
//! SqliteLibrary::open can upgrade these fixtures.
use super::{Error, books::SOURCE, checkpoint, destination};
use crate::{
    data::{
        diagnostics::library_diagnostics,
        linked::linked_digest,
        sqlite::{self, SCHEMA_VERSION, SqliteLibrary},
    },
    domain::{book_digest, diagnostics::LibraryHealth},
};
use rusqlite::{Connection, params};

pub const HISTORICAL_VERSIONS: [u32; 3] = [1, 3, 5];
const URL: &str = "https://fixture.invalid/book/7";
const BODY: &str = "A sail appeared on the horizon.";

pub(super) fn stage(db: &str, version: u32, seed: u32) -> Result<(), Error> {
    let created = sqlite::publish_fixture(std::path::Path::new(db), |conn| {
        initialize(conn, version, seed).map_err(|_| "fixture.storage".into())
    })
    .map_err(|_| Error::Storage)?;
    created.then_some(()).ok_or(Error::Occupied)
}

fn initialize(conn: &mut Connection, version: u32, seed: u32) -> Result<(), Error> {
    let tx = conn.transaction()?;
    for migration in [
        include_str!("../library.sql"),
        include_str!("../categories.sql"),
        include_str!("../activity.sql"),
        include_str!("../linked.sql"),
        include_str!("../annotations.sql"),
    ]
    .into_iter()
    .take(version as usize)
    {
        tx.execute_batch(migration)?;
    }
    let title = format!("Voyage {seed}");
    let digest = if version >= 4 {
        linked_digest(SOURCE, URL)
    } else {
        book_digest(&title, "Mariner", [("Opening", BODY)].into_iter())
            .map_err(|_| Error::Contract)?
    };
    tx.execute(
        "INSERT INTO books(id,digest,title,author,chapter_count,progress,last_read)
         VALUES(7,?1,?2,'Mariner',1,0.25,42)",
        params![&digest[..], title],
    )?;
    tx.execute(
        "INSERT INTO chapters(book_id,ordinal,title,body,bookmarked) VALUES(7,0,'Opening',?1,1)",
        [BODY],
    )?;
    if version >= 3 {
        tx.execute_batch("UPDATE chapters SET was_read=1,added_at=20,visited_at=42")?;
    }
    if version >= 4 {
        tx.execute("INSERT INTO linked_books VALUES(7,?1,?2,'')", [SOURCE, URL])?;
        tx.execute(
            "INSERT INTO linked_chapters VALUES(7,0,?1)",
            [format!("{URL}/1")],
        )?;
    }
    tx.commit()?;
    Ok(())
}

fn rollback(db: &str) -> Result<(), Error> {
    // Fault injected only in this private v1 database. The category migration
    // must roll back both earlier ALTERs when the later CREATE fails.
    let conn = Connection::open(db)?;
    conn.execute("CREATE TABLE categories(interrupted INTEGER)", [])?;
    if SqliteLibrary::open(db).is_ok() {
        return Err(Error::Contract);
    }
    let intact = conn.query_row(
        "SELECT (SELECT user_version FROM pragma_user_version)=1
         AND NOT EXISTS(SELECT 1 FROM pragma_table_info('chapters') WHERE name IN ('available','was_read'))
         AND EXISTS(SELECT 1 FROM chapters WHERE book_id=7 AND body=?1 AND bookmarked=1)",
        [BODY], |row| row.get::<_, bool>(0),
    )?;
    if !intact {
        return Err(Error::Contract);
    }
    conn.execute("DROP TABLE categories", [])?;
    Ok(())
}

fn exercise(db: &str, version: u32, cancelled: &mut impl FnMut() -> bool) -> Result<(), Error> {
    stage(db, version, 0)?;
    let previous = library_diagnostics(db, true).map_err(|_| Error::Storage)?;
    if previous.status != LibraryHealth::NeedsUpgrade || previous.schema_version != version {
        return Err(Error::Contract);
    }
    if version == 1 {
        rollback(db)?;
    }
    for _ in 0..2 {
        checkpoint(cancelled)?;
        let mut library = SqliteLibrary::open(db).map_err(|_| Error::Contract)?;
        let unchanged = library.connection().query_row(
            "SELECT progress=0.25 AND last_read=42 AND visited_at=42
                 AND available=1 AND bookmarked=1 AND was_read=?1 AND body=?2
                 AND coalesce(source_id,'')=?3 AND coalesce(chapter_url,'')=?4
             FROM books b JOIN chapters c ON b.id=c.book_id
             LEFT JOIN linked_books l ON l.book_id=b.id
             LEFT JOIN linked_chapters lc ON lc.book_id=b.id AND lc.ordinal=c.ordinal
             WHERE b.id=7 AND c.ordinal=0",
            params![
                version >= 3,
                BODY,
                if version >= 4 { SOURCE } else { "" },
                if version >= 4 {
                    format!("{URL}/1")
                } else {
                    String::new()
                }
            ],
            |row| row.get::<_, bool>(0),
        )?;
        drop(library);
        sqlite::evict_path(db);
        let report = library_diagnostics(db, true).map_err(|_| Error::Storage)?;
        if !unchanged
            || report.status != LibraryHealth::Healthy
            || report.schema_version != SCHEMA_VERSION
            || !report
                .counts
                .is_some_and(|c| c.books == 1 && c.chapters == 1)
        {
            return Err(Error::Contract);
        }
    }
    Ok(())
}

pub fn verify_migrations(mut cancelled: impl FnMut() -> bool) -> Result<(), Error> {
    for version in HISTORICAL_VERSIONS {
        checkpoint(&mut cancelled)?;
        let root = tempfile::tempdir().map_err(|_| Error::Storage)?;
        let db = destination(root.path())?;
        let result = exercise(&db, version, &mut cancelled);
        sqlite::evict_path(&db);
        result?;
    }
    Ok(())
}
