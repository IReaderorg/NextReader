//! Highlights and notes use the same UTF-16 ranges as a Flutter text selection.
use unicode_segmentation::GraphemeCursor;

pub(crate) const CONTEXT_CHARS: usize = 32;
pub(crate) const MAX_ANNOTATIONS: u32 = 1_000;
pub(crate) const MAX_NOTE_BYTES: usize = 16 * 1024;
pub(crate) const MAX_QUOTE_BYTES: usize = 8192;
const MAX_PAGE: u32 = 250;
const MAX_COLOR: u32 = 5;

/// Single local chapter review for a reader that has not opened the catalog.
/// Its revision is scoped to one edition, chapter and bookmark value.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReaderBookmark {
    pub row: crate::domain::ChapterInfo,
    pub total: u32,
    pub revision: String,
}

/// One snapshot for Book Details. The two flag sets can be edited independently.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterCatalog {
    pub rows: Vec<crate::domain::ChapterInfo>,
    pub read_revision: String,
    pub bookmark_revision: String,
}

/// Filter an open drawer snapshot. A plain number can match a title or a
/// chapter number. An empty term with an ordinal means that chapter only.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterMatchQuery {
    pub book_id: u32,
    pub read_revision: String,
    pub bookmark_revision: String,
    pub term: String,
    pub ordinal: Option<u32>,
    pub unread_only: bool,
    pub bookmarked_only: bool,
    pub offline_only: bool,
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterMatch {
    pub index: u32,
    pub row: crate::domain::ChapterInfo,
}

/// The first 512 rows and both whole-book flag revisions. Each subsequent
/// stamp covers the next page, starting at ordinal 512.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterCatalogWindow {
    pub catalog: ChapterCatalog,
    pub total: u32,
    pub rest: Vec<String>,
}

/// Only these ordinals may be inverted by the corresponding undo operation.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterFlagChange {
    pub changed: Vec<u32>,
    pub revision: String,
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AnnotationDraft {
    pub book_id: u32,
    pub index: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub quote: String,
    pub note: String,
    pub color: u32,
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReaderAnnotation {
    pub id: u32,
    pub book_id: u32,
    pub index: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub quote: String,
    pub note: String,
    pub color: u32,
    pub revision: u32,
    pub updated_at: f64,
    /// Nonempty when the original range cannot safely be highlighted.
    pub status: Option<String>,
}

/// Read-only paint data. Missing quotes keep unresolved rows in the page
/// without making the underlying note or an invalid location paintable.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReaderHighlight {
    pub id: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub color: u32,
    pub updated_at: f64,
    pub quote: Option<String>,
}

pub type ChapterVisitor<'a> = dyn FnMut(u32, &str, &str) -> Result<bool, String> + 'a;

/// Compile the literal once per request. A blank query can still restrict
/// the notebook to one color or to highlights carrying a note.
#[derive(Default)]
pub struct AnnotationFilter {
    pub(crate) color: Option<u32>,
    pub(crate) notes_only: bool,
    literal: Option<regex::Regex>,
}

pub(crate) fn validate_notebook_query(query: &str) -> Result<(), String> {
    if query.chars().nth(256).is_some() || query.contains('\0') {
        return Err("Search for a word or phrase up to 256 characters.".into());
    }
    Ok(())
}

impl AnnotationFilter {
    pub(crate) fn new(query: &str, color: Option<u32>, notes_only: bool) -> Result<Self, String> {
        validate_notebook_query(query)?;
        if color.is_some_and(|value| value > MAX_COLOR) {
            return Err("Select a highlight color.".into());
        }
        let query = query.trim();
        Ok(Self {
            color,
            notes_only,
            literal: (!query.is_empty())
                .then(|| literal_search(query))
                .transpose()?,
        })
    }

    pub(crate) fn needs_text(&self) -> bool {
        self.literal.is_some()
    }

    pub fn matches(&self, color: u32, quote: &str, note: &str) -> bool {
        self.color.is_none_or(|value| value == color)
            && (!self.notes_only || !note.is_empty())
            && self.matches_text(quote, note)
    }

    pub(crate) fn matches_text(&self, quote: &str, note: &str) -> bool {
        self.literal
            .as_ref()
            .is_none_or(|literal| literal.is_match(quote) || literal.is_match(note))
    }
}

pub trait AnnotationRepository {
    fn set_flags(
        &mut self,
        book_id: u32,
        indices: &[u32],
        read: Option<bool>,
        bookmarked: Option<bool>,
    ) -> Result<(), String>;
    fn evict(&mut self, book_id: u32, urls: &[String]) -> Result<(), String>;
    /// Stop as soon as the visitor has filled the requested page.
    fn visit_text(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        from_index: u32,
        visit: &mut ChapterVisitor<'_>,
    ) -> Result<(), String>;
    fn create(&mut self, draft: AnnotationDraft) -> Result<ReaderAnnotation, String>;
    fn edit(
        &mut self,
        id: u32,
        revision: u32,
        note: &str,
        color: u32,
    ) -> Result<ReaderAnnotation, String>;
    fn delete(&mut self, id: u32, revision: u32) -> Result<(), String>;
    fn list(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ReaderAnnotation>, String>;

    /// Alternate repositories can keep their existing paged implementation.
    /// SQLite overrides this to skip anchor resolution for rejected hits.
    fn find(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        filter: &AnnotationFilter,
        mut offset: u32,
        limit: u32,
    ) -> Result<Vec<ReaderAnnotation>, String> {
        validate_annotation_page(limit)?;
        let chapters = if index.is_some() {
            1
        } else {
            super::linked::MAX_CHAPTERS
        };
        let mut selected = Vec::new();
        let mut start = 0;
        while start < MAX_ANNOTATIONS * chapters as u32 {
            let rows = self.list(book_id, index, start, MAX_PAGE)?;
            let last_page = rows.len() < MAX_PAGE as usize;
            start += rows.len() as u32;
            for item in rows {
                if !filter.matches(item.color, &item.quote, &item.note) {
                    continue;
                }
                if offset > 0 {
                    offset -= 1;
                    continue;
                }
                selected.push(item);
                if selected.len() == limit as usize {
                    return Ok(selected);
                }
            }
            if last_page {
                break;
            }
        }
        Ok(selected)
    }
}

pub(crate) fn validate_note(note: &str, color: u32) -> Result<(), String> {
    if color > MAX_COLOR || note.len() > MAX_NOTE_BYTES || note.contains('\0') {
        return Err("Select a highlight color and keep the note within 16 KiB.".into());
    }
    Ok(())
}

pub(crate) fn validate_quote(start: u32, end: u32, quote: &str) -> Result<(), String> {
    if quote.len() > MAX_QUOTE_BYTES
        || quote.trim().is_empty()
        || quote.contains('\0')
        || end.checked_sub(start) != Some(quote.encode_utf16().count() as u32)
    {
        return Err("Choose a nonempty passage up to 8 KiB.".into());
    }
    Ok(())
}

/// A notebook contains only the visible passages and notes, or only numbered
/// chapter headings. Neither format includes anchors or internal identifiers.
pub(crate) struct NotebookExport {
    text: String,
    markdown: bool,
    entries: usize,
}

impl NotebookExport {
    pub(crate) fn new(title: &str, markdown: bool) -> Self {
        let mut file = Self {
            text: String::new(),
            markdown,
            entries: 0,
        };
        if markdown {
            file.text.push_str("# ");
        }
        let heading = file.literal(title, "&#10;");
        file.text.push_str(&heading);
        file.text.push_str("\n\n");
        file
    }

    fn literal(&self, value: &str, continuation: &str) -> String {
        if !self.markdown {
            return value.to_owned();
        }
        // Escape punctuation including URL separators and backslashes, so a
        // literal link, image or HTML fragment cannot become active markup.
        let mut text = String::with_capacity(value.len());
        let mut chars = value.chars().peekable();
        while let Some(c) = chars.next() {
            match c {
                '\r' | '\n' | '\u{2028}' | '\u{2029}' => {
                    if c == '\r' && chars.peek() == Some(&'\n') {
                        chars.next();
                    }
                    text.push_str(continuation);
                }
                '&' => text.push_str("&amp;"),
                '<' => text.push_str("&lt;"),
                '>' => text.push_str("&gt;"),
                _ => {
                    if c.is_ascii_punctuation() {
                        text.push('\\');
                    }
                    text.push(c);
                }
            }
        }
        text
    }

    fn append(&mut self, piece: &str) -> Result<(), String> {
        if self.text.len() + piece.len() > 2 * 1024 * 1024 {
            return Err(super::collection_page::LIMIT.into());
        }
        self.text.push_str(piece);
        Ok(())
    }

    pub(crate) fn entry(
        &mut self,
        heading: Option<(u32, &str)>,
        passage: Option<(&str, &str)>,
    ) -> Result<(), String> {
        if self.entries == 10_000 {
            return Err(super::collection_page::LIMIT.into());
        }
        self.entries += 1;
        if let Some((index, title)) = heading {
            let prefix = if self.markdown { "## " } else { "" };
            let sep = if title.is_empty() { "" } else { " · " };
            let title = self.literal(title, "&#10;");
            self.append(&format!("{prefix}{}{sep}{title}\n\n", u64::from(index) + 1))?;
        }
        if let Some((quote, note)) = passage {
            let quote = self.literal(quote, "  \n> ");
            self.append(&format!("> {quote}\n\n"))?;
            if !note.is_empty() {
                let note = self.literal(note, "  \n  ");
                self.append(&format!("- {note}\n\n"))?;
            }
        }
        Ok(())
    }

    pub(crate) fn finish(self) -> Vec<u8> {
        if self.entries == 0 {
            Vec::new()
        } else {
            self.text.into_bytes()
        }
    }
}

pub fn create_annotation(
    repo: &mut impl AnnotationRepository,
    draft: AnnotationDraft,
) -> Result<ReaderAnnotation, String> {
    validate_quote(draft.start_utf16, draft.end_utf16, &draft.quote)?;
    validate_note(&draft.note, draft.color)?;
    repo.create(draft)
}

pub fn edit_annotation(
    repo: &mut impl AnnotationRepository,
    id: u32,
    revision: u32,
    note: &str,
    color: u32,
) -> Result<ReaderAnnotation, String> {
    validate_note(note, color)?;
    repo.edit(id, revision, note, color)
}

pub fn delete_annotation(
    repo: &mut impl AnnotationRepository,
    id: u32,
    revision: u32,
) -> Result<(), String> {
    if revision == 0 {
        return Err("Refresh this annotation before deleting it.".into());
    }
    repo.delete(id, revision)
}

pub fn list_annotations(
    repo: &mut impl AnnotationRepository,
    book_id: u32,
    index: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderAnnotation>, String> {
    validate_annotation_page(limit)?;
    repo.list(book_id, index, offset, limit)
}

pub(crate) fn validate_annotation_page(limit: u32) -> Result<(), String> {
    if !(1..=MAX_PAGE).contains(&limit) {
        return Err("Request between 1 and 250 annotations.".into());
    }
    Ok(())
}

/// Offset and limit count matching annotations in original chapter order.
#[allow(clippy::too_many_arguments)]
pub fn find_annotations(
    repo: &mut impl AnnotationRepository,
    book_id: u32,
    index: Option<u32>,
    query: String,
    color: Option<u32>,
    notes_only: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderAnnotation>, String> {
    validate_annotation_page(limit)?;
    let filter = AnnotationFilter::new(&query, color, notes_only)?;
    if color.is_none() && !notes_only && !filter.needs_text() {
        return repo.list(book_id, index, offset, limit);
    }
    repo.find(book_id, index, &filter, offset, limit)
}

fn boundary(text: &str, byte: usize) -> bool {
    text.is_char_boundary(byte)
        && (byte == 0
            || byte == text.len()
            || GraphemeCursor::new(byte, text.len(), true)
                .is_boundary(text, 0)
                .unwrap_or(false))
}

fn byte_offset(text: &str, offset: u32) -> Option<usize> {
    let mut remaining = offset;
    for (i, c) in text.char_indices() {
        if remaining == 0 {
            return Some(i);
        }
        remaining = remaining.checked_sub(c.len_utf16() as u32)?;
    }
    (remaining == 0).then_some(text.len())
}

fn context(text: &str, start: usize, end: usize) -> (&str, &str) {
    let prefix = &text[..start];
    let suffix = &text[end..];
    let left = prefix
        .char_indices()
        .rev()
        .nth(CONTEXT_CHARS - 1)
        .map_or(0, |(i, _)| i);
    let right = suffix
        .char_indices()
        .nth(CONTEXT_CHARS)
        .map_or(suffix.len(), |(i, _)| i);
    (&prefix[left..], &suffix[..right])
}

/// Annotations arrive in UTF-16 order. Advance once through each chapter even
/// when many highlights overlap. Reset the cursor when changing chapters.
#[derive(Default)]
pub(crate) struct AnchorCursor {
    utf16: u32,
    byte: usize,
}

impl AnchorCursor {
    pub(crate) fn locate<'a>(
        &mut self,
        text: &'a str,
        start: u32,
        quote: &str,
    ) -> Result<(&'a str, &'a str), String> {
        let mismatch = "Select the passage again in the current chapter.";
        let delta = start.checked_sub(self.utf16).ok_or(mismatch)?;
        let begin = self.byte + byte_offset(&text[self.byte..], delta).ok_or(mismatch)?;
        let end = begin.checked_add(quote.len()).ok_or(mismatch)?;
        if text.get(begin..end) != Some(quote) || !boundary(text, begin) || !boundary(text, end) {
            return Err(mismatch.into());
        }
        self.utf16 = start;
        self.byte = begin;
        Ok(context(text, begin, end))
    }
}
pub(crate) const CHANGED_PASSAGE: &str = "The original passage has changed.";

/// Collapses cross-device whitespace/newline differences (`\r\n`, `\n`, tabs,
/// multiple spaces) to single ASCII spaces while recording each emitted byte's
/// original byte span `(start_byte, end_byte)` in `raw`.
fn normalize_with_spans(raw: &str) -> (String, Vec<(usize, usize)>) {
    let mut normalized = String::with_capacity(raw.len());
    let mut spans = Vec::with_capacity(raw.len());
    let mut pending_ws: Option<(usize, usize)> = None;
    for (idx, ch) in raw.char_indices() {
        let end = idx + ch.len_utf8();
        if ch.is_whitespace() {
            pending_ws = Some(match pending_ws {
                Some((start, _)) => (start, end),
                None => (idx, end),
            });
            continue;
        }
        if let Some(ws_span) = pending_ws.take()
            && !normalized.is_empty()
        {
            normalized.push(' ');
            spans.push(ws_span);
        }
        let mut buf = [0u8; 4];
        let encoded = ch.encode_utf8(&mut buf);
        normalized.push_str(encoded);
        for _ in 0..encoded.len() {
            spans.push((idx, end));
        }
    }
    (normalized, spans)
}

fn try_unique_exact(
    text: &str,
    needle: &str,
    quote_offset_in_needle: usize,
    quote_len: usize,
) -> Option<(usize, usize)> {
    let i = text.find(needle)?;
    if text.rfind(needle) != Some(i) {
        return None;
    }
    let start = i + quote_offset_in_needle;
    let end = start + quote_len;
    (boundary(text, start) && boundary(text, end)).then_some((start, end))
}

/// Match even overlapping repeats conservatively: both searches must agree.
/// Supports cross-device line-ending/whitespace reflow normalization while
/// strictly refusing ambiguous matches.
pub(crate) fn relocate(text: &str, mark: &mut ReaderAnnotation, prefix: &str, suffix: &str) {
    let passage = [prefix, &mark.quote, suffix].concat();
    // Stage 1: Exact byte match on prefix + quote + suffix.
    if let Some((start, end)) = try_unique_exact(text, &passage, prefix.len(), mark.quote.len()) {
        mark.start_utf16 = text[..start].encode_utf16().count() as u32;
        mark.end_utf16 = text[..end].encode_utf16().count() as u32;
        return;
    }

    // Stage 2: Cross-device whitespace/newline-normalized match (CRLF vs LF / reflow).
    let (norm_text, spans) = normalize_with_spans(text);
    let (norm_prefix, _) = normalize_with_spans(prefix);
    let (norm_quote, _) = normalize_with_spans(&mark.quote);
    let (norm_suffix, _) = normalize_with_spans(suffix);
    if !norm_quote.is_empty() {
        let mut norm_passage = String::new();
        if !norm_prefix.is_empty() {
            norm_passage.push_str(&norm_prefix);
            norm_passage.push(' ');
        }
        let quote_start_in_passage = norm_passage.len();
        norm_passage.push_str(&norm_quote);
        let quote_end_in_passage = norm_passage.len();
        if !norm_suffix.is_empty() {
            norm_passage.push(' ');
            norm_passage.push_str(&norm_suffix);
        }
        if let Some(pos) = norm_text.find(&norm_passage)
            && norm_text.rfind(&norm_passage) == Some(pos)
        {
            let first_norm = pos + quote_start_in_passage;
            let last_norm = pos + quote_end_in_passage - 1;
            if let (Some(&(orig_start, _)), Some(&(_, orig_end))) =
                (spans.get(first_norm), spans.get(last_norm))
                && orig_start < orig_end
                && boundary(text, orig_start)
                && boundary(text, orig_end)
            {
                // This is the resolved view only. Keep the saved quotation and
                // its historical context intact for a later edition or export.
                let quote = &text[orig_start..orig_end];
                let start = text[..orig_start].encode_utf16().count() as u32;
                let end = start + quote.encode_utf16().count() as u32;
                if validate_quote(start, end, quote).is_err() {
                    mark.status = Some(CHANGED_PASSAGE.into());
                    return;
                }
                mark.start_utf16 = start;
                mark.end_utf16 = end;
                mark.quote = quote.to_owned();
                return;
            }
        }
    }

    // Stage 3: Single-side unique context match (when only neighboring prefix OR suffix changed).
    let before = if prefix.chars().count() >= 8 {
        let left = [prefix, &mark.quote].concat();
        try_unique_exact(text, &left, prefix.len(), mark.quote.len())
    } else {
        None
    };
    let after = if suffix.chars().count() >= 8 {
        let right = [mark.quote.as_str(), suffix].concat();
        try_unique_exact(text, &right, 0, mark.quote.len())
    } else {
        None
    };
    // Two individually unique anchors can point at different occurrences.
    let matched = match (before, after) {
        (Some(a), Some(b)) if a != b => None,
        _ => before.or(after),
    };
    if let Some((start, end)) = matched {
        mark.start_utf16 = text[..start].encode_utf16().count() as u32;
        mark.end_utf16 = text[..end].encode_utf16().count() as u32;
    } else {
        mark.status = Some(CHANGED_PASSAGE.into());
    }
}

#[derive(Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchHit {
    pub index: u32,
    pub title: String,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub excerpt: String,
}

#[derive(Default, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchPage {
    pub hits: Vec<SearchHit>,
    /// Resume here even if the previous page contained no matching passages.
    pub next_index: Option<u32>,
    pub next_utf16: u32,
}

/// Keep previews within their byte budget without splitting a grapheme.
/// Both call sites supply a range that includes at least one known boundary.
fn preview(text: &str, mut start: usize, mut end: usize) -> &str {
    while start < end && !boundary(text, start) {
        start += 1;
    }
    while end > start && !boundary(text, end) {
        end -= 1;
    }
    text.get(start..end).unwrap_or_default()
}

fn heading(title: &str) -> String {
    const MAX: usize = 2048;
    if title.len() <= MAX {
        return title.to_owned();
    }
    let prefix = preview(title, 0, MAX - "…".len());
    format!("{prefix}…")
}

pub(crate) fn literal_search(query: &str) -> Result<regex::Regex, String> {
    regex::RegexBuilder::new(&regex::escape(query))
        .case_insensitive(true)
        .size_limit(1 << 20)
        .build()
        .map_err(|_| "Try a shorter search phrase.".into())
}

/// A compiled literal shared by book scans and single saved chapters.
pub(crate) struct PassageSearch {
    literal: regex::Regex,
    limit: usize,
}

impl PassageSearch {
    pub(crate) fn new(query: &str, limit: u32) -> Result<Self, String> {
        if query.len() > 256 || query.trim().is_empty() || query.contains('\0') {
            return Err("Search for a word or phrase up to 256 bytes.".into());
        }
        if !(1..=100).contains(&limit) {
            return Err("Request between 1 and 100 search results.".into());
        }
        Ok(Self {
            literal: literal_search(query)?,
            limit: limit as usize,
        })
    }

    /// False means the next unprocessed match is the continuation cursor.
    pub(crate) fn scan(
        &self,
        page: &mut SearchPage,
        index: u32,
        title: &str,
        body: &str,
        mut utf16: u32,
    ) -> Result<bool, String> {
        let begin = byte_offset(body, utf16)
            .filter(|&b| boundary(body, b))
            .ok_or("Refresh to search the current text.")?;
        let mut previous = begin;
        for found in self.literal.find_iter(&body[begin..]) {
            let start = begin + found.start();
            let end = begin + found.end();
            if !boundary(body, start) || !boundary(body, end) {
                continue;
            }
            utf16 += body[previous..start].encode_utf16().count() as u32;
            if page.hits.len() == self.limit {
                page.next_index = Some(index);
                page.next_utf16 = utf16;
                return Ok(false);
            }
            let (left, right) = context(body, start, end);
            let end_utf16 = utf16 + found.as_str().encode_utf16().count() as u32;
            page.hits.push(SearchHit {
                index,
                title: heading(title),
                start_utf16: utf16,
                end_utf16,
                excerpt: preview(body, start - left.len(), end + right.len()).to_owned(),
            });
            previous = end;
            utf16 = end_utf16;
        }
        Ok(true)
    }
}

/// Queries are literal, case-insensitive and constrained to complete graphemes.
/// The cursor points to the next unprocessed match or chapter, never a row ID.
pub fn search_book(
    repo: &mut impl AnnotationRepository,
    book_id: u32,
    index: Option<u32>,
    query: &str,
    from_index: u32,
    from_utf16: u32,
    limit: u32,
) -> Result<SearchPage, String> {
    let search = PassageSearch::new(query, limit)?;
    let mut page = SearchPage::default();
    let mut chapters = 0;
    let mut bytes = 0;
    repo.visit_text(book_id, index, from_index, &mut |i, title, body| {
        if chapters >= 256 || bytes >= 16 * 1024 * 1024 {
            page.next_index = Some(i);
            return Ok(false);
        }
        chapters += 1;
        bytes += body.len();
        let utf16 = if i == from_index { from_utf16 } else { 0 };
        search.scan(&mut page, i, title, body, utf16)
    })?;
    Ok(page)
}

pub(crate) fn check_batch(count: usize) -> Result<(), String> {
    if !(1..=super::linked::MAX_CHAPTERS).contains(&count) {
        return Err("Select between 1 and 10,000 chapters.".into());
    }
    Ok(())
}

/// Both flags, when supplied, are applied in the same transaction.
pub fn batch_chapters(
    repo: &mut impl AnnotationRepository,
    book_id: u32,
    indices: &[u32],
    read: Option<bool>,
    bookmarked: Option<bool>,
) -> Result<u32, String> {
    check_batch(indices.len())?;
    if read.is_none() && bookmarked.is_none() {
        return Err("Choose a chapter action.".into());
    }
    let mut distinct = indices.to_vec();
    distinct.sort_unstable();
    distinct.dedup();
    repo.set_flags(book_id, &distinct, read, bookmarked)?;
    Ok(distinct.len() as u32)
}

pub(crate) fn eviction_targets(urls: &[String]) -> Result<Vec<String>, String> {
    check_batch(urls.len())?;
    let mut distinct = urls
        .iter()
        .map(|url| super::linked::parse_url(url).map(String::from))
        .collect::<Result<Vec<_>, _>>()?;
    distinct.sort_unstable();
    distinct.dedup();

    Ok(distinct)
}

pub fn evict_chapters(
    repo: &mut impl AnnotationRepository,
    book_id: u32,
    urls: &[String],
) -> Result<u32, String> {
    let distinct = eviction_targets(urls)?;
    repo.evict(book_id, &distinct)?;
    Ok(distinct.len() as u32)
}
