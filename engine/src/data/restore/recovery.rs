//! Explicitly recover missing text without altering ordinary duplicate imports.
use super::{
    Archive, Guard, LegacyBook, LegacyRecoveryReview, PreparedRestore, SqliteLibrary, db_error,
    inspect_target, legacy_digest, table_exists, validate_preview_id,
};
use crate::data::{diagnostics, sqlite};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};

// The exact legacy identity must still own its original book. A migration
// and subsequent undo also advance link_revision. A queued download always
// has a download_jobs parent, even while paused.
const BOOK: &str = "SELECT b.id FROM legacy_books old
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

    /// Check consent before a server takes its collection lock. The apply
    /// step checks it again under the same reservation as the updates.
    pub fn confirm_missing(self, db: &str, expected: &str) -> Result<ApprovedRecovery, String> {
        validate_preview_id(expected)?;
        let input = self.into_recovery()?;
        let review = input.review(db)?;
        if review.preview_id != expected {
            return Err("restore.stale".into());
        }
        Ok(ApprovedRecovery {
            input,
            db: db.to_owned(),
            review,
        })
    }
}

impl RecoveryInput {
    fn review(&self, db: &str) -> Result<LegacyRecoveryReview, String> {
        inspect_target(db, |tx| self.select(tx, db, |_| {}))
    }

    fn select<'a>(
        &'a self,
        conn: &Connection,
        db: &str,
        mut visit: impl FnMut(Target<'a>),
    ) -> Result<LegacyRecoveryReview, String> {
        let mut identity = Sha256::new()
            .chain_update(b"nextreader/recover-legacy/v1\0")
            .chain_update(self.digest);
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
            let mut find_book = conn.prepare(BOOK).map_err(db_error)?;
            let mut find_chapter = conn.prepare(CHAPTER).map_err(db_error)?;
            // The decoder caps this at 10,000 books and 100,000 chapters,
            // rejects duplicate keys and owns the only copy of each body.
            for (book_index, book) in self.books.iter().enumerate() {
                let digest = legacy_digest(book.source_id, &book.key);
                let Some(id) = find_book
                    .query_row(params![book.source_id, book.key, &digest[..]], |r| {
                        r.get::<_, u32>(0)
                    })
                    .optional()
                    .map_err(db_error)?
                else {
                    continue;
                };
                let before = chapters;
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
                    for value in [book_index as u32, index as u32, id, ordinal] {
                        identity.update(value.to_be_bytes());
                    }
                    visit(Target { id, ordinal, text });
                    chapters += 1;
                }
                books += u32::from(chapters != before);
            }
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
        let current = self
            .input
            .select(&tx, &self.db, |target| targets.push(target))?;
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
