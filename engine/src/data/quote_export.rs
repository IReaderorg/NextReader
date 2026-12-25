//! Render the selected revision once. Flutter supplies its theme colors and
//! owns clipboard/file access, so both bridges produce the same portable card.
use super::{quotes, xml_text::escape};
use crate::domain::quotes::{QuoteExports, QuoteStyle};
use std::fmt::Write;
use unicode_bidi::{Direction, get_base_direction};
use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

pub(crate) fn export(
    db: &str,
    id: &str,
    updated_at_ms: i64,
    background: u32,
    foreground: u32,
    accent: u32,
) -> Result<QuoteExports, String> {
    let quote = quotes::get(db, id)?;
    quote.validate()?;
    if quote.updated_at_ms != updated_at_ms {
        return Err(quotes::CONFLICT.into());
    }
    let text = quote.text.trim().replace("\r\n", "\n").replace('\r', "\n");
    let mut credit = quote.book_title.trim().to_owned();
    let mut styled = format!("*{}*", markdown_text(&credit));
    for part in [quote.author.trim(), quote.chapter_title.trim()] {
        if !part.is_empty() {
            credit.push_str(" · ");
            credit.push_str(part);
            styled.push_str(" · ");
            styled.push_str(&markdown_text(part));
        }
    }
    let mut markdown = String::new();
    for line in text.lines() {
        writeln!(markdown, "> {}", markdown_text(line)).expect("string write");
    }
    write!(markdown, ">\n> — {styled}").expect("string write");
    Ok(QuoteExports {
        plain: format!("“{text}”\n— {credit}"),
        markdown,
        svg: card(&text, &credit, background, foreground, accent, quote.style),
    })
}

fn markdown_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for c in escape(raw).chars() {
        if matches!(c, '\\' | '[' | ']' | '*' | '_' | '\u{60}' | '~' | '#' | '|') {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

// Use display columns for East Asian text and emoji. Only split a long
// word at grapheme boundaries, and keep the paragraph direction on every row.
fn lines(text: &str, columns: usize) -> Vec<(String, bool)> {
    let mut rows = Vec::new();
    for paragraph in text.lines().filter(|line| !line.trim().is_empty()) {
        let rtl = get_base_direction(paragraph) == Direction::Rtl;
        let mut row = String::new();
        let mut used = 0;
        for word in paragraph.split_whitespace() {
            if !row.is_empty() {
                if used + 1 + word.width() > columns {
                    rows.push((std::mem::take(&mut row), rtl));
                    used = 0;
                } else {
                    row.push(' ');
                    used += 1;
                }
            }
            for cluster in word.graphemes(true) {
                let width = cluster.width();
                if used > 0 && used + width > columns {
                    rows.push((std::mem::take(&mut row), rtl));
                    used = 0;
                }
                row.push_str(cluster);
                used += width;
            }
        }
        rows.push((row, rtl));
    }
    rows
}

fn card(text: &str, credit: &str, bg: u32, fg: u32, accent: u32, style: QuoteStyle) -> String {
    let body = lines(text, 46);
    let byline = lines(&format!("— {credit}"), 62);
    let credit_top = 134 + 32 * body.len();
    let height = credit_top + 24 * byline.len() + 12;
    let (bg, fg, accent) = (bg & 0xffffff, fg & 0xffffff, accent & 0xffffff);
    let mark = if body.first().is_some_and(|row| row.1) {
        730
    } else {
        48
    };
    let (surface, accent) = match style {
        QuoteStyle::Paper
        | QuoteStyle::Midnight
        | QuoteStyle::Sepia
        | QuoteStyle::Ocean
        | QuoteStyle::Forest => (
            format!(r##"<rect width="800" height="{height}" rx="24" fill="#{bg:06X}"/>"##),
            accent,
        ),
        // The story palettes carry the second gradient stop in the accent
        // slot. Keep legacy exports byte-compatible with their solid fills.
        _ => (
            format!(
                r##"<defs><linearGradient id="story" x2="0%" y2="100%"><stop stop-color="#{bg:06X}"/><stop offset="1" stop-color="#{accent:06X}"/></linearGradient></defs>
  <rect width="800" height="{height}" rx="24" fill="url(#story)"/>"##
            ),
            fg,
        ),
    };
    let mut svg = format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" width="800" height="{height}" viewBox="0 0 800 {height}">
  {surface}
  <text x="{mark}" y="64" font-family="Georgia, serif" font-size="44" fill="#{accent:06X}">“</text>
  <g font-family="Georgia, serif" font-size="22" fill="#{fg:06X}">
"##
    );
    render_rows(&mut svg, body, 102, 32);
    writeln!(
        svg,
        r##"  </g>
  <g font-family="system-ui, sans-serif" font-size="16" font-weight="600" fill="#{accent:06X}">"##
    )
    .expect("string write");
    render_rows(&mut svg, byline, credit_top, 24);
    svg.push_str("  </g>\n</svg>");
    svg
}

fn render_rows(svg: &mut String, rows: Vec<(String, bool)>, top: usize, spacing: usize) {
    for (index, (row, rtl)) in rows.into_iter().enumerate() {
        let (x, direction) = if rtl { (752, "rtl") } else { (48, "ltr") };
        let y = top + index * spacing;
        writeln!(
            svg,
            r#"    <text x="{x}" y="{y}" direction="{direction}">{}</text>"#,
            escape(&row)
        )
        .expect("string write");
    }
}
