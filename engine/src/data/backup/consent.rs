//! Keep the approval scope beside the actual merge operations. Only domains
//! present in the archive can change a plan. The catalog is shared across
//! books, source identities, collections and reading history attachments.
use super::{Snapshot, existing_book, matched_ordinal, table_exists};
use crate::data::{restore::Guard, sqlite::db_error};
use rusqlite::Connection;

impl Snapshot {
    pub(in crate::data) fn bind(&self, conn: &Connection, guard: &mut Guard) -> Result<(), String> {
        guard.catalog(conn)?;
        if self.shelf.hide_empty_categories || !self.shelf.positions.is_empty() {
            // Clearing the preference can make a previously skipped layout eligible.
            guard.scan(
                conn,
                "category_display",
                "SELECT show_empty FROM category_display WHERE NOT EXISTS(SELECT 1 FROM categories)",
            )?;
        }
        self.media.bind(conn, guard)?;
        if !self.providers.is_empty() {
            guard.scan(
                conn,
                "provider_works",
                "SELECT book_id,work_key,revision FROM provider_works ORDER BY book_id",
            )?;
        }
        self.log.bind(conn, guard)?;
        if !self.quotes.is_empty() {
            guard.scan(
                conn,
                "saved_quotes",
                "SELECT * FROM saved_quotes ORDER BY id",
            )?;
        }
        if !self.rules.is_empty() {
            guard.scan(
                conn,
                "category_rules",
                "SELECT * FROM category_rules ORDER BY ordinal",
            )?;
        }
        if !self.text_rules.is_empty() {
            guard.scan(
                conn,
                "reading_rules",
                "SELECT * FROM reading_rules ORDER BY id",
            )?;
        }
        if self.strategy.is_some() {
            guard.scan(
                conn,
                "cloud_state",
                "SELECT strategy FROM cloud_state WHERE singleton=1 AND strategy IS NOT NULL",
            )?;
        }
        let translations = self
            .shelf
            .books
            .iter()
            .any(|entry| !entry.saved.translations.is_empty());
        let reviews = self
            .shelf
            .books
            .iter()
            .any(|entry| !entry.saved.reviews.is_empty());
        if reviews || translations || self.log.linked || !self.downloads.is_empty() {
            guard.scan(
                conn,
                "linked_books",
                "SELECT book_id,source_id,book_url FROM linked_books ORDER BY book_id",
            )?;
            guard.scan(
                conn,
                "linked_chapters",
                "SELECT * FROM linked_chapters ORDER BY book_id,ordinal",
            )?;
        }
        if !self.downloads.is_empty() {
            guard.scan(
                conn,
                "chapters",
                "SELECT book_id,ordinal,available FROM chapters ORDER BY book_id,ordinal",
            )?;
            guard.scan(
                conn,
                "download_clock",
                "SELECT revision FROM download_clock WHERE revision<>0",
            )?;
            guard.scan(
                conn,
                "download_jobs",
                "SELECT position,book_id,link_revision,completed,state,failure
                 FROM download_jobs ORDER BY position",
            )?;
            guard.scan(
                conn,
                "download_pending",
                "SELECT * FROM download_pending ORDER BY position",
            )?;
        }
        if reviews || translations || self.log.legacy {
            guard.scan(
                conn,
                "legacy_chapters",
                "SELECT book_id,ordinal,chapter_key FROM legacy_chapters ORDER BY book_id,ordinal",
            )?;
        }
        if reviews {
            guard.scan(
                conn,
                "book_reviews",
                "SELECT * FROM book_reviews ORDER BY book_id",
            )?;
            guard.scan(
                conn,
                "chapter_reviews",
                "SELECT * FROM chapter_reviews ORDER BY book_id,ordinal",
            )?;
        }
        if translations {
            guard.scan(
                conn,
                "saved_translations",
                "SELECT * FROM saved_translations ORDER BY book_id,ordinal",
            )?;
            self.bind_originals(conn, guard)?;
        }
        Ok(())
    }

    fn bind_originals(&self, conn: &Connection, guard: &mut Guard) -> Result<(), String> {
        let sources = table_exists(conn, "legacy_books").map_err(db_error)?;
        let books = table_exists(conn, "books").map_err(db_error)?;
        for entry in &self.shelf.books {
            if entry.saved.translations.is_empty() {
                continue;
            }
            let Some(id) = existing_book(conn, &entry.book, sources, books).map_err(db_error)?
            else {
                continue;
            };
            for translation in &entry.saved.translations {
                let index = translation.chapter_index;
                let chapter = &entry.chapters[index as usize];
                if let Some(ordinal) =
                    matched_ordinal(conn, id, &entry.book, chapter, index).map_err(db_error)?
                {
                    guard.chapter(conn, id, ordinal)?;
                }
            }
        }
        Ok(())
    }
}
