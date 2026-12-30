//! Import-only mapping of IReader and LNReader local backups. Never install sources or follow URLs.
mod ireader_json;
mod lnreader;
mod stage;
mod wire;
use super::restore::job;
use stage::Stage;
pub(crate) use stage::StagedText;
use wire::Header;

use super::backup::LIMIT;
use super::restore::{RestoreNotice, RestoreNoticeKind};
use flate2::bufread::GzDecoder;
use prost::encoding::{WireType, decode_key, decode_length_delimiter, decode_varint};
use sha2::Sha256;
use std::borrow::Cow;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Cursor, Read, Seek, SeekFrom};
use std::{fs::File, path::Path};

const MIB: usize = 1024 * 1024;
/// File-backed imports may hold up to 2 GiB compressed, with independent
/// metadata, chapter, entry-count and actual decompression budgets.
pub const MAX_FILE_BYTES: usize = 2048 * MIB;
pub(super) const MAX_EXPANDED: usize = 96 * MIB;
pub(super) const MAX_BOOKS: usize = 10_000;
pub(super) const MAX_CHAPTERS: usize = 100_000;
const MAX_PAGES: usize = 50_000;
pub(super) const MAX_DATE_MS: i64 = 253_402_300_799_999;
pub(super) const INVALID: &str = "Invalid IReader backup metadata.";

#[derive(Debug, Default)]
pub struct LegacyBackup {
    pub books: Vec<LegacyBook>,
    pub warnings: Vec<RestoreNotice>,
}

#[derive(Debug, Default)]
pub struct LegacyBook {
    pub source_id: i64,
    pub key: String,
    pub title: String,
    pub author: String,
    pub description: String,
    pub cover: String,
    pub publication_status: i64,
    pub last_updated: f64,
    pub categories: Vec<String>,
    pub genres: Vec<String>,
    pub chapters: Vec<LegacyChapter>,
}

#[derive(Debug, Default)]
pub struct LegacyChapter {
    pub key: String,
    pub title: String,
    pub text: Option<String>,
    pub(super) staged: Option<StagedText>,
    pub read: bool,
    pub bookmark: bool,
    pub added_at: f64,
    pub uploaded_at_ms: Option<i64>,
    pub last_page_read: i64,
    pub last_read: i64,
    pub progress: f64,
    pub source_order: i64,
    pub number: f32,
}

impl LegacyChapter {
    pub(super) fn has_text(&self) -> bool {
        self.text.is_some() || self.staged.is_some()
    }

    pub(super) fn body(&self) -> Result<Cow<'_, str>, String> {
        match &self.staged {
            Some(body) => body.read().map(Cow::Owned),
            None => Ok(Cow::Borrowed(self.text.as_deref().unwrap_or_default())),
        }
    }
}

// Visit repeated protobuf fields without allocating vectors from untrusted counts.
enum Field<'a> {
    Int(i64),
    Bytes(&'a [u8]),
    Float(f32),
}
impl<'a> Field<'a> {
    fn int(self) -> Result<i64, String> {
        match self {
            Self::Int(v) => Ok(v),
            _ => Err(INVALID.into()),
        }
    }
    fn float(self) -> Result<f32, String> {
        match self {
            Self::Float(x) => Ok(x),
            _ => Err(INVALID.into()),
        }
    }
    fn bytes(self) -> Result<&'a [u8], String> {
        match self {
            Self::Bytes(v) => Ok(v),
            _ => Err(INVALID.into()),
        }
    }
    fn string(self) -> Result<String, String> {
        let bytes = self.bytes()?;
        if bytes.len() > 64 * 1024 {
            return Err(LIMIT.into());
        }
        std::str::from_utf8(bytes)
            .map(str::to_owned)
            .map_err(|_| INVALID.into())
    }
}

fn fields<'a>(
    mut data: &'a [u8],
    mut visit: impl FnMut(u32, Field<'a>) -> Result<(), String>,
) -> Result<(), String> {
    while !data.is_empty() {
        let (tag, wire) = decode_key(&mut data).map_err(|_| INVALID)?;
        let field = match wire {
            WireType::Varint => Field::Int(decode_varint(&mut data).map_err(|_| INVALID)? as i64),
            WireType::LengthDelimited => {
                let len = decode_length_delimiter(&mut data).map_err(|_| INVALID)?;
                let (value, rest) = data.split_at_checked(len).ok_or(INVALID)?;
                data = rest;
                Field::Bytes(value)
            }
            WireType::ThirtyTwoBit => {
                let (v, rest) = data.split_first_chunk::<4>().ok_or(INVALID)?;
                data = rest;
                Field::Float(f32::from_le_bytes(*v))
            }
            _ => return Err("Unsupported IReader backup record type.".into()),
        };
        visit(tag, field)?;
    }
    Ok(())
}

#[derive(Default)]
struct Import {
    backup: LegacyBackup,
    categories: HashMap<i64, String>,
    category_orders: Vec<Vec<i64>>,
    chapters: usize,
    skipped: usize,
    uncertain_text: bool,
    stable: bool,
    numeric_histories: usize,
    books: HashMap<(i64, String), usize>,
    indices: Vec<HashMap<String, usize>>,
    histories: Vec<History>,
    unsupported: bool,
}

impl Import {
    fn record_chapter(&mut self) -> Result<(), String> {
        self.chapters += 1;
        if self.chapters > MAX_CHAPTERS {
            return Err(LIMIT.into());
        }
        Ok(())
    }
    // IReader stores epoch milliseconds. Zero is unknown, never the import time.
    fn seconds(&mut self, field: Field<'_>) -> Result<f64, String> {
        let ms = field.int()?;
        if !(0..=MAX_DATE_MS).contains(&ms) {
            self.unsupported = true;
            return Ok(0.0);
        }
        Ok(ms as f64 / 1000.0)
    }
    fn chapter(&mut self, bytes: &[u8], stage: &mut Stage) -> Result<LegacyChapter, String> {
        let mut chapter = LegacyChapter::default();
        let mut pages = 0;
        fields(bytes, |tag, f| {
            match tag {
                1 => chapter.key = f.string()?,
                2 => chapter.title = f.string()?,
                4 => chapter.read = f.int()? != 0,
                5 => chapter.bookmark = f.int()? != 0,
                6 => chapter.added_at = self.seconds(f)?,
                7 => match f {
                    Field::Int(0) => {}
                    Field::Int(ms @ 1..=MAX_DATE_MS) => chapter.uploaded_at_ms = Some(ms),
                    _ => self.unsupported = true,
                },
                8 => chapter.number = f.float()?,
                9 => chapter.source_order = f.int()?,
                10 => {
                    pages += 1;
                    if pages > MAX_PAGES {
                        return Err(LIMIT.into());
                    }
                    if pages > 1 && !self.stable {
                        return Err("Invalid IReader chapter page count.".into());
                    }
                    if let Some(text) = page_text(
                        f.bytes()?,
                        self.stable,
                        &mut self.skipped,
                        &mut self.uncertain_text,
                        &mut pages,
                    )? {
                        let existing = chapter.text.get_or_insert_default();
                        if !existing.is_empty() {
                            existing.push_str("\n\n");
                        }
                        if existing.len() + text.len() > 8 * MIB {
                            return Err(LIMIT.into());
                        }
                        existing.push_str(&text);
                    }
                }
                12 => chapter.last_page_read = f.int()?,
                _ => self.unsupported = true,
            }
            Ok(())
        })?;
        if chapter.key.is_empty() {
            return Err("IReader chapter has no key.".into());
        }
        stage.charge(chapter.key.len() + chapter.title.len())?;
        chapter.staged = chapter
            .text
            .take()
            .map(|body| stage.store(body))
            .transpose()?;
        Ok(chapter)
    }

    fn book(&mut self, input: &mut dyn BufRead, stage: &mut Stage) -> Result<(), String> {
        if self.backup.books.len() >= MAX_BOOKS {
            return Err(LIMIT.into());
        }
        let mut book = LegacyBook::default();
        let mut orders = Vec::new();
        let mut source = None;
        let mut keys = HashMap::new();
        let mut buffer = Vec::new();
        while let Some((tag, header)) = Header::next(input)? {
            job::check()?;
            let f = header.field(input, &mut buffer, wire::CHAPTER_RECORD)?;
            if tag != 15
                && let Field::Bytes(value) = &f
            {
                stage.charge(value.len())?;
            }
            match tag {
                1 => source = Some(f.int()?),
                2 => book.key = f.string()?,
                3 => book.title = f.string()?,
                4 => book.author = f.string()?,
                5 => book.description = f.string()?,
                // Genre is a repeated string, independent of the reader's
                // categories. Ignore oversized optional values before copying.
                6 => match f {
                    Field::Bytes(bytes) if book.genres.len() < 32 && bytes.len() <= 128 => {
                        if let Ok(value) = std::str::from_utf8(bytes) {
                            book.genres.push(value.to_owned());
                        } else {
                            self.unsupported = true;
                        }
                    }
                    _ => self.unsupported = true,
                },
                7 => {
                    book.publication_status = match f.int()? {
                        status @ 0..=6 => status,
                        _ => {
                            self.unsupported = true;
                            0
                        }
                    }
                }
                8 => book.cover = f.string()?,
                10 => book.last_updated = self.seconds(f)?,
                15 => {
                    self.record_chapter()?;
                    let chapter = self.chapter(f.bytes()?, stage)?;
                    if keys
                        .insert(chapter.key.clone(), book.chapters.len())
                        .is_some()
                    {
                        return Err("Duplicate IReader chapter key.".into());
                    }
                    book.chapters.push(chapter);
                }
                16 => {
                    if orders.len() >= 256 {
                        return Err(LIMIT.into());
                    }
                    orders.push(f.int()?);
                }
                18 if self.stable => self.numeric_histories += 1,
                _ => self.unsupported = true,
            }
        }
        let genre_count = book.genres.len();
        book.genres = super::local::details::normalize_genres(book.genres);
        self.unsupported |= book.genres.len() != genre_count;
        book.source_id = source.ok_or(INVALID)?;
        if book.key.is_empty() || book.title.trim().is_empty() {
            return Err("Missing IReader book key or title.".into());
        }
        if self
            .books
            .insert((book.source_id, book.key.clone()), self.backup.books.len())
            .is_some()
        {
            return Err("Duplicate IReader source and book key.".into());
        }
        self.indices.push(keys);
        self.backup.books.push(book);
        self.category_orders.push(orders);
        Ok(())
    }

    fn category(&mut self, bytes: &[u8]) -> Result<(), String> {
        let mut name = String::new();
        let mut order = None;
        fields(bytes, |tag, f| {
            match tag {
                1 => name = f.string()?,
                2 => order = Some(f.int()?),
                _ => self.unsupported = true,
            }
            Ok(())
        })?;
        if name.len() > 512 || self.categories.len() >= 4096 {
            return Err(LIMIT.into());
        }
        if self
            .categories
            .insert(order.ok_or(INVALID)?, name)
            .is_some()
        {
            return Err("Duplicate category order.".into());
        }
        Ok(())
    }

    fn finish(mut self) -> Result<LegacyBackup, String> {
        if self.backup.books.is_empty() {
            return Err("No IReader books in this backup.".into());
        }
        let mut unmatched = 0;
        for history in self.histories {
            let Some(&book) = self.books.get(&(history.source, history.book)) else {
                unmatched += 1;
                continue;
            };
            let Some(&chapter) = self.indices[book].get(&history.chapter) else {
                unmatched += 1;
                continue;
            };
            if !(0..=MAX_DATE_MS).contains(&history.last_read) {
                self.unsupported = true;
                continue;
            }
            let item = &mut self.backup.books[book].chapters[chapter];
            if history.last_read >= item.last_read {
                item.last_read = history.last_read;
                if (0.0..=1.0).contains(&history.progress) {
                    item.progress = history.progress as f64;
                } else {
                    self.unsupported = true;
                }
            }
        }
        if unmatched > 0 {
            self.backup.warnings.push(RestoreNotice::new(
                RestoreNoticeKind::UnmatchedHistory,
                unmatched,
            ));
        }
        let mut missing = 0;
        let mut empty = 0;
        let mut links = 0;
        for (book, orders) in self.backup.books.iter_mut().zip(self.category_orders) {
            for order in orders {
                links += 1;
                if links > 100_000 {
                    return Err(LIMIT.into());
                }
                if let Some(name) = self.categories.get(&order) {
                    book.categories.push(name.clone())
                } else {
                    self.unsupported = true;
                }
            }
            book.chapters.sort_by_key(|c| c.source_order);
            if book.chapters.is_empty() {
                empty += 1;
            }
            missing += book.chapters.iter().filter(|c| !c.has_text()).count();
        }
        if missing > 0 {
            self.backup.warnings.push(RestoreNotice::new(
                RestoreNoticeKind::MissingOfflineText,
                missing as u32,
            ));
        }
        if empty > 0 {
            self.backup.warnings.push(RestoreNotice::new(
                RestoreNoticeKind::BooksWithoutChapters,
                empty,
            ));
        }
        if self.skipped > 0 {
            self.backup.warnings.push(RestoreNotice::new(
                RestoreNoticeKind::SkippedPages,
                self.skipped as u32,
            ));
        }
        if self.numeric_histories > 0 {
            self.backup.warnings.push(RestoreNotice::new(
                RestoreNoticeKind::NumericHistory,
                self.numeric_histories as u32,
            ));
        }
        if self.unsupported {
            self.backup
                .warnings
                .push(RestoreNotice::new(RestoreNoticeKind::UnsupportedFields, 0));
        }
        Ok(self.backup)
    }
}

#[derive(Default)]
struct History {
    source: i64,
    book: String,
    chapter: String,
    last_read: i64,
    progress: f32,
}

fn history(bytes: &[u8]) -> Result<History, String> {
    let mut record = History::default();
    let mut source = None;
    fields(bytes, |tag, value| {
        match tag {
            1 => record.book = value.string()?,
            2 => source = Some(value.int()?),
            3 => record.chapter = value.string()?,
            4 => record.last_read = value.int()?,
            6 => record.progress = value.float()?,
            _ => {}
        }
        Ok(())
    })?;
    record.source = source.ok_or(INVALID)?;
    Ok(record)
}

pub(super) fn bounded_read(reader: impl Read, limit: usize) -> Result<Vec<u8>, String> {
    let mut data = Vec::new();
    reader
        .take(limit as u64 + 1)
        .read_to_end(&mut data)
        .map_err(|_| "Damaged compressed backup.")?;
    if data.len() > limit {
        return Err(LIMIT.into());
    }
    Ok(data)
}

#[test]
fn compressed_budget_is_inclusive_and_classifies_only_overflow_as_a_limit() {
    let exact = bounded_read(&b"data"[..], 4).expect("at budget");
    assert_eq!(exact, b"data");
    let over = bounded_read(&b"data!"[..], 4).expect_err("over budget");
    assert_eq!(super::restore::checked_error(over), "restore.limit");
    let error = bounded_read(GzDecoder::new(&b"bad"[..]), 4).expect_err("malformed");
    assert_eq!(super::restore::checked_error(error), "restore.invalid");
}

fn unpack<R: Read + Seek + 'static>(
    mut source: R,
    mut len: u64,
    stage: &Stage,
) -> Result<(Box<dyn ReadSeek>, u64), String> {
    source.rewind().map_err(|_| INVALID)?;
    let mut data: Box<dyn ReadSeek> = Box::new(source);
    for depth in 0..=2 {
        let mut reader = BufReader::new(data);
        if !reader
            .fill_buf()
            .map_err(|_| INVALID)?
            .starts_with(&[0x1f, 0x8b])
        {
            if len > stage.limit() {
                return Err(LIMIT.into());
            }
            return Ok((reader.into_inner(), len));
        }
        if depth == 2 {
            return Err(INVALID.into());
        }
        let mut decoder = GzDecoder::new(reader);
        let (next, size) = stage.copy(&mut decoder, stage.limit())?;
        if !decoder
            .into_inner()
            .fill_buf()
            .map_err(|_| INVALID)?
            .is_empty()
        {
            return Err("Unexpected data after gzip stream.".into());
        }
        data = Box::new(next);
        len = size;
    }
    Err(INVALID.into())
}

trait ReadSeek: Read + Seek {}
impl<T: Read + Seek> ReadSeek for T {}

fn metadata(input: &mut dyn BufRead, stage: &mut Stage) -> Result<Import, String> {
    let mut import = Import::default();
    let mut first = true;
    let mut buffer = Vec::new();
    let mut counts = [None, None];
    let mut other = [0u32; 4];
    while let Some((tag, header)) = Header::next(input)? {
        job::check()?;
        if first {
            import.stable = tag == 1 && matches!(header, Header::Bytes(_));
            first = false;
        }
        if matches!((import.stable, tag), (false, 3) | (true, 1)) {
            header.nested(input, |reader| import.book(reader, stage))?;
            continue;
        }
        let f = header.field(input, &mut buffer, wire::CHAPTER_RECORD)?;
        if let Field::Bytes(value) = &f {
            stage.charge(value.len())?;
        }
        match (import.stable, tag) {
            (false, 1) => {
                if !(1..=4).contains(&f.int()?) {
                    return Err("Unsupported IReader backup version.".into());
                }
            }
            (false, 2) => {
                if !f.bytes()?.is_empty() {
                    return Err("Cannot verify this backup checksum.".into());
                }
            }
            (false, 4) | (true, 2) => import.category(f.bytes()?)?,
            (false, 5) => fields(f.bytes()?, |id, value| {
                if matches!(id, 4 | 5) {
                    counts[(id - 4) as usize] = Some(value.int()?);
                }
                Ok(())
            })?,
            (false, 6) => {
                if import.histories.len() >= MAX_CHAPTERS {
                    return Err(LIMIT.into());
                }
                import.histories.push(history(f.bytes()?)?);
            }
            (false, 7..=10) => other[(tag - 7) as usize] += 1,
            _ => import.unsupported = true,
        }
    }
    for (declared, actual) in counts
        .into_iter()
        .zip([import.backup.books.len(), import.chapters])
    {
        if declared.is_some_and(|v| v != actual as i64) {
            return Err("IReader backup record counts do not match.".into());
        }
    }
    for (count, kind) in other.into_iter().zip([
        RestoreNoticeKind::ExcludedTrackers,
        RestoreNoticeKind::ExcludedThemes,
        RestoreNoticeKind::ExcludedStatistics,
        RestoreNoticeKind::ExcludedSettings,
    ]) {
        if count > 0 {
            import.backup.warnings.push(RestoreNotice::new(kind, count));
        }
    }
    Ok(import)
}

// Mirrors source-api Page.kt. Unsupported pages remain a warning, never an HTTP request.
pub(super) fn page_text(
    raw: &[u8],
    stable: bool,
    skipped: &mut usize,
    uncertain_text: &mut bool,
    page_count: &mut usize,
) -> Result<Option<String>, String> {
    if raw.len() > 8 * MIB {
        return Err(LIMIT.into());
    }
    let encoded = std::str::from_utf8(raw)
        .map_err(|_| "Invalid chapter page encoding.")?
        .trim();
    if encoded.is_empty() || encoded == "[]" {
        return Ok(None);
    }
    let mut parts = Vec::new();
    // The protobuf field already consumed one slot. A list can hold many
    // pages, including unsupported ones, and all fields share this limit.
    let mut count_list = |len: usize| {
        *page_count += len.saturating_sub(1);
        if *page_count > MAX_PAGES {
            return Err(LIMIT);
        }
        Ok(())
    };
    if encoded.starts_with('[') {
        if encoded.matches('{').count() > MAX_PAGES {
            return Err(LIMIT.into());
        }
        // A map alone accepts duplicate type/text keys, using just the last.
        // Preserve that decoder for ordinary import only.
        #[derive(serde::Deserialize)]
        #[serde(untagged, deny_unknown_fields)]
        enum Page {
            Simple { r#type: String, text: String },
            Other(HashMap<String, Option<String>>),
        }
        let pages =
            serde_json::from_str::<Vec<Page>>(encoded).map_err(|_| "Corrupt IReader page JSON.")?;
        count_list(pages.len())?;
        for page in pages {
            let (kind, text) = match page {
                Page::Simple { r#type, text } => (Some(r#type), Some(text)),
                Page::Other(mut fields) => {
                    *uncertain_text = true;
                    (
                        fields.remove("type").flatten(),
                        fields.remove("text").flatten(),
                    )
                }
            };
            if matches!(
                kind.as_deref(),
                Some("ireader.core.source.model.Text" | "Text")
            ) {
                let text = text.ok_or("Missing IReader text page.")?;
                if !text.trim().is_empty() {
                    parts.push(text);
                }
            } else {
                *skipped += 1;
            }
        }
    } else if encoded.contains("##$@@") {
        let entries = encoded
            .split("##$%%@@")
            .filter(|item| !item.trim().is_empty());
        count_list(entries.clone().count())?;
        for entry in entries {
            if let Some((kind, text)) = entry.split_once("##$@@")
                && kind.to_ascii_lowercase().contains("text")
                && !text.trim().is_empty()
            {
                *uncertain_text |= !kind.eq_ignore_ascii_case("text")
                    && !kind.eq_ignore_ascii_case("ireader.core.source.model.Text");
                parts.push(text.to_owned());
            } else {
                *skipped += 1;
            }
        }
    } else if stable {
        // NineteenSepLegacy.kt stores repeated plain UTF-8 strings. Binary Page
        // records are a distinct historical format and must not appear as prose.
        if encoded
            .chars()
            .any(|c| c.is_control() && !c.is_whitespace())
        {
            return Err("Unsupported binary IReader page format.".into());
        }
        parts.push(encoded.to_owned());
    } else {
        *skipped += 1;
    }
    Ok((!parts.is_empty()).then(|| parts.join("\n\n")))
}

fn archive<R: Read + Seek>(input: R, stage: &mut Stage) -> Result<Decoded, String> {
    let mut zip = stage::open_zip(input, MAX_BOOKS + MAX_CHAPTERS + 64)?;
    let index = match (
        zip.index_for_name("metadata.pb"),
        zip.index_for_name("metadata.proto.gz"),
    ) {
        (Some(i), None) | (None, Some(i)) => i,
        (None, None) if lnreader::is_lnreader_zip(&mut zip) => {
            return lnreader::decode(&mut zip, stage);
        }
        _ => return Err("Expected one IReader metadata file in ZIP.".into()),
    };
    if zip.len() > MAX_BOOKS + 1 {
        return Err(LIMIT.into());
    }
    let entry = zip
        .by_index(index)
        .map_err(|_| "Missing backup metadata.")?;
    let (raw, size) = stage.copy(entry, stage.limit())?;
    let (mut data, len) = unpack(raw, size, stage)?;
    data.rewind().map_err(|_| INVALID)?;
    let mut budget = stage.limit().checked_sub(len).ok_or(LIMIT)?;
    let mut import = metadata(&mut BufReader::new(data), stage)?;
    let mut content = 0;
    let mut seen = std::collections::HashSet::new();
    for i in 0..zip.len() {
        job::progress(25, 70, i as u64, zip.len() as u64)?;
        if i == index {
            continue;
        }
        let entry = zip.by_index(i).map_err(|_| "Missing backup ZIP entry.")?;
        let name = entry.name().map_err(|_| "Invalid backup filename.")?;
        if !(name.starts_with("chapters/") || name.ends_with(".pb")) {
            import.unsupported = true;
            continue;
        }
        if entry.size() > budget {
            return Err(LIMIT.into());
        }
        let mut input = BufReader::new(entry.take(budget + 1));
        let mut buffer = Vec::new();
        let mut key = String::new();
        let mut source = None;
        let mut records = Vec::new();
        while let Some((tag, header)) = Header::next(&mut input)? {
            job::check()?;
            let field = header.field(&mut input, &mut buffer, wire::CHAPTER_RECORD)?;
            match tag {
                1 => key = field.string()?,
                2 => source = Some(field.int()?),
                3 => {
                    content += 1;
                    if content > MAX_CHAPTERS {
                        return Err(LIMIT.into());
                    }
                    records.push(import.chapter(field.bytes()?, stage)?);
                }
                _ => import.unsupported = true,
            }
        }
        budget = input.into_inner().limit().checked_sub(1).ok_or(LIMIT)?;
        let book = *import
            .books
            .get(&(source.ok_or(INVALID)?, key))
            .ok_or("Orphaned IReader book content.")?;
        for chapter in records {
            if let Some(&idx) = import.indices[book].get(&chapter.key) {
                if !seen.insert((book, idx)) {
                    return Err("Duplicate chapter content in ZIP.".into());
                }
                let dest = &mut import.backup.books[book].chapters[idx];
                // The content entry also carries ChapterSnapshot.name. Keep
                // the metadata title whenever it has a value.
                if dest.title.trim().is_empty() && !chapter.title.trim().is_empty() {
                    dest.title = chapter.title;
                }
                dest.uploaded_at_ms = dest.uploaded_at_ms.or(chapter.uploaded_at_ms);
                // Either ZIP record may carry the first discovery time.
                if chapter.added_at > 0.0
                    && (dest.added_at == 0.0 || chapter.added_at < dest.added_at)
                {
                    dest.added_at = chapter.added_at;
                }
                if let Some(text) = chapter.staged {
                    if dest.has_text() && dest.body()? != text.read()? {
                        return Err("Conflicting chapter content in ZIP.".into());
                    }
                    dest.staged = Some(text);
                }
            } else {
                // IReader can export chapter content independently of its metadata option.
                import.record_chapter()?;
                let chapters = &mut import.backup.books[book].chapters;
                let idx = chapters.len();
                seen.insert((book, idx));
                import.indices[book].insert(chapter.key.clone(), idx);
                chapters.push(chapter);
            }
        }
    }
    Ok(Decoded {
        uncertain_text: import.uncertain_text,
        backup: import.finish()?,
    })
}

pub fn decode(bytes: &[u8]) -> Result<LegacyBackup, String> {
    // This compatibility API explicitly returns owned strings. Keep its
    // original bounds. Restore callers use the staged file path below.
    if bytes.len() > 128 * MIB {
        return Err(LIMIT.into());
    }
    let mut stage = Stage::new(None, true);
    let input = if bytes.starts_with(b"PK\x03\x04") {
        archive(Cursor::new(bytes), &mut stage)?
    } else {
        decode_data(Cursor::new(bytes.to_vec()), bytes.len() as u64, stage)?
    };
    let mut backup = input.backup;
    for chapter in backup.books.iter_mut().flat_map(|b| &mut b.chapters) {
        if let Some(body) = chapter.staged.take() {
            chapter.text = Some(body.read()?);
        }
    }
    Ok(backup)
}

pub(super) struct Decoded {
    pub backup: LegacyBackup,
    uncertain_text: bool,
}

impl Decoded {
    pub(super) fn into_recoverable_books(self) -> Result<Vec<LegacyBook>, String> {
        let backup = self.backup;
        if self.uncertain_text
            || backup
                .warnings
                .iter()
                .any(|w| w.kind == RestoreNoticeKind::SkippedPages)
            || backup
                .books
                .iter()
                .flat_map(|b| &b.chapters)
                .any(|c| c.staged.as_ref().is_some_and(|body| body.uncertain))
        {
            return Err("restore.invalid".into());
        }
        Ok(backup.books)
    }
}

pub(super) fn decode_file(
    file: File,
    digest: &mut Sha256,
    scratch: Option<&Path>,
) -> Result<Decoded, String> {
    let size = file.metadata().map_err(|_| "transfer.storage")?.len();
    let mut input = stage::snapshot(file, digest, scratch)?;
    let mut stage = Stage::new(scratch, false);
    let mut prefix = [0; 4];
    let zip = input.read_exact(&mut prefix).is_ok() && prefix == *b"PK\x03\x04";
    input.rewind().map_err(|_| "transfer.storage")?;
    let result = if zip {
        archive(input, &mut stage)?
    } else {
        decode_data(input, size, stage)?
    };
    job::progress(25, 72, 1, 1)?;
    Ok(result)
}

fn decode_data<R: Read + Seek + 'static>(
    source: R,
    size: u64,
    mut stage: Stage,
) -> Result<Decoded, String> {
    let (mut raw, len) = unpack(source, size, &stage)?;
    raw.rewind().map_err(|_| INVALID)?;
    let mut input = BufReader::new(raw);
    let json = loop {
        job::check()?;
        let chunk = input.fill_buf().map_err(|_| INVALID)?;
        if chunk.is_empty() {
            return Err(INVALID.into());
        }
        if let Some(first) = chunk.iter().find(|b| !b.is_ascii_whitespace()) {
            break *first == b'{';
        }
        let size = chunk.len();
        input.consume(size);
    };
    input.seek(SeekFrom::Start(0)).map_err(|_| INVALID)?;
    if json {
        return ireader_json::decode(input.into_inner(), len, stage);
    }
    let import = metadata(&mut input, &mut stage)?;
    Ok(Decoded {
        uncertain_text: import.uncertain_text,
        backup: import.finish()?,
    })
}
