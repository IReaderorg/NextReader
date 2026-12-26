//! Project the readable text once for both the online page and any permitted
//! offline copy. A failed text projection must not hide otherwise usable images.
use super::super::attachments::paragraph;
use super::{
    Segment,
    download::{MAX_TEXT, Recipe},
};

const BLOCK: usize = 8192;
const MAX_BLOCKS: usize = 4096;

#[derive(Default)]
pub(super) struct Passages {
    pending: Vec<String>,
    used: usize,
    count: usize,
    pub(super) omitted: bool,
}

impl Passages {
    pub(super) fn take(&mut self) -> Option<Vec<String>> {
        (!self.pending.is_empty()).then(|| std::mem::take(&mut self.pending))
    }

    pub(super) fn push(
        &mut self,
        segment: &Segment,
        book: &str,
        metadata_only: bool,
        recipe: &mut Option<Recipe>,
    ) -> bool {
        if self.omitted {
            return false;
        }
        let remaining = MAX_TEXT.saturating_sub(self.used);
        if metadata_only || segment.text.as_ref().is_none_or(|s| s.len() > remaining) {
            self.omitted = true;
            return false;
        }
        let Ok(text) = paragraph(segment, book) else {
            self.omitted = true;
            return false;
        };
        if text.len() > remaining || text.trim().is_empty() {
            self.omitted = true;
            return false;
        }
        self.used += text.len().max(segment.text.as_ref().map_or(0, String::len));
        let mut rest = text.as_str();
        while !rest.is_empty() {
            if self.count >= MAX_BLOCKS {
                self.omitted = true;
                return false;
            }
            // Prefer a paragraph or word boundary. Unbroken CJK text still
            // gets a finite layout block without dropping a Unicode scalar.
            let mut end = rest.len().min(BLOCK);
            if end < rest.len() {
                while !rest.is_char_boundary(end) {
                    end -= 1;
                }
                let sample = &rest[..end];
                let newline = sample.rfind('\n').filter(|n| *n >= BLOCK / 2);
                if let Some(at) = newline.or_else(|| {
                    sample
                        .rfind(char::is_whitespace)
                        .filter(|n| *n >= BLOCK / 2)
                }) {
                    end = at + sample[at..].chars().next().map_or(0, char::len_utf8);
                }
            }
            let (block, tail) = rest.split_at(end);
            self.pending.push(block.to_owned());
            self.count += 1;
            rest = tail;
        }
        recipe.as_mut().is_none_or(|copy| copy.text(segment, &text))
    }
}
