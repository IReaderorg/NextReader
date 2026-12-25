//! Byte spans point into the prepared text. Provider and UI limits use UTF-16
//! units so a supplementary-plane character always consumes two units.
use super::{TranslationIssue as Issue, trim, whitespace};
use std::ops::Range;

const INPUT_UNITS: usize = 500_000;
pub(crate) const MAX_INPUT_BYTES: usize = 3 * INPUT_UNITS;
const OUTPUT_UNITS: usize = 2_000_000;
pub(super) const MAX_OUTPUT_BYTES: usize = 3 * OUTPUT_UNITS;
const BATCH_UNITS: usize = 2_000;
const BATCH_ITEMS: usize = 32;
const MAX_BATCHES: usize = 256;

pub(crate) fn validate_input(text: &str) -> Result<(), Issue> {
    if text.len() > MAX_INPUT_BYTES || text.encode_utf16().count() > INPUT_UNITS {
        return Err(Issue::TooLarge);
    }
    if trim(text).is_empty() {
        return Err(Issue::Empty);
    }
    if text.contains('\0') {
        return Err(Issue::Rejected);
    }
    Ok(())
}

pub(crate) struct Plan {
    text: String,
    batches: Vec<Vec<Range<usize>>>,
    done: usize,
    output: String,
    output_units: usize,
}

impl Plan {
    pub(crate) fn new(text: String) -> Result<Self, Issue> {
        Self::with_limits(text, BATCH_UNITS, BATCH_ITEMS)
    }

    pub(crate) fn for_server(
        text: String,
        server: &crate::domain::reading_preferences::ReadingServer,
    ) -> Result<Self, Issue> {
        // The public Google endpoint carries percent-encoded UTF-8 in a
        // bounded query. Reserve room for separators and language codes.
        if server.provider == "googleTranslate" {
            let items = server.tuning.as_ref().map_or(0, |t| t.paragraphs);
            return Self::with_limits(
                text,
                400,
                if items == 0 {
                    BATCH_ITEMS
                } else {
                    (items as usize).min(BATCH_ITEMS)
                },
            );
        }
        if server.provider == "geminiNano" {
            // Bound the prompt and leave room for the generated translation.
            return Self::with_limits(text, 700, 1);
        }
        if server.provider == "huggingFace" {
            return Self::with_limits(text, BATCH_UNITS, 1);
        }
        let Some(options) = &server.tuning else {
            return Self::new(text);
        };
        let chat = server.uses_model();
        let items = match options.paragraphs {
            0 if chat => 12,
            0 => BATCH_ITEMS,
            n => (n as usize).min(BATCH_ITEMS),
        };
        // Leave headroom for the system prompt, the JSON envelope and the
        // translation. These are UTF-16 limits, never exact token counts.
        let units = if chat && options.context_tokens != 0 {
            (options.context_tokens as usize / 4).clamp(512, 16_000)
        } else {
            BATCH_UNITS
        };
        Self::with_limits(text, units, items)
    }

    fn with_limits(text: String, unit_limit: usize, item_limit: usize) -> Result<Self, Issue> {
        validate_input(&text)?;
        let mut batches: Vec<Vec<Range<usize>>> = Vec::new();
        let mut units = 0;
        let mut base = 0;
        for line in text.split_inclusive(['\r', '\n']) {
            let mut rest = line.trim_end_matches(['\r', '\n']);
            while !rest.is_empty() {
                let (part, tail) = split(rest, unit_limit);
                let fragment = trim(part);
                if !fragment.is_empty() {
                    let size = fragment.encode_utf16().count();
                    if units + size > unit_limit
                        || batches.last().is_none_or(|b| b.len() >= item_limit)
                    {
                        if batches.len() >= MAX_BATCHES {
                            return Err(Issue::TooLarge);
                        }
                        batches.push(Vec::new());
                        units = 0;
                    }
                    let start = base + part.len() - part.trim_start_matches(whitespace).len();
                    batches
                        .last_mut()
                        .expect("nonempty batches")
                        .push(start..start + fragment.len());
                    units += size;
                }
                base += part.len();
                rest = tail;
            }
            base += line.len() - line.trim_end_matches(['\r', '\n']).len();
        }
        Ok(Self {
            output: String::with_capacity(text.len()),
            text,
            batches,
            done: 0,
            output_units: 0,
        })
    }

    pub(crate) fn total(&self) -> u32 {
        self.batches.len() as u32
    }

    pub(crate) fn done(&self) -> u32 {
        self.done as u32
    }

    pub(crate) fn next(&self) -> Option<Vec<&str>> {
        self.batches.get(self.done).map(|batch| {
            batch
                .iter()
                .map(|range| &self.text[range.clone()])
                .collect()
        })
    }

    /// Build and validate an entire response before changing the cursor.
    /// The returned fragment includes the original separators and is the
    /// smallest unit that can be persisted and resumed independently.
    pub(crate) fn accept(&mut self, response: Vec<String>) -> Result<&str, Issue> {
        let batch = self.batches.get(self.done).ok_or(Issue::BadResponse)?;
        if response.len() != batch.len()
            || response
                .iter()
                .any(|s| trim(s).is_empty() || s.contains('\0'))
        {
            return Err(Issue::BadResponse);
        }
        let mut chunk = String::new();
        let mut cursor = if self.done == 0 {
            0
        } else {
            self.batches[self.done - 1].last().expect("batch").end
        };
        for (span, translated) in batch.iter().zip(response) {
            chunk.push_str(&self.text[cursor..span.start]);
            chunk.push_str(&translated);
            cursor = span.end;
        }
        if self.done + 1 == self.batches.len() {
            chunk.push_str(&self.text[cursor..]);
        }
        let start = self.output.len();
        self.resume(&chunk)?;
        Ok(&self.output[start..])
    }

    pub(crate) fn resume(&mut self, chunk: &str) -> Result<(), Issue> {
        if self.done >= self.batches.len() || chunk.is_empty() || chunk.contains('\0') {
            return Err(Issue::Storage);
        }
        let units = self.output_units + chunk.encode_utf16().count();
        if units > OUTPUT_UNITS {
            return Err(Issue::TooLarge);
        }
        self.output_units = units;
        self.output.push_str(chunk);
        self.done += 1;
        Ok(())
    }

    pub(crate) fn finish(self) -> Result<String, Issue> {
        if self.done != self.batches.len() {
            return Err(Issue::Storage);
        }
        Ok(self.output)
    }
}

/// Prefer the last sentence or word boundary in the second half of a full
/// request. Each character participates in at most two scans.
fn split(line: &str, unit_limit: usize) -> (&str, &str) {
    let mut units = 0;
    let mut boundary = None;
    for (offset, ch) in line.char_indices() {
        units += ch.len_utf16();
        if units > unit_limit {
            return line.split_at(boundary.unwrap_or(offset));
        }
        if units > unit_limit / 2 && (whitespace(ch) || ".!?。！？".contains(ch)) {
            boundary = Some(offset + ch.len_utf8());
        }
    }
    (line, "")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_remains_aligned_across_surrogate_pairs_blank_lines_and_long_sentences() {
        let original = format!(
            "  {}\r\n\r\n  {}。\u{feff}{}  \ncloud  ",
            "a".repeat(1999) + "🌕xy",
            "海".repeat(1070),
            "x".repeat(1000)
        );
        let mut plan = Plan::new(original.clone()).expect("plan");
        while let Some(texts) = plan.next() {
            assert!(texts.len() <= BATCH_ITEMS);
            assert!(
                texts
                    .iter()
                    .map(|s| s.encode_utf16().count())
                    .sum::<usize>()
                    <= BATCH_UNITS
            );
            let translated = texts.iter().map(|s| s.to_uppercase()).collect();
            plan.accept(translated).expect("batch");
        }
        assert_eq!(plan.finish().expect("complete"), original.to_uppercase());
    }

    #[test]
    fn input_count_response_shape_and_output_limits_never_advance_the_cursor_on_error() {
        for (text, issue) in [
            (" \r\n \t".to_owned(), Issue::Empty),
            ("🌕".repeat(INPUT_UNITS / 2 + 1), Issue::TooLarge),
            ("x\n".repeat(BATCH_ITEMS * MAX_BATCHES + 1), Issue::TooLarge),
        ] {
            assert!(matches!(Plan::new(text), Err(actual) if actual == issue));
        }
        let mut plan = Plan::new("sun\nmoon".into()).expect("plan");
        assert_eq!(plan.accept(vec!["A".into()]), Err(Issue::BadResponse));
        assert_eq!(
            plan.accept(vec![" ".into(), "B".into()]),
            Err(Issue::BadResponse)
        );
        assert_eq!(
            plan.accept(vec!["A".repeat(OUTPUT_UNITS), "B".into()]),
            Err(Issue::TooLarge)
        );
        assert_eq!(plan.done(), 0);
        plan.accept(vec!["A".into(), "B".into()]).expect("retry");
        assert_eq!(plan.finish().expect("complete"), "A\nB");
    }
}
