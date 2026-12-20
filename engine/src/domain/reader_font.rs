//! Structural preflight for standalone TTF and OTF files. Flutter's font
//! engine still interprets glyph programs after the user approves a face.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub(crate) const MAX_BYTES: usize = 16 * 1024 * 1024;
const CHECKSUM: u32 = 0xb1b0_afba;
const TRUETYPE: usize = 0x0001_0000;
const OPENTYPE: usize = 0x4f54_544f;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReaderFontInfo {
    pub digest: String,
    pub name: String,
    pub size: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReaderFontQuery {
    pub search: String,
    pub category: String,
    pub script: String,
    pub order: String,
    pub favorites_only: bool,
    pub offset: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReaderFontFamily {
    pub name: String,
    pub category: String,
    pub variants: Vec<String>,
    pub favorite: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReaderFontDownload {
    pub family: String,
    pub variant: String,
    pub info: ReaderFontInfo,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReaderFontPage {
    pub families: Vec<ReaderFontFamily>,
    pub total: u32,
    pub scripts: Vec<String>,
    pub downloads: Vec<ReaderFontDownload>,
}

fn word(bytes: &[u8], offset: usize) -> Option<usize> {
    Some(usize::from(u16::from_be_bytes(
        *bytes.get(offset..)?.first_chunk()?,
    )))
}

fn long(bytes: &[u8], offset: usize) -> Option<usize> {
    Some(u32::from_be_bytes(*bytes.get(offset..)?.first_chunk()?) as usize)
}

fn checksum(bytes: &[u8], head: bool) -> u32 {
    let (words, _) = bytes.as_chunks::<4>();
    let mut sum = 0u32;
    for (i, word) in words.iter().enumerate() {
        // For the head table alone the checkSumAdjustment field counts as zero.
        if !head || i != 2 {
            sum = sum.wrapping_add(u32::from_be_bytes(*word));
        }
    }
    sum
}

pub(crate) fn verified_name(bytes: &[u8]) -> Option<String> {
    if !(12..=MAX_BYTES).contains(&bytes.len()) || !bytes.len().is_multiple_of(4) {
        return None;
    }
    let version = long(bytes, 0)?;
    let count = word(bytes, 4)?;
    let directory = 12 + 16 * count;
    if !matches!(version, TRUETYPE | OPENTYPE)
        || !(8..=128).contains(&count)
        || directory > bytes.len()
    {
        return None;
    }
    let selector = count.ilog2() as usize;
    let range = 16usize << selector;
    if word(bytes, 6)? != range
        || word(bytes, 8)? != selector
        || word(bytes, 10)? != 16 * count - range
    {
        return None;
    }
    let mut tables = BTreeMap::new();
    let mut previous = [0; 4];
    let mut spans = Vec::with_capacity(count);
    for entry in bytes[12..directory].as_chunks::<16>().0 {
        let tag = *entry.first_chunk::<4>()?;
        let offset = long(entry, 8)?;
        let length = long(entry, 12)?;
        let end = offset.checked_add(length)?;
        if tag <= previous
            || !tag.iter().all(|c| (32..=126).contains(c))
            || offset < directory
            || !offset.is_multiple_of(4)
            || length == 0
            || end > bytes.len()
        {
            return None;
        }
        previous = tag;
        tables.insert(tag, &bytes[offset..end]);
        spans.push((offset, end, tag == *b"head", long(entry, 4)? as u32));
    }
    // Reject overlap before visiting any table bodies. Repeated or aliased
    // ranges must never multiply the checksum work on a large file.
    spans.sort_unstable_by_key(|s| s.0);
    if spans.windows(2).any(|pair| pair[0].1 > pair[1].0) {
        return None;
    }
    for (start, end, head, expected) in spans {
        if checksum(&bytes[start..end.next_multiple_of(4)], head) != expected {
            return None;
        }
    }
    if checksum(bytes, false) != CHECKSUM {
        return None;
    }
    let table = |tag: &[u8; 4], min: usize| tables.get(tag).copied().filter(|t| t.len() >= min);
    let head = table(b"head", 54)?;
    if long(head, 0)? != TRUETYPE
        || long(head, 12)? != 0x5f0f_3cf5
        || !(16..=16384).contains(&word(head, 18)?)
        || word(head, 52)? != 0
    {
        return None;
    }
    let tt = version == TRUETYPE;
    let maxp = table(b"maxp", if tt { 32 } else { 6 })?;
    if long(maxp, 0)? != if tt { TRUETYPE } else { 0x5000 } {
        return None;
    }
    let glyphs = word(maxp, 4)?;
    let widths = word(table(b"hhea", 36)?, 34)?;
    if !(1..=glyphs).contains(&widths) {
        return None;
    }
    table(b"hmtx", widths * 4 + (glyphs - widths) * 2)?;
    table(b"OS/2", 68)?;
    table(b"post", 32)?;
    if tt {
        check_locations(
            word(head, 50)?,
            glyphs,
            table(b"loca", 2)?,
            table(b"glyf", 1)?.len(),
        )?;
    } else {
        let extended = tables.contains_key(b"CFF2");
        let cff = if extended {
            table(b"CFF2", 5)?
        } else {
            table(b"CFF ", 4)?
        };
        if !cff_valid(cff, extended) {
            return None;
        }
    }
    check_cmap(table(b"cmap", 12)?)?;
    font_name(table(b"name", 18)?)
}

fn check_locations(format: usize, glyphs: usize, loca: &[u8], outlines: usize) -> Option<()> {
    let mut previous = 0;
    for i in 0..=glyphs {
        let current = match format {
            0 => word(loca, i * 2)? * 2,
            1 => long(loca, i * 4)?,
            _ => return None,
        };
        if current > outlines
            || current < previous
            || (i == 0 && current != 0)
            || (current != previous && current - previous < 10)
        {
            return None;
        }
        previous = current;
    }
    Some(())
}

fn cff_valid(cff: &[u8], extended: bool) -> bool {
    let minimum = if extended { 5 } else { 4 };
    if cff.len() <= minimum || cff[0] != if extended { 2 } else { 1 } {
        return false;
    }
    let header = usize::from(cff[2]);
    if !(minimum..cff.len()).contains(&header) {
        return false;
    }
    if extended {
        word(cff, 3).is_some_and(|length| length > 0 && header + length <= cff.len())
    } else {
        (1..=4).contains(&cff[3])
    }
}

fn check_cmap(table: &[u8]) -> Option<()> {
    let count = word(table, 2)?;
    let start = 4 + 8 * count;
    if word(table, 0)? != 0 || !(1..=256).contains(&count) || start > table.len() {
        return None;
    }
    let mut unicode = false;
    for entry in table[4..start].as_chunks::<8>().0 {
        let offset = long(entry, 4)?;
        if offset < start {
            return None;
        }
        let map = table.get(offset..)?;
        let format = word(map, 0)?;
        let length = match format {
            0 | 2 | 4 | 6 => word(map, 2)?,
            8 | 10 | 12 | 13 => long(map, 4)?,
            14 => long(map, 2)?,
            _ => return None,
        };
        if length < 6 || length > map.len() {
            return None;
        }
        if format == 4 {
            let segments = word(map, 6)?;
            if segments < 2 || !segments.is_multiple_of(2) || length < 16 + 4 * segments {
                return None;
            }
        } else if matches!(format, 12 | 13) && (length < 16 || long(map, 12)? > (length - 16) / 12)
        {
            return None;
        }
        let platform = word(entry, 0)?;
        if format != 14 && (platform == 0 || (platform == 3 && matches!(word(entry, 2)?, 1 | 10))) {
            unicode = true;
        }
    }
    unicode.then_some(())
}

fn safe_name(name: &str) -> bool {
    !name.trim().is_empty()
        && !name.chars().any(|ch| {
            ch.is_control() || matches!(ch,'/'|'\\'|'\u{2028}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
        })
}

fn font_name(names: &[u8]) -> Option<String> {
    let count = word(names, 2)?;
    let base = word(names, 4)?;
    let directory = 6 + 12 * count;
    if word(names, 0)? > 1 || count > 4096 || !(directory..=names.len()).contains(&base) {
        return None;
    }
    let mut best = None;
    let mut score = 0;
    for entry in names[6..directory].as_chunks::<12>().0 {
        let length = word(entry, 8)?;
        let offset = base + word(entry, 10)?;
        let text = names.get(offset..offset + length)?;
        if !matches!(word(entry, 0)?, 0 | 3)
            || length == 0
            || length > 192
            || !length.is_multiple_of(2)
        {
            continue;
        }
        // Preserve the previous preference for US English, then full name,
        // typographic family and family name, in that order.
        let rank = match word(entry, 6)? {
            4 => 3,
            16 => 2,
            1 => 1,
            _ => continue,
        } + if word(entry, 4)? == 0x409 { 4 } else { 0 };
        if rank <= score {
            continue;
        }
        let units = text
            .as_chunks::<2>()
            .0
            .iter()
            .copied()
            .map(u16::from_be_bytes);
        if let Ok(value) = char::decode_utf16(units).collect::<Result<String, _>>() {
            best = Some(value);
            score = rank;
        }
    }
    let best = best?;
    if !safe_name(&best) {
        return None;
    }
    let clean = best.trim_matches(|ch: char| ch.is_whitespace() || ch == '\u{feff}');
    (!clean.is_empty()).then(|| clean.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    const LORA: &[u8] = include_bytes!("../../../app/assets/fonts/Lora.ttf");

    fn table(data: &[u8], tag: &[u8; 4]) -> usize {
        let count = word(data, 4).expect("count");
        (12..12 + 16 * count)
            .step_by(16)
            .find(|&i| &data[i..i + 4] == tag)
            .expect("test table")
    }

    fn malformed(tag: &[u8; 4], mutate: impl FnOnce(&mut [u8])) {
        let mut data = LORA.to_vec();
        let entry = table(&data, tag);
        let start = long(&data, entry + 8).expect("offset");
        let length = long(&data, entry + 12).expect("length");
        let head = long(&data, table(&data, b"head") + 8).expect("head");
        data[head + 8..head + 12].fill(0);
        mutate(&mut data[start..start + length]);
        let expected = checksum(&data[start..start + length.next_multiple_of(4)], false);
        data[entry + 4..entry + 8].copy_from_slice(&expected.to_be_bytes());
        let correction = CHECKSUM.wrapping_sub(checksum(&data, false));
        data[head + 8..head + 12].copy_from_slice(&correction.to_be_bytes());
        assert_eq!(checksum(&data, false), CHECKSUM);
        assert!(verified_name(&data).is_none(), "invalid table {tag:?}");
    }

    #[test]
    fn reject_broken_fields_even_if_their_checksums_are_valid() {
        assert!(verified_name(LORA).is_some_and(|name| name.contains("Lora")));
        malformed(b"head", |t| t[12..16].fill(0));
        malformed(b"maxp", |t| t[4..6].fill(0));
        malformed(b"hhea", |t| t[34..36].fill(0));
        malformed(b"loca", |t| {
            let n = t.len();
            t[n - 2..].fill(0xff)
        });
        malformed(b"cmap", |t| t[8..12].fill(0xff));
        malformed(b"name", |t| t[4..6].fill(0xff));
    }

    #[test]
    fn reject_collections_bad_lengths_ambiguous_tables_and_untrusted_labels() {
        for cut in [0, 11, 12, 16, 28, LORA.len() - 16, LORA.len() - 1] {
            assert!(verified_name(&LORA[..cut]).is_none());
        }
        assert!(verified_name(&vec![0; MAX_BYTES + 1]).is_none());
        let mut data = LORA.to_vec();
        data[..4].copy_from_slice(b"ttcf");
        assert!(verified_name(&data).is_none());
        let mut data = LORA.to_vec();
        data.copy_within(12..28, 28);
        assert!(verified_name(&data).is_none());
        let mut data = LORA.to_vec();
        data[20..24].fill(0xff);
        assert!(verified_name(&data).is_none());
        let mut data = LORA.to_vec();
        data[LORA.len() - 6] ^= 1;
        assert!(verified_name(&data).is_none());
        for text in ["", "  ", "A/B", "X\\Y", "A\u{202e}B", "\u{2067}", "X\0Y"] {
            assert!(!safe_name(text));
        }
    }

    #[test]
    fn validates_both_compact_outline_headers() {
        assert!(cff_valid(&[1, 0, 4, 1, 0], false));
        assert!(cff_valid(&[2, 0, 5, 0, 1, 0], true));
        assert!(!cff_valid(&[2, 0, 5, 0, 2, 0], true));
        assert!(!cff_valid(&[1, 0, 3, 1, 0], false));
        assert!(!cff_valid(&[1, 0, 4, 0, 0], false));
    }
}
