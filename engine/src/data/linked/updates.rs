//! Installation-scoped continuation of a linked chapter listing. The state
//! is local cache data, never a portable grant or a replacement for the book.
use crate::{
    data::restore::{preview_library, table_exists},
    domain::{
        linked::{LinkedChapter, LinkedDetails, canonical_book, validate_book},
        migration::RefreshResult,
    },
};
use nextreader_source_host::{
    policy::NetworkPolicy,
    repository::CatalogSession,
    runtime::{SourceContext, WasmSourceHost},
    updates::{self, Request, Response},
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};

pub(crate) const SCHEMA: &str = "
    CREATE TABLE linked_update_cursors(
        book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        background INTEGER NOT NULL CHECK(background IN (0,1)),
        binding BLOB NOT NULL CHECK(length(binding)=32),
        cursor TEXT NOT NULL CHECK(length(cursor) BETWEEN 1 AND 256),
        PRIMARY KEY(book_id,background)
    ) WITHOUT ROWID;
";

const STORAGE: &str = "refresh.storage";
const STALE: &str = "refresh.stale";
const INVALID: &str = "catalog.invalid";
const MAX_PAGES: usize = 4;

pub(crate) enum Mode<'a> {
    Manual(&'a str),
    #[cfg(any(test, target_os = "android"))]
    Scheduled(&'a Connection),
}

pub(crate) struct Target<'a> {
    pub id: u32,
    pub revision: u32,
    pub book_url: &'a str,
    pub mode: Mode<'a>,
}

#[derive(PartialEq)]
struct Prior {
    revision: u32,
    policy_revision: u32,
    updated: f64,
    count: u32,
    binding: Option<[u8; 32]>,
    cursor: Option<String>,
}

fn prior(conn: &Connection, id: u32, background: bool) -> Result<Prior, String> {
    conn.query_row(
        "SELECT b.link_revision,b.last_updated,b.chapter_count,u.binding,u.cursor,
                coalesce(p.revision,0)
         FROM books b LEFT JOIN linked_update_cursors u
           ON u.book_id=b.id AND u.background=?2
         LEFT JOIN book_update_policy p ON p.book_id=b.id
         WHERE b.id=?1",
        params![id, background],
        |row| {
            Ok(Prior {
                revision: row.get(0)?,
                updated: row.get(1)?,
                count: row.get(2)?,
                binding: row.get(3)?,
                cursor: row.get(4)?,
                policy_revision: row.get(5)?,
            })
        },
    )
    .optional()
    .map_err(|_| STORAGE)?
    .ok_or_else(|| STALE.into())
}

pub(crate) struct Checkpoint {
    id: u32,
    background: bool,
    previous: Prior,
    binding: [u8; 32],
    next: Option<String>,
    incremental: bool,
}

impl Checkpoint {
    #[cfg(test)]
    pub(in crate::data) fn for_scheduled_test(conn: &Connection, id: u32) -> Self {
        Self {
            id,
            background: true,
            previous: prior(conn, id, true).expect("current catalog"),
            binding: [1; 32],
            next: Some("new-page".into()),
            incremental: true,
        }
    }

    pub(crate) fn has_cursor(&self) -> bool {
        self.next.is_some()
    }

    pub(crate) fn canonical(&self, mut details: LinkedDetails) -> Result<LinkedDetails, String> {
        if !self.incremental || !details.chapters.is_empty() {
            return canonical_book(details).map_err(|_| INVALID.into());
        }
        // An empty change feed is valid only for a book with actual chapters.
        // Never allow an empty full listing to seed a checkpoint.
        let key = validate_book(
            &details.source_id,
            &details.book_url,
            &details.title,
            &details.author,
            &details.synopsis,
            self.previous.count as usize,
        )
        .map_err(|_| INVALID)?;
        details.book_url = key.into();
        Ok(details)
    }

    /// The caller already owns an immediate write transaction. Compare the
    /// exact read snapshot so overlapping manual and scheduled publications
    /// cannot rewind each other's chapter headings or cursor.
    pub(crate) fn save(
        &self,
        tx: &Connection,
        details: &LinkedDetails,
    ) -> Result<RefreshResult, String> {
        self.require_current(tx)?;
        let receipt = super::save_link(tx, details, Some(self.id)).map_err(|error| {
            if error == super::CHANGED_SOURCE {
                STALE
            } else {
                STORAGE
            }
        })?;
        self.advance(tx)?;
        Ok(receipt)
    }

    fn require_current(&self, tx: &Connection) -> Result<(), String> {
        if prior(tx, self.id, self.background)? != self.previous {
            return Err(STALE.into());
        }
        Ok(())
    }

    fn advance(&self, tx: &Connection) -> Result<(), String> {
        match &self.next {
            Some(cursor) => {
                tx.execute(
                    "INSERT INTO linked_update_cursors(book_id,background,binding,cursor)
                     VALUES(?1,?2,?3,?4)
                     ON CONFLICT(book_id,background) DO UPDATE SET
                         binding=excluded.binding,cursor=excluded.cursor
                     WHERE binding<>excluded.binding OR cursor<>excluded.cursor",
                    params![self.id, self.background, &self.binding[..], cursor],
                )
                .map_err(|_| STORAGE)?;
            }
            None => {
                tx.execute(
                    "DELETE FROM linked_update_cursors WHERE book_id=? AND background=?",
                    params![self.id, self.background],
                )
                .map_err(|_| STORAGE)?;
            }
        }
        Ok(())
    }
}

/// A rolling catalog can fit on its own but overflow once local chapters
/// are retained. Skip only that book, without changing its update cursor.
#[cfg(any(test, target_os = "android"))]
pub(in crate::data) fn save_scheduled(
    tx: &Connection,
    id: u32,
    details: &LinkedDetails,
    checkpoint: Option<&Checkpoint>,
) -> Result<Option<RefreshResult>, String> {
    use crate::domain::linked::MAX_CHAPTERS;

    if let Some(checkpoint) = checkpoint {
        if checkpoint.id != id || !checkpoint.background {
            return Err(STALE.into());
        }
        checkpoint.require_current(tx)?;
    }
    let merge = super::plan_link(tx, details, Some(id))?.ok_or(STALE)?;
    if (1..=MAX_CHAPTERS).contains(&(merge.occupied as usize)) && merge.count > MAX_CHAPTERS {
        return Ok(None);
    }
    let receipt = super::write_link(tx, details, Some(merge))?;
    if let Some(checkpoint) = checkpoint {
        checkpoint.advance(tx)?;
    }
    Ok(Some(receipt))
}

#[derive(Default)]
pub(crate) struct Batch {
    /// None means the authoritative full chapter listing is still needed.
    pub changes: Option<Vec<LinkedChapter>>,
    pub checkpoint: Option<Checkpoint>,
}

impl Batch {
    fn full(checkpoint: Checkpoint, cursor: Option<String>) -> Self {
        Self {
            changes: None,
            checkpoint: Some(Checkpoint {
                next: cursor,
                incremental: false,
                ..checkpoint
            }),
        }
    }
}

fn checkpoint(target: &Target<'_>, session: &CatalogSession) -> Result<Option<Checkpoint>, String> {
    let library;
    let (conn, background) = match &target.mode {
        Mode::Manual(db) => {
            library = preview_library(db).map_err(|_| STORAGE)?;
            (&library, false)
        }
        #[cfg(any(test, target_os = "android"))]
        Mode::Scheduled(reader) => (*reader, true),
    };
    // A read against an older library must never upgrade it as a side effect.
    if !table_exists(conn, "linked_update_cursors").map_err(|_| STORAGE)? {
        return Ok(None);
    }
    let previous = prior(conn, target.id, background)?;
    if previous.revision != target.revision {
        return Err(STALE.into());
    }
    let binding = Sha256::new()
        .chain_update(b"nextreader/linked-updates/v1\0")
        .chain_update(session.update_binding(background)?)
        .chain_update(target.revision.to_be_bytes())
        .chain_update(target.book_url.as_bytes())
        .finalize()
        .into();
    Ok(Some(Checkpoint {
        id: target.id,
        background,
        previous,
        binding,
        next: None,
        incremental: false,
    }))
}

pub(crate) fn load(
    target: Target<'_>,
    session: &CatalogSession,
    host: &WasmSourceHost,
    wasm: &[u8],
    mut invoke: impl FnMut(&Request) -> Result<Response, String>,
) -> Result<Batch, String> {
    let mut request = Request {
        book_key: target.book_url.to_owned(),
        cursor: None,
        limit: updates::MAX_ROWS,
    };
    let closed = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    if request
        .validate(&NetworkPolicy::strict(session.origins().to_vec()))
        .is_err()
        || !host
            .inspect_capabilities(wasm, &closed)
            .is_ok_and(|capabilities| {
                capabilities
                    .enabled
                    .iter()
                    .any(|entry| entry.id == updates::ID && entry.version == updates::VERSION)
            })
    {
        return Ok(Batch::default());
    }
    let Some(mut checkpoint) = checkpoint(&target, session)? else {
        return Ok(Batch::default());
    };
    if checkpoint.previous.binding == Some(checkpoint.binding) {
        request.cursor = checkpoint
            .previous
            .cursor
            .as_ref()
            .filter(|value| updates::valid_cursor(value))
            .cloned();
    }
    let mut seen = HashSet::new();
    let mut positions = HashMap::new();
    let mut changes = Vec::new();
    // At most four 512 KiB responses per pass. The next eligible refresh
    // resumes immediately after the final committed page, even with more data.
    for _ in 0..MAX_PAGES {
        let Some(cursor) = &request.cursor else {
            break;
        };
        seen.insert(cursor.clone());
        let reply = match invoke(&request) {
            Ok(reply) => reply,
            Err(error) if error == "source.unsupported" => {
                return Ok(Batch::full(checkpoint, None));
            }
            Err(error) if error == "source.expired" => {
                // Discard the whole partial batch. Establish a fresh watermark
                // before running the normal complete catalog operation.
                request.cursor = None;
                break;
            }
            Err(error) => return Err(error),
        };
        if &reply.cursor != cursor && seen.contains(&reply.cursor) {
            return Err(INVALID.into());
        }
        for item in reply.chapters {
            let chapter = LinkedChapter {
                title: item.title,
                url: item.key,
                uploaded_at_ms: item.date_upload,
            };
            // Multiple revisions of one chapter retain its first position.
            let index = *positions
                .entry(chapter.url.clone())
                .or_insert(changes.len());
            if index == changes.len() {
                changes.push(chapter);
            } else {
                changes[index] = chapter;
            }
        }
        request.cursor = Some(reply.cursor);
        if !reply.has_more {
            break;
        }
    }
    if request.cursor.is_none() {
        let seed = match invoke(&request) {
            Ok(reply) => Some(reply.cursor),
            Err(error) if matches!(error.as_str(), "source.unsupported" | "source.expired") => None,
            Err(error) => return Err(error),
        };
        return Ok(Batch::full(checkpoint, seed));
    }
    checkpoint.next = request.cursor;
    checkpoint.incremental = true;
    Ok(Batch {
        changes: Some(changes),
        checkpoint: Some(checkpoint),
    })
}
