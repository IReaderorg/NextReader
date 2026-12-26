use super::Chapter;
use crate::domain::book_digest;
use std::borrow::Cow;

const MAX_CHAPTERS: usize = 10_000;
const MAX_HEADING: usize = 256;

fn explicit(line: &str) -> bool {
    line.len() <= MAX_HEADING
        && (line
            .get(..8)
            .is_some_and(|p| p.eq_ignore_ascii_case("chapter "))
            || line.starts_with("# ")
            || line.starts_with("## "))
}

fn number(text: &str, han: bool) -> Option<(&str, &str)> {
    let digit = |c: char| match c {
        '0'..='9' => 1,
        '０'..='９' => 2,
        '٠'..='٩' => 3,
        '۰'..='۹' => 4,
        _ if han && "〇零一二三四五六七八九十百千万萬两兩".contains(c) => 5,
        _ => 0,
    };
    let script = digit(text.chars().next()?);
    if script == 0 {
        return None;
    }
    let rest = text.trim_start_matches(|c| digit(c) == script);
    let value = &text[..text.len() - rest.len()];
    (value.chars().count() <= 12).then_some((value, rest))
}

// Require the chapter word and its number, not a bare number or a list item.
// Word-first labels need a separator before a subtitle to exclude prose.
fn numbered(line: &str) -> Option<(&str, &str)> {
    if !(5..=MAX_HEADING).contains(&line.len()) {
        return None;
    }
    let (kind, value, tail, east_asian) = if let Some(rest) = line.strip_prefix(['第', '제']) {
        let han = line.starts_with('第');
        let (value, suffix) = number(rest.trim_start(), han)?;
        let suffix = suffix.trim_start();
        let unit = suffix.chars().next()?;
        let units = if han { "章話话" } else { "장화" };
        if !units.contains(unit) {
            return None;
        }
        let (kind, tail) = suffix.split_at(unit.len_utf8());
        (kind, value, tail, true)
    } else {
        let (word, rest) = line.split_once(char::is_whitespace)?;
        let (value, tail) = number(rest.trim_start(), false)?;
        let kind = [
            "الفصل",
            "فصل",
            "Глава",
            "ГЛАВА",
            "Chapitre",
            "Kapitel",
            "Capítulo",
            "Capitolo",
            "Bölüm",
            "Chương",
            "Bab",
            "Rozdział",
        ]
        .into_iter()
        .find(|wording| word.eq_ignore_ascii_case(wording))?;
        (kind, value, tail, false)
    };
    if line.chars().any(char::is_control) {
        return None;
    }
    let subtitle = tail.trim_start();
    let delimited = if let Some(title) = subtitle.strip_prefix([':', '：', '-', '–', '—', '、'])
    {
        !title.trim().is_empty()
    } else if let Some(title) = subtitle.strip_prefix('.') {
        title.starts_with(char::is_whitespace) && !title.trim().is_empty()
    } else {
        east_asian && tail.starts_with(char::is_whitespace) && !tail.ends_with(['。', '.'])
    };
    (tail.is_empty() || delimited).then_some((kind, value))
}

fn boundaries(text: &str) -> Vec<usize> {
    let mut found = Vec::new();
    let mut first = None;
    let mut distinct = false;
    let mut pending = None;
    let mut in_list = false;
    for (index, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if explicit(line) {
            return Vec::new();
        }
        if let Some(marker) = numbered(line) {
            // A run of adjacent headings may be a contents list. Keep the
            // entire run as text, as well as a final heading without a body.
            pending = (!in_list).then_some((index, marker));
            in_list = true;
            continue;
        }
        in_list = false;
        if let Some((at, (kind, value))) = pending.take() {
            let (style, initial) = *first.get_or_insert((kind, value));
            if style != kind || found.len() == MAX_CHAPTERS {
                return Vec::new();
            }
            distinct |= value != initial;
            found.push(at);
        }
    }
    if distinct { found } else { Vec::new() }
}

// Match str::lines followed by a single newline per body line. Compact CRLF
// in place so both the prior and the current split can borrow the same text.
fn normalized(text: String) -> Result<String, String> {
    if !text.contains("\r\n") {
        return Ok(text);
    }
    let mut bytes = text.into_bytes();
    let mut write = 0;
    for read in 0..bytes.len() {
        if bytes[read] == b'\r' && bytes.get(read + 1) == Some(&b'\n') {
            continue;
        }
        bytes[write] = bytes[read];
        write += 1;
    }
    bytes.truncate(write);
    String::from_utf8(bytes).map_err(|_| "Please use a UTF-8 text file.".into())
}

fn split<'a>(
    text: &'a str,
    title: &'a str,
    mut markers: &[usize],
) -> Result<Vec<(Cow<'a, str>, &'a str)>, String> {
    let mut chapters = Vec::new();
    let mut heading = Cow::Borrowed(title);
    let (mut start, mut end) = (0, 0);
    for (index, line) in text.split_inclusive('\n').enumerate() {
        let offset = end;
        end += line.len();
        let trimmed = line.trim();
        if start == offset && trimmed.is_empty() {
            start = end;
            continue;
        }
        let localized = markers.first() == Some(&index);
        if localized {
            markers = &markers[1..];
        }
        let named = localized || explicit(trimmed);
        if named || (offset - start > 100_000 && trimmed.is_empty()) {
            if offset > start {
                chapters.push((heading, text[start..offset].trim()));
                if chapters.len() > MAX_CHAPTERS {
                    return Err("Too many chapters.".into());
                }
            }
            heading = if named {
                Cow::Borrowed(trimmed.trim_start_matches('#').trim())
            } else {
                Cow::Owned(format!("Part {}", chapters.len() + 1))
            };
            start = end;
        }
    }
    if start < end {
        if chapters.len() >= MAX_CHAPTERS {
            return Err("Too many chapters.".into());
        }
        chapters.push((heading, text[start..end].trim()));
    }
    Ok(chapters)
}

pub(super) fn chapters(
    text: String,
    title: &str,
    plain: bool,
    previous: Option<&mut Option<[u8; 32]>>,
) -> Result<Vec<Chapter>, String> {
    let text = normalized(text)?;
    let text = text.trim_start_matches('\u{feff}');
    let markers = if plain { boundaries(text) } else { Vec::new() };
    if !markers.is_empty()
        && let Some(previous) = previous
    {
        let old = split(text, title, &[])?;
        *previous = Some(book_digest(
            title,
            "",
            old.iter().map(|(name, body)| (name.as_ref(), *body)),
        )?);
    }
    Ok(split(text, title, &markers)?
        .into_iter()
        .map(|(name, body)| Chapter {
            title: name.into_owned(),
            text: body.to_owned(),
        })
        .collect())
}
