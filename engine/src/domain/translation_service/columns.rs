use super::{TranslationIssue, bilingual_limits, whitespace};

const MAX_ROWS: usize = 65_536;

/// Four UTF-16 offsets per row: [original start, original end, translation
/// start, translation end]. Ends are exclusive. A missing side is [0, 0].
pub fn bilingual_columns(original: String, translated: String) -> Result<Vec<u32>, String> {
    bilingual_limits(&original, &translated)?;
    let mut left = paragraphs(&original);
    let mut right = paragraphs(&translated);
    let mut offsets = Vec::new();
    loop {
        let pair = (left.next(), right.next());
        if pair == (None, None) {
            return Ok(offsets);
        }
        if offsets.len() == MAX_ROWS * 4 {
            return Err(TranslationIssue::TooLarge.public());
        }
        let (a, b) = pair.0.unwrap_or_default();
        let (c, d) = pair.1.unwrap_or_default();
        offsets.extend([a, b, c, d]);
    }
}

// Each input byte budget is smaller than u32::MAX. Track the first and
// last non-space code point while advancing, including skipped lines in
// the absolute position. This handles CRLF without allocating a line.
fn paragraphs(text: &str) -> impl Iterator<Item = (u32, u32)> + '_ {
    let mut chars = text.chars();
    let mut offset = 0u32;
    std::iter::from_fn(move || {
        let mut start = None;
        let mut end = 0;
        for ch in chars.by_ref() {
            let before = offset;
            offset += ch.len_utf16() as u32;
            if ch == '\n' {
                if start.is_some() {
                    break;
                }
            } else if !whitespace(ch) {
                start.get_or_insert(before);
                end = offset;
            }
        }
        start.map(|first| (first, end))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairs_nonempty_lines_and_pads_the_shorter_side() {
        assert_eq!(
            bilingual_columns("First.\n\nSecond.\r\n".into(), "Premier.\nDeuxieme.".into())
                .expect("pair bilingual text"),
            [0, 6, 0, 8, 8, 15, 9, 18],
        );
        assert_eq!(
            bilingual_columns("Only one.".into(), "Un.\nDeux.\n\n".into())
                .expect("pair bilingual text"),
            [0, 9, 0, 3, 0, 0, 4, 9],
        );
        assert_eq!(
            bilingual_columns("A\n B".into(), String::new()).expect("pair bilingual text"),
            [0, 1, 0, 0, 3, 4, 0, 0],
        );
        assert!(
            bilingual_columns("\r\n\t\u{feff}\u{2003}".into(), "  \n".into())
                .expect("pair bilingual text")
                .is_empty()
        );
        assert!(
            bilingual_columns(String::new(), String::new())
                .expect("pair bilingual text")
                .is_empty()
        );
    }

    #[test]
    fn positions_are_utf16_code_units_in_the_unmodified_strings() {
        let left = "\u{feff}\t🦊 e\u{301}  \r\n\r\n \t猫\t";
        let right = " \r\n😀\t\r\n\n";
        assert_eq!(
            bilingual_columns(left.into(), right.into()).expect("pair bilingual text"),
            [2, 7, 3, 5, 15, 16, 0, 0],
        );
        // A bare CR inside a line is content, unlike the LF in CRLF.
        assert_eq!(
            bilingual_columns("\n \r\t A\rB \u{2003}\n\t".into(), "\u{a0}α\tβ ".into())
                .expect("pair bilingual text"),
            [5, 8, 1, 4],
        );
    }

    #[test]
    fn bounds_apply_to_bytes_and_nonempty_rows_without_truncation() {
        let blank = "\n".repeat(MAX_ROWS + 1);
        assert_eq!(
            bilingual_columns("x\n".repeat(MAX_ROWS), blank)
                .expect("pair bilingual text")
                .len(),
            MAX_ROWS * 4,
        );
        for (original, translated) in [
            ("a\n".repeat(MAX_ROWS + 1), String::new()),
            (String::new(), "a\n".repeat(MAX_ROWS + 1)),
            ("x".repeat(32 * 1024 * 1024 + 1), String::new()),
            (
                String::new(),
                "猫".repeat(super::super::plan::MAX_OUTPUT_BYTES / 3 + 1),
            ),
        ] {
            assert_eq!(
                bilingual_columns(original, translated)
                    .expect_err("reject invalid request to pair bilingual text"),
                "translation.tooLarge"
            );
        }
    }
}
