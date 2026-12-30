//! Import-only decoder for LNReader backup ZIP archives.
//! Never executes plugins, installs sources or opens URLs.
use super::super::backup::LIMIT;
use super::super::local::details::normalize_genres;
use super::super::restore::{RestoreNotice, RestoreNoticeKind};
use super::{
    Decoded, INVALID, LegacyBackup, LegacyBook, LegacyChapter, MAX_BOOKS, MAX_CHAPTERS,
    MAX_DATE_MS, MAX_EXPANDED, MAX_FILE_BYTES, Stage, StagedText, bounded_read, job, stage,
};
use scraper::{ElementRef, Html, Node};
use serde::Deserialize;
use serde::de::{self, Deserializer, SeqAccess, Visitor};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::io::{Read, Seek};
use time::OffsetDateTime;
use time::format_description::well_known::Rfc3339;
use zip::ZipArchive;

const MIB: usize = 1024 * 1024;
const MAX_FIELD_BYTES: usize = 64 * 1024;
const MAX_CHAPTER_BYTES: usize = 8 * MIB;
const MAX_CATEGORIES: usize = 4096;
const MAX_CATEGORY_LINKS: usize = 100_000;
const MAX_VERSION_BYTES: usize = 64 * 1024;
const MAX_SETTINGS_BYTES: usize = 4 * MIB;
const MAX_DOWNLOAD_ENTRIES: usize = MAX_CHAPTERS + MAX_BOOKS * 2 + 64;

/// Derive a deterministic negative source ID for an LNReader plugin identifier.
/// Kept distinct from positive IReader source IDs and -1 (IReader local source).
pub(crate) fn lnreader_source_id(plugin_id: &str) -> i64 {
    let normalized = plugin_id.trim().to_ascii_lowercase();
    let key = if normalized.is_empty() {
        "local"
    } else {
        normalized.as_str()
    };
    let hash = Sha256::new()
        .chain_update(b"omnira/lnreader/source/v1\0")
        .chain_update(key.as_bytes())
        .finalize();
    let raw = i64::from_be_bytes([
        hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
    ]);
    let neg = raw | i64::MIN;
    if neg == -1 { -2 } else { neg }
}

pub(super) fn is_lnreader_zip<R: Read + Seek>(zip: &mut ZipArchive<R>) -> bool {
    if zip.index_for_name("Version.json").is_some() || zip.index_for_name("Category.json").is_some()
    {
        return true;
    }
    for i in 0..zip.len() {
        if let Ok(entry) = zip.by_index_raw(i)
            && let Ok(name) = entry.name()
            && is_novel_entry(&name)
        {
            return true;
        }
    }
    false
}

fn is_novel_entry(name: &str) -> bool {
    let trimmed = name.trim_start_matches("./").trim_start_matches('/');
    trimmed.starts_with("NovelAndChapters/")
        && trimmed.ends_with(".json")
        && !trimmed.ends_with('/')
}

fn parse_chapter_html_path(name: &str) -> Option<(i64, i64)> {
    let trimmed = name.trim_start_matches("./").trim_start_matches('/');
    let rest = trimmed
        .strip_prefix("Novels/")
        .or_else(|| trimmed.strip_prefix("novels/"))?;
    let body = rest.strip_suffix("/index.html")?;
    let mut parts = body.split('/');
    let _source = parts.next()?;
    let novel_id = parts.next()?.parse::<i64>().ok()?;
    let chapter_id = parts.next()?.parse::<i64>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some((novel_id, chapter_id))
}

fn bool_or_int_false<'de, D>(deserializer: D) -> Result<bool, D::Error>
where
    D: Deserializer<'de>,
{
    bool_or_int_with_default(deserializer, false)
}

fn bool_or_int_true<'de, D>(deserializer: D) -> Result<bool, D::Error>
where
    D: Deserializer<'de>,
{
    bool_or_int_with_default(deserializer, true)
}

fn bool_or_int_with_default<'de, D>(deserializer: D, default: bool) -> Result<bool, D::Error>
where
    D: Deserializer<'de>,
{
    struct BoolOrInt(bool);
    impl<'de> Visitor<'de> for BoolOrInt {
        type Value = bool;
        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("a boolean or integer")
        }
        fn visit_bool<E: de::Error>(self, v: bool) -> Result<bool, E> {
            Ok(v)
        }
        fn visit_i64<E: de::Error>(self, v: i64) -> Result<bool, E> {
            Ok(v != 0)
        }
        fn visit_u64<E: de::Error>(self, v: u64) -> Result<bool, E> {
            Ok(v != 0)
        }
        fn visit_none<E: de::Error>(self) -> Result<bool, E> {
            Ok(self.0)
        }
        fn visit_unit<E: de::Error>(self) -> Result<bool, E> {
            Ok(self.0)
        }
    }
    deserializer.deserialize_any(BoolOrInt(default))
}

fn null_as_empty<'de, D, T>(deserializer: D) -> Result<Vec<T>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    Ok(Option::<Vec<T>>::deserialize(deserializer)?.unwrap_or_default())
}

fn genres_field<'de, D>(deserializer: D) -> Result<Vec<String>, D::Error>
where
    D: Deserializer<'de>,
{
    struct GenresVisitor;
    impl<'de> Visitor<'de> for GenresVisitor {
        type Value = Vec<String>;
        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("a comma-separated string, list of strings, or null")
        }
        fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(Vec::new())
        }
        fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(Vec::new())
        }
        fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
            Ok(v.split(',')
                .map(str::trim)
                .filter(|item| !item.is_empty())
                .map(str::to_owned)
                .collect())
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
            let mut out = Vec::new();
            while let Some(item) = seq.next_element::<Option<String>>()? {
                if let Some(value) = item {
                    let trimmed = value.trim();
                    if !trimmed.is_empty() && out.len() < 64 {
                        out.push(trimmed.to_owned());
                    }
                }
            }
            Ok(out)
        }
    }
    deserializer.deserialize_any(GenresVisitor)
}

#[derive(Deserialize)]
struct LnReaderCategory {
    #[serde(default)]
    name: String,
    #[serde(default)]
    sort: i64,
    #[serde(rename = "novelIds", default, deserialize_with = "null_as_empty")]
    novel_ids: Vec<i64>,
}

#[derive(Deserialize)]
struct LnReaderNovel {
    id: i64,
    #[serde(default)]
    path: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(rename = "pluginId", default)]
    plugin_id: Option<String>,
    #[serde(rename = "sourceId", default)]
    source_id: Option<serde_json::Value>,
    #[serde(default)]
    name: String,
    #[serde(default)]
    cover: Option<String>,
    #[serde(default)]
    summary: Option<String>,
    #[serde(default)]
    author: Option<String>,
    #[serde(default)]
    status: Option<String>,
    #[serde(default, deserialize_with = "genres_field")]
    genres: Vec<String>,
    #[serde(default, deserialize_with = "null_as_empty")]
    chapters: Vec<LnReaderChapter>,
}

#[derive(Deserialize)]
struct LnReaderChapter {
    id: i64,
    #[serde(default)]
    path: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    name: String,
    #[serde(rename = "releaseTime", default)]
    release_time: Option<String>,
    #[serde(rename = "readTime", default)]
    read_time: Option<String>,
    #[serde(default, deserialize_with = "bool_or_int_false")]
    bookmark: bool,
    #[serde(default = "default_true", deserialize_with = "bool_or_int_true")]
    unread: bool,
    #[serde(default)]
    progress: Option<f64>,
    #[serde(rename = "chapterNumber", default)]
    chapter_number: Option<f32>,
    #[serde(default)]
    position: Option<i64>,
}

fn default_true() -> bool {
    true
}

fn map_status(status: Option<&str>) -> i64 {
    let Some(label) = status.map(str::trim).filter(|s| !s.is_empty()) else {
        return 0;
    };
    if label.len() > 32 {
        return 0;
    }
    match label.to_ascii_lowercase().as_str() {
        "ongoing" | "publishing" => 1,
        "completed" | "finished" => 2,
        "licensed" => 3,
        "publishing finished" => 4,
        "cancelled" | "canceled" | "dropped" => 5,
        "hiatus" | "on hiatus" => 6,
        _ => 0,
    }
}

fn is_virtual_category(name: &str) -> bool {
    matches!(
        name.trim().to_ascii_lowercase().as_str(),
        "default" | "all" | "uncategorized" | "library"
    )
}

fn sanitize_cover(cover: Option<String>) -> String {
    let Some(raw) = cover else {
        return String::new();
    };
    let trimmed = raw.trim();
    if trimmed.len() <= 4096 && (trimmed.starts_with("http://") || trimmed.starts_with("https://"))
    {
        trimmed.to_owned()
    } else {
        String::new()
    }
}

fn bounded_field(value: String) -> Result<String, String> {
    if value.len() > MAX_FIELD_BYTES {
        return Err(LIMIT.into());
    }
    Ok(value)
}

fn parse_date_ms(raw: Option<&str>) -> Option<i64> {
    let text = raw?.trim();
    if text.is_empty() || text.len() > 64 {
        return None;
    }
    if let Ok(dt) = OffsetDateTime::parse(text, &Rfc3339) {
        return valid_ms(dt.unix_timestamp_nanos() / 1_000_000);
    }
    // Date-only "YYYY-MM-DD"
    if text.len() == 10
        && text.as_bytes()[4] == b'-'
        && text.as_bytes()[7] == b'-'
        && let Ok(dt) = OffsetDateTime::parse(&format!("{text}T00:00:00Z"), &Rfc3339)
    {
        return valid_ms(dt.unix_timestamp_nanos() / 1_000_000);
    }
    // Space-separated "YYYY-MM-DD HH:MM:SS[.fff]"
    if let Some((date, time_part)) = text.split_once(' ')
        && date.len() == 10
        && date.as_bytes()[4] == b'-'
        && date.as_bytes()[7] == b'-'
    {
        let normalized = if time_part.ends_with('Z')
            || time_part.ends_with('z')
            || time_part.contains('+')
            || time_part.contains('-')
        {
            format!("{date}T{time_part}")
        } else {
            format!("{date}T{time_part}Z")
        };
        if let Ok(dt) = OffsetDateTime::parse(&normalized, &Rfc3339) {
            return valid_ms(dt.unix_timestamp_nanos() / 1_000_000);
        }
    }
    // Pure integer epoch ms
    if text.bytes().all(|b| b.is_ascii_digit())
        && let Ok(value) = text.parse::<i128>()
    {
        return valid_ms(value);
    }
    None
}

fn valid_ms(ms: i128) -> Option<i64> {
    if (1..=MAX_DATE_MS as i128).contains(&ms) {
        Some(ms as i64)
    } else {
        None
    }
}

fn is_ignored_tag(name: &str) -> bool {
    matches!(
        name,
        "script" | "style" | "iframe" | "svg" | "template" | "noscript" | "head"
    )
}

fn is_block_tag(name: &str) -> bool {
    matches!(
        name,
        "p" | "div"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "li"
            | "blockquote"
            | "pre"
            | "article"
            | "section"
            | "header"
            | "footer"
            | "tr"
            | "hr"
            | "dd"
            | "dt"
            | "figcaption"
    )
}

fn flush_paragraph(
    current: &mut String,
    paragraphs: &mut Vec<String>,
    total: &mut usize,
) -> Result<(), String> {
    let mut lines = Vec::new();
    for line in current.split('\n') {
        let collapsed: String = line.split_whitespace().collect::<Vec<_>>().join(" ");
        if !collapsed.is_empty() {
            lines.push(collapsed);
        }
    }
    current.clear();
    if lines.is_empty() {
        return Ok(());
    }
    let paragraph = lines.join("\n");
    let extra = paragraph.len() + if paragraphs.is_empty() { 0 } else { 2 };
    if *total + extra > MAX_CHAPTER_BYTES {
        return Err(LIMIT.into());
    }
    *total += extra;
    paragraphs.push(paragraph);
    Ok(())
}

fn collect_html_element(
    element: ElementRef<'_>,
    depth: usize,
    current: &mut String,
    paragraphs: &mut Vec<String>,
    total: &mut usize,
) -> Result<(), String> {
    const MAX_DEPTH: usize = 128;
    if depth > MAX_DEPTH {
        return Ok(());
    }
    let tag = element.value().name();
    if is_ignored_tag(tag) || element.value().attr("hidden").is_some() {
        return Ok(());
    }
    if tag == "br" {
        current.push('\n');
        return Ok(());
    }
    let block = is_block_tag(tag);
    if block {
        flush_paragraph(current, paragraphs, total)?;
    }
    for child in element.children() {
        match child.value() {
            Node::Text(text) => {
                let s: &str = text;
                if !s.is_empty() {
                    if current.len() + s.len() > MAX_CHAPTER_BYTES * 2 {
                        return Err(LIMIT.into());
                    }
                    current.push_str(s);
                }
            }
            Node::Element(_) => {
                if let Some(el) = ElementRef::wrap(child) {
                    collect_html_element(el, depth + 1, current, paragraphs, total)?;
                }
            }
            _ => {}
        }
    }
    if block {
        flush_paragraph(current, paragraphs, total)?;
    }
    Ok(())
}

pub(crate) fn html_to_text(html: &str) -> Result<Option<String>, String> {
    if html.len() > MAX_CHAPTER_BYTES {
        return Err(LIMIT.into());
    }
    let doc = Html::parse_document(html);
    let root = doc
        .root_element()
        .descendants()
        .find_map(|n| ElementRef::wrap(n).filter(|e| e.value().name() == "body"))
        .unwrap_or_else(|| doc.root_element());
    let mut current = String::new();
    let mut paragraphs = Vec::new();
    let mut total = 0usize;
    collect_html_element(root, 0, &mut current, &mut paragraphs, &mut total)?;
    flush_paragraph(&mut current, &mut paragraphs, &mut total)?;
    Ok((!paragraphs.is_empty()).then(|| paragraphs.join("\n\n")))
}

struct ChapterTexts {
    exact: HashMap<(i64, i64), StagedText>,
    by_chapter: HashMap<i64, Option<StagedText>>,
}

impl ChapterTexts {
    fn new() -> Self {
        Self {
            exact: HashMap::new(),
            by_chapter: HashMap::new(),
        }
    }

    fn insert(
        &mut self,
        stage: &mut Stage,
        novel_id: i64,
        chapter_id: i64,
        text: String,
    ) -> Result<(), String> {
        if let Some(existing) = self.exact.get(&(novel_id, chapter_id)) {
            if existing.read()? != text {
                return Err("Conflicting chapter content in LNReader backup.".into());
            }
            return Ok(());
        }
        if self.exact.len() >= MAX_CHAPTERS {
            return Err(LIMIT.into());
        }
        let value = stage.store(text)?;
        match self.by_chapter.get(&chapter_id) {
            None => {
                self.by_chapter.insert(chapter_id, Some(value.clone()));
            }
            Some(Some(existing)) if existing.read()? == value.read()? => {}
            Some(_) => {
                self.by_chapter.insert(chapter_id, None);
            }
        }
        self.exact.insert((novel_id, chapter_id), value);
        Ok(())
    }

    fn get(&self, novel_id: i64, chapter_id: i64) -> Option<StagedText> {
        self.exact
            .get(&(novel_id, chapter_id))
            .cloned()
            .or_else(|| self.by_chapter.get(&chapter_id).and_then(Clone::clone))
    }
}

fn chapter_html(
    entry: impl Read,
    budget: &mut u64,
    texts: &mut ChapterTexts,
    stage: &mut Stage,
    novel_id: i64,
    chapter_id: i64,
) -> Result<(), String> {
    let cap = (*budget).min(MAX_CHAPTER_BYTES as u64) as usize;
    let bytes = bounded_read(entry, cap)?;
    // Count actual inflation, including markup that is removed later.
    *budget -= bytes.len() as u64;
    let html = std::str::from_utf8(&bytes).map_err(|_| "Invalid LNReader chapter UTF-8.")?;
    if let Some(text) = html_to_text(html)? {
        texts.insert(stage, novel_id, chapter_id, text)?;
    }
    Ok(())
}

fn extract_download_zip(
    reader: impl Read,
    budget: &mut u64,
    texts: &mut ChapterTexts,
    stage: &mut Stage,
) -> Result<(), String> {
    let (raw, size) = stage.copy(reader, (*budget).min(MAX_FILE_BYTES as u64))?;
    if size == 0 {
        return Ok(());
    }
    *budget -= size;
    let mut inner = stage::open_zip(raw, MAX_DOWNLOAD_ENTRIES)?;
    for i in 0..inner.len() {
        job::check()?;
        let entry = inner
            .by_index(i)
            .map_err(|_| "Missing download.zip entry.")?;
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().map_err(|_| "Invalid download.zip filename.")?;
        let Some((novel_id, chapter_id)) = parse_chapter_html_path(&name) else {
            continue;
        };
        if entry.size() > (*budget).min(MAX_CHAPTER_BYTES as u64) {
            return Err(LIMIT.into());
        }
        chapter_html(entry, budget, texts, stage, novel_id, chapter_id)?;
    }
    Ok(())
}

pub(super) fn decode<R: Read + Seek>(
    zip: &mut ZipArchive<R>,
    stage: &mut Stage,
) -> Result<Decoded, String> {
    let mut budget = MAX_EXPANDED;
    let mut expanded = stage.limit();
    let mut nested = false;
    let mut declared_chapters = 0usize;
    let mut novels = Vec::<LnReaderNovel>::new();
    let mut categories = Vec::<LnReaderCategory>::new();
    let mut texts = ChapterTexts::new();
    let mut excluded_settings = 0u32;
    let mut unsupported = false;

    for i in 0..zip.len() {
        job::progress(25, 70, i as u64, zip.len() as u64)?;
        let entry = zip.by_index(i).map_err(|_| "Missing backup ZIP entry.")?;
        if entry.is_dir() {
            continue;
        }
        let name = entry
            .name()
            .map_err(|_| "Invalid backup filename.")?
            .into_owned();
        let trimmed = name.trim_start_matches("./").trim_start_matches('/');
        if trimmed == "Version.json" {
            let cap = budget.min(MAX_VERSION_BYTES);
            if entry.size() > cap as u64 {
                return Err(LIMIT.into());
            }
            let raw = bounded_read(entry, cap)?;
            budget -= raw.len();
            expanded = expanded.checked_sub(raw.len() as u64).ok_or(LIMIT)?;
            let text = std::str::from_utf8(&raw).map_err(|_| INVALID)?;
            let parsed: serde_json::Value = serde_json::from_str(text).map_err(|_| INVALID)?;
            if !parsed.is_object() {
                return Err(INVALID.into());
            }
        } else if trimmed == "Category.json" {
            if entry.size() > budget as u64 {
                return Err(LIMIT.into());
            }
            let raw = bounded_read(entry, budget)?;
            budget -= raw.len();
            expanded = expanded.checked_sub(raw.len() as u64).ok_or(LIMIT)?;
            let text = std::str::from_utf8(&raw).map_err(|_| INVALID)?;
            let parsed: Vec<LnReaderCategory> =
                serde_json::from_str(text).map_err(|_| "Invalid LNReader Category.json.")?;
            if parsed.len() > MAX_CATEGORIES {
                return Err(LIMIT.into());
            }
            categories = parsed;
        } else if trimmed == "Setting.json" {
            let cap = budget.min(MAX_SETTINGS_BYTES);
            if entry.size() > cap as u64 {
                return Err(LIMIT.into());
            }
            let raw = bounded_read(entry, cap)?;
            budget -= raw.len();
            expanded = expanded.checked_sub(raw.len() as u64).ok_or(LIMIT)?;
            let text = std::str::from_utf8(&raw).map_err(|_| INVALID)?;
            let parsed: serde_json::Value =
                serde_json::from_str(text).map_err(|_| "Invalid LNReader Setting.json.")?;
            if let Some(map) = parsed.as_object() {
                excluded_settings = excluded_settings.saturating_add(map.len() as u32);
            }
        } else if trimmed == "download.zip" {
            if nested {
                return Err(INVALID.into());
            }
            nested = true;
            if entry.size() > MAX_FILE_BYTES as u64 {
                return Err(LIMIT.into());
            }
            extract_download_zip(entry, &mut expanded, &mut texts, stage)?;
        } else if is_novel_entry(trimmed) {
            if novels.len() >= MAX_BOOKS {
                return Err(LIMIT.into());
            }
            if entry.size() > budget as u64 {
                return Err(LIMIT.into());
            }
            let raw = bounded_read(entry, budget)?;
            budget -= raw.len();
            expanded = expanded.checked_sub(raw.len() as u64).ok_or(LIMIT)?;
            let text = std::str::from_utf8(&raw).map_err(|_| INVALID)?;
            let novel: LnReaderNovel =
                serde_json::from_str(text).map_err(|_| "Invalid LNReader novel JSON.")?;
            declared_chapters += novel.chapters.len();
            if declared_chapters > MAX_CHAPTERS {
                return Err(LIMIT.into());
            }
            novels.push(novel);
        } else if let Some((novel_id, chapter_id)) = parse_chapter_html_path(trimmed) {
            if entry.size() > expanded.min(MAX_CHAPTER_BYTES as u64) {
                return Err(LIMIT.into());
            }
            chapter_html(
                entry,
                &mut expanded,
                &mut texts,
                stage,
                novel_id,
                chapter_id,
            )?;
        } else {
            unsupported = true;
        }
    }

    if novels.is_empty() {
        return Err("No LNReader books in this backup.".into());
    }

    categories.sort_by_key(|c| c.sort);
    let mut novel_categories: HashMap<i64, Vec<String>> = HashMap::new();
    let mut links = 0usize;
    for cat in categories {
        let name = cat.name.trim();
        if name.is_empty() || is_virtual_category(name) {
            continue;
        }
        if name.len() > 512 {
            return Err(LIMIT.into());
        }
        for novel_id in cat.novel_ids {
            links += 1;
            if links > MAX_CATEGORY_LINKS {
                return Err(LIMIT.into());
            }
            let entry = novel_categories.entry(novel_id).or_default();
            if !entry.iter().any(|existing| existing == name) {
                entry.push(name.to_owned());
            }
        }
    }

    // Deterministic book ordering regardless of ZIP central directory order.
    novels.sort_by(|a, b| a.id.cmp(&b.id).then_with(|| a.name.cmp(&b.name)));

    let mut backup = LegacyBackup::default();
    let mut seen_books = HashSet::new();
    // The legacy fallback key may match more than one metadata record.
    // Bound effective database output as well as physical archive bytes.
    let mut remaining_text = stage.limit();
    let mut total_chapters = 0usize;
    let mut missing = 0usize;
    let mut empty_books = 0u32;

    for novel in novels {
        let plugin_id = novel
            .plugin_id
            .filter(|s| !s.trim().is_empty())
            .or_else(|| match novel.source_id {
                Some(serde_json::Value::String(s)) if !s.trim().is_empty() => Some(s),
                Some(serde_json::Value::Number(n)) => Some(n.to_string()),
                _ => None,
            })
            .unwrap_or_default();
        let source_id = lnreader_source_id(&plugin_id);
        let key = bounded_field(
            novel
                .path
                .filter(|s| !s.trim().is_empty())
                .or_else(|| novel.url.filter(|s| !s.trim().is_empty()))
                .ok_or("Missing LNReader book path.")?,
        )?;
        let title = bounded_field(novel.name)?;
        if title.trim().is_empty() {
            return Err("Missing LNReader book title.".into());
        }
        if !seen_books.insert((source_id, key.clone())) {
            return Err("Duplicate LNReader source and book path.".into());
        }

        let author = bounded_field(novel.author.unwrap_or_default())?;
        let description = bounded_field(novel.summary.unwrap_or_default())?;
        let cover = sanitize_cover(novel.cover);
        let publication_status = map_status(novel.status.as_deref());
        let raw_genre_count = novel.genres.len();
        let genres = normalize_genres(novel.genres);
        unsupported |= genres.len() != raw_genre_count;

        let mut chapter_keys = HashSet::new();
        let mut chapters = Vec::with_capacity(novel.chapters.len());
        for (index, ch) in novel.chapters.into_iter().enumerate() {
            total_chapters += 1;
            if total_chapters > MAX_CHAPTERS {
                return Err(LIMIT.into());
            }
            let ch_key = bounded_field(
                ch.path
                    .filter(|s| !s.trim().is_empty())
                    .or_else(|| ch.url.filter(|s| !s.trim().is_empty()))
                    .ok_or("LNReader chapter has no path.")?,
            )?;
            if !chapter_keys.insert(ch_key.clone()) {
                return Err("Duplicate LNReader chapter path.".into());
            }
            let ch_title = bounded_field(ch.name)?;
            let progress = match ch.progress {
                None => 0.0,
                Some(v) if v.is_finite() && (0.0..=100.0).contains(&v) => v / 100.0,
                Some(_) => {
                    unsupported = true;
                    0.0
                }
            };
            let number = ch
                .chapter_number
                .filter(|n| n.is_finite())
                .unwrap_or((index + 1) as f32);
            let source_order = ch.position.unwrap_or(index as i64);
            let uploaded_at_ms = parse_date_ms(ch.release_time.as_deref());
            let last_read = parse_date_ms(ch.read_time.as_deref()).unwrap_or(0);
            let text = texts.get(novel.id, ch.id);
            if let Some(body) = &text {
                remaining_text = remaining_text.checked_sub(body.len as u64).ok_or(LIMIT)?;
            } else {
                missing += 1;
            }
            chapters.push(LegacyChapter {
                key: ch_key,
                title: ch_title,
                text: None,
                staged: text,
                read: !ch.unread,
                bookmark: ch.bookmark,
                added_at: 0.0,
                uploaded_at_ms,
                last_page_read: (progress * 100.0).round() as i64,
                last_read,
                progress,
                source_order,
                number,
            });
        }
        chapters.sort_by_key(|c| c.source_order);
        if chapters.is_empty() {
            empty_books += 1;
        }
        let categories_for_book = novel_categories.remove(&novel.id).unwrap_or_default();
        backup.books.push(LegacyBook {
            source_id,
            key,
            title,
            author,
            description,
            cover,
            publication_status,
            last_updated: 0.0,
            categories: categories_for_book,
            genres,
            chapters,
        });
    }

    if missing > 0 {
        backup.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::MissingOfflineText,
            missing as u32,
        ));
    }
    if empty_books > 0 {
        backup.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::BooksWithoutChapters,
            empty_books,
        ));
    }
    if excluded_settings > 0 {
        backup.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::ExcludedSettings,
            excluded_settings,
        ));
    }
    if unsupported {
        backup
            .warnings
            .push(RestoreNotice::new(RestoreNoticeKind::UnsupportedFields, 0));
    }

    Ok(Decoded {
        backup,
        uncertain_text: false,
    })
}
