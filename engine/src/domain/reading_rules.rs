//! Reader text preparation shared by native and server-backed clients.
use super::ReaderPosition;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuleBook {
    pub id: u32,
    pub title: String,
    pub author: String,
    pub count: u32,
}

pub const MAX_RULES: usize = 512;
pub const MAX_CHARACTERS: usize = 2_000_000;
const MAX_ID_UNITS: usize = 128;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "camelCase")]
pub enum RuleKind {
    Replacement,
    Glossary,
    Filter,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "camelCase")]
pub enum TermType {
    Character,
    Place,
    Item,
    Custom,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TextRule {
    pub id: String,
    pub kind: RuleKind,
    pub source: String,
    pub target: String,
    pub enabled: bool,
    pub match_case: bool,
    #[serde(default)]
    pub is_regex: bool,
    #[serde(alias = "book")]
    pub book_id: Option<u32>,
    #[serde(alias = "type")]
    pub term_type: TermType,
    pub note: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenedChapter {
    pub reading: PreparedChapter,
    pub translation: Option<String>,
    pub translation_unavailable: bool,
}

/// A single, display-only offline chapter. Explicit entry always takes a
/// fresh position and translation snapshot, even after a prefetch hit.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterPreload {
    pub reading: PreparedChapter,
    pub identity: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterPreloadEntry {
    pub position: Option<ReaderPosition>,
    pub translation: Option<String>,
    pub translation_unavailable: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreparedChapter {
    pub title: String,
    pub original: String,
    pub display: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position: Option<ReaderPosition>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub images: Option<ChapterImages>,
    /// Display-only mappings for unchanged highlights in this exact preparation.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub highlight_offsets: Option<Vec<PreparedHighlight>>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PreparedHighlight {
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub prepared_start_utf16: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ChapterImages {
    pub revision: String,
    pub items: Vec<ChapterImageLocation>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ChapterImageLocation {
    pub sequence: u32,
    /// UTF-16 boundary in the original text. Equal offsets retain sequence order.
    pub offset: u32,
    /// UTF-16 boundary after reading rules. None requires the original view.
    pub prepared_offset: Option<u32>,
    pub alt: Option<String>,
    pub width: u32,
    pub height: u32,
    pub bytes: u32,
}

impl RuleKind {
    pub fn key(self) -> &'static str {
        match self {
            Self::Replacement => "replacement",
            Self::Glossary => "glossary",
            Self::Filter => "filter",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        [Self::Replacement, Self::Glossary, Self::Filter]
            .into_iter()
            .find(|v| v.key() == key)
    }
}

impl TermType {
    pub fn key(self) -> &'static str {
        match self {
            Self::Character => "character",
            Self::Place => "place",
            Self::Item => "item",
            Self::Custom => "custom",
        }
    }
    pub fn from_key(key: &str) -> Option<Self> {
        [Self::Character, Self::Place, Self::Item, Self::Custom]
            .into_iter()
            .find(|v| v.key() == key)
    }
}

impl TextRule {
    pub fn key(&self) -> (Option<u32>, RuleKind, bool, bool, String) {
        (
            self.book_id,
            self.kind,
            self.match_case,
            self.is_regex,
            if self.match_case {
                self.source.clone()
            } else {
                self.source.to_lowercase()
            },
        )
    }
}

const INVALID: &str = "rules.invalid";
const PATTERN: &str = "rules.pattern";
const COMPLEXITY: &str = "rules.complexity";

fn fits(value: &str, max: usize) -> bool {
    // A UTF-16 code unit contributes one to three UTF-8 bytes. Short
    // chapters therefore need no extra traversal for the length guard.
    value.len() <= max || (value.len() <= max * 3 && value.encode_utf16().count() <= max)
}

fn spacing(c: char) -> bool {
    c.is_whitespace() || c == '\u{feff}'
}

fn trim(value: &str) -> &str {
    value.trim_matches(spacing)
}

/// Batch edits refer to exact saved IDs. Never trim an identifier into
/// another selection or treat a blank one as a request to create a rule.
pub fn valid_selected_id(value: &str) -> bool {
    fits(value, MAX_ID_UNITS)
        && !trim(value).is_empty()
        && !value.chars().any(char::is_control)
}

fn fields(rule: &TextRule) -> Result<(), String> {
    if rule.id.is_empty()
        || !fits(&rule.id, MAX_ID_UNITS)
        || rule.book_id == Some(0)
        || !fits(&rule.source, 256)
        || trim(&rule.source).is_empty()
        || !fits(&rule.target, 512)
        || !fits(&rule.note, 512)
        || (rule.kind == RuleKind::Glossary && (rule.match_case || trim(&rule.target).is_empty()))
        || (rule.is_regex && rule.kind == RuleKind::Glossary)
        || (rule.kind == RuleKind::Filter && !rule.target.is_empty())
    {
        return Err(INVALID.into());
    }
    Ok(())
}

fn unique(rules: &[TextRule]) -> Result<(), String> {
    if rules.len() > MAX_RULES {
        return Err("rules.limit".into());
    }
    let mut ids = std::collections::HashSet::with_capacity(rules.len());
    let mut terms = std::collections::HashSet::with_capacity(rules.len());
    for rule in rules {
        fields(rule)?;
        if !ids.insert(&rule.id) || !terms.insert(rule.key()) {
            return Err("rules.duplicate".into());
        }
    }
    Ok(())
}

/// Native and HTTP workers can prepare chapters in parallel, but each
/// processor owns bounded scratch space. No chapter or term is cached.
fn processor() -> std::sync::MutexGuard<'static, ()> {
    use std::sync::Mutex;
    static SLOTS: [Mutex<()>; 2] = [Mutex::new(()), Mutex::new(())];
    SLOTS
        .iter()
        .find_map(|slot| slot.try_lock().ok())
        .unwrap_or_else(|| {
            SLOTS[0]
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
        })
}

pub fn validate(rules: &[TextRule]) -> Result<(), String> {
    unique(rules)?;
    let patterns: Vec<_> = rules.iter().filter(|r| r.enabled && r.is_regex).collect();
    if !patterns.is_empty() {
        let _slot = processor();
        matcher::LinePatterns::compile(&patterns)?;
    }
    Ok(())
}

/// New patterns must compile even when inserted disabled. A disabled legacy
/// filter can still be shown, edited, or removed after upgrading.
pub fn validate_edit(rule: &TextRule) -> Result<(), String> {
    fields(rule)?;
    if rule.is_regex {
        let _slot = processor();
        matcher::LinePatterns::compile(&[rule])?;
    }
    Ok(())
}

pub fn sanitize_legacy(rule: &mut TextRule) -> Result<(), String> {
    match validate_edit(rule) {
        Err(error) if rule.is_regex && matches!(error.as_str(), PATTERN | COMPLEXITY) => {
            rule.enabled = false;
            Ok(())
        }
        other => other,
    }
}

/// Move within a single editor list, leaving unrelated rows in place.
pub fn move_rule(rules: &mut [TextRule], id: &str, direction: i32) -> Result<(), String> {
    let Some(from) = rules.iter().position(|r| r.id == id) else {
        return Ok(());
    };
    if !matches!(direction, -1 | 1) {
        return Ok(());
    }
    let mut index = from;
    while let Some(next) = index
        .checked_add_signed(direction as isize)
        .filter(|i| *i < rules.len())
    {
        if rules[next].kind == rules[from].kind && rules[next].book_id == rules[from].book_id {
            rules.swap(from, next);
            break;
        }
        index = next;
    }
    Ok(())
}

/// Resolve book-specific overrides before running global then local entries.
fn selected(rules: &[TextRule], book_id: u32) -> Vec<&TextRule> {
    let local: Vec<_> = rules
        .iter()
        .filter(|r| r.enabled && r.book_id == Some(book_id))
        .collect();
    let overrides: std::collections::HashSet<_> = local
        .iter()
        .map(|rule| {
            let mut key = rule.key();
            key.0 = None;
            key
        })
        .collect();
    rules
        .iter()
        .filter(|r| r.enabled && r.book_id.is_none() && !overrides.contains(&r.key()))
        .chain(local)
        .collect()
}

/// Limit cumulative passes even when each one stays within the output cap.
struct Work(usize);

impl Work {
    fn charge(&mut self, text: &str, passes: usize) -> Result<(), String> {
        let cost = text.len().saturating_add(1).saturating_mul(passes);
        self.0 = self.0.checked_sub(cost).ok_or(COMPLEXITY)?;
        Ok(())
    }
}

pub fn apply(
    rules: &[TextRule],
    book_id: u32,
    text: &str,
    glossary: bool,
) -> Result<String, String> {
    apply_with_offsets(rules, book_id, text, glossary, &mut [])
}

/// Track only the ordered image boundaries. Each copied source slice keeps
/// both endpoints. A boundary inside an edited gap has no exact destination.
struct Boundaries<'a> {
    offsets: &'a mut [Option<usize>],
    next: usize,
}

impl<'a> Boundaries<'a> {
    fn new(offsets: &'a mut [Option<usize>]) -> Self {
        Self { offsets, next: 0 }
    }

    fn copied(&mut self, source: std::ops::Range<usize>, output: usize) {
        while let Some(offset) = self.offsets.get_mut(self.next) {
            if let Some(position) = *offset {
                if position > source.end {
                    break;
                }
                *offset = position
                    .checked_sub(source.start)
                    .map(|delta| output + delta);
            }
            self.next += 1;
        }
    }

    fn finish(self) {
        self.offsets[self.next..].fill(None);
    }
}

/// Offsets are UTF-8 bytes throughout matching. On failure the caller falls
/// back to the original text and its unmodified manifest.
pub(crate) fn apply_with_offsets(
    rules: &[TextRule],
    book_id: u32,
    text: &str,
    glossary: bool,
    offsets: &mut [Option<usize>],
) -> Result<String, String> {
    use std::{borrow::Cow, collections::HashMap};
    if !fits(text, MAX_CHARACTERS) {
        return Err("rules.tooLong".into());
    }
    unique(rules)?;
    let selected = selected(rules, book_id);
    if selected.is_empty() {
        return Ok(text.to_owned());
    }
    let _slot = processor();
    let mut work = Work(128 * 1024 * 1024);
    let mut result = Cow::Borrowed(text);
    let filters: Vec<_> = selected
        .iter()
        .copied()
        .filter(|e| e.kind == RuleKind::Filter)
        .collect();
    if !filters.is_empty() {
        work.charge(text, filters.len())?;
        if let Some(kept) = filter_lines(text, &filters, offsets)? {
            result = Cow::Owned(kept);
        }
    }
    let mut terms = HashMap::new();
    for rule in selected {
        match rule.kind {
            RuleKind::Filter => continue,
            RuleKind::Glossary => {
                if glossary {
                    terms.insert(rule.source.to_lowercase(), rule.target.as_str());
                }
            }
            RuleKind::Replacement => {
                work.charge(&result, 1)?;
                let next = if rule.is_regex {
                    matcher::replace(&result, rule, offsets, &mut work)?
                } else {
                    replace_literal(&result, rule, offsets)?
                };
                if let Some(next) = next {
                    result = Cow::Owned(next);
                }
            }
        }
    }
    if !terms.is_empty() {
        work.charge(&result, 1)?;
        let mut phrases: Vec<_> = terms.keys().map(String::as_str).collect();
        phrases.sort_by_cached_key(|s| std::cmp::Reverse(s.encode_utf16().count()));
        let pattern = matcher::Literals::compile(&phrases)?;
        let matches = pattern.ranges(&result).filter_map(|range| {
            let term = result[range.clone()].to_lowercase();
            terms.get(&term).map(|target| (range, *target))
        });
        if let Some(next) = replaced(&result, matches, offsets)? {
            return Ok(next);
        }
    }
    Ok(result.into_owned())
}

fn filter_lines(
    text: &str,
    filters: &[&TextRule],
    offsets: &mut [Option<usize>],
) -> Result<Option<String>, String> {
    let mut expressions = Vec::new();
    let mut exact = Vec::new();
    let mut folded = Vec::new();
    for rule in filters {
        if rule.is_regex {
            expressions.push(*rule);
        } else if rule.match_case {
            exact.push(rule.source.as_str());
        } else {
            folded.push(rule.source.to_lowercase());
        }
    }
    let patterns = matcher::LinePatterns::compile(&expressions)?;
    let mut output = String::with_capacity(text.len());
    let mut kept = false;
    let mut removed = false;
    let mut mapped = Boundaries::new(offsets);
    let mut source = 0;
    for raw in text.split('\n') {
        let line = raw.strip_suffix('\r').unwrap_or(raw);
        let matched = patterns.matches(line)
            || exact.iter().any(|needle| line.contains(needle))
            || (!folded.is_empty() && {
                let lower = line.to_lowercase();
                folded.iter().any(|needle| lower.contains(needle))
            });
        if matched {
            removed = true;
        } else {
            if kept {
                output.push('\n');
            }
            mapped.copied(source..source + raw.len(), output.len());
            output.push_str(raw);
            kept = true;
        }
        source += raw.len() + 1;
    }
    if !removed {
        return Ok(None);
    }
    mapped.finish();
    let left = output.trim_start_matches(spacing);
    let start = output.len() - left.len();
    let trimmed = left.trim_end_matches(spacing);
    let mut mapped = Boundaries::new(offsets);
    mapped.copied(start..start + trimmed.len(), 0);
    mapped.finish();
    matcher::collapse(trimmed, offsets).map(Some)
}

fn replace_literal(
    text: &str,
    rule: &TextRule,
    offsets: &mut [Option<usize>],
) -> Result<Option<String>, String> {
    let target = rule.target.as_str();
    if rule.match_case {
        let matches = text
            .match_indices(&rule.source)
            .map(|(i, s)| (i..i + s.len(), target));
        return replaced(text, matches, offsets);
    }
    let literal = matcher::Literals::compile(&[&rule.source])?;
    replaced(
        text,
        literal.ranges(text).map(|range| (range, target)),
        offsets,
    )
}

/// Substitution values are plain text, never capture references. Enforce
/// the cap while appending each piece, including unchanged prefixes and tail.
fn replaced<'a>(
    text: &str,
    matches: impl Iterator<Item = (std::ops::Range<usize>, &'a str)>,
    offsets: &mut [Option<usize>],
) -> Result<Option<String>, String> {
    let mut output = String::new();
    let mut remaining = MAX_CHARACTERS;
    let mut append = |piece: &str| -> Result<usize, String> {
        remaining = remaining
            .checked_sub(piece.encode_utf16().count())
            .ok_or("rules.expansion")?;
        let start = output.len();
        output.push_str(piece);
        Ok(start)
    };
    let mut mapped = Boundaries::new(offsets);
    let mut cursor = 0;
    for (range, value) in matches {
        let start = append(&text[cursor..range.start])?;
        append(value)?;
        if mapped.next < mapped.offsets.len() {
            let end = if &text[range.clone()] == value {
                range.end
            } else {
                range.start
            };
            mapped.copied(cursor..end, start);
        }
        cursor = range.end;
    }
    if cursor == 0 {
        return Ok(None);
    }
    let start = append(&text[cursor..])?;
    mapped.copied(cursor..text.len(), start);
    mapped.finish();
    Ok(Some(output))
}

/// Bind a preview to one draft. It never writes to the collection or invokes a provider.
pub fn preview(mut entry: TextRule, text: &str) -> Result<String, String> {
    if !fits(text, 4096) {
        return Err("rules.tooLong".into());
    }
    entry.id = "preview".into();
    entry.enabled = true;
    validate_edit(&entry)?;
    preview_rules(
        std::slice::from_ref(&entry),
        entry.book_id,
        text,
        true,
    )
}

/// Use the actual display or translation pipeline, with the smaller output
/// bound shared by both local preview operations. Book IDs start at one.
pub(crate) fn preview_rules(
    rules: &[TextRule],
    book_id: Option<u32>,
    text: &str,
    glossary: bool,
) -> Result<String, String> {
    let result = apply(rules, book_id.unwrap_or(0), text, glossary)?;
    if !fits(&result, 16384) {
        return Err("rules.expansion".into());
    }
    Ok(result)
}

/// Exact, consecutive preview lines, including their original line endings.
/// Each position is one-based, including the insertion point of an empty span.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuleChange {
    pub before_line: u32,
    pub after_line: u32,
    pub before: String,
    pub after: String,
}

/// Find the nearest unchanged line. For repeated lines, prefer an equal
/// number of skipped lines on both sides when the total distance ties.
fn next_matching_line(
    before: &[&str],
    positions: &[(&str, usize)],
    from: usize,
    to: usize,
) -> Option<(usize, usize)> {
    let mut best = None;
    let mut distance = (usize::MAX, usize::MAX);
    for (removed, &line) in before[from..].iter().enumerate() {
        // A later match would skip more lines than the current pair combined.
        if removed > distance.0 {
            break;
        }
        let at = positions.partition_point(|&key| key < (line, to));
        if let Some(&(candidate, index)) = positions.get(at)
            && candidate == line
        {
            let added = index - to;
            let cost = (removed + added, removed.abs_diff(added));
            if cost < distance {
                best = Some((from + removed, index));
                distance = cost;
            }
        }
    }
    best
}

/// Compare two already rendered previews without running the rules again.
pub fn changes(before: &str, after: &str) -> Result<Vec<RuleChange>, String> {
    const MAX_BLOCKS: usize = 128;
    if !fits(before, 16_384) || !fits(after, 16_384) {
        return Err("rules.tooLong".into());
    }
    if before == after {
        return Ok(Vec::new());
    }
    let mut old: Vec<_> = before.split_inclusive('\n').collect();
    let mut new: Vec<_> = after.split_inclusive('\n').collect();
    let start = old.iter().zip(&new).take_while(|(a, b)| a == b).count();
    while old.len() > start && new.len() > start && old.last() == new.last() {
        old.pop();
        new.pop();
    }

    // Index occurrences by exact text and then by position. Memory stays
    // linear even when every line in both previews is identical.
    let mut positions: Vec<_> = (start..new.len()).map(|i| (new[i], i)).collect();
    positions.sort_unstable();
    let mut blocks = Vec::new();
    let (mut i, mut j) = (start, start);
    while i < old.len() || j < new.len() {
        if old.get(i) == new.get(j) {
            i += 1;
            j += 1;
            continue;
        }
        // Reserve the last block for the whole remaining changed range.
        let next = if blocks.len() + 1 == MAX_BLOCKS || j == new.len() {
            None
        } else {
            next_matching_line(&old, &positions, i, j)
        };
        let (end_i, end_j) = next.unwrap_or((old.len(), new.len()));
        blocks.push(RuleChange {
            before_line: i as u32 + 1,
            after_line: j as u32 + 1,
            before: old[i..end_i].concat(),
            after: new[j..end_j].concat(),
        });
        (i, j) = (end_i, end_j);
    }
    Ok(blocks)
}

/// Stable preset keys are replaced with a fresh rule ID when the user saves a draft.
pub fn cleanup_presets() -> Vec<TextRule> {
    [
        ("navigation", r"^\s*(?:(?:previous|next)(?:\s+chapter)?|table of contents|chapter list)(?:\s*[|«»<>→←-]+\s*.+)?\s*$"),
        ("promotion", r"^\s*(?:read (?:the )?(?:latest|more) chapters? (?:at|on)|join (?:our|the) discord|support us (?:on|at))\b"),
        ("watermark", r"^\s*(?:(?:translated|edited|posted|published) by|translator\s*:|editor\s*:|source\s*:\s*https?://)"),
        ("brackets", r"^\s*(?:\[[^\]\r\n]+\]|【[^】\r\n]+】)\s*$"),
    ]
    .into_iter()
    .map(|(key, pattern)| TextRule {
        id: key.into(),
        kind: RuleKind::Filter,
        source: pattern.into(),
        target: String::new(),
        enabled: true,
        match_case: false,
        is_regex: true,
        book_id: None,
        term_type: TermType::Custom,
        note: String::new(),
    })
    .collect()
}

/// Only bounded, per-line searches accept expressions. Targets are always literal.
mod matcher {
    use super::{COMPLEXITY, PATTERN, TextRule, fits};
    use regex::{Regex, RegexBuilder, RegexSet, RegexSetBuilder};
    use std::sync::LazyLock;

    pub(super) struct Literals(Regex);

    impl Literals {
        pub fn compile(phrases: &[&str]) -> Result<Self, String> {
            let escaped = phrases
                .iter()
                .map(|phrase| regex::escape(phrase))
                .collect::<Vec<_>>()
                .join("|");
            RegexBuilder::new(&escaped)
                .case_insensitive(true)
                .size_limit(8 * 1024 * 1024)
                .dfa_size_limit(DFA_BYTES)
                .build()
                .map(Self)
                .map_err(error)
        }

        pub fn ranges<'a>(
            &'a self,
            text: &'a str,
        ) -> impl Iterator<Item = std::ops::Range<usize>> + 'a {
            self.0.find_iter(text).map(|m| m.range())
        }
    }

    pub fn collapse(text: &str, offsets: &mut [Option<usize>]) -> Result<String, String> {
        static BLANKS: LazyLock<Regex> =
            LazyLock::new(|| Regex::new(r"(?:\r?\n){3,}").expect("static blank line pattern"));
        if offsets.is_empty() {
            return Ok(BLANKS.replace_all(text, "\n\n").into_owned());
        }
        let matches = BLANKS.find_iter(text).map(|m| (m.range(), "\n\n"));
        Ok(super::replaced(text, matches, offsets)?.unwrap_or_else(|| text.to_owned()))
    }

    const PATTERN_BYTES: usize = 256 * 1024;
    const SET_BYTES: usize = 2 * 1024 * 1024;
    const DFA_BYTES: usize = 256 * 1024;

    fn error(error: regex::Error) -> String {
        match error {
            regex::Error::CompiledTooBig(_) => COMPLEXITY,
            _ => PATTERN,
        }
        .into()
    }

    pub(super) struct LinePatterns(Option<RegexSet>);

    fn replacement_pattern(rule: &TextRule) -> Result<Regex, String> {
        if !fits(&rule.source, 128) {
            return Err(PATTERN.into());
        }
        let pattern = RegexBuilder::new(&line_pattern(rule))
            .size_limit(PATTERN_BYTES)
            .dfa_size_limit(DFA_BYTES)
            .nest_limit(64)
            .build()
            .map_err(error)?;
        if pattern.is_match("") {
            return Err(PATTERN.into());
        }
        Ok(pattern)
    }

    pub(super) fn replace(
        text: &str,
        rule: &TextRule,
        offsets: &mut [Option<usize>],
        budget: &mut super::Work,
    ) -> Result<Option<String>, String> {
        let pattern = replacement_pattern(rule)?;
        let mut error = None;
        let mut lines = text.split_inclusive('\n');
        let mut base = 0;
        let mut line = "";
        let mut start = 0;
        let mut next = 0;
        let ranges = std::iter::from_fn(|| {
            loop {
                if start >= line.len() {
                    let raw = lines.next()?;
                    base = next;
                    next += raw.len();
                    line = raw.trim_end_matches(['\r', '\n']);
                    start = 0;
                    continue;
                }
                // Charge the *remaining* line for each search so greedy failures
                // and repeated matches cannot cause unbounded quadratic work.
                if let Err(cause) = budget.charge(&line[start..], 1) {
                    error = Some(cause);
                    return None;
                }
                let Some(found) = pattern.find_at(line, start) else {
                    start = line.len();
                    continue;
                };
                if found.is_empty() {
                    error = Some(PATTERN.into());
                    return None;
                }
                start = found.end();
                return Some((base + found.start()..base + start, rule.target.as_str()));
            }
        });
        let result = super::replaced(text, ranges, offsets)?;
        if let Some(cause) = error {
            return Err(cause);
        }
        Ok(result)
    }

    /// The previous editor used Dart's Unicode RegExp. Its shorthand classes
    /// and word boundaries are ASCII-oriented even on non-Latin chapters.
    /// Only translate syntax, never escaped punctuation or literal terms.
    fn line_pattern(rule: &TextRule) -> String {
        let mut out = String::with_capacity(rule.source.len());
        if !rule.match_case {
            out.push_str("(?i)");
        }
        let mut in_class = false;
        let mut chars = rule.source.chars();
        while let Some(ch) = chars.next() {
            match ch {
                '\\' => match chars.next() {
                    Some('d') => out.push_str("[0-9]"),
                    Some('D') => out.push_str("[^0-9]"),
                    Some('w') => out.push_str("[A-Za-z0-9_]"),
                    Some('W') => out.push_str("[^A-Za-z0-9_]"),
                    Some('s') => out.push_str(r"[\p{Z}\x09-\x0D\u{FEFF}]"),
                    Some('S') => out.push_str(r"[^\p{Z}\x09-\x0D\u{FEFF}]"),
                    Some('b') if in_class => out.push_str(r"\x08"),
                    Some('b') => out.push_str(r"(?-u:\b)"),
                    Some('B') if !in_class => out.push_str(r"(?-u:\B)"),
                    Some(other) => out.extend(['\\', other]),
                    None => out.push('\\'),
                },
                '.' if !in_class => out.push_str(r"[^\n\r\u{2028}\u{2029}]"),
                '[' | '&' | '~' if in_class => out.extend(['\\', ch]),
                _ => {
                    if ch == '[' || ch == ']' {
                        in_class = ch == '[';
                    }
                    out.push(ch);
                }
            }
        }
        out
    }

    fn set(patterns: &[String], limit: usize) -> Result<RegexSet, String> {
        RegexSetBuilder::new(patterns)
            .size_limit(limit)
            .dfa_size_limit(DFA_BYTES)
            .nest_limit(64)
            .build()
            .map_err(error)
    }

    impl LinePatterns {
        pub fn compile(rules: &[&TextRule]) -> Result<Self, String> {
            if rules.is_empty() {
                return Ok(Self(None));
            }
            if rules.iter().any(|rule| !fits(&rule.source, 128)) {
                return Err(PATTERN.into());
            }
            for rule in rules
                .iter()
                .filter(|r| r.kind == super::RuleKind::Replacement)
            {
                replacement_pattern(rule)?;
            }
            let patterns: Vec<_> = rules.iter().map(|r| line_pattern(r)).collect();
            if patterns.len() == 1 {
                return set(&patterns, PATTERN_BYTES).map(|set| Self(Some(set)));
            }
            let combined = set(&patterns, SET_BYTES)?;
            for pattern in &patterns {
                set(std::slice::from_ref(pattern), PATTERN_BYTES)?;
            }
            Ok(Self(Some(combined)))
        }

        pub fn matches(&self, line: &str) -> bool {
            self.0.as_ref().is_some_and(|set| set.is_match(line))
        }
    }
}

#[cfg(test)]
mod tests;
