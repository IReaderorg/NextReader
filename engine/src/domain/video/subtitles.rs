//! Decode SRT, WebVTT, ASS and SSA tracks to bounded, plain-text cues.
//! Never interpret styles, load references, or forward cue metadata for translation.
use super::VideoCue;

const MAX_FILE_BYTES: usize = 2 * 1024 * 1024;
const MAX_CUES: usize = 6000;
pub(crate) const MAX_CUE_BYTES: usize = 1024;
const INVALID: &str = "video.caption";
const LIMIT: &str = "video.limit";

pub fn parse(bytes: &[u8]) -> Result<Vec<VideoCue>, String> {
    if bytes.len() > MAX_FILE_BYTES {
        return Err(LIMIT.into());
    }
    let raw = std::str::from_utf8(bytes).map_err(|_| INVALID)?;
    let raw = raw.strip_prefix('\u{feff}').unwrap_or(raw);
    if raw
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err(INVALID.into());
    }
    let mut lines = raw
        .lines()
        .map(str::trim)
        .skip_while(|s| s.is_empty())
        .peekable();
    if lines
        .peek()
        .is_some_and(|line| line.starts_with(['[', ';']))
    {
        return script_events(lines);
    }
    let webvtt = lines.peek().is_some_and(|s| keyword(s, "WEBVTT"));
    if webvtt {
        for line in lines.by_ref().take_while(|s| !s.is_empty()) {
            if line.contains("-->") {
                return Err(INVALID.into());
            }
        }
    }
    let mut cues = Vec::new();
    let mut intervals = 0;
    while let Some(line) = lines.next() {
        if line.is_empty() {
            continue;
        }
        if webvtt && (keyword(line, "NOTE") || matches!(line, "STYLE" | "REGION")) {
            for _ in lines.by_ref().take_while(|s| !s.is_empty()) {}
            continue;
        }
        intervals += 1;
        if intervals > MAX_CUES {
            return Err(LIMIT.into());
        }
        // A cue may have a WebVTT identifier or an SRT sequence number.
        let timing = if line.contains("-->") {
            line
        } else {
            if !webvtt && !line.bytes().all(|b| b.is_ascii_digit()) {
                return Err(INVALID.into());
            }
            lines.next().ok_or(INVALID)?
        };
        let (start_ms, end_ms) = interval(timing, webvtt)?;
        // Some SRT writers terminate a nonempty track with a numbered,
        // zero-length blank. No visible cue may have zero duration.
        if start_ms == end_ms {
            if webvtt || line.contains("-->") || cues.is_empty() || lines.any(|s| !s.is_empty()) {
                return Err(INVALID.into());
            }
            break;
        }
        // Some public SRT exports contain timed gaps. Count and validate
        // those intervals, but never turn a gap into an empty displayed cue.
        if !webvtt && lines.peek().is_none_or(|line| line.is_empty()) {
            continue;
        }
        let mut text = String::new();
        let mut hidden = None;
        for line in lines.by_ref().take_while(|s| !s.is_empty()) {
            if line.contains('\r') {
                return Err(INVALID.into());
            }
            if !text.is_empty() && !text.ends_with('\n') {
                text.push('\n');
            }
            plain(line, &mut text, &mut hidden, false)?;
        }
        if hidden.is_some() || text.trim().is_empty() {
            return Err(INVALID.into());
        }
        cues.push(VideoCue {
            start_ms,
            end_ms,
            text: text.trim().to_owned(),
        });
    }
    finish(cues)
}

/// A decoder can expose embedded text tracks without exporting the video.
/// Keep the same timing and plain-text limits as a selected sidecar file.
pub fn embedded(chunks: Vec<String>) -> Result<Vec<VideoCue>, String> {
    if chunks.is_empty() || chunks.len() > 128 {
        return Err(LIMIT.into());
    }
    let mut budget = MAX_FILE_BYTES;
    let mut cues = Vec::new();
    for chunk in chunks {
        if chunk.len() > 128 * 1024 {
            return Err(LIMIT.into());
        }
        budget = budget.checked_sub(chunk.len()).ok_or(LIMIT)?;
        let rows: Vec<(u32, u32, String)> = serde_json::from_str(&chunk).map_err(|_| INVALID)?;
        if rows.len() > 64 || cues.len() + rows.len() > MAX_CUES {
            return Err(LIMIT.into());
        }
        for (start_ms, end_ms, raw) in rows {
            if end_ms <= start_ms
                || raw.len() > MAX_CUE_BYTES
                || raw
                    .chars()
                    .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
            {
                return Err(INVALID.into());
            }
            let mut text = String::new();
            let mut hidden = None;
            plain(&raw, &mut text, &mut hidden, false)?;
            if hidden.is_some() || text.trim().is_empty() {
                return Err(INVALID.into());
            }
            cues.push(VideoCue {
                start_ms,
                end_ms,
                text,
            });
        }
    }
    finish(cues)
}

fn finish(mut cues: Vec<VideoCue>) -> Result<Vec<VideoCue>, String> {
    if cues.is_empty() {
        return Err(INVALID.into());
    }
    // Keep overlapping cues and the original order of simultaneous speakers.
    cues.sort_by_key(|cue| cue.start_ms);
    Ok(cues)
}

// ASS Layer and SSA Marked occupy the same first column in the standard
// layouts. Only the two times and dialogue text may leave the parser.
struct EventFormat {
    count: usize,
    start: usize,
    end: usize,
    text: usize,
}

impl EventFormat {
    const STANDARD: Self = Self {
        count: 10,
        start: 1,
        end: 2,
        text: 9,
    };

    fn read(value: &str) -> Result<Self, &'static str> {
        let mut count = 0;
        let mut columns = [None; 3];
        for field in value.split(',').map(str::trim) {
            if field.is_empty() {
                return Err(INVALID);
            }
            if let Some(index) = ["Start", "End", "Text"]
                .iter()
                .position(|key| field.eq_ignore_ascii_case(key))
                && columns[index].replace(count).is_some()
            {
                return Err(INVALID);
            }
            count += 1;
        }
        let [Some(start), Some(end), Some(text)] = columns else {
            return Err(INVALID);
        };
        Ok(Self {
            count,
            start,
            end,
            text,
        })
    }

    fn dialogue(&self, mut row: &str) -> Result<Option<VideoCue>, &'static str> {
        let (mut start_ms, mut end_ms) = (0, 0);
        // Peel off the fixed columns from each end. Every comma left in Text
        // belongs to the dialogue, including commas inside override tags.
        for index in (0..self.text).chain((self.text + 1..self.count).rev()) {
            let (field, rest) = if index < self.text {
                row.split_once(',').ok_or(INVALID)?
            } else {
                let (rest, field) = row.rsplit_once(',').ok_or(INVALID)?;
                (field, rest)
            };
            row = rest;
            if index == self.start || index == self.end {
                let (clock, fraction) = field.trim().split_once('.').ok_or(INVALID)?;
                let ms = clock_ms(clock, fraction, true)?;
                if index == self.start {
                    start_ms = ms;
                } else {
                    end_ms = ms;
                }
            }
        }
        if end_ms <= start_ms {
            return Err(INVALID);
        }
        let mut text = String::new();
        let mut hidden = None;
        plain(row.trim(), &mut text, &mut hidden, true)?;
        if hidden.is_some() {
            return Err(INVALID);
        }
        // Typeset tracks often contain whole events made only of drawings.
        let text = text.trim();
        Ok((!text.is_empty()).then(|| VideoCue {
            start_ms,
            end_ms,
            text: text.to_owned(),
        }))
    }
}

fn script_events<'a>(lines: impl Iterator<Item = &'a str>) -> Result<Vec<VideoCue>, String> {
    let mut cues = Vec::new();
    let mut in_events = false;
    let mut format = EventFormat::STANDARD;
    let mut dialogues = 0;
    for line in lines {
        if line.contains('\r') {
            return Err(INVALID.into());
        }
        if let Some(header) = line.strip_prefix('[') {
            in_events = header
                .strip_suffix(']')
                .is_some_and(|name| name.trim().eq_ignore_ascii_case("Events"));
            format = EventFormat::STANDARD;
            continue;
        }
        if !in_events {
            continue;
        }
        let Some((kind, value)) = line.split_once(':') else {
            continue;
        };
        let kind = kind.trim();
        if kind.eq_ignore_ascii_case("Format") {
            format = EventFormat::read(value)?;
        } else if kind.eq_ignore_ascii_case("Dialogue") {
            if dialogues == MAX_CUES {
                return Err(LIMIT.into());
            }
            dialogues += 1;
            if let Some(cue) = format.dialogue(value)? {
                cues.push(cue);
            }
        }
    }
    finish(cues)
}

fn keyword(line: &str, word: &str) -> bool {
    line.strip_prefix(word)
        .is_some_and(|s| s.is_empty() || s.starts_with([' ', '\t']))
}

fn interval(line: &str, webvtt: bool) -> Result<(u32, u32), &'static str> {
    let (left, right) = line.split_once("-->").ok_or(INVALID)?;
    let mut fields = right.split_ascii_whitespace();
    let start = timestamp(left.trim(), webvtt)?;
    let end = timestamp(fields.next().ok_or(INVALID)?, webvtt)?;
    // Ignore positioning and alignment. Reject trailing text and extra arrows.
    if end < start
        || fields.any(|s| {
            s.split_once(':').is_none_or(|(key, value)| {
                key.is_empty() || value.is_empty() || s.contains(['<', '>'])
            })
        })
    {
        return Err(INVALID);
    }
    Ok((start, end))
}

pub(crate) fn timestamp(value: &str, webvtt: bool) -> Result<u32, &'static str> {
    let (clock, ms) = if webvtt {
        value.split_once('.')
    } else {
        value.split_once([',', '.'])
    }
    .ok_or(INVALID)?;
    clock_ms(clock, ms, false)
}

fn clock_ms(clock: &str, fraction: &str, centiseconds: bool) -> Result<u32, &'static str> {
    fn number(s: &str) -> Result<u32, &'static str> {
        if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
            return Err(INVALID);
        }
        s.parse().map_err(|_| LIMIT)
    }
    let (prefix, seconds) = clock.rsplit_once(':').ok_or(INVALID)?;
    let (hours, minutes) = match prefix.split_once(':') {
        Some((h, m)) => (number(h)?, m),
        None if centiseconds => return Err(INVALID),
        None => (0, prefix),
    };
    let digits = if centiseconds { 2 } else { 3 };
    if minutes.len() != 2 || seconds.len() != 2 || fraction.len() != digits {
        return Err(INVALID);
    }
    let (minutes, seconds) = (number(minutes)?, number(seconds)?);
    if minutes >= 60 || seconds >= 60 {
        return Err(INVALID);
    }
    let ms = number(fraction)? * if centiseconds { 10 } else { 1 };
    let within_hour = minutes * 60_000 + seconds * 1000 + ms;
    hours
        .checked_mul(3_600_000)
        .and_then(|t| t.checked_add(within_hour))
        .ok_or(LIMIT)
}

/// One pass over each line. Keep only the text inside formatting/voice tags.
fn plain(
    mut line: &str,
    text: &mut String,
    hidden: &mut Option<&'static str>,
    script: bool,
) -> Result<(), &'static str> {
    let mut drawing = false;
    while !line.is_empty() {
        if let Some(end) = *hidden {
            let Some(i) = line
                .as_bytes()
                .windows(end.len())
                .position(|s| s.eq_ignore_ascii_case(end.as_bytes()))
            else {
                break;
            };
            *hidden = None;
            line = &line[i + end.len()..];
            continue;
        }
        let mut c = line.chars().next().ok_or(INVALID)?;
        line = &line[c.len_utf8()..];
        if script && c == '{' {
            let (overrides, rest) = line.split_once('}').ok_or(INVALID)?;
            line = rest;
            // \p1 through \pN introduce vector paths until \p0. Do not
            // confuse other positioning tags such as \pos and \pbo with \p.
            for tag in overrides.split('\\').skip(1) {
                if let Some(argument) = tag.strip_prefix(['p', 'P']) {
                    let digits = argument.trim_start().bytes().take_while(u8::is_ascii_digit);
                    let mut digits = digits.peekable();
                    if digits.peek().is_some() {
                        drawing = digits.any(|d| d != b'0');
                    }
                }
            }
            continue;
        }
        if drawing {
            continue;
        }
        match c {
            '\\' if script => {
                if let Some(rest) = line.strip_prefix(['N', 'n']) {
                    c = '\n';
                    line = rest;
                } else if let Some(rest) = line.strip_prefix('h') {
                    c = '\u{a0}';
                    line = rest;
                } else if let Some(rest) = line.strip_prefix('\\') {
                    line = rest;
                }
            }
            // A second timing line without a separator is a malformed cue.
            '-' if !script && line.starts_with("->") => return Err(INVALID),
            '<' if line.starts_with("!--") => {
                *hidden = Some("-->");
                continue;
            }
            '<' if line.starts_with(|c: char| {
                c.is_ascii_alphanumeric() || matches!(c, '/' | '!' | '?')
            }) =>
            {
                let (tag, rest) = line.split_once('>').ok_or(INVALID)?;
                line = rest;
                let name = tag.split([' ', '\t', '/']).next().ok_or(INVALID)?;
                if !tag.trim_end().ends_with('/') {
                    if name.eq_ignore_ascii_case("script") {
                        *hidden = Some("</script>");
                    } else if name.eq_ignore_ascii_case("style") {
                        *hidden = Some("</style>");
                    }
                }
                if !name.eq_ignore_ascii_case("br") || text.ends_with('\n') {
                    continue;
                }
                c = '\n';
            }
            // Some SRT exporters include SSA formatting such as {\an8}.
            '{' if line.starts_with('\\') => {
                line = line.split_once('}').ok_or(INVALID)?.1;
                continue;
            }
            '&' => {
                if let Some(n) = line.bytes().take(12).position(|b| b == b';')
                    && let Some(decoded) = entity(&line[..n])
                {
                    if decoded.is_control() {
                        return Err(INVALID);
                    }
                    c = decoded;
                    line = &line[n + 1..];
                }
            }
            _ => {}
        }
        if text.len() + c.len_utf8() > MAX_CUE_BYTES {
            return Err(LIMIT);
        }
        text.push(c);
    }
    Ok(())
}

fn entity(name: &str) -> Option<char> {
    Some(match name {
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "nbsp" => '\u{a0}',
        "lrm" => '\u{200e}',
        "rlm" => '\u{200f}',
        _ => {
            let digits = name.strip_prefix('#')?;
            let code = match digits.strip_prefix(['x', 'X']) {
                Some(hex) => u32::from_str_radix(hex, 16).ok()?,
                None => digits.parse().ok()?,
            };
            char::from_u32(code)?
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timed_blank_between_visible_cues_does_not_drop_a_public_srt_track() {
        let track = b"1\n00:00:00,000 --> 00:00:01,500\nOne\n\n\
                      2\n00:00:01,500 --> 00:00:02,000\n\n\
                      3\n00:00:02,000 --> 00:00:04,500\nTwo\n";
        let cues = parse(track).expect("timed, empty SRT interval");
        assert_eq!(cues.len(), 2);
        assert_eq!((cues[0].text.as_str(), cues[1].start_ms), ("One", 2000));
        assert_eq!(cues[1].text, "Two");
    }

    #[test]
    fn numbered_srt_end_marker_preserves_cues_but_never_displays_zero_length_text() {
        let first = "1\n00:00:01,000 --> 00:00:02,000\nOne\n\n";
        let marker = "2\n00:00:02,000 --> 00:00:02,000\n";
        let closed = format!("{first}{marker}\n\n");
        let cues = parse(closed.as_bytes()).expect("SRT end marker");
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "One");
        for invalid in [
            marker.to_owned(),
            format!("{first}{marker}Zero length\n"),
            format!("{closed}3\n00:00:03,000 --> 00:00:04,000\nTwo"),
            format!("{first}00:00:02,000 --> 00:00:02,000\n"),
            format!("WEBVTT\n\n{first}{marker}").replace(',', "."),
        ] {
            assert_eq!(
                parse(invalid.as_bytes()).expect_err("not an SRT end marker"),
                INVALID
            );
        }
    }

    #[test]
    fn empty_intervals_still_validate_timing_count_format_and_visible_content() {
        let blank = "00:00:00,000 --> 00:00:01,000\n\n";
        let visible = "00:00:01,000 --> 00:00:02,000\nVisible\n";
        for invalid in [
            blank.to_owned(),
            format!("00:00:02,000 --> 00:00:01,000\n\n{visible}"),
            format!("00:00:00,000 --> 00:00:01,000\n<i></i>\n\n{visible}"),
        ] {
            assert_eq!(
                parse(invalid.as_bytes()).expect_err("reject malformed or empty captions"),
                INVALID
            );
        }
        let oversized = blank.repeat(MAX_CUES) + visible;
        assert_eq!(
            parse(oversized.as_bytes()).expect_err("empty intervals count toward the cue limit"),
            LIMIT
        );
    }
}
