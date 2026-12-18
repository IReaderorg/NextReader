//! Highlights and notes use the same UTF-16 ranges as a Flutter text selection.
use unicode_segmentation::GraphemeCursor;

pub(crate) const CONTEXT_CHARS: usize = 32;
pub(crate) const MAX_ANNOTATIONS: u32 = 1_000;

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

pub type ChapterVisitor<'a> = dyn FnMut(u32, &str, &str) -> Result<bool, String> + 'a;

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
}

pub(crate) fn validate_note(note: &str, color: u32) -> Result<(), String> {
    if color > 5 || note.len() > 16 * 1024 || note.contains('\0') {
        return Err("Select a highlight color and keep the note within 16 KiB.".into());
    }
    Ok(())
}

pub(crate) fn validate_quote(start: u32, end: u32, quote: &str) -> Result<(), String> {
    if quote.len() > 8192
        || quote.trim().is_empty()
        || quote.contains('\0')
        || end.checked_sub(start) != Some(quote.encode_utf16().count() as u32)
    {
        return Err("Choose a nonempty passage up to 8 KiB.".into());
    }
    Ok(())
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
    if !(1..=250).contains(&limit) {
        return Err("Request between 1 and 250 annotations.".into());
    }
    repo.list(book_id, index, offset, limit)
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

/// Match even overlapping repeats conservatively: both searches must agree.
pub(crate) fn relocate(text: &str, mark: &mut ReaderAnnotation, prefix: &str, suffix: &str) {
    let passage = [prefix, &mark.quote, suffix].concat();
    if let Some(i) = text.find(&passage)
        && text.rfind(&passage) == Some(i)
        && boundary(text, i + prefix.len())
        && boundary(text, i + prefix.len() + mark.quote.len())
    {
        mark.start_utf16 = text[..i + prefix.len()].encode_utf16().count() as u32;
        mark.end_utf16 = mark.start_utf16 + mark.quote.encode_utf16().count() as u32;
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
    if query.len() > 256 || query.trim().is_empty() || query.contains('\0') {
        return Err("Search for a word or phrase up to 256 bytes.".into());
    }
    if !(1..=100).contains(&limit) {
        return Err("Request between 1 and 100 search results.".into());
    }
    let literal = regex::RegexBuilder::new(&regex::escape(query))
        .case_insensitive(true)
        .size_limit(1 << 20)
        .build()
        .map_err(|_| "Try a shorter search phrase.")?;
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
        let mut utf16 = if i == from_index { from_utf16 } else { 0 };
        let begin = byte_offset(body, utf16)
            .filter(|&b| boundary(body, b))
            .ok_or("Refresh to search the current text.")?;
        let mut previous = begin;
        for found in literal.find_iter(&body[begin..]) {
            let start = begin + found.start();
            let end = begin + found.end();
            if !boundary(body, start) || !boundary(body, end) {
                continue;
            }
            utf16 += body[previous..start].encode_utf16().count() as u32;
            if page.hits.len() == limit as usize {
                page.next_index = Some(i);
                page.next_utf16 = utf16;
                return Ok(false);
            }
            let (left, right) = context(body, start, end);
            let end_utf16 = utf16 + found.as_str().encode_utf16().count() as u32;
            page.hits.push(SearchHit {
                index: i,
                title: heading(title),
                start_utf16: utf16,
                end_utf16,
                excerpt: preview(body, start - left.len(), end + right.len()).to_owned(),
            });
            previous = end;
            utf16 = end_utf16;
        }
        Ok(true)
    })?;
    Ok(page)
}

fn check_batch(count: usize) -> Result<(), String> {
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
