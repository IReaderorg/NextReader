//! Map only known selection endpoints. Never search for the quote in the
//! edited text, where repetitions could identify a different passage.
use crate::domain::{
    annotations::{MAX_QUOTE_BYTES, validate_quote},
    reading_rules::{MAX_CHARACTERS, PreparedHighlight},
};
use std::collections::BTreeMap;
use unicode_segmentation::UnicodeSegmentation;

// Each side advances once, even for nested or overlapping marks. Endpoints
// inside a surrogate pair or grapheme have no corresponding boundary.
fn boundaries(text: &str) -> impl Iterator<Item = (usize, u32)> + '_ {
    let mut at = (0usize, 0u32);
    std::iter::once(at).chain(text.graphemes(true).map(move |cluster| {
        at.0 += cluster.len();
        at.1 += cluster.encode_utf16().count() as u32;
        at
    }))
}

fn project(
    display: &str,
    points: Vec<usize>,
    mapped: Vec<Option<usize>>,
) -> BTreeMap<usize, (usize, u32)> {
    let mut target = boundaries(display).peekable();
    let mut projected = BTreeMap::new();
    for (byte, offset) in points.into_iter().zip(mapped) {
        let Some(offset) = offset else { continue };
        while target.next_if(|&(at, _)| at < offset).is_some() {}
        // Deletions can map multiple original endpoints to one output point.
        if let Some(&(at, units)) = target.peek()
            && at == offset
        {
            projected.insert(byte, (at, units));
        }
    }
    projected
}

pub(super) fn prepare(
    original: &str,
    ranges: &[(u32, u32)],
    images: &mut [Option<usize>],
    apply: impl FnOnce(&mut [Option<usize>]) -> Option<String>,
) -> (Option<String>, Option<Vec<PreparedHighlight>>) {
    let mut endpoints = BTreeMap::new();
    for &(start, end) in ranges {
        if start < end
            && end as usize <= original.len().min(MAX_CHARACTERS)
            && end - start <= MAX_QUOTE_BYTES as u32
        {
            endpoints.insert(start, None);
            endpoints.insert(end, None);
        }
    }
    if endpoints.is_empty() {
        return (apply(images), None);
    }
    let mut source = boundaries(original).peekable();
    for (&offset, byte) in &mut endpoints {
        while source.next_if(|&(_, units)| units < offset).is_some() {}
        if let Some((at, _)) = source.next_if(|&(_, units)| units == offset) {
            *byte = Some(at);
        }
    }
    let mut points: Vec<_> = endpoints
        .values()
        .chain(images.iter())
        .flatten()
        .copied()
        .collect();
    points.sort_unstable();
    points.dedup();
    let mut mapped: Vec<_> = points.iter().copied().map(Some).collect();
    let Some(display) = apply(&mut mapped) else {
        return (None, None);
    };
    // Image locations only require a scalar boundary. Restore their original
    // sequence and duplicates independently of stricter highlight validation.
    for image in images {
        *image = image.and_then(|byte| mapped[points.binary_search(&byte).ok()?]);
    }
    let projected = project(&display, points, mapped);
    let mut highlights = Vec::new();
    for same in ranges.chunk_by(|a, b| a == b) {
        // Different historic anchors can share the same selection geometry.
        let &[(start, end)] = same else { continue };
        let (Some(&Some(from)), Some(&Some(to))) = (endpoints.get(&start), endpoints.get(&end))
        else {
            continue;
        };
        let (Some(&(left, units)), Some(&(right, _))) = (projected.get(&from), projected.get(&to))
        else {
            continue;
        };
        let Some(quote) = original.get(from..to) else {
            continue;
        };
        if validate_quote(start, end, quote).is_ok() && display.get(left..right) == Some(quote) {
            highlights.push(PreparedHighlight {
                start_utf16: start,
                end_utf16: end,
                prepared_start_utf16: units,
            });
        }
    }
    (
        Some(display),
        (!highlights.is_empty()).then_some(highlights),
    )
}
