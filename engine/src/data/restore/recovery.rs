//! Explicit missing-chapter recovery, independent of ordinary duplicate imports.
use super::{
    Archive, Guard, LegacyRecoveryBook, LegacyRecoveryOptions, LegacyRecoveryReview,
    PortableRecovery, PreparedRestore, RecoveryBook, RecoveryChapter, RecoverySource,
    SqliteLibrary, db_error, inspect_target, legacy_digest, table_exists, validate_preview_id,
};
use crate::data::{
    chapter_images, diagnostics, linked::linked_digest, sqlite, wasm_sources::parts::ChapterImage,
};
use crate::domain::collection_page::MAX_BOOK_METADATA_BYTES;
use rusqlite::{Connection, OptionalExtension, Statement, ToSql, TransactionBehavior, params};
use sha2::{Digest, Sha256};

// Leave space for counts, the digest and array delimiters. Count escaped
// JSON bytes as well as bounding the metadata read for any one book.
const CHOICE_BYTES: usize = 4 * 1024 * 1024 - 256;

struct Lookup<'db> {
    book: Statement<'db>,
    chapter: Statement<'db>,
}

// Only fixed table/column names vary. A migration and subsequent undo also
// advance link_revision. A paused or active download has a download_jobs row.
fn lookup(
    conn: &Connection,
    linked: Option<PortableRecovery>,
    has_legacy: bool,
    labeled: bool,
) -> Result<Lookup<'_>, String> {
    let (owner, book_key, chapter_key, exclusive) = if linked.is_some() {
        let exclusive = if has_legacy {
            "AND NOT EXISTS(SELECT 1 FROM legacy_books WHERE book_id=b.id)
             AND NOT EXISTS(SELECT 1 FROM legacy_chapters WHERE book_id=b.id)"
        } else {
            ""
        };
        ("linked", "book_url", "chapter_url", exclusive)
    } else {
        (
            "legacy",
            "book_key",
            "chapter_key",
            "AND NOT EXISTS(SELECT 1 FROM linked_books WHERE book_id=b.id)",
        )
    };
    let labels = if labeled {
        format!(
            ", CASE WHEN octet_length(b.title)+octet_length(b.author)
                    <= {MAX_BOOK_METADATA_BYTES} THEN b.title END,
               CASE WHEN octet_length(b.title)+octet_length(b.author)
                    <= {MAX_BOOK_METADATA_BYTES} THEN b.author END"
        )
    } else {
        String::new()
    };
    // Keep the text-only query unchanged. Even a detached page or a pending
    // checkpoint without a parent job must exclude an illustrated write.
    let (book_guard, chapter_guard) = if linked == Some(PortableRecovery::Illustrated) {
        (
            "AND NOT EXISTS(SELECT 1 FROM download_pending WHERE book_id=b.id)
             AND NOT EXISTS(SELECT 1 FROM migration_undo_chapters WHERE book_id=b.id)
             AND NOT EXISTS(SELECT 1 FROM linked_books other
                            WHERE other.source_id=?1 AND other.book_url=?2 AND other.book_id<>b.id)",
            "AND NOT EXISTS(SELECT 1 FROM chapter_images i
                            WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)
             AND NOT EXISTS(SELECT 1 FROM linked_chapters other
                            WHERE other.book_id=?1 AND other.chapter_url=?2 AND other.ordinal<>c.ordinal)",
        )
    } else {
        ("", "")
    };
    let book = conn
        .prepare(&format!(
            "SELECT b.id{labels} FROM {owner}_books old JOIN books b ON b.id=old.book_id
         WHERE old.source_id=?1 AND old.{book_key}=?2 AND b.digest=?3 AND b.link_revision=0
           {exclusive} {book_guard}
           AND NOT EXISTS(SELECT 1 FROM migration_undo WHERE book_id=b.id)
           AND NOT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=b.id)"
        ))
        .map_err(db_error)?;
    let chapter = conn
        .prepare(&format!(
            "SELECT c.ordinal FROM {owner}_chapters old JOIN chapters c USING(book_id,ordinal)
         WHERE old.book_id=?1 AND old.{chapter_key}=?2 AND c.available=0 AND c.body=''
           {chapter_guard}
           AND NOT EXISTS(SELECT 1 FROM chapter_image_sets i
                          WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)"
        ))
        .map_err(db_error)?;
    Ok(Lookup { book, chapter })
}

/// The archive owns decoded bytes. Never reopen the path after approval.
pub struct ApprovedRecovery {
    input: RecoveryInput,
    db: String,
    review: LegacyRecoveryReview,
    slots: Option<Vec<u32>>,
}

struct RecoveryInput {
    digest: [u8; 32],
    portable: Option<PortableRecovery>,
    books: Vec<Option<RecoveryBook>>,
}

struct Target<'a> {
    id: u32,
    ordinal: u32,
    chapter: &'a RecoveryChapter,
    images: Option<&'a [ChapterImage]>,
}

enum Scope<'a> {
    All,
    Choices(&'a mut Vec<LegacyRecoveryBook>),
    Selected(&'a [u32]),
}

fn label<'a>(row: &'a rusqlite::Row<'_>, index: usize) -> Result<&'a str, String> {
    let value = row.get_ref(index).map_err(db_error)?;
    if matches!(value, rusqlite::types::ValueRef::Null) {
        return Err("restore.limit".into());
    }
    value.as_str().map_err(|_| "profile.damaged".into())
}

impl PreparedRestore {
    /// Skipped legacy pages can leave part of a chapter missing. Do not mark
    /// a partial copy available. Retain the original slots even for empty rows.
    fn into_recovery(self) -> Result<RecoveryInput, String> {
        let Archive::Legacy(input) = self.archive else {
            return Err("restore.invalid".into());
        };
        let books = input
            .into_recoverable_books()?
            .into_iter()
            .map(|book| {
                let chapters = book
                    .chapters
                    .into_iter()
                    .map(|chapter| {
                        if !chapter.has_text() {
                            return None;
                        }
                        Some(RecoveryChapter {
                            key: chapter.key,
                            staged: chapter.staged,
                            text: chapter.text.unwrap_or_default(),
                        })
                    })
                    .collect();
                Some(RecoveryBook {
                    source: RecoverySource::Legacy(book.source_id),
                    key: book.key,
                    chapters,
                    images: Default::default(),
                })
            })
            .collect();
        Ok(RecoveryInput {
            digest: self.input,
            portable: None,
            books,
        })
    }

    fn into_portable_recovery(self, mode: PortableRecovery) -> Result<RecoveryInput, String> {
        let Archive::Portable(snapshot) = self.archive else {
            return Err("restore.invalid".into());
        };
        Ok(RecoveryInput {
            digest: self.input,
            portable: Some(mode),
            books: (*snapshot).into_recovery_books(mode),
        })
    }

    pub fn preview_missing(self, db: &str) -> Result<LegacyRecoveryReview, String> {
        self.into_recovery()?.review(db)
    }

    pub fn missing_options(self, db: &str) -> Result<LegacyRecoveryOptions, String> {
        self.into_recovery()?.options(db)
    }

    pub fn portable_missing_options(self, db: &str) -> Result<LegacyRecoveryOptions, String> {
        self.into_portable_recovery(PortableRecovery::Text)?
            .options(db)
    }

    pub fn portable_illustrated_options(self, db: &str) -> Result<LegacyRecoveryOptions, String> {
        self.into_portable_recovery(PortableRecovery::Illustrated)?
            .options(db)
    }

    pub fn confirm_missing(self, db: &str, expected: &str) -> Result<ApprovedRecovery, String> {
        self.into_recovery()?.confirm(db, expected, None)
    }

    pub fn confirm_missing_selected(
        self,
        db: &str,
        expected: &str,
        slots: Vec<u32>,
    ) -> Result<ApprovedRecovery, String> {
        self.into_recovery()?.confirm(db, expected, Some(slots))
    }

    pub fn confirm_portable_missing_selected(
        self,
        db: &str,
        expected: &str,
        slots: Vec<u32>,
    ) -> Result<ApprovedRecovery, String> {
        self.into_portable_recovery(PortableRecovery::Text)?
            .confirm(db, expected, Some(slots))
    }

    pub fn confirm_portable_illustrated_selected(
        self,
        db: &str,
        expected: &str,
        slots: Vec<u32>,
    ) -> Result<ApprovedRecovery, String> {
        self.into_portable_recovery(PortableRecovery::Illustrated)?
            .confirm(db, expected, Some(slots))
    }
}

impl RecoveryInput {
    fn options(&self, db: &str) -> Result<LegacyRecoveryOptions, String> {
        let mut choices = Vec::new();
        let review = inspect_target(db, |tx| {
            self.select(tx, db, Scope::Choices(&mut choices), |_| {})
        })?;
        Ok(LegacyRecoveryOptions {
            books: review.books,
            chapters: review.chapters,
            preview_id: review.preview_id,
            choices: Some(choices),
        })
    }

    /// Check consent before a server takes its collection lock. The apply
    /// step checks it again under the same reservation as the updates.
    fn confirm(
        self,
        db: &str,
        expected: &str,
        mut slots: Option<Vec<u32>>,
    ) -> Result<ApprovedRecovery, String> {
        validate_preview_id(expected)?;
        let review = if let Some(picks) = &mut slots {
            let count = self.books.len();
            if picks.is_empty() || picks.len() > count || picks.iter().any(|&s| s as usize >= count)
            {
                return Err("restore.invalid".into());
            }
            picks.sort_unstable();
            if picks.windows(2).any(|pair| pair[0] == pair[1]) {
                return Err("restore.invalid".into());
            }
            inspect_target(db, |tx| self.select(tx, db, Scope::Selected(picks), |_| {}))?
        } else {
            self.review(db)?
        };
        if review.preview_id != expected {
            return Err("restore.stale".into());
        }
        Ok(ApprovedRecovery {
            input: self,
            db: db.to_owned(),
            review,
            slots,
        })
    }

    fn review(&self, db: &str) -> Result<LegacyRecoveryReview, String> {
        inspect_target(db, |tx| self.select(tx, db, Scope::All, |_| {}))
    }

    fn select<'a>(
        &'a self,
        conn: &Connection,
        db: &str,
        mut scope: Scope<'_>,
        mut visit: impl FnMut(Target<'a>),
    ) -> Result<LegacyRecoveryReview, String> {
        let labeled = !matches!(&scope, Scope::All);
        let domain: &[u8] = match (self.portable, labeled) {
            (Some(_), false) => return Err("restore.invalid".into()),
            (Some(PortableRecovery::Illustrated), true) => {
                b"omnira/recover-portable/illustrated/selected/v1\0"
            }
            (Some(PortableRecovery::Text), true) => b"omnira/recover-portable/selected/v1\0",
            (None, true) => b"omnira/recover-legacy/selected/v1\0",
            (None, false) => b"omnira/recover-legacy/v1\0",
        };
        let mut identity = Sha256::new().chain_update(domain).chain_update(self.digest);
        let mut remaining = CHOICE_BYTES;
        let mut encoded = Vec::new();
        let mut books = 0;
        let mut chapters = 0;
        let has_legacy = table_exists(conn, "legacy_books").map_err(db_error)?;
        if has_legacy != table_exists(conn, "legacy_chapters").map_err(db_error)? {
            return Err("profile.damaged".into());
        }
        let illustrated = self.portable == Some(PortableRecovery::Illustrated);
        if has_legacy
            || (self.portable.is_some() && table_exists(conn, "books").map_err(db_error)?)
        {
            // Foreground startup owns schema upgrades. A delayed recovery
            // never creates a database or migrates one to make it eligible.
            if sqlite::schema_version(conn, false)? != sqlite::SCHEMA_VERSION {
                return Err("profile.storage".into());
            }
            let mut legacy = (has_legacy && !illustrated)
                .then(|| lookup(conn, None, true, labeled))
                .transpose()?;
            let mut linked = self
                .portable
                .map(|mode| lookup(conn, Some(mode), has_legacy, true))
                .transpose()?;
            // Both archive decoders cap input at 10,000 books and 100,000
            // chapters. The input owns the only copy of each recoverable body.
            for (book_index, book) in self.books.iter().enumerate() {
                let Some(book) = book else { continue };
                let (query, source, digest): (_, &dyn ToSql, _) = match &book.source {
                    RecoverySource::Legacy(id) => {
                        (legacy.as_mut(), id, legacy_digest(*id, &book.key))
                    }
                    RecoverySource::Linked(id) => {
                        (linked.as_mut(), id, linked_digest(id, &book.key))
                    }
                };
                let Some(query) = query else { continue };
                let mut rows = query
                    .book
                    .query(params![source, book.key, &digest[..]])
                    .map_err(db_error)?;
                let Some(row) = rows.next().map_err(db_error)? else {
                    continue;
                };
                let id = row.get::<_, u32>(0).map_err(db_error)?;
                let slot = book_index as u32;
                // Selected slots are sorted once. Only an eligible book can
                // advance the cursor, so a hidden or skipped slot fails closed.
                let include = match &scope {
                    Scope::Selected(slots) => slots.get(books as usize) == Some(&slot),
                    _ => true,
                };
                let mut eligible = 0u32;
                for (index, chapter) in book.chapters.iter().enumerate() {
                    let Some(chapter) = chapter else { continue };
                    let images = if illustrated {
                        let pages = book
                            .images
                            .get(&(index as u32))
                            .filter(|pages| !pages.is_empty())
                            .ok_or("restore.invalid")?;
                        Some(pages.as_slice())
                    } else {
                        None
                    };
                    let Some(ordinal) = query
                        .chapter
                        .query_row(params![id, chapter.key], |r| r.get::<_, u32>(0))
                        .optional()
                        .map_err(db_error)?
                    else {
                        continue;
                    };
                    // Fixed-width archive indices bind the reviewed source,
                    // keys, text and images through the exact archive digest. Bind
                    // each destination too, even if a swap keeps the counts.
                    if labeled {
                        identity.update([0]);
                    }
                    for value in [slot, index as u32, id, ordinal] {
                        identity.update(value.to_be_bytes());
                    }
                    if include {
                        visit(Target {
                            id,
                            ordinal,
                            chapter,
                            images,
                        });
                    }
                    eligible += 1;
                }
                if eligible == 0 {
                    continue;
                }
                if labeled {
                    // Hash the entire choice list on each pass. A change to
                    // the displayed list invalidates approval even if selected
                    // totals happen to stay the same.
                    let title = label(row, 1)?;
                    let author = label(row, 2)?;
                    identity.update([1]);
                    identity.update(slot.to_be_bytes());
                    identity.update(eligible.to_be_bytes());
                    for field in [title, author] {
                        identity.update((field.len() as u32).to_be_bytes());
                        identity.update(field.as_bytes());
                    }
                    if let Scope::Choices(choices) = &mut scope {
                        let choice = LegacyRecoveryBook {
                            slot,
                            title: title.to_owned(),
                            author: author.to_owned(),
                            chapters: eligible,
                        };
                        encoded.clear();
                        serde_json::to_writer(&mut encoded, &choice)
                            .map_err(|_| "restore.invalid")?;
                        remaining = remaining
                            .checked_sub(encoded.len() + 1)
                            .ok_or("restore.limit")?;
                        choices.push(choice);
                    }
                }
                if include {
                    books += 1;
                    chapters += eligible;
                }
            }
        }
        if let Scope::Selected(slots) = scope
            && books as usize != slots.len()
        {
            return Err("restore.stale".into());
        }
        let preview_id = Guard::new(db, &identity.finalize().into())?.finish();
        Ok(LegacyRecoveryReview {
            books,
            chapters,
            preview_id,
        })
    }
}

impl ApprovedRecovery {
    pub fn apply(self) -> Result<LegacyRecoveryReview, String> {
        if self.review.chapters == 0 {
            if self.input.review(&self.db)? != self.review {
                return Err("restore.stale".into());
            }
            return Ok(self.review);
        }
        let mut library = SqliteLibrary::open_existing(&self.db)?;
        let tx = library
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        diagnostics::require_restore(&tx)?;
        let mut targets = Vec::with_capacity(self.review.chapters as usize);
        let scope = self.slots.as_deref().map_or(Scope::All, Scope::Selected);
        let current = self.input.select(&tx, &self.db, scope, |target| {
            targets.push(target);
        })?;
        if current != self.review {
            return Err("restore.stale".into());
        }
        {
            let mut fill = tx
                .prepare(
                    "UPDATE chapters SET body=?3, available=1
                     WHERE book_id=?1 AND ordinal=?2 AND available=0 AND body=''",
                )
                .map_err(db_error)?;
            for target in targets {
                let body = target
                    .chapter
                    .staged
                    .as_ref()
                    .map(|text| text.read())
                    .transpose()?;
                let text = body.as_deref().unwrap_or(&target.chapter.text);
                if fill
                    .execute(params![target.id, target.ordinal, text])
                    .map_err(db_error)?
                    != 1
                {
                    return Err("profile.storage".into());
                }
                if let Some(images) = target.images {
                    chapter_images::save(&tx, target.id, target.ordinal, text, images)
                        .map_err(|_| "profile.storage")?;
                }
            }
        }
        tx.commit().map_err(db_error)?;
        Ok(current)
    }
}
