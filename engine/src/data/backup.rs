//! Portable data records. An archive never contains executable SQL or a database.
mod annotations;
mod category_rules;
mod clear;
pub use clear::clear_books;
mod cloud_sync;
mod consent;
mod downloads;
mod folder;
mod images;
mod media;
#[cfg(test)]
mod organization_tests;
mod providers;
mod quotes;
mod reading_rules;
mod reviews;
#[cfg(any(test, target_os = "android"))]
mod scheduled;
mod statistics;
mod translations;
use annotations::BackupAnnotation;
pub use folder::{export_to_folder, write_to_folder};
pub(in crate::data) use images::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS};

use super::linked::{INSERT_CHAPTER_LINK, INSERT_LINK, linked_digest};
use super::local::details;
use super::restore::{
    ENSURE_COLLECTION, INSERT_CHAPTER, INSERT_SOURCE_BOOK, INSERT_SOURCE_CHAPTER, LEGACY_SCHEMA,
    LINK_COLLECTION, PortableRecovery, PreparedRestore, RecoveryBook, RecoveryChapter,
    RecoverySource, RestoreNotice, RestoreNoticeKind, RestoreReport, legacy_digest,
    publication_on_promotion, table_exists, valid_publication,
};
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::category_rules::{CategoryRuleRecord, MAX_RULES};
use crate::domain::cloud_sync::CloudStrategy;
use crate::domain::linked::{chapter_key, validate_book, validate_text};
use crate::domain::migration::ProviderState;
use crate::domain::quotes::{MAX_QUOTES, QuoteRecord};
use crate::domain::reading_rules::{MAX_RULES as MAX_TEXT_RULES, TextRule};
use crate::domain::reviews::ReviewRecord;
use crate::domain::translations::TranslationRecord;
use crate::domain::{Illustrations, digest_with_illustrations};
use flate2::{Compression, bufread::GzDecoder, write::GzEncoder};
use prost::Message;
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, Write};

const MAGIC: &[u8] = b"OmniraBook\x1a\x01";
const LINKED_MAGIC: &[u8] = b"OmniraBook\x1a\x02";
const ANNOTATED_MAGIC: &[u8] = b"OmniraBook\x1a\x03";
const MIGRATED_MAGIC: &[u8] = b"OmniraBook\x1a\x04";
const READING_MAGIC: &[u8] = b"OmniraBook\x1a\x05";
const TRANSLATED_MAGIC: &[u8] = b"OmniraBook\x1a\x06";
const REVIEWED_MAGIC: &[u8] = b"OmniraBook\x1a\x07";
const QUOTED_MAGIC: &[u8] = b"OmniraBook\x1a\x08";
const RULES_MAGIC: &[u8] = b"OmniraBook\x1a\x09";
const TEXT_RULES_MAGIC: &[u8] = b"OmniraBook\x1a\x0a";
const DOWNLOADS_MAGIC: &[u8] = b"OmniraBook\x1a\x0b";
const CLOUD_MAGIC: &[u8] = b"OmniraBook\x1a\x0c";
const PENDING_MAGIC: &[u8] = b"OmniraBook\x1a\x0d";
const IMAGES_MAGIC: &[u8] = b"OmniraBook\x1a\x0e";
const PUBLICATION_MAGIC: &[u8] = b"OmniraBook\x1a\x0f";
// Older clients reject v16 rather than losing organization on restore.
// Libraries with default organization still use the oldest applicable version.
const ORGANIZATION_MAGIC: &[u8] = b"OmniraBook\x1a\x10";
// Only archives with explicit provider links need the book-ID mapping footer.
const PROVIDERS_MAGIC: &[u8] = b"OmniraBook\x1a\x11";
// Only titles or illustrated reading state require the v18 media section.
const MEDIA_MAGIC: &[u8] = b"OmniraBook\x1a\x12";
// Do not let older clients silently discard original IReader genres or dates.
const ORIGINAL_METADATA_MAGIC: &[u8] = b"OmniraBook\x1a\x13";
const MAX_MARKS: usize = 100_000;
const MIB: usize = 1024 * 1024;
pub const MAX_FILE: usize = 128 * MIB;
const MAX_EXPANDED: usize = 160 * MIB;
const MAX_BOOKS: usize = 10_000;
const MAX_CHAPTERS: usize = 100_000;
const MAX_COLLECTIONS: usize = 10_000;
pub(super) const MAX_MEMBERSHIPS: usize = 250_000;
const INVALID: &str = "The Omnira backup is incomplete or damaged.";
/// Preserved across legacy engine callers and mapped to a stable terminal code.
pub const LIMIT: &str = "This library exceeds Omnira backup limits.";

#[cfg(test)]
#[test]
fn transfer_streams_are_rewindable_and_use_the_portable_backup_format() {
    let dir = tempfile::tempdir().expect("temporary library");
    let db = dir.path().join("library.db").display().to_string();
    let mut file = export_file(&db).expect("export");
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).expect("read");
    assert_eq!(export(&db).expect("portable archive"), bytes);
    let target = dir.path().join("restored.db").display().to_string();
    restore_file(&target, file.try_clone().expect("handle"), false).expect("preview");
    restore_file(&target, file, true).expect("apply");
    let mut output = LimitedWriter {
        inner: Vec::new(),
        remaining: 2,
    };
    assert!(output.write_all(b"bad").is_err());
    assert!(output.inner.is_empty());
}

#[derive(Message)]
struct BackupHeader {
    #[prost(uint32, tag = "1")]
    books: u32,
    #[prost(uint32, tag = "2")]
    collections: u32,
    #[prost(uint32, tag = "3")]
    pending: u32,
    #[prost(uint32, tag = "4")]
    sessions: u32,
    #[prost(message, optional, tag = "5")]
    goals: Option<statistics::BackupGoals>,
    #[prost(uint32, tag = "6")]
    quotes: u32,
    #[prost(uint32, tag = "7")]
    rules: u32,
    #[prost(uint32, tag = "8")]
    text_rules: u32,
    #[prost(uint32, tag = "9")]
    downloads: u32,
    #[prost(uint32, tag = "10")]
    cloud: u32,
    #[prost(bool, tag = "11")]
    hide_empty_categories: bool,
}
impl BackupHeader {
    fn validate(&self) -> Result<(), String> {
        if (self.books as u64 + self.pending as u64) > MAX_BOOKS as u64
            || self.collections as usize > MAX_COLLECTIONS
            || self.sessions > statistics::MAX_SESSIONS
            || self.quotes as usize > MAX_QUOTES
            || self.rules as usize > MAX_RULES
            || self.text_rules as usize > MAX_TEXT_RULES
            || self.downloads as usize > crate::domain::downloads::MAX_JOBS
            || self.cloud > 1
        {
            return Err(LIMIT.into());
        }
        Ok(())
    }
}
#[derive(Message)]
struct BackupCollection {
    #[prost(uint32, tag = "1")]
    id: u32,
    #[prost(string, tag = "2")]
    name: String,
    #[prost(int64, tag = "3")]
    position: i64,
}

#[derive(Message)]
struct BackupBook {
    #[prost(bytes = "vec", tag = "1")]
    digest: Vec<u8>,
    #[prost(string, tag = "2")]
    title: String,
    #[prost(string, tag = "3")]
    author: String,
    #[prost(uint32, tag = "4")]
    count: u32,
    #[prost(uint32, tag = "5")]
    chapter: u32,
    #[prost(double, tag = "6")]
    progress: f64,
    #[prost(double, tag = "7")]
    last_read: f64,
    #[prost(bool, tag = "8")]
    favorite: bool,
    #[prost(bytes = "vec", optional, tag = "9")]
    cover: Option<Vec<u8>>,
    #[prost(fixed32, repeated, tag = "10")]
    collections: Vec<u32>,
    #[prost(message, optional, tag = "11")]
    source: Option<SourceBook>,
    #[prost(message, optional, tag = "12")]
    link: Option<BackupLink>,
    #[prost(uint32, tag = "13")]
    annotation_count: u32,
    #[prost(bool, tag = "14")]
    migrated: bool,
    #[prost(uint32, tag = "15")]
    translation_count: u32,
    #[prost(uint32, tag = "16")]
    review_count: u32,
    #[prost(int64, tag = "17")]
    publication_status: i64,
    #[prost(double, tag = "18")]
    last_updated: f64,
    #[prost(bool, tag = "19")]
    archived: bool,
    #[prost(int64, tag = "20")]
    pinned_order: i64,
    // Advisory local metadata. Older readers ignore this optional field.
    #[prost(string, optional, tag = "21")]
    details_v1: Option<String>,
}

#[derive(Message)]
struct BackupLink {
    #[prost(string, tag = "1")]
    source_id: String,
    #[prost(string, tag = "2")]
    book_url: String,
    #[prost(string, tag = "3")]
    synopsis: String,
    #[prost(string, repeated, tag = "4")]
    genres: Vec<String>,
}

impl BackupLink {
    fn validate(&self, book: &BackupBook, chapters: &[BackupChapter]) -> Result<[u8; 32], String> {
        let origin = validate_book(
            &self.source_id,
            &self.book_url,
            &book.title,
            &book.author,
            &self.synopsis,
            chapters.len(),
        )?;
        if origin.as_str() != self.book_url
            || !crate::domain::similar_titles::valid_genres(&self.genres)
        {
            return Err(INVALID.into());
        }
        let mut keys = HashSet::new();
        for chapter in chapters {
            if let Some(url) = chapter.link_url.as_deref()
                && (chapter_key(&origin, &chapter.title, url)? != url || !keys.insert(url))
            {
                return Err(INVALID.into());
            }
            chapter.validate_download()?;
        }
        if keys.is_empty() {
            return Err(INVALID.into());
        }
        Ok(linked_digest(&self.source_id, &self.book_url))
    }
}

#[derive(Message)]
struct BackupChapter {
    #[prost(string, tag = "1")]
    title: String,
    #[prost(string, tag = "2")]
    body: String,
    #[prost(bool, tag = "3")]
    bookmarked: bool,
    #[prost(bool, tag = "4")]
    available: bool,
    #[prost(bool, tag = "5")]
    was_read: bool,
    #[prost(message, optional, tag = "6")]
    source: Option<SourceChapter>,
    #[prost(double, tag = "7")]
    added_at: f64,
    #[prost(double, tag = "8")]
    visited_at: f64,
    #[prost(string, optional, tag = "9")]
    link_url: Option<String>,
    #[prost(int64, optional, tag = "11")]
    uploaded_at_ms: Option<i64>,
    // Absent for every pre-v14 record. The scalar is checked before reading
    // even one subsequent image frame or allocating the chapter page vector.
    #[prost(uint32, tag = "10")]
    image_count: u32,
}

impl BackupChapter {
    fn validate_download(&self) -> Result<(), String> {
        if self.available {
            if self.image_count == 0 || !self.body.is_empty() {
                validate_text(&self.body)?;
            }
        } else if !self.body.is_empty() || self.image_count > 0 {
            return Err(INVALID.into());
        }
        Ok(())
    }
}

#[derive(Message)]
struct SourceBook {
    #[prost(int64, tag = "1")]
    id: i64,
    #[prost(string, tag = "2")]
    key: String,
    #[prost(string, tag = "3")]
    title: String,
    #[prost(string, tag = "4")]
    author: String,
    #[prost(string, tag = "5")]
    description: String,
    #[prost(string, tag = "6")]
    cover_url: String,
    #[prost(string, tag = "7")]
    categories: String,
    // Only staged books carry these fields here. A complete book owns them itself.
    #[prost(int64, tag = "8")]
    publication_status: i64,
    #[prost(double, tag = "9")]
    last_updated: f64,
    #[prost(string, optional, tag = "10")]
    legacy_genres: Option<String>,
}
impl SourceBook {
    fn read(r: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            id: r.get(0)?,
            key: r.get(1)?,
            title: r.get(2)?,
            author: r.get(3)?,
            description: r.get(4)?,
            cover_url: r.get(5)?,
            categories: r.get(6)?,
            publication_status: r.get(7)?,
            last_updated: r.get(8)?,
            legacy_genres: r.get(9)?,
        })
    }
    fn has_publication(&self) -> bool {
        self.publication_status != 0 || self.last_updated != 0.0
    }
    fn validate(&self) -> Result<(), String> {
        if let Some(raw) = &self.legacy_genres {
            details::legacy_genres(raw).map_err(|_| INVALID)?;
        }
        if self.key.is_empty()
            || self.title.trim().is_empty()
            || !valid_publication(self.publication_status, self.last_updated)
            || self.categories.len() > MIB
            || serde_json::from_str::<Vec<String>>(&self.categories).is_err()
        {
            return Err(INVALID.into());
        }
        Ok(())
    }
    fn save(&self, conn: &Connection, book_id: Option<i64>) -> rusqlite::Result<()> {
        let (status, updated) = if book_id.is_some() {
            (0, 0.0)
        } else {
            (self.publication_status, self.last_updated)
        };
        conn.prepare_cached(INSERT_SOURCE_BOOK)?.execute(params![
            self.id,
            self.key,
            book_id,
            self.title,
            self.author,
            self.description,
            self.cover_url,
            self.categories,
            status,
            updated,
            self.legacy_genres,
        ])?;
        Ok(())
    }
}
#[derive(Message)]
struct SourceChapter {
    #[prost(string, tag = "1")]
    key: String,
    #[prost(int64, tag = "2")]
    order: i64,
    #[prost(double, optional, tag = "3")]
    number: Option<f64>,
    #[prost(int64, tag = "4")]
    page: i64,
    #[prost(int64, tag = "5")]
    last_read: i64,
    #[prost(double, tag = "6")]
    progress: f64,
    #[prost(int64, optional, tag = "7")]
    uploaded_at_ms: Option<i64>,
}

impl BackupBook {
    fn is_local(&self) -> bool {
        self.link.is_none() && self.source.is_none() && !self.migrated
    }

    // Linked and legacy identities come from their existing source keys.
    // Only a local import binds content (including pictures) into its digest.
    fn local_identity(&self) -> Option<Illustrations> {
        self.is_local().then(Illustrations::default)
    }

    fn imported_details(&self) -> Result<Option<crate::domain::ImportedBookDetails>, String> {
        let Some(value) = self.details_v1.as_deref() else {
            return Ok(None);
        };
        if !self.is_local() {
            return Err(INVALID.into());
        }
        details::decode(value).map(Some).map_err(|_| INVALID.into())
    }

    fn validate(
        &self,
        chapters: &[BackupChapter],
        local: Option<Illustrations>,
    ) -> Result<(), String> {
        if !self.migrated && self.link.is_some() && self.source.is_some()
            || self.migrated && self.link.is_none() && self.source.is_none()
            || self.title.trim().is_empty()
            || self.count as usize != chapters.len()
            || self.translation_count > self.count
            || self.review_count > self.count.saturating_add(1)
            || self.chapter >= self.count
            || !(0.0..=1.0).contains(&self.progress)
            || !self.last_read.is_finite()
            || self.last_read < 0.0
            || self.pinned_order < 0
            || !valid_publication(self.publication_status, self.last_updated)
            || self
                .cover
                .as_ref()
                .is_some_and(|c| c.len() > super::cover::MAX_COVER)
            || chapters.iter().any(|c| {
                c.link_url.is_some() && self.link.is_none()
                    || c.source.is_some() && self.source.is_none()
                    || c.image_count > 0
                        && (!self.migrated && self.source.is_some()
                            || c.validate_download().is_err())
                    || !self.migrated
                        && (c.link_url.is_some() != self.link.is_some()
                            || c.source.is_some() != self.source.is_some())
                    || c.uploaded_at_ms.is_some_and(|date| {
                        c.link_url.is_none() || !(1..=253_402_300_799_999).contains(&date)
                    })
                    || !c.added_at.is_finite()
                    || c.added_at < 0.0
                    || !c.visited_at.is_finite()
                    || c.visited_at < 0.0
            })
        {
            return Err(INVALID.into());
        }
        if let Some(source) = &self.source {
            source.validate()?;
            if source.has_publication() {
                return Err(INVALID.into());
            }
            let mut keys = HashSet::new();
            // Legacy records remain a contiguous prefix. Later additions from
            // a replacement source have no historical key or page position.
            for (i, c) in chapters.iter().enumerate() {
                let Some(item) = c.source.as_ref() else {
                    c.validate_download()?;
                    continue;
                };
                if i != keys.len()
                    || item.key.is_empty()
                    || !keys.insert(&item.key)
                    || !(0.0..=1.0).contains(&item.progress)
                    || item.number.is_some_and(|n| !n.is_finite())
                    || item
                        .uploaded_at_ms
                        .is_some_and(|date| !(1..=253_402_300_799_999).contains(&date))
                    || c.available == (c.image_count == 0 && c.body.trim().is_empty())
                {
                    return Err(INVALID.into());
                }
            }
            if keys.is_empty() {
                return Err(INVALID.into());
            }
        }
        let digest = if let Some(link) = &self.link {
            link.validate(self, chapters)?
        } else if let Some(source) = &self.source {
            legacy_digest(source.id, &source.key)
        } else {
            digest_with_illustrations(
                &self.title,
                &self.author,
                chapters.iter().map(|c| (c.title.as_str(), c.body.as_str())),
                local.ok_or(INVALID)?,
            )?
        };
        if self.digest != digest {
            return Err(INVALID.into());
        }
        Ok(())
    }
}

// One length-prefixed record at a time. Repeated books and chapters never allocate
// from a count in the input. Include every record length in the expansion budget.
trait Record: Message + Default {
    const MAX_BYTES: usize;
}
impl Record for BackupHeader {
    const MAX_BYTES: usize = 1024;
}
impl Record for BackupCollection {
    const MAX_BYTES: usize = 64 * 1024 + 16;
}
impl Record for SourceBook {
    const MAX_BYTES: usize = 2 * MIB;
}
impl Record for BackupBook {
    const MAX_BYTES: usize = 12 * MIB;
}
impl Record for BackupChapter {
    const MAX_BYTES: usize = 33 * MIB;
}
struct Frames<T> {
    stream: T,
    remaining: usize,
}
impl<T> Frames<T> {
    fn reserve<M: Record>(&mut self, len: usize) -> Result<(), String> {
        if len > M::MAX_BYTES {
            return Err(LIMIT.into());
        }
        self.remaining = self
            .remaining
            .checked_sub(len.saturating_add(4))
            .ok_or(LIMIT)?;
        Ok(())
    }
}
impl<W: Write> Frames<W> {
    fn put<M: Record>(&mut self, record: &M) -> Result<(), String> {
        let len = record.encoded_len();
        self.reserve::<M>(len)?;
        self.stream
            .write_all(&(len as u32).to_le_bytes())
            .and_then(|_| self.stream.write_all(&record.encode_to_vec()))
            .map_err(backup_write_error)
    }
}
impl<R: Read> Frames<R> {
    fn get<M: Record>(&mut self) -> Result<M, String> {
        let mut len = [0; 4];
        self.stream.read_exact(&mut len).map_err(|_| INVALID)?;
        let len = u32::from_le_bytes(len) as usize;
        self.reserve::<M>(len)?;
        let mut raw = Vec::new();
        self.stream
            .by_ref()
            .take(len as u64)
            .read_to_end(&mut raw)
            .map_err(|_| INVALID)?;
        if raw.len() != len {
            return Err(INVALID.into());
        }
        M::decode(raw.as_slice()).map_err(|_| INVALID.into())
    }
}

struct Entry {
    book: BackupBook,
    chapters: Vec<BackupChapter>,
    images: images::Pages,
    marks: Vec<BackupAnnotation>,
    saved: SavedData,
}

// A migrated linked book can also claim the legacy identity of its origin.
fn book_identities(books: &[Entry]) -> impl Iterator<Item = Vec<u8>> + '_ {
    books.iter().flat_map(|entry| {
        let book = &entry.book;
        let original = match (&book.link, &book.source) {
            (Some(_), Some(source)) => Some(legacy_digest(source.id, &source.key).to_vec()),
            _ => None,
        };
        std::iter::once(book.digest.clone()).chain(original)
    })
}

#[derive(Default)]
struct SavedData {
    translations: Vec<TranslationRecord>,
    reviews: Vec<ReviewRecord>,
}

/// A full collection can still accept updates. Compare distinct IDs only
/// when counts cannot prove that the merge fits. Apply rechecks under lock.
fn check_merge_limit<T>(
    conn: &Connection,
    incoming: &[T],
    limit: usize,
    count: fn(&Connection) -> Result<u32, String>,
    list: fn(&Connection) -> Result<Vec<T>, String>,
    id: fn(&T) -> &str,
) -> Result<(), String> {
    if incoming.len() > limit {
        return Err(LIMIT.into());
    }
    if count(conn)? as usize > limit - incoming.len() {
        let existing = list(conn)?;
        let ids: HashSet<_> = existing.iter().chain(incoming).map(id).collect();
        if ids.len() > limit {
            return Err(LIMIT.into());
        }
    }
    Ok(())
}

#[derive(Clone, Copy)]
struct LibraryCounts {
    quotes: u32,
    rules: u32,
    text_rules: u32,
    downloads: u32,
    cloud: u32,
}

fn version(
    linked: bool,
    annotated: bool,
    migrated: bool,
    reading: bool,
    translated: bool,
    reviewed: bool,
    counts: LibraryCounts,
) -> &'static [u8] {
    if counts.cloud > 0 {
        CLOUD_MAGIC
    } else if counts.downloads > 0 {
        DOWNLOADS_MAGIC
    } else if counts.text_rules > 0 {
        TEXT_RULES_MAGIC
    } else if counts.rules > 0 {
        RULES_MAGIC
    } else if counts.quotes > 0 {
        QUOTED_MAGIC
    } else if reviewed {
        REVIEWED_MAGIC
    } else if translated {
        TRANSLATED_MAGIC
    } else if reading {
        READING_MAGIC
    } else if migrated {
        MIGRATED_MAGIC
    } else if annotated {
        ANNOTATED_MAGIC
    } else if linked {
        LINKED_MAGIC
    } else {
        MAGIC
    }
}
pub(super) struct Snapshot {
    shelf: Shelf,
    providers: Vec<ProviderState>,
    media: media::Archive,
    log: statistics::Log,
    quotes: Vec<QuoteRecord>,
    rules: Vec<CategoryRuleRecord>,
    text_rules: Vec<TextRule>,
    downloads: Vec<downloads::Intent>,
    strategy: Option<CloudStrategy>,
}

struct Shelf {
    books: Vec<Entry>,
    collections: HashMap<u32, String>,
    positions: HashMap<i64, u32>,
    hide_empty_categories: bool,
    pending: Vec<SourceBook>,
}

pub fn export(db: &str) -> Result<Vec<u8>, String> {
    export_to(db, Vec::new())
}

/// One local export only. Restore identities and chapter text are inseparable.
#[derive(Clone, Copy)]
pub struct BackupSelection {
    pub covers: bool,
    pub annotations: bool,
    pub translations: bool,
    pub reviews: bool,
    pub quotes: bool,
    pub reading_rules: bool,
    pub statistics: bool,
    pub categories: bool,
    pub downloads: bool,
    pub cloud: bool,
}

impl BackupSelection {
    fn full(covers: bool) -> Self {
        Self {
            covers,
            annotations: true,
            translations: true,
            reviews: true,
            quotes: true,
            reading_rules: true,
            statistics: true,
            categories: true,
            downloads: true,
            cloud: true,
        }
    }

    fn source(self, row: &rusqlite::Row<'_>) -> rusqlite::Result<SourceBook> {
        let mut book = SourceBook::read(row)?;
        if !self.categories {
            book.categories = "[]".into();
        }
        // The cover option controls cached image bytes. Keep the source URL
        // so an offline restore can fetch the image again later.
        Ok(book)
    }
}

pub fn export_custom(db: &str, selection: BackupSelection) -> Result<Vec<u8>, String> {
    if selection.translations {
        super::translations::migrate(db)?;
    }
    let mut library = SqliteLibrary::open_existing(db)?;
    let txn = library.connection().transaction().map_err(db_error)?;
    write_selected(txn, Vec::new(), selection)
}

/// Keep Drive transfers off the bridge and in the app's private directory.
pub(crate) fn export_file(db: &str) -> Result<File, String> {
    let parent = std::path::Path::new(db).parent().ok_or(INVALID)?;
    let file = tempfile::tempfile_in(parent).map_err(|_| "Cannot create an Omnira backup.")?;
    // The local backup switch does not change Drive's existing full export.
    let mut file = export_configured_to(db, file, Some(true))?;
    file.rewind().map_err(|_| INVALID)?;
    Ok(file)
}

struct LimitedWriter<W> {
    inner: W,
    remaining: usize,
}

impl<W: Write> Write for LimitedWriter<W> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        if bytes.len() > self.remaining {
            return Err(std::io::ErrorKind::FileTooLarge.into());
        }
        let written = self.inner.write(bytes)?;
        self.remaining -= written;
        Ok(written)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.inner.flush()
    }
}

fn backup_write_error(error: std::io::Error) -> String {
    if error.kind() == std::io::ErrorKind::FileTooLarge {
        LIMIT.into()
    } else {
        "Cannot create an Omnira backup.".into()
    }
}

/// The read transaction spans the entire snapshot, including every chapter body.
pub fn export_to<W: Write>(db: &str, inner: W) -> Result<W, String> {
    export_configured_to(db, inner, None)
}

/// An explicit choice affects only this archive. Otherwise read the saved
/// preference in the same transaction as the book data.
pub fn export_configured_to<W: Write>(
    db: &str,
    inner: W,
    include_covers: Option<bool>,
) -> Result<W, String> {
    super::translations::migrate(db)?;
    let mut library = SqliteLibrary::open(db)?;
    let txn = library.connection().transaction().map_err(db_error)?;
    let include_covers = match include_covers {
        Some(value) => value,
        None => super::sync_config::include_covers_in(&txn)?,
    };
    write_archive(txn, inner, include_covers)
}

fn write_archive<W: Write>(
    txn: rusqlite::Transaction<'_>,
    inner: W,
    include_covers: bool,
) -> Result<W, String> {
    write_selected(txn, inner, BackupSelection::full(include_covers))
}

fn write_selected<W: Write>(
    txn: rusqlite::Transaction<'_>,
    inner: W,
    selection: BackupSelection,
) -> Result<W, String> {
    let data = write_snapshot_in(&txn, inner, selection)?;
    txn.commit().map_err(db_error)?;
    Ok(data)
}

fn write_snapshot_in<W: Write>(
    txn: &Connection,
    inner: W,
    selection: BackupSelection,
) -> Result<W, String> {
    let text_rules = if selection.reading_rules {
        super::reading_rules::rules_in(txn, None)?
    } else {
        Vec::new()
    };
    let counts = LibraryCounts {
        quotes: if selection.quotes {
            super::quotes::count_in(txn)?
        } else {
            0
        },
        rules: if selection.categories {
            super::category_rules::count_in(txn)?
        } else {
            0
        },
        text_rules: text_rules.len() as u32,
        downloads: if selection.downloads {
            downloads::count(txn)?
        } else {
            0
        },
        cloud: if selection.cloud {
            cloud_sync::count(txn)?
        } else {
            0
        },
    };
    // Old readers must reject features they cannot preserve.
    let mut images = images::Writer::inspect(txn)?;
    let legacy = table_exists(txn, "legacy_books").map_err(db_error)?;
    let publication = txn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM books WHERE publication_status<>0 OR last_updated<>0)",
            [],
            |row| row.get::<_, bool>(0),
        )
        .map_err(db_error)?
        || legacy
            && txn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM legacy_books WHERE book_id IS NULL
                       AND (publication_status<>0 OR last_updated<>0))",
                    [],
                    |row| row.get::<_, bool>(0),
                )
                .map_err(db_error)?;
    let organized: bool = txn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM book_organization o JOIN books b ON b.id=o.book_id
                        WHERE o.archived<>0 OR o.pinned_order<>0)",
            [],
            |row| row.get(0),
        )
        .map_err(db_error)?;
    let category_layout = selection.categories && txn.query_row(
        "SELECT EXISTS(SELECT 1 FROM category_order o JOIN categories c ON c.id=o.category_id)
             OR EXISTS(SELECT 1 FROM category_display WHERE singleton=1 AND show_empty=0)",
        [], |r| r.get::<_, bool>(0),
    ).map_err(db_error)?;
    let media = media::collect(txn)?;
    let providers = providers::present(txn)?;
    let original_metadata = legacy
        && txn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM legacy_books WHERE legacy_genres IS NOT NULL)
             OR EXISTS(SELECT 1 FROM legacy_chapters l JOIN chapters c USING(book_id,ordinal)
                       WHERE c.imported_upload_ms IS NOT NULL)",
                [],
                |row| row.get::<_, bool>(0),
            )
            .map_err(db_error)?;
    let magic = if original_metadata {
        ORIGINAL_METADATA_MAGIC
    } else if media.present() {
        MEDIA_MAGIC
    } else if providers {
        PROVIDERS_MAGIC
    } else if organized || category_layout {
        ORGANIZATION_MAGIC
    } else if publication {
        PUBLICATION_MAGIC
    } else if images.has_sets() {
        IMAGES_MAGIC
    } else {
        txn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM linked_books), EXISTS(SELECT 1 FROM annotations), EXISTS(SELECT 1 FROM books WHERE link_revision>0),
             EXISTS(SELECT 1 FROM reading_sessions) OR EXISTS(SELECT 1 FROM reading_goals),
             EXISTS(SELECT 1 FROM saved_translations),
             EXISTS(SELECT 1 FROM book_reviews) OR EXISTS(SELECT 1 FROM chapter_reviews),
             EXISTS(SELECT 1 FROM reading_pending_chapters)",
            [],
            |r| if selection.statistics && r.get::<_,bool>(6)? {
                Ok(PENDING_MAGIC)
            } else {
                Ok(version(
                    r.get(0)?, selection.annotations && r.get(1)?, r.get(2)?,
                    selection.statistics && r.get(3)?, selection.translations && r.get(4)?,
                    selection.reviews && r.get(5)?, counts,
                ))
            },
        )
        .map_err(db_error)?
    };
    let mut writer = LimitedWriter {
        inner,
        remaining: MAX_FILE,
    };
    writer
        .write_all(magic)
        .map_err(|_| "Cannot create an Omnira backup.")?;
    let mut out = Frames {
        stream: GzEncoder::new(writer, Compression::fast()),
        remaining: MAX_EXPANDED,
    };
    write_snapshot(txn, &mut out, counts, legacy, selection, &mut images)?;
    if images.has_sets() {
        return Err(INVALID.into());
    }
    if selection.statistics {
        statistics::write(txn, &mut out)?;
    }
    if selection.quotes {
        quotes::write(txn, &mut out, counts.quotes)?;
    }
    if selection.categories {
        category_rules::write(txn, &mut out, counts.rules)?;
    }
    if selection.reading_rules {
        reading_rules::write(txn, &mut out, text_rules)?;
    }
    if selection.downloads {
        downloads::write(txn, &mut out, counts.downloads)?;
    }
    if selection.cloud {
        cloud_sync::write(txn, &mut out, counts.cloud)?;
    }
    if magic == MEDIA_MAGIC || magic == ORIGINAL_METADATA_MAGIC {
        media.write(&mut out, providers)?;
    }
    if providers {
        providers::write(txn, &mut out)?;
    }
    let data = out.stream.finish().map_err(backup_write_error)?;
    Ok(data.inner)
}

const SOURCES: &str = "SELECT source_id,book_key,title,author,description,cover_url,category_names,
            publication_status,last_updated,legacy_genres FROM legacy_books";

fn write_catalog(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    legacy: bool,
    counts: LibraryCounts,
    selection: BackupSelection,
) -> Result<(), String> {
    let pending = if legacy {
        conn.query_row(
            "SELECT count(*) FROM legacy_books WHERE book_id IS NULL",
            [],
            |r| r.get(0),
        )
        .map_err(db_error)?
    } else {
        0
    };
    let header = conn
        .query_row(
            "SELECT (SELECT count(*) FROM books),(SELECT count(*) FROM categories),
             (SELECT count(*) FROM reading_sessions),
             EXISTS(SELECT 1 FROM category_display WHERE singleton=1 AND show_empty=0)",
            [],
            |r| {
                Ok(BackupHeader {
                    books: r.get(0)?,
                    collections: if selection.categories { r.get(1)? } else { 0 },
                    pending,
                    sessions: if selection.statistics { r.get(2)? } else { 0 },
                    goals: if selection.statistics {
                        super::statistics::goals(conn)?.map(Into::into)
                    } else {
                        None
                    },
                    quotes: counts.quotes,
                    rules: counts.rules,
                    text_rules: counts.text_rules,
                    downloads: counts.downloads,
                    cloud: counts.cloud,
                    hide_empty_categories: selection.categories && r.get(3)?,
                })
            },
        )
        .map_err(db_error)?;
    header.validate()?;
    out.put(&header)?;
    let mut collections = conn
        .prepare(
            "SELECT c.id,c.name,coalesce(o.position,0) FROM categories c
                  LEFT JOIN category_order o ON o.category_id=c.id WHERE ?1 ORDER BY c.id",
        )
        .map_err(db_error)?;
    for row in collections
        .query_map([selection.categories], |r| {
            Ok(BackupCollection {
                id: r.get(0)?,
                name: r.get(1)?,
                position: r.get(2)?,
            })
        })
        .map_err(db_error)?
    {
        out.put(&row.map_err(db_error)?)?;
    }
    if pending > 0 {
        let mut staged = conn
            .prepare(&format!(
                "{SOURCES} WHERE book_id IS NULL ORDER BY source_id,book_key"
            ))
            .map_err(db_error)?;
        for row in staged
            .query_map([], |r| selection.source(r))
            .map_err(db_error)?
        {
            let source = row.map_err(db_error)?;
            source.validate()?;
            out.put(&source)?;
        }
    }
    Ok(())
}

fn write_snapshot(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    counts: LibraryCounts,
    legacy: bool,
    selection: BackupSelection,
    images: &mut images::Writer,
) -> Result<(), String> {
    write_catalog(conn, out, legacy, counts, selection)?;
    let has_details = table_exists(conn, "imported_book_details").map_err(db_error)?
        && conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM imported_book_details)",
                [],
                |r| r.get::<_, bool>(0),
            )
            .map_err(db_error)?;
    let mut memberships = conn
        .prepare("SELECT category_id FROM membership WHERE book_id=?1 AND ?2 ORDER BY category_id")
        .map_err(db_error)?;
    let mut links = MAX_MEMBERSHIPS;
    let mut source = if legacy {
        Some(
            conn.prepare(&format!("{SOURCES} WHERE book_id=?"))
                .map_err(db_error)?,
        )
    } else {
        None
    };
    let mut mark_rows=conn.prepare("SELECT ordinal,start_utf16,end_utf16,quote,note,color,revision,updated_at,body_hash,prefix,suffix
        FROM annotations WHERE book_id=? ORDER BY ordinal,start_utf16,id").map_err(db_error)?;
    let mut remaining_marks = MAX_MARKS;
    // Check storage lengths in SQLite before materializing large fields.
    // An excluded cover is deliberately never read, even if it is oversized.
    let mut books = conn
        .prepare(
            "SELECT id,digest,title,author,chapter_count,chapter,progress,last_read,favorite,
                    CASE WHEN ?1 AND octet_length(cover)<=?2 THEN cover END,
                    source_id,book_url,synopsis,(SELECT count(*) FROM annotations WHERE book_id=books.id),link_revision>0,
                    (SELECT count(*) FROM saved_translations WHERE book_id=books.id),
                    (SELECT count(*) FROM book_reviews WHERE book_id=books.id)
                    + (SELECT count(*) FROM chapter_reviews WHERE book_id=books.id),
                    ?1 AND coalesce(octet_length(cover)>?2,0),
                    books.publication_status,books.last_updated,linked_books.genres_json,
                    coalesce(o.archived,0),coalesce(o.pinned_order,0) FROM books
             LEFT JOIN book_organization o ON books.id=o.book_id
             LEFT JOIN linked_books ON books.id=linked_books.book_id ORDER BY id",
        )
        .map_err(db_error)?;
    let mut pages = conn
        .prepare(if legacy {
            "SELECT ordinal,title,CASE WHEN octet_length(body)<=?2 THEN body END,
                    bookmarked,available,was_read,added_at,visited_at,
                    chapter_url,chapter_key,source_order,chapter_number,last_page_read,last_read_ms,
                    progress,uploaded_at_ms,imported_upload_ms
             FROM chapters LEFT JOIN linked_chapters USING(book_id,ordinal)
             LEFT JOIN legacy_chapters USING(book_id,ordinal)
             WHERE book_id=?1 ORDER BY ordinal"
        } else {
            "SELECT ordinal,title,CASE WHEN octet_length(body)<=?2 THEN body END,
                    bookmarked,available,was_read,added_at,visited_at,chapter_url,uploaded_at_ms
             FROM chapters LEFT JOIN linked_chapters USING(book_id,ordinal)
             WHERE book_id=?1 ORDER BY ordinal"
        })
        .map_err(db_error)?;
    let rows = books
        .query_map(
            params![selection.covers, super::cover::MAX_COVER as i64],
            |r| {
                if r.get::<_, bool>(17)? {
                    return Ok(None);
                }
                Ok(Some((
                    r.get::<_, i64>(0)?,
                    BackupBook {
                        digest: r.get(1)?,
                        title: r.get(2)?,
                        author: r.get(3)?,
                        count: r.get(4)?,
                        chapter: r.get(5)?,
                        progress: r.get(6)?,
                        last_read: r.get(7)?,
                        favorite: r.get(8)?,
                        cover: r.get(9)?,
                        collections: Vec::new(),
                        source: None,
                        annotation_count: if selection.annotations { r.get(13)? } else { 0 },
                        migrated: r.get(14)?,
                        translation_count: if selection.translations {
                            r.get(15)?
                        } else {
                            0
                        },
                        review_count: if selection.reviews { r.get(16)? } else { 0 },
                        publication_status: r.get(18)?,
                        last_updated: r.get(19)?,
                        archived: r.get(21)?,
                        pinned_order: r.get(22)?,
                        details_v1: None,
                        link: match r.get(10)? {
                            Some(source_id) => Some(BackupLink {
                                source_id,
                                book_url: r.get(11)?,
                                synopsis: r.get(12)?,
                                genres: super::similar_titles::decode(r.get(20)?)?
                                    .unwrap_or_default(),
                            }),
                            None => None,
                        },
                    },
                )))
            },
        )
        .map_err(db_error)?;
    let mut remaining = MAX_CHAPTERS;
    for row in rows {
        let (id, mut book) = row.map_err(db_error)?.ok_or(LIMIT)?;
        if let Some(s) = source.as_mut() {
            book.source = s
                .query_row([id], |r| selection.source(r))
                .optional()
                .map_err(db_error)?;
        }
        if has_details && book.is_local() {
            book.details_v1 = details::encoded(conn, u32::try_from(id).map_err(|_| INVALID)?)?;
        }
        for category in memberships
            .query_map(params![id, selection.categories], |r| r.get(0))
            .map_err(db_error)?
        {
            links = links.checked_sub(1).ok_or(LIMIT)?;
            book.collections.push(category.map_err(db_error)?);
        }
        remaining = remaining.checked_sub(book.count as usize).ok_or(LIMIT)?;
        out.put(&book)?;
        let records = pages
            .query_map(params![id, BackupChapter::MAX_BYTES as i64], |r| {
                let Some(body) = r.get(2)? else {
                    return Ok(None);
                };
                let source = if book.source.is_some()
                    && let Some(key) = r.get::<_, Option<String>>(9)?
                {
                    Some(SourceChapter {
                        key,
                        order: r.get(10)?,
                        number: r.get(11)?,
                        page: r.get(12)?,
                        last_read: r.get(13)?,
                        progress: r.get(14)?,
                        uploaded_at_ms: r.get("imported_upload_ms")?,
                    })
                } else {
                    None
                };
                Ok(Some((
                    r.get::<_, u32>(0)? as usize,
                    BackupChapter {
                        title: r.get(1)?,
                        body,
                        bookmarked: r.get(3)?,
                        available: r.get(4)?,
                        was_read: r.get(5)?,
                        added_at: r.get(6)?,
                        visited_at: r.get(7)?,
                        link_url: r.get(8)?,
                        uploaded_at_ms: r.get("uploaded_at_ms")?,
                        source,
                        image_count: 0,
                    },
                )))
            })
            .map_err(db_error)?;
        let mut chapters = Vec::new();
        let mut local = book.local_identity();
        for record in records {
            let (ordinal, mut chapter) = record.map_err(db_error)?.ok_or(LIMIT)?;
            if ordinal != chapters.len() || ordinal >= book.count as usize {
                return Err(INVALID.into());
            }
            images.write(conn, out, id, ordinal as u32, &mut chapter, local.as_mut())?;
            chapters.push(chapter);
        }
        book.validate(&chapters, local)?;
        remaining_marks = remaining_marks
            .checked_sub(book.annotation_count as usize)
            .ok_or(LIMIT)?;
        if book.annotation_count > 0 {
            let mut marks = Vec::new();
            for row in mark_rows
                .query_map([id], BackupAnnotation::read)
                .map_err(db_error)?
            {
                let mark = row.map_err(db_error)?;
                // Charge the archive budget before retaining another annotation.
                out.put(&mark)?;
                marks.push(mark);
            }
            annotations::validate(&marks, &chapters, book.migrated)?;
        }
        if book.translation_count != 0 {
            translations::write(conn, out, id, &book)?;
        }
        if book.review_count != 0 {
            reviews::write(conn, out, id, &book)?;
        }
    }
    Ok(())
}

/// Hash the exact bytes fed to the verified parser, even when the file is
/// replaced while it is open. Do not reopen for a separate fingerprint pass.
struct ArchiveReader<'a>(File, &'a mut Sha256);
impl Read for ArchiveReader<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        let count = self.0.read(buffer)?;
        self.1.update(&buffer[..count]);
        Ok(count)
    }
}

pub(super) fn read_snapshot(mut file: File, digest: &mut Sha256) -> Result<Snapshot, String> {
    let info = file.metadata().map_err(|_| INVALID)?;
    if !info.is_file() || info.len() > MAX_FILE as u64 {
        return Err(LIMIT.into());
    }
    file.rewind().map_err(|_| INVALID)?;
    let mut file = ArchiveReader(file, digest);
    let mut magic = [0u8; MAGIC.len()];
    file.read_exact(&mut magic).map_err(|_| INVALID)?;
    if magic != MAGIC
        && magic != LINKED_MAGIC
        && magic != ANNOTATED_MAGIC
        && magic != MIGRATED_MAGIC
        && magic != READING_MAGIC
        && magic != TRANSLATED_MAGIC
        && magic != REVIEWED_MAGIC
        && magic != QUOTED_MAGIC
        && magic != RULES_MAGIC
        && magic != TEXT_RULES_MAGIC
        && magic != DOWNLOADS_MAGIC
        && magic != CLOUD_MAGIC
        && magic != PENDING_MAGIC
        && magic != IMAGES_MAGIC
        && magic != PUBLICATION_MAGIC
        && magic != ORGANIZATION_MAGIC
        && magic != PROVIDERS_MAGIC
        && magic != MEDIA_MAGIC
        && magic != ORIGINAL_METADATA_MAGIC
    {
        return Err("Choose a supported Omnira .nrb backup.".into());
    }
    let expected = info.len().checked_sub(MAGIC.len() as u64).ok_or(INVALID)?;
    let input = BufReader::new(file.take(expected + 1));
    let mut frames = Frames {
        stream: GzDecoder::new(input),
        remaining: MAX_EXPANDED,
    };
    let header: BackupHeader = frames.get()?;
    header.validate()?;
    let mut collections = HashMap::new();
    let mut positions = HashMap::new();
    let hide_empty_categories = header.hide_empty_categories;

    for _ in 0..header.collections {
        let collection: BackupCollection = frames.get()?;
        if collection.name.trim().is_empty()
            || collection.name.len() > 64 * 1024
            || collection.position < 0
            || (collection.position > 0
                && positions
                    .insert(collection.position, collection.id)
                    .is_some())
            || collections.insert(collection.id, collection.name).is_some()
        {
            return Err(INVALID.into());
        }
    }
    if collections.values().collect::<HashSet<_>>().len() != collections.len() {
        return Err(INVALID.into());
    }
    let mut original_metadata = false;
    let mut pending = Vec::new();
    for _ in 0..header.pending {
        let source: SourceBook = frames.get()?;
        source.validate()?;
        original_metadata |= source.legacy_genres.is_some();
        pending.push(source);
    }
    let mut links = MAX_MEMBERSHIPS;
    let mut books = Vec::new();
    let mut remaining = MAX_CHAPTERS;
    let mut remaining_marks = MAX_MARKS;
    let mut image_budget = images::Budget::new();
    for position in 0..header.books {
        let book: BackupBook = frames.get()?;
        original_metadata |= book
            .source
            .as_ref()
            .is_some_and(|s| s.legacy_genres.is_some());
        // Validate even duplicate records before offering a restore preview.
        let _ = book.imported_details()?;
        links = links.checked_sub(book.collections.len()).ok_or(LIMIT)?;
        if book.collections.windows(2).any(|w| w[0] >= w[1])
            || book
                .collections
                .iter()
                .any(|id| !collections.contains_key(id))
        {
            return Err(INVALID.into());
        }
        remaining = remaining.checked_sub(book.count as usize).ok_or(LIMIT)?;
        let mut chapters = Vec::new();
        let mut images = images::Pages::new();
        let mut local = book.local_identity();
        for index in 0..book.count {
            let chapter: BackupChapter = frames.get()?;
            original_metadata |= chapter
                .source
                .as_ref()
                .is_some_and(|s| s.uploaded_at_ms.is_some());
            if chapter.image_count > 0 {
                if (magic != IMAGES_MAGIC
                    && magic != PUBLICATION_MAGIC
                    && magic != ORGANIZATION_MAGIC
                    && magic != PROVIDERS_MAGIC
                    && magic != MEDIA_MAGIC
                    && magic != ORIGINAL_METADATA_MAGIC)
                    || !book.migrated && book.source.is_some()
                {
                    return Err(INVALID.into());
                }
                chapter.validate_download()?;
                images.insert(
                    index,
                    image_budget.read(&mut frames, &chapter, index, local.as_mut())?,
                );
            }
            chapters.push(chapter);
        }
        book.validate(&chapters, local)?;
        remaining_marks = remaining_marks
            .checked_sub(book.annotation_count as usize)
            .ok_or(LIMIT)?;
        let mut marks = Vec::new();
        for _ in 0..book.annotation_count {
            marks.push(frames.get()?);
        }
        annotations::validate(&marks, &chapters, book.migrated)?;
        let saved = SavedData {
            translations: translations::read(&mut frames, position + 1, &book)?,
            reviews: reviews::read(&mut frames, position + 1, &book)?,
        };
        books.push(Entry {
            book,
            chapters,
            images,
            marks,
            saved,
        });
    }
    if original_metadata != (magic == ORIGINAL_METADATA_MAGIC) {
        return Err(INVALID.into());
    }
    let has_media_section = magic == MEDIA_MAGIC || original_metadata;
    if header.text_rules > 0
        || header.downloads > 0
        || magic == PROVIDERS_MAGIC
        || has_media_section
    {
        // Each portable rule or job must resolve to one distinct book frame.
        // A normal export is unique by digest. Reject ambiguous scopes before
        // either a read-only preview or an apply can allocate destination IDs.
        let mut identities = HashSet::new();
        for identity in book_identities(&books) {
            if !identities.insert(identity) {
                return Err(INVALID.into());
            }
        }
    }
    let counts = LibraryCounts {
        quotes: header.quotes,
        rules: header.rules,
        text_rules: header.text_rules,
        downloads: header.downloads,
        cloud: header.cloud,
    };
    let reading = header.sessions > 0 || header.goals.is_some();
    let log = statistics::read(&mut frames, header, &books)?;
    let expected = if hide_empty_categories
        || !positions.is_empty()
        || books
            .iter()
            .any(|e| e.book.archived || e.book.pinned_order > 0)
    {
        ORGANIZATION_MAGIC
    } else if pending.iter().any(SourceBook::has_publication)
        || books
            .iter()
            .any(|e| e.book.publication_status != 0 || e.book.last_updated != 0.0)
    {
        PUBLICATION_MAGIC
    } else if image_budget.any() {
        IMAGES_MAGIC
    } else if log.has_pending() {
        PENDING_MAGIC
    } else {
        version(
            books.iter().any(|e| e.book.link.is_some()),
            remaining_marks != MAX_MARKS,
            books.iter().any(|e| e.book.migrated),
            reading,
            books.iter().any(|e| !e.saved.translations.is_empty()),
            books.iter().any(|e| !e.saved.reviews.is_empty()),
            counts,
        )
    };
    if magic != expected && magic != PROVIDERS_MAGIC && !has_media_section {
        return Err(INVALID.into());
    }
    let quotes = quotes::read(&mut frames, counts.quotes)?;
    let rules = category_rules::read(&mut frames, counts.rules, &collections)?;
    let text_rules = reading_rules::read(&mut frames, counts.text_rules, books.len())?;
    let downloads = downloads::read(&mut frames, counts.downloads, &books)?;
    let strategy = cloud_sync::read(&mut frames, counts.cloud)?;
    let (media, has_providers) = if has_media_section {
        media::read(&mut frames, &books, original_metadata)?
    } else {
        (media::Archive::default(), magic == PROVIDERS_MAGIC)
    };
    let providers = if has_providers {
        providers::read(&mut frames, &books)?
    } else {
        Vec::new()
    };
    // Force gzip trailer verification and reject trailing bytes or concatenated archives.
    if frames.stream.read(&mut [0]).map_err(|_| INVALID)? != 0
        || !frames
            .stream
            .get_mut()
            .fill_buf()
            .map_err(|_| INVALID)?
            .is_empty()
        || frames.stream.get_ref().get_ref().limit() != 1
    {
        return Err(INVALID.into());
    }
    Ok(Snapshot {
        media,
        providers,
        shelf: Shelf {
            books,
            collections,
            positions,
            hide_empty_categories,
            pending,
        },
        log,
        quotes,
        rules,
        text_rules,
        downloads,
        strategy,
    })
}

fn insert(
    conn: &Connection,
    book: &BackupBook,
    chapters: &[BackupChapter],
    marks: &[BackupAnnotation],
    collections: &HashMap<u32, String>,
) -> rusqlite::Result<u32> {
    let (status, updated) = match &book.source {
        Some(source) => publication_on_promotion(
            conn,
            source.id,
            &source.key,
            book.publication_status,
            book.last_updated,
        )?,
        None => (book.publication_status, book.last_updated),
    };
    conn.prepare_cached(
        "INSERT INTO books(digest,title,author,chapter_count,chapter,progress,
                          last_read,favorite,cover,link_revision,publication_status,last_updated)
         VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
    )?
    .execute(params![
        book.digest,
        book.title,
        book.author,
        book.count,
        book.chapter,
        book.progress,
        book.last_read,
        book.favorite,
        book.cover,
        book.migrated,
        status,
        updated,
    ])?;
    let id = conn.last_insert_rowid();
    let book_id = u32::try_from(id).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(0, id))?;
    if let Some(source) = &book.source {
        source.save(conn, Some(id))?;
    }
    if let Some(link) = &book.link {
        conn.prepare_cached(INSERT_LINK)?.execute(params![
            id,
            link.source_id,
            link.book_url,
            link.synopsis
        ])?;
        if !link.genres.is_empty() {
            super::similar_titles::save_genres(conn, book_id, Some(&link.genres))
                .map_err(|_| rusqlite::Error::InvalidQuery)?;
        }
    }
    let mut link = conn.prepare_cached(LINK_COLLECTION)?;
    for category in &book.collections {
        link.execute(params![id, collections[category]])?;
    }
    let mut add = conn.prepare_cached(INSERT_CHAPTER)?;
    for (i, chapter) in chapters.iter().enumerate() {
        add.execute(params![
            id,
            i as u32,
            chapter.title,
            chapter.body,
            chapter.bookmarked,
            chapter.available,
            chapter.was_read,
            chapter.added_at,
            chapter.visited_at,
            chapter
                .source
                .as_ref()
                .and_then(|original| original.uploaded_at_ms),
        ])?;
        if chapter.added_at == 0.0 {
            // The insert trigger dates new chapters. Pre-v3 rows may have no known date.
            // Preserve that distinction and any visit a user intentionally cleared.
            conn.prepare_cached(
                "UPDATE chapters SET added_at=0,visited_at=? WHERE book_id=? AND ordinal=?",
            )?
            .execute(params![chapter.visited_at, id, i as u32])?;
        }
        if let Some(url) = &chapter.link_url {
            conn.prepare_cached(INSERT_CHAPTER_LINK)?.execute(params![
                id,
                i as u32,
                url,
                chapter.uploaded_at_ms
            ])?;
        }
        if let Some(source) = &chapter.source {
            conn.prepare_cached(INSERT_SOURCE_CHAPTER)?
                .execute(params![
                    id,
                    i as u32,
                    source.key,
                    source.order,
                    source.number,
                    source.page,
                    source.last_read,
                    source.progress
                ])?;
        }
    }
    for mark in marks {
        mark.insert(conn, id)?;
    }
    Ok(book_id)
}

/// Duplicate linked or imported books can have a different chapter order.
/// Match reviews, translations and timed sessions by their stable chapter keys.
fn matched_ordinal(
    conn: &Connection,
    id: u32,
    book: &BackupBook,
    chapter: &BackupChapter,
    ordinal: u32,
) -> rusqlite::Result<Option<u32>> {
    if let (Some(source), Some(original)) = (&book.source, &chapter.source)
        && (book.link.is_none() || table_exists(conn, "legacy_chapters")?)
    {
        let matched = conn
            .prepare_cached(
                "SELECT ordinal FROM legacy_chapters JOIN legacy_books USING(book_id)
             WHERE book_id=? AND source_id=? AND book_key=? AND chapter_key=?",
            )?
            .query_row(params![id, source.id, source.key, original.key], |row| {
                row.get(0)
            })
            .optional()?;
        if matched.is_some() {
            return Ok(matched);
        }
    }
    if let (Some(link), Some(url)) = (&book.link, &chapter.link_url) {
        return conn
            .prepare_cached(
                "SELECT ordinal FROM linked_chapters JOIN linked_books USING(book_id)
             WHERE book_id=? AND source_id=? AND book_url=? AND chapter_url=?",
            )?
            .query_row(params![id, link.source_id, link.book_url, url], |row| {
                row.get(0)
            })
            .optional();
    }
    // Plain file imports match by content digest, including chapter order.
    Ok((book.source.is_none() && book.link.is_none()).then_some(ordinal))
}

fn existing_book(
    conn: &Connection,
    book: &BackupBook,
    has_sources: bool,
    has_books: bool,
) -> rusqlite::Result<Option<u32>> {
    if let Some(source) = &book.source
        && has_sources
        && let Some(id) = conn
            .prepare_cached(
                "SELECT book_id FROM legacy_books
             WHERE source_id=? AND book_key=? AND book_id IS NOT NULL",
            )?
            .query_row(params![source.id, source.key], |r| r.get(0))
            .optional()?
    {
        return Ok(Some(id));
    }
    if !has_books {
        return Ok(None);
    }
    conn.prepare_cached("SELECT id FROM books WHERE digest=?")?
        .query_row([&book.digest], |r| r.get(0))
        .optional()
}

/// Only new books participate. If an order is taken, append the incoming
/// pins together in their original order, leaving every local pin unchanged.
fn merge_organization(
    conn: &Connection,
    mut rows: Vec<(i64, bool, Option<u32>)>,
) -> Result<(), String> {
    if rows.is_empty() {
        return Ok(());
    }
    rows.sort_by_key(|row| row.0);
    let pins = &rows[rows.partition_point(|row| row.0 == 0)..];
    let mut append = pins.windows(2).any(|pair| pair[0].0 == pair[1].0)
        || pins
            .last()
            .is_some_and(|row| row.0 >= i64::MAX - MAX_BOOKS as i64);
    let mut last = 0i64;
    if !pins.is_empty() && table_exists(conn, "book_organization").map_err(db_error)? {
        last = conn
            .query_row(
                "SELECT coalesce(max(pinned_order),0) FROM book_organization WHERE pinned_order>0",
                [],
                |r| r.get(0),
            )
            .map_err(db_error)?;
        let mut occupied = conn.prepare(
            "SELECT EXISTS(SELECT 1 FROM book_organization WHERE pinned_order>0 AND pinned_order=?)",
        ).map_err(db_error)?;
        for &(order, _, _) in pins {
            if append || order > last {
                break;
            }
            append = occupied
                .query_row([order], |r| r.get(0))
                .map_err(db_error)?;
        }
    }
    if append && last >= i64::MAX - pins.len() as i64 {
        return Err(LIMIT.into());
    }
    for (mut order, archived, book) in rows {
        if append && order > 0 {
            last += 1;
            order = last;
        }
        if let Some(id) = book {
            conn.prepare_cached(
                "INSERT INTO book_organization(book_id,archived,pinned_order) VALUES(?,?,?)",
            )
            .map_err(db_error)?
            .execute(params![id, archived, order])
            .map_err(db_error)?;
        }
    }
    Ok(())
}

fn merge(
    conn: &Connection,
    backup: Shelf,
    apply: bool,
    rules: &mut [CategoryRuleRecord],
    resolved_books: &mut Vec<Option<u32>>,
) -> Result<(RestoreReport, SavedData), String> {
    let mut report = RestoreReport {
        added: 0,
        duplicates: 0,
        unavailable: 0,
        quotes: 0,
        translations: 0,
        reviews: 0,
        warnings: Vec::new(),
    };
    let has_books = table_exists(conn, "books").map_err(db_error)?;
    let mut organization = Vec::new();
    let mut has_sources = table_exists(conn, "legacy_books").map_err(db_error)?;
    if apply
        && !has_sources
        && (!backup.pending.is_empty() || backup.books.iter().any(|e| e.book.source.is_some()))
    {
        conn.execute_batch(LEGACY_SCHEMA).map_err(db_error)?;
        has_sources = true;
    }
    // Ordering and visibility describe the whole category list. Never mix
    // them into a destination with its own categories or explicit preferences.
    let restore_layout = apply && (backup.hide_empty_categories || !backup.positions.is_empty())
        && conn.query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM categories) AND NOT EXISTS(SELECT 1 FROM category_display)",
            [], |r| r.get::<_, bool>(0),
        ).map_err(db_error)?;
    if !backup.collections.is_empty() {
        report.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::Collections,
            backup.collections.len() as u32,
        ));
        if apply {
            let mut category = conn.prepare(ENSURE_COLLECTION).map_err(db_error)?;
            for name in backup.collections.values() {
                category.execute([name]).map_err(db_error)?;
            }
            category_rules::remap(conn, rules, &backup.collections).map_err(db_error)?;
        }
    }
    if restore_layout {
        let mut rank = conn.prepare(
            "INSERT INTO category_order(category_id,position) SELECT id,?2 FROM categories WHERE name=?1",
        ).map_err(db_error)?;
        for (position, id) in &backup.positions {
            if rank
                .execute(params![backup.collections[id], position])
                .map_err(db_error)?
                != 1
            {
                return Err(INVALID.into());
            }
        }
        if backup.hide_empty_categories {
            conn.execute(
                "INSERT INTO category_display(singleton,show_empty) VALUES(1,0)",
                [],
            )
            .map_err(db_error)?;
        }
    }
    let mut seen = HashSet::new();
    let mut annotations = 0;
    let mut attached = SavedData::default();
    for Entry {
        book,
        chapters,
        images,
        marks,
        saved: SavedData {
            translations,
            reviews,
        },
    } in backup.books
    {
        report.translations += translations.len() as u32;
        report.reviews += reviews.len() as u32;
        let origin = book
            .source
            .as_ref()
            .map(|s| legacy_digest(s.id, &s.key).to_vec());
        let existing = existing_book(conn, &book, has_sources, has_books).map_err(db_error)?;
        if existing.is_some()
            || seen.contains(&book.digest)
            || origin.as_ref().is_some_and(|key| seen.contains(key))
        {
            report.duplicates += 1;
            resolved_books.push(existing);
            if apply && let Some(id) = existing {
                for mut translation in translations {
                    let chapter = &chapters[translation.chapter_index as usize];
                    if translations::remap(conn, id, &book, chapter, &mut translation)
                        .map_err(db_error)?
                    {
                        attached.translations.push(translation);
                    }
                }
                for mut review in reviews {
                    if let Some(index) = review.chapter_index {
                        let Some(ordinal) =
                            matched_ordinal(conn, id, &book, &chapters[index as usize], index)
                                .map_err(db_error)?
                        else {
                            continue;
                        };
                        review.chapter_index = Some(ordinal);
                    }
                    review.book_id = id;
                    attached.reviews.push(review);
                }
            }
            continue;
        }
        seen.insert(book.digest.clone());
        seen.extend(origin);
        report.added += 1;
        annotations += marks.len();
        report.unavailable += chapters.iter().filter(|c| !c.available).count() as u32;
        if apply {
            if report.added == 1 {
                super::tracking::before_book_restore(conn)?;
            }
            let id =
                insert(conn, &book, &chapters, &marks, &backup.collections).map_err(db_error)?;
            if let Some(metadata) = book.imported_details()? {
                details::insert(conn, id, &metadata)?;
            }
            // Only newly inserted books own incoming images. A duplicate
            // retains its exact local text and media, even after reordering.
            for (index, pages) in images {
                super::chapter_images::save(
                    conn,
                    id,
                    index,
                    &chapters[index as usize].body,
                    &pages,
                )
                .map_err(|_| "profile.storage")?;
            }
            resolved_books.push(Some(id));
            for mut translation in translations {
                translation.book_id = id;
                attached.translations.push(translation);
            }
            for mut review in reviews {
                review.book_id = id;
                attached.reviews.push(review);
            }
        } else {
            resolved_books.push(None);
        }
        if book.archived || book.pinned_order > 0 {
            organization.push((
                book.pinned_order,
                book.archived,
                resolved_books.last().copied().flatten(),
            ));
        }
    }
    merge_organization(conn, organization)?;
    if annotations > 0 {
        report.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::Annotations,
            annotations as u32,
        ));
    }
    let mut pending = 0;
    for source in backup.pending {
        if !seen.insert(legacy_digest(source.id,&source.key).to_vec()) || has_sources && conn.prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM legacy_books WHERE source_id=? AND book_key=?)")
            .map_err(db_error)?.query_row(params![source.id,source.key],|r|r.get::<_,bool>(0)).map_err(db_error)? {
            report.duplicates += 1;
            continue;
        }
        pending += 1;
        if apply {
            source.save(conn, None).map_err(db_error)?;
        }
    }
    if pending > 0 {
        report
            .warnings
            .push(RestoreNotice::new(RestoreNoticeKind::PendingBooks, pending));
    }
    Ok((report, attached))
}

/// Always verify the complete archive before opening the destination library.
pub fn restore(db: &str, path: &str, apply: bool) -> Result<RestoreReport, String> {
    let file = File::open(path).map_err(|_| "Cannot open the selected backup.")?;
    restore_file(db, file, apply)
}

/// Validate a portable archive independently of the selected library.
pub fn inspect_file(file: File) -> Result<RestoreReport, String> {
    let empty = Connection::open_in_memory().map_err(db_error)?;
    merge_snapshot(&empty, read_snapshot(file, &mut Sha256::new())?, false)
}

pub fn restore_file(db: &str, file: File, apply: bool) -> Result<RestoreReport, String> {
    PreparedRestore::read(file, false)?.merge(db, apply)
}

impl Snapshot {
    /// Only read_snapshot constructs this validated snapshot. Keep slots from
    /// the original frames, discarding the rest of the archive before approval.
    pub(super) fn into_recovery_books(self, mode: PortableRecovery) -> Vec<Option<RecoveryBook>> {
        let illustrated = mode == PortableRecovery::Illustrated;
        // Older versions could merge repeated book records. Neither a pending
        // record nor a migrated alias may silently select a duplicate here.
        let pending = self
            .shelf
            .pending
            .iter()
            .map(|source| legacy_digest(source.id, &source.key).to_vec());
        let mut unique = HashMap::new();
        for identity in book_identities(&self.shelf.books).chain(pending) {
            unique
                .entry(identity)
                .and_modify(|v| *v = false)
                .or_insert(true);
        }
        self.shelf
            .books
            .into_iter()
            .map(|entry| {
                let book = entry.book;
                if book.migrated
                    || unique.get(&book.digest) != Some(&true)
                    || illustrated && entry.images.is_empty()
                {
                    return None;
                }
                let (source, key) = match (book.link, book.source) {
                    (Some(link), None) => (RecoverySource::Linked(link.source_id), link.book_url),
                    (None, Some(old)) if !illustrated && old.key.len() <= 64 * 1024 => {
                        (RecoverySource::Legacy(old.id), old.key)
                    }
                    _ => return None,
                };
                // These are the normalized pages from the bounded image decoder.
                // Never copy the payloads or reassemble them from a path or URL.
                let mut images = if illustrated {
                    entry.images
                } else {
                    images::Pages::new()
                };
                let chapters: Vec<_> = entry
                    .chapters
                    .into_iter()
                    .map(|chapter| {
                        if !chapter.available
                            || (chapter.image_count > 0) != illustrated
                            || chapter.validate_download().is_err()
                            || chapter
                                .body
                                .chars()
                                .any(|c| c.is_control() && !c.is_whitespace())
                        {
                            return None;
                        }
                        let key = match (&source, chapter.link_url, chapter.source) {
                            (RecoverySource::Linked(_), Some(url), None) => url,
                            (RecoverySource::Legacy(_), None, Some(old))
                                if old.key.len() <= 64 * 1024
                                    && !chapter.body.contains("##$$@@")
                                    && !chapter.body.contains("##$$%%@@") =>
                            {
                                old.key
                            }
                            _ => return None,
                        };
                        Some(RecoveryChapter {
                            key,
                            staged: None,
                            text: chapter.body,
                        })
                    })
                    .collect();
                if illustrated {
                    images.retain(|&ordinal, _| {
                        chapters.get(ordinal as usize).is_some_and(Option::is_some)
                    });
                    if images.is_empty() {
                        return None;
                    }
                }
                Some(RecoveryBook {
                    source,
                    key,
                    chapters,
                    images,
                })
            })
            .collect()
    }

    pub(super) fn restores_downloads(&self) -> bool {
        !self.downloads.is_empty()
    }

    pub(super) fn migrate_before_merge(&self, db: &str) -> Result<(), String> {
        // Resolve legacy files against the original library before any archive
        // can reuse a missing book's numeric ID, including pre-v6 backups.
        if !self.shelf.books.is_empty() {
            super::translations::migrate(db)?;
        }
        Ok(())
    }
}

pub(super) fn merge_snapshot(
    conn: &Connection,
    snapshot: Snapshot,
    apply: bool,
) -> Result<RestoreReport, String> {
    let Snapshot {
        shelf,
        media,
        providers,
        mut log,
        quotes,
        mut rules,
        text_rules,
        downloads,
        strategy,
    } = snapshot;
    let providers = providers::plan(conn, &shelf.books, providers)?;
    log.remap(conn, &shelf.books).map_err(db_error)?;
    let mut resolved_books = Vec::with_capacity(shelf.books.len());
    let (mut report, saved) = merge(conn, shelf, apply, &mut rules, &mut resolved_books)?;
    providers::merge(conn, providers, &resolved_books, apply, &mut report)?;
    media.merge(conn, &resolved_books, apply, &mut report)?;
    if apply {
        for translation in saved.translations {
            super::translations::upsert_if_newer(conn, &translation)?;
        }
        reviews::merge(conn, saved.reviews)?;
    }
    statistics::merge(conn, log, apply, &mut report)?;
    quotes::merge(conn, quotes, apply, &mut report)?;
    category_rules::merge(conn, rules, apply, &mut report)?;
    downloads::merge(conn, downloads, &resolved_books, apply, &mut report)?;
    cloud_sync::merge(conn, strategy, apply, &mut report)?;
    reading_rules::merge(conn, text_rules, resolved_books, apply, &mut report)?;
    Ok(report)
}
