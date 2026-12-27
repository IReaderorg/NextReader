//! Reassign source links and publication metadata. Keep chapter rows and user data in place.
mod candidates;
pub use candidates::candidates;
pub(crate) mod page;
pub(in crate::data) mod provider_links;
pub use provider_links::{
    apply_provider_links, preview_provider_links, provider_links, provider_targets,
    resolve_external_id,
};
pub mod online;
mod recovery;
pub use recovery::{apply_recovery, preview_recovery};
pub mod update;

use super::{
    linked::{INSERT_CHAPTER_LINK, INSERT_LINK, linked_digest, read_link, read_link_metadata},
    restore::{INSERT_CHAPTER, preview_library, table_exists, valid_publication},
    sqlite::{FIELDS, SqliteLibrary, by_digest, db_error, summary},
};
use crate::domain::{
    BookSummary,
    linked::{self, LinkedDetails, valid_author, valid_heading, valid_title, validate_book},
    migration::{
        ActiveBookLink, BookLinks, CatalogLink, ChapterIdentity, LinkedChapterWindow, LinkedState,
        MigrationDraft, MigrationOrigin, MigrationPlan, MigrationRepository, MigrationRow,
        RefreshResult, RefreshTarget, plan,
    },
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params, params_from_iter};

pub fn open(db: &str) -> Result<impl MigrationRepository + use<>, String> {
    if db.is_empty() {
        return Err("Choose an existing library.".into());
    }
    Ok(MigrationStore(db.to_owned()))
}

struct MigrationStore(String);

pub(super) fn save_incremental(
    db: &str,
    checkpoint: super::linked::updates::Checkpoint,
    details: LinkedDetails,
) -> Result<RefreshResult, String> {
    let details = checkpoint.canonical(details)?;
    MigrationStore(db.to_owned())
        .write(|conn| checkpoint.save(conn, &details))
        .map_err(|issue| {
            if issue == "refresh.stale" {
                issue
            } else {
                "refresh.storage".into()
            }
        })
}

const STALE: &str = "The source or book changed. Review it again.";
const CONFLICT: &str = "Another book already uses this source and book URL.";

impl MigrationStore {
    // Preview must not create a missing file or upgrade an old schema.
    fn read<T>(&self, f: impl FnOnce(&Connection) -> Result<T, String>) -> Result<T, String> {
        let mut conn = preview_library(&self.0)?;
        let tx = conn.transaction().map_err(db_error)?;
        if !table_exists(&tx, "linked_books").map_err(db_error)? {
            return Err("Open your library before reviewing a migration.".into());
        }
        let result = f(&tx)?;
        tx.rollback().map_err(db_error)?;
        Ok(result)
    }

    fn save_refresh(
        &self,
        id: u32,
        expected: u32,
        target: &LinkedDetails,
    ) -> Result<RefreshResult, String> {
        self.write(|conn| {
            require_revision(conn, id, expected)?;
            super::linked::save_link(conn, target, Some(id))
        })
    }

    fn write<T>(&self, f: impl FnOnce(&Connection) -> Result<T, String>) -> Result<T, String> {
        let mut library = SqliteLibrary::open(&self.0)?;
        let tx = library
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let result = f(&tx)?;
        tx.commit().map_err(db_error)?;
        Ok(result)
    }
}

fn origin(conn: &Connection, id: u32) -> Result<Option<MigrationOrigin>, String> {
    let active: Option<(String, String)> = conn
        .query_row(
            "SELECT source_id,book_url FROM linked_books WHERE book_id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(db_error)?;
    origin_with_active(conn, id, active)
}

fn origin_with_active(
    conn: &Connection,
    id: u32,
    active: Option<(String, String)>,
) -> Result<Option<MigrationOrigin>, String> {
    let legacy: Option<(String, String)> =
        if table_exists(conn, "legacy_books").map_err(db_error)? {
            conn.query_row(
                "SELECT CAST(source_id AS TEXT),book_key FROM legacy_books WHERE book_id=?",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(db_error)?
        } else {
            None
        };
    if active.is_none() && legacy.is_none() {
        return Ok(None);
    }
    let can_undo = table_exists(conn, "migration_undo").map_err(db_error)?
        && conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM migration_undo WHERE book_id=?)",
                [id],
                |r| r.get(0),
            )
            .map_err(db_error)?;
    let (source_id, book_url) = active.unzip();
    let (legacy_source_id, legacy_book_key) = legacy.unzip();
    Ok(Some(MigrationOrigin {
        legacy_source_id,
        legacy_book_key,
        source_id,
        book_url,
        can_undo,
    }))
}

fn linked_ordinals(conn: &Connection, id: u32, limit: usize) -> Result<Vec<u32>, String> {
    conn.prepare("SELECT ordinal FROM linked_chapters WHERE book_id=? ORDER BY ordinal")
        .map_err(db_error)?
        .query_map([id], |r| r.get(0))
        .map_err(db_error)?
        .take(limit)
        .collect::<rusqlite::Result<_>>()
        .map_err(db_error)
}

pub(super) fn revision(conn: &Connection, id: u32) -> Result<u32, String> {
    if !table_exists(conn, "migration_undo").map_err(db_error)? {
        return Ok(0);
    }
    conn.query_row("SELECT link_revision FROM books WHERE id=?", [id], |r| {
        r.get(0)
    })
    .map_err(db_error)
}

fn catalog_link(
    conn: &Connection,
    source_id: &str,
    book_url: &str,
    chapter_url: Option<&str>,
) -> Result<Option<CatalogLink>, String> {
    // UNIQUE(source_id,book_url) resolves one active book. The two indexed
    // summary counts cover that book only, including retained offline rows.
    let Some(book) = conn
        .query_row(
            &format!("{FIELDS} WHERE id=(SELECT book_id FROM linked_books WHERE source_id=? AND book_url=?)"),
            params![source_id, book_url],
            summary,
        )
        .optional()
        .map_err(db_error)?
    else {
        return Ok(None);
    };
    validate_book(
        source_id,
        book_url,
        &book.title,
        &book.author,
        "",
        book.chapter_count as usize,
    )?;
    let read = book
        .chapter_count
        .checked_sub(book.unread)
        .ok_or("catalog.library")?;
    let ordinal = if let Some(key) = chapter_url {
        conn.query_row(
            "SELECT ordinal FROM linked_chapters WHERE book_id=? AND chapter_url=?",
            params![book.id, key],
            |row| row.get::<_, u32>(0),
        )
        .optional()
        .map_err(db_error)?
    } else {
        None
    };
    if ordinal.is_some_and(|position| position >= book.chapter_count) {
        return Err("catalog.library".into());
    }
    Ok(Some(CatalogLink {
        revision: revision(conn, book.id)?,
        book,
        read,
        ordinal,
    }))
}

fn refresh_targets(conn: &Connection, ids: &[u32]) -> Result<Vec<RefreshTarget>, String> {
    // Older linked libraries predate source replacement. Read revision zero
    // without upgrading their schema, as for a single linked state.
    let revision = if table_exists(conn, "migration_undo").map_err(db_error)? {
        "b.link_revision"
    } else {
        "0"
    };
    let requested = (0..ids.len())
        .map(|index| format!("({index},?)"))
        .collect::<Vec<_>>()
        .join(",");
    let mut statement = conn
        .prepare(&format!(
            "WITH requested(position,id) AS (VALUES {requested})
         SELECT b.id,{revision},l.source_id,l.book_url,b.title,b.author,b.chapter_count
         FROM requested r JOIN books b ON b.id=r.id JOIN linked_books l ON l.book_id=r.id
         ORDER BY r.position"
        ))
        .map_err(db_error)?;
    let mut rows = statement.query(params_from_iter(ids)).map_err(db_error)?;
    let mut targets = Vec::with_capacity(ids.len());
    while let Some(row) = rows.next().map_err(db_error)? {
        let target = RefreshTarget {
            book_id: row.get(0).map_err(db_error)?,
            revision: row.get(1).map_err(db_error)?,
            source_id: row.get(2).map_err(db_error)?,
            book_url: row.get(3).map_err(db_error)?,
            title: row.get(4).map_err(db_error)?,
            author: row.get(5).map_err(db_error)?,
        };
        validate_book(
            &target.source_id,
            &target.book_url,
            &target.title,
            &target.author,
            "",
            row.get::<_, u32>(6).map_err(db_error)? as usize,
        )?;
        targets.push(target);
    }
    Ok(targets)
}

fn no_conflict(conn: &Connection, id: u32, digest: &[u8]) -> Result<(), String> {
    let clash: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM books WHERE digest=? AND id<>?)",
            params![digest, id],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    if clash {
        return Err(CONFLICT.into());
    }
    Ok(())
}

fn review(conn: &Connection, draft: &MigrationDraft) -> Result<MigrationPlan, String> {
    let id = draft.book_id;
    let info =
        origin(conn, id)?.ok_or("Only a restored or linked source book can change sources.")?;
    no_conflict(
        conn,
        id,
        &linked_digest(&draft.target.source_id, &draft.target.book_url),
    )?;
    let (key, join) = if info.source_id.is_some() {
        (
            "chapter_url",
            "LEFT JOIN linked_chapters USING(book_id,ordinal)",
        )
    } else {
        (
            "chapter_key",
            "LEFT JOIN legacy_chapters USING(book_id,ordinal)",
        )
    };
    let notes = if table_exists(conn, "annotations").map_err(db_error)? {
        "(SELECT count(*) FROM annotations a WHERE a.book_id=c.book_id AND a.ordinal=c.ordinal)"
    } else {
        "0"
    };
    let sql = format!(
        "SELECT c.ordinal,c.title,c.available,c.bookmarked,c.was_read,{notes},{key}
        FROM chapters c {join} WHERE c.book_id=? ORDER BY c.ordinal LIMIT 10001"
    );
    let mut query = conn.prepare(&sql).map_err(db_error)?;
    let chapters = query
        .query_map([id], |r| {
            Ok(ChapterIdentity {
                row: MigrationRow {
                    index: r.get(0)?,
                    title: r.get(1)?,
                    available: r.get(2)?,
                    bookmarked: r.get(3)?,
                    was_read: r.get(4)?,
                    notes: r.get(5)?,
                    target_index: None,
                    reason: String::new(),
                },
                key: r.get(6)?,
            })
        })
        .map_err(db_error)?
        .collect::<rusqlite::Result<Vec<_>>>()
        .map_err(db_error)?;
    if chapters
        .iter()
        .enumerate()
        .any(|(i, c)| i != c.row.index as usize)
    {
        return Err(STALE.into());
    }
    // Reviewing a pre-v27 profile is read-only. The upgrade creates these
    // same defaults before apply checks the token again.
    let publication = if super::sqlite::schema_version(conn, false)? < 27 {
        (0, 0.0)
    } else {
        conn.query_row(
            "SELECT publication_status,last_updated FROM books WHERE id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .map_err(db_error)?
    };
    if !valid_publication(publication.0, publication.1) {
        return Err("profile.damaged".into());
    }
    let mut review = plan(draft, &info, revision(conn, id)?, publication, chapters)?;
    provider_links::bind_review(conn, draft, &info, &mut review)?;
    Ok(review)
}

fn remember(conn: &Connection, id: u32) -> rusqlite::Result<()> {
    conn.execute("DELETE FROM migration_undo WHERE book_id=?", [id])?;
    conn.execute(
        "INSERT INTO migration_undo(book_id,digest,source_id,book_url,synopsis,
                                    publication_status,last_updated,genres_json)
         SELECT id,digest,source_id,book_url,synopsis,publication_status,last_updated,genres_json
         FROM books LEFT JOIN linked_books ON id=book_id WHERE id=?",
        [id],
    )?;
    conn.execute("INSERT INTO migration_undo_chapters SELECT book_id,ordinal,chapter_url,uploaded_at_ms FROM linked_chapters WHERE book_id=?",[id])?;
    Ok(())
}

fn assign(
    conn: &Connection,
    draft: &MigrationDraft,
    review: &MigrationPlan,
) -> rusqlite::Result<BookSummary> {
    let id = draft.book_id;
    remember(conn, id)?;
    conn.execute("DELETE FROM linked_books WHERE book_id=?", [id])?;
    let target = &draft.target;
    let digest = linked_digest(&target.source_id, &target.book_url);
    let count = review.rows.len() + review.append.len();
    // Some legacy backups have blank or oversized headings. Retain each
    // usable label and fall back to the explicitly reviewed edition otherwise.
    let (title, author): (String, String) =
        conn.query_row("SELECT title,author FROM books WHERE id=?", [id], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })?;
    let title = if valid_title(&title) {
        &title
    } else {
        &target.title
    };
    let author = if valid_author(&author) {
        &author
    } else {
        &target.author
    };
    conn.execute(
        "UPDATE books SET digest=?,chapter_count=?,title=?,author=?,
            publication_status=COALESCE(?,publication_status),last_updated=unixepoch('subsec'),
            link_revision=link_revision+1 WHERE id=?",
        params![
            &digest[..],
            count as u32,
            title,
            author,
            target.publication_status,
            id
        ],
    )?;
    conn.execute(
        INSERT_LINK,
        params![id, target.source_id, target.book_url, target.synopsis],
    )?;
    super::similar_titles::save_genres(conn, id, target.genres.as_deref())
        .map_err(|_| rusqlite::Error::InvalidQuery)?;
    let mut link = conn.prepare(INSERT_CHAPTER_LINK)?;
    for row in &review.rows {
        if let Some(index) = row.target_index {
            let chapter = &target.chapters[index as usize];
            if !valid_heading(&row.title) {
                conn.prepare_cached("UPDATE chapters SET title=? WHERE book_id=? AND ordinal=?")?
                    .execute(params![chapter.title, id, row.index])?;
            }
            link.execute(params![id, row.index, chapter.url, chapter.uploaded_at_ms])?;
        }
    }
    let mut add = conn.prepare(INSERT_CHAPTER)?;
    for (i, index) in review.append.iter().enumerate() {
        let ordinal = (review.rows.len() + i) as u32;
        let chapter = &target.chapters[*index as usize];
        add.execute(params![
            id,
            ordinal,
            chapter.title,
            "",
            0,
            0,
            0,
            0,
            0,
            None::<i64>
        ])?;
        link.execute(params![id, ordinal, chapter.url, chapter.uploaded_at_ms])?;
    }
    super::statistics::pending::attach(conn, id)?;
    by_digest(conn, &digest)
}

fn undo(conn: &Connection, id: u32, expected: u32) -> Result<BookSummary, String> {
    require_revision(conn, id, expected)?;
    let (digest, status, updated): (Vec<u8>, i64, f64) = conn
        .query_row(
            "SELECT digest,publication_status,last_updated FROM migration_undo WHERE book_id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(db_error)?
        .ok_or("There is no migration to undo.")?;
    if !valid_publication(status, updated) {
        return Err("profile.damaged".into());
    }
    no_conflict(conn, id, &digest)?;
    conn.execute("DELETE FROM linked_books WHERE book_id=?", [id])
        .map_err(db_error)?;
    conn.execute(
        "UPDATE books SET digest=?,publication_status=?,last_updated=?,
            link_revision=link_revision+1 WHERE id=?",
        params![digest, status, updated, id],
    )
    .map_err(db_error)?;
    conn.execute("INSERT INTO linked_books(book_id,source_id,book_url,synopsis,genres_json)
        SELECT book_id,source_id,book_url,synopsis,genres_json FROM migration_undo WHERE book_id=? AND source_id IS NOT NULL",[id]).map_err(db_error)?;
    conn.execute(
        "INSERT INTO linked_chapters(book_id,ordinal,chapter_url,uploaded_at_ms)
        SELECT book_id,ordinal,chapter_url,uploaded_at_ms FROM migration_undo_chapters WHERE book_id=?",
        [id],
    )
    .map_err(db_error)?;
    conn.execute("DELETE FROM migration_undo WHERE book_id=?", [id])
        .map_err(db_error)?;
    super::statistics::pending::attach(conn, id).map_err(db_error)?;
    by_digest(conn, &digest).map_err(db_error)
}

pub(super) fn require_revision(conn: &Connection, id: u32, expected: u32) -> Result<(), String> {
    if revision(conn, id)? != expected {
        return Err(STALE.into());
    }
    Ok(())
}

impl MigrationRepository for MigrationStore {
    fn save_cover(
        &mut self,
        id: u32,
        expected: u32,
        url: &str,
        bytes: &[u8],
    ) -> Result<BookSummary, String> {
        // Complete decoding without a database write lock and recheck identity inside the transaction.
        super::cover::validate_remote(bytes)?;
        self.write(|conn| {
            require_revision(conn, id, expected)?;
            super::cover::save(conn, id, url, bytes)
        })
    }
    fn catalog_link(
        &mut self,
        source_id: &str,
        book_url: &str,
        chapter_url: Option<&str>,
    ) -> Result<Option<CatalogLink>, String> {
        // A first visit before library initialization must neither create nor
        // upgrade a database. A present but unreadable library is an error.
        if !std::path::Path::new(&self.0)
            .try_exists()
            .map_err(|_| "catalog.library")?
        {
            return Ok(None);
        }
        self.read(|conn| catalog_link(conn, source_id, book_url, chapter_url))
            .map_err(|_| "catalog.library".into())
    }
    fn refresh_targets(&mut self, book_ids: &[u32]) -> Result<Vec<RefreshTarget>, String> {
        self.read(|conn| refresh_targets(conn, book_ids))
            .map_err(|_| "refresh.storage".into())
    }
    fn refresh_counted(
        &mut self,
        id: u32,
        expected: u32,
        target: &LinkedDetails,
    ) -> Result<RefreshResult, String> {
        self.save_refresh(id, expected, target).map_err(|error| {
            match error.as_str() {
                STALE | super::linked::CHANGED_SOURCE => "refresh.stale",
                _ => "refresh.storage",
            }
            .into()
        })
    }
    fn refresh(
        &mut self,
        id: u32,
        expected: u32,
        target: &LinkedDetails,
    ) -> Result<BookSummary, String> {
        self.save_refresh(id, expected, target)
            .map(|result| result.book)
    }
    fn evict(&mut self, id: u32, expected: u32, urls: &[String]) -> Result<(), String> {
        self.write(|conn| super::linked::evict(conn, id, expected, urls))
    }
    fn store(
        &mut self,
        id: u32,
        expected: u32,
        index: u32,
        url: &str,
        text: &str,
    ) -> Result<(), String> {
        self.write(|conn| {
            // A download can commit text and images before the reader's fetch
            // returns a different copy. Keep the first complete chapter and
            // its assets. Explicit repair uses the queue's reviewed token.
            // This check and the write share the same immediate transaction.
            let stored: bool = conn
                .query_row(
                    "SELECT EXISTS(
                       SELECT 1 FROM chapters c
                       JOIN linked_chapters l USING(book_id,ordinal)
                       JOIN books b ON b.id=c.book_id
                       WHERE c.book_id=?1 AND c.ordinal=?2 AND b.link_revision=?3
                         AND l.chapter_url=?4 AND c.available=1)",
                    params![id, index, expected, url],
                    |row| row.get(0),
                )
                .map_err(db_error)?;
            if stored {
                return Ok(());
            }
            super::linked::set_download(conn, id, expected, Some(index), url, Some(text))
        })
    }
    fn origin(&mut self, id: u32) -> Result<Option<MigrationOrigin>, String> {
        self.read(|conn| origin(conn, id))
    }
    fn book_links(&mut self, book_id: u32) -> Result<BookLinks, String> {
        self.read(|conn| {
            let version = super::sqlite::schema_version(conn, false)?;
            let active = if let Some(book) = read_link_metadata(conn, book_id, version)? {
                // One extra ordinal detects oversize mappings without silently truncating.
                let ordinals = linked_ordinals(conn, book_id, linked::MAX_CHAPTERS + 1)?;
                if !ordinals.is_empty() {
                    linked::check_count(ordinals.len())?;
                }
                Some(ActiveBookLink {
                    source_id: book.source_id,
                    book_url: book.book_url,
                    title: book.title,
                    author: book.author,
                    synopsis: book.synopsis,
                    genres: book.genres,
                    publication_status: book.publication_status,
                    revision: revision(conn, book_id)?,
                    ordinals,
                })
            } else {
                None
            };
            let identity = active
                .as_ref()
                .map(|link| (link.source_id.clone(), link.book_url.clone()));
            let origin = origin_with_active(conn, book_id, identity)?;
            Ok(BookLinks { origin, active })
        })
    }
    fn chapter_window(
        &mut self,
        book_id: u32,
        ordinals: &[u32],
    ) -> Result<Option<LinkedChapterWindow>, String> {
        self.read(|conn| super::linked::linked_chapter_window(conn, book_id, ordinals))
    }
    fn state(&mut self, id: u32) -> Result<Option<LinkedState>, String> {
        self.read(|conn| {
            let Some(details) = read_link(conn, id)? else {
                return Ok(None);
            };
            let ordinals = linked_ordinals(conn, id, usize::MAX)?;
            Ok(Some(LinkedState {
                details,
                ordinals,
                revision: revision(conn, id)?,
            }))
        })
    }
    fn preview(&mut self, draft: &MigrationDraft) -> Result<MigrationPlan, String> {
        self.read(|conn| review(conn, draft))
    }
    fn apply(&mut self, draft: &MigrationDraft, token: &str) -> Result<BookSummary, String> {
        self.write(|conn| {
            let current = review(conn, draft)?;
            if current.token != token {
                return Err(STALE.into());
            }
            if current.matched == 0 {
                return Err("Match at least one chapter before changing sources.".into());
            }
            assign(conn, draft, &current).map_err(db_error)
        })
    }
    fn undo(&mut self, id: u32, revision: u32) -> Result<BookSummary, String> {
        self.write(|conn| undo(conn, id, revision))
    }
}
