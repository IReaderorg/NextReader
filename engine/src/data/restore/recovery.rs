//! Explicitly recover missing text without altering ordinary duplicate imports.
use super::{
    Archive, Guard, LegacyBook, LegacyRecoveryBook, LegacyRecoveryOptions, LegacyRecoveryReview,
    PreparedRestore, SqliteLibrary, db_error, inspect_target, legacy_digest, table_exists,
    validate_preview_id,
};
use crate::data::{diagnostics, sqlite};
use crate::domain::collection_page::MAX_BOOK_METADATA_BYTES;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};

// Leave space for counts, the digest and array delimiters. Count escaped
// JSON bytes as well as bounding the metadata read for any one book.
const CHOICE_BYTES: usize = 4 * 1024 * 1024 - 256;

// The exact legacy identity must still own its original book. A migration
// and subsequent undo also advance link_revision. A queued download always
// has a download_jobs parent, even while paused.
const BOOK: &str = "FROM legacy_books old
    JOIN books b ON b.id=old.book_id
    WHERE old.source_id=?1 AND old.book_key=?2 AND b.digest=?3 AND b.link_revision=0
      AND NOT EXISTS(SELECT 1 FROM linked_books WHERE book_id=b.id)
      AND NOT EXISTS(SELECT 1 FROM migration_undo WHERE book_id=b.id)
      AND NOT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=b.id)";
const CHAPTER: &str = "SELECT c.ordinal FROM legacy_chapters old
    JOIN chapters c USING(book_id,ordinal)
    WHERE old.book_id=?1 AND old.chapter_key=?2 AND c.available=0 AND c.body=''
      AND NOT EXISTS(SELECT 1 FROM chapter_image_sets i
                     WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)";

/// The archive owns decoded bytes. Never reopen the path after approval.
pub struct ApprovedRecovery {
    input: RecoveryInput,
    db: String,
    review: LegacyRecoveryReview,
    slots: Option<Vec<u32>>,
}

struct RecoveryInput {
    digest: [u8; 32],
    books: Vec<LegacyBook>,
}

struct Target<'a> {
    id: u32,
    ordinal: u32,
    text: &'a str,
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
    /// This operation accepts only legacy input. Skipped pages can leave
    /// part of a chapter missing. Do not mark a partial copy available.
    fn into_recovery(self) -> Result<RecoveryInput, String> {
        let Archive::Legacy(input) = self.archive else {
            return Err("restore.invalid".into());
        };
        Ok(RecoveryInput {
            digest: self.input,
            books: input.into_recoverable_books()?,
        })
    }

    pub fn preview_missing(self, db: &str) -> Result<LegacyRecoveryReview, String> {
        self.into_recovery()?.review(db)
    }

    pub fn missing_options(self, db: &str) -> Result<LegacyRecoveryOptions, String> {
        let input = self.into_recovery()?;
        let mut choices = Vec::new();
        let review = inspect_target(db, |tx| {
            input.select(tx, db, Scope::Choices(&mut choices), |_| {})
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
    pub fn confirm_missing(self, db: &str, expected: &str) -> Result<ApprovedRecovery, String> {
        self.confirm_recovery(db, expected, None)
    }

    pub fn confirm_missing_selected(
        self,
        db: &str,
        expected: &str,
        mut slots: Vec<u32>,
    ) -> Result<ApprovedRecovery, String> {
        let Archive::Legacy(input) = &self.archive else {
            return Err("restore.invalid".into());
        };
        // Bound validation by the decoder's existing 10,000-book limit.
        let count = input.backup.books.len();
        if slots.is_empty() || slots.len() > count || slots.iter().any(|&s| s as usize >= count) {
            return Err("restore.invalid".into());
        }
        slots.sort_unstable();
        if slots.windows(2).any(|pair| pair[0] == pair[1]) {
            return Err("restore.invalid".into());
        }
        self.confirm_recovery(db, expected, Some(slots))
    }

    fn confirm_recovery(
        self,
        db: &str,
        expected: &str,
        slots: Option<Vec<u32>>,
    ) -> Result<ApprovedRecovery, String> {
        validate_preview_id(expected)?;
        let input = self.into_recovery()?;
        let review = match &slots {
            None => input.review(db)?,
            Some(picks) => inspect_target(db, |tx| {
                input.select(tx, db, Scope::Selected(picks), |_| {})
            })?,
        };
        if review.preview_id != expected {
            return Err("restore.stale".into());
        }
        Ok(ApprovedRecovery {
            input,
            db: db.to_owned(),
            review,
            slots,
        })
    }
}

impl RecoveryInput {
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
        let domain: &[u8] = if labeled {
            b"nextreader/recover-legacy/selected/v1\0"
        } else {
            b"nextreader/recover-legacy/v1\0"
        };
        let mut identity = Sha256::new().chain_update(domain).chain_update(self.digest);
        let mut remaining = CHOICE_BYTES;
        let mut encoded = Vec::new();
        let mut books = 0;
        let mut chapters = 0;
        let existing = table_exists(conn, "legacy_books").map_err(db_error)?;
        if existing != table_exists(conn, "legacy_chapters").map_err(db_error)? {
            return Err("profile.damaged".into());
        }
        if existing {
            // Foreground startup owns schema upgrades. A delayed recovery
            // never creates a database or migrates one to make it eligible.
            if sqlite::schema_version(conn, false)? != sqlite::SCHEMA_VERSION {
                return Err("profile.storage".into());
            }
            // Ordinary recovery keeps its ID-only lookup and original digest.
            // The new projection uses the same eligibility conditions without
            // reading an unbounded local title or author into the result row.
            let query = if labeled {
                format!(
                    "SELECT b.id,
                       CASE WHEN octet_length(b.title)+octet_length(b.author)
                            <= {MAX_BOOK_METADATA_BYTES} THEN b.title END,
                       CASE WHEN octet_length(b.title)+octet_length(b.author)
                            <= {MAX_BOOK_METADATA_BYTES} THEN b.author END {BOOK}"
                )
            } else {
                format!("SELECT b.id {BOOK}")
            };
            let mut find_book = conn.prepare(&query).map_err(db_error)?;
            let mut find_chapter = conn.prepare(CHAPTER).map_err(db_error)?;
            // The decoder caps this at 10,000 books and 100,000 chapters,
            // rejects duplicate keys and owns the only copy of each body.
            for (book_index, book) in self.books.iter().enumerate() {
                let digest = legacy_digest(book.source_id, &book.key);
                let mut rows = find_book
                    .query(params![book.source_id, book.key, &digest[..]])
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
                    let Some(text) = chapter.text.as_deref() else {
                        continue;
                    };
                    let Some(ordinal) = find_chapter
                        .query_row(params![id, chapter.key], |r| r.get::<_, u32>(0))
                        .optional()
                        .map_err(db_error)?
                    else {
                        continue;
                    };
                    // Fixed-width archive indices bind the reviewed source,
                    // keys and text through the exact archive digest. Bind
                    // each destination too, even if a swap keeps the counts.
                    if labeled {
                        identity.update([0]);
                    }
                    for value in [slot, index as u32, id, ordinal] {
                        identity.update(value.to_be_bytes());
                    }
                    if include {
                        visit(Target { id, ordinal, text });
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
                        serde_json::to_writer(&mut encoded, &choice).map_err(|_| "restore.invalid")?;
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
                if fill
                    .execute(params![target.id, target.ordinal, target.text])
                    .map_err(db_error)?
                    != 1
                {
                    return Err("profile.storage".into());
                }
            }
        }
        tx.commit().map_err(db_error)?;
        Ok(current)
    }
}
