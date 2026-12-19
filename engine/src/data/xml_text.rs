//! Untrusted text for XML element content in EPUB and SVG exports.
pub(super) fn escape(text: &str) -> String {
    let mut output = String::with_capacity(text.len());
    for c in text.chars() {
        if let Some(entity) = replacement(c) {
            output.push_str(entity);
        } else {
            output.push(c);
        }
    }
    output
}

pub(super) fn replacement(c: char) -> Option<&'static str> {
    match c {
        '<' => Some("&lt;"),
        '>' => Some("&gt;"),
        '&' => Some("&amp;"),
        '\t' | '\n' | '\r' => None,
        '\u{0}'..='\u{1f}' | '\u{fffe}' | '\u{ffff}' => Some("\u{fffd}"),
        _ => None,
    }
}
