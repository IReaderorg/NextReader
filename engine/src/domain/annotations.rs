//! Highlights and notes use the same UTF-16 ranges as a Flutter text selection.
use unicode_segmentation::GraphemeCursor;

const CONTEXT_CHARS: usize = 32;
pub(crate) const MAX_ANNOTATIONS: u32 = 1_000;

#[derive(Clone, Debug, PartialEq)]
pub struct AnnotationDraft {
    pub book_id: u32,
    pub index: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub quote: String,
    pub note: String,
    pub color: u32,
}

#[derive(Clone, Debug, PartialEq)]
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

pub trait AnnotationRepository {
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

/// Both ends must be whole grapheme boundaries on the current chapter.
pub(crate) fn original_context<'a>(
    text: &'a str,
    start: u32,
    quote: &str,
) -> Result<(&'a str, &'a str), String> {
    let mismatch = "Select the passage again in the current chapter.";
    let begin = byte_offset(text, start).ok_or(mismatch)?;
    let end = begin.checked_add(quote.len()).ok_or(mismatch)?;
    if text.get(begin..end) != Some(quote) || !boundary(text, begin) || !boundary(text, end) {
        return Err(mismatch.into());
    }
    Ok(context(text, begin, end))
}
