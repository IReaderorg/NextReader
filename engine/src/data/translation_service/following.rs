//! A foreground approval may cover exactly one adjacent, already downloaded
//! chapter. Reviewing it does not migrate the library, reserve a slot or issue
//! credentials. A background completion can never start another chapter.
use super::{
    Connection, Exclusive, Issue, Request, Session, State, Status, checked_id, queue, submit,
};
use crate::{
    data::collection_page,
    domain::{translation_service::NextTranslation, translations::source_hash},
};
use rusqlite::{OptionalExtension, params};

pub fn review_next(
    db: &str,
    book_id: u32,
    chapter_index: u32,
    revision: i64,
) -> Result<Option<NextTranslation>, String> {
    if book_id == 0 || revision < 0 {
        return Err(Issue::Rejected.public());
    }
    let Some(next) = chapter_index.checked_add(1) else {
        return Ok(None);
    };
    collection_page::read(db, |conn| {
        let review = || {
            let (_, provider) = queue::settings(conn, revision)?;
            let (title, body) = queue::preview(conn, book_id, next, false)?;
            let hash = source_hash(&body);
            drop(body);
            let identity = identity(
                conn,
                book_id,
                next,
                revision,
                &provider,
                (&title, &hash),
                None,
            )?;
            Ok(NextTranslation {
                chapter_index: next,
                title,
                identity,
            })
        };
        Ok(review())
    })
    .map_err(|_| Issue::Storage.public())?
    .map(Some)
    .or_else(|issue| match issue {
        Issue::Busy | Issue::Stale | Issue::Empty | Issue::TooLarge | Issue::Rejected => Ok(None),
        issue => Err(issue.public()),
    })
}

pub fn enqueue_next(
    db: &str,
    request: Request,
    foreground_job: String,
    identity: String,
) -> Result<State, String> {
    submit(
        db,
        request,
        Some(Exclusive::Following {
            job: &foreground_job,
            identity: &identity,
        }),
        None,
    )
}

// Called before the worker is launched, in the same IMMEDIATE transaction
// as enqueue. Use the provisional job's captured hashes to avoid reading the
// target chapter twice. An error rolls back that row without issuing a permit.
pub(super) fn authorize(
    conn: &Connection,
    local: &Session,
    parent_id: &str,
    approved: &str,
    new_id: &str,
) -> Result<(), Issue> {
    checked_id(Some(parent_id))?;
    if approved.len() != 64 || !approved.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(Issue::Rejected);
    }
    let result = local
        .views
        .get(parent_id)
        .filter(|view| !view.queued_next && !view.expired())
        .and_then(|view| view.result.as_deref())
        .ok_or(Issue::Stale)?;
    let parent = queue::job(conn, parent_id)?;
    let next = queue::job(conn, new_id)?;
    let task = &next.task;
    let ordinal = task.chapter_index.ok_or(Issue::Stale)?;
    let previous = ordinal.checked_sub(1).ok_or(Issue::Stale)?;
    if parent.owner != local.owner
        || !parent.task.foreground
        || !parent.task.saved
        || parent.task.status != Status::Completed
        || parent.task.book_id != task.book_id
        || parent.task.chapter_index != Some(previous)
        || parent.task.revision != task.revision
        || parent.task.use_glossary != task.use_glossary
    {
        return Err(Issue::Stale);
    }
    let exact_save = conn
        .prepare_cached(
            "SELECT 1 FROM saved_translations t
         JOIN translation_attribution a ON a.book_id=t.book_id AND a.ordinal=t.ordinal
         WHERE t.book_id=?1 AND t.ordinal=?2 AND t.text=?3 AND t.source_hash=?4
           AND a.foreground=1 AND a.job_id=?5",
        )?
        .exists(params![
            task.book_id,
            previous,
            result,
            parent.source_hash,
            parent_id
        ])?;
    if !exact_save
        || identity(
            conn,
            task.book_id,
            ordinal,
            task.revision,
            &next.provider_hash,
            (&task.title, &next.source_hash),
            Some(&parent),
        )? != approved
    {
        return Err(Issue::Stale);
    }
    Ok(())
}

fn identity(
    conn: &Connection,
    book: u32,
    next: u32,
    revision: i64,
    provider: &str,
    target: (&str, &str),
    parent: Option<&queue::Job>,
) -> Result<String, Issue> {
    let previous = next.checked_sub(1).ok_or(Issue::Stale)?;
    let (title, body) = queue::chapter(conn, book, previous)?;
    let hash = source_hash(&body);
    if parent.is_some_and(|job| job.source_hash != hash || job.task.title != title) {
        return Err(Issue::Stale);
    }
    // Keep source keys inside the engine, including across relinking where
    // the same local ID and chapter text may be retained.
    let origin = conn
        .query_row(
            "SELECT b.digest,b.title,b.author,l.source_id,l.book_url,p.chapter_url,n.chapter_url
         FROM books b
         LEFT JOIN linked_books l ON l.book_id=b.id
         LEFT JOIN linked_chapters p ON p.book_id=b.id AND p.ordinal=?2
         LEFT JOIN linked_chapters n ON n.book_id=b.id AND n.ordinal=?3
         WHERE b.id=?1 AND octet_length(b.digest) BETWEEN 1 AND 128
         AND octet_length(b.title)<=4096 AND octet_length(b.author)<=4096
         AND octet_length(coalesce(l.source_id,''))<=512
         AND octet_length(coalesce(l.book_url,''))<=8192
         AND octet_length(coalesce(p.chapter_url,''))<=8192
         AND octet_length(coalesce(n.chapter_url,''))<=8192",
            params![book, previous, next],
            |r| {
                Ok((
                    r.get::<_, Vec<u8>>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, Option<String>>(4)?,
                    r.get::<_, Option<String>>(5)?,
                    r.get::<_, Option<String>>(6)?,
                ))
            },
        )
        .optional()?
        .ok_or(Issue::Stale)?;
    let fields = serde_json::to_string(&(
        "nextreader/following/v1",
        book,
        origin,
        previous,
        title,
        hash,
        next,
        target,
        revision,
        provider,
    ))
    .map_err(|_| Issue::Storage)?;
    Ok(source_hash(&fields))
}
