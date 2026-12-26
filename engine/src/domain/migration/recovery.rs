//! Only the user-reviewed edition can supply missing chapter content.
use super::{
    MigrationOrigin, MigrationRow, ProviderRecoveryDraft, ProviderState, offer,
    provider_links::{INVALID, LIMIT},
    titles, unique,
};
use std::collections::HashSet;

const PAGE: usize = 32;

pub(crate) struct Heading {
    pub title: String,
    pub available: bool,
    pub key: Option<String>,
}

/// A work can also contain adaptations. Resolve the actual book from its self
/// link or active catalog identity before considering another edition.
pub(crate) fn same_kind(
    state: &ProviderState,
    origin: Option<&MigrationOrigin>,
    kind: &str,
) -> bool {
    if !matches!(
        kind,
        "novel" | "book" | "text" | "manga" | "manhwa" | "manhua" | "comic" | "webtoon"
    ) {
        return false;
    }
    let mut found = false;
    for edition in &state.editions {
        let active = origin.is_some_and(|o| {
            o.source_id.is_some()
                && o.source_id == edition.source_id
                && o.book_url.as_ref().is_some_and(|url| {
                    edition.book_url.as_ref() == Some(url) || edition.aliases.contains(url)
                })
        });
        if edition.local_book_id == Some(state.book_id) || active {
            if edition.kind != kind {
                return false;
            }
            found = true;
        }
    }
    found || state.editions.iter().all(|e| e.kind == kind)
}

pub(crate) fn candidates(
    draft: &ProviderRecoveryDraft,
    local: &[Heading],
    provider: &[Heading],
) -> Result<(Vec<MigrationRow>, Option<u32>), String> {
    if draft.choices.len() > PAGE {
        return Err(LIMIT.into());
    }
    if draft.start as usize > local.len() {
        return Err(INVALID.into());
    }
    let mut missing = local
        .iter()
        .enumerate()
        .skip(draft.start as usize)
        .filter(|(_, h)| !h.available);
    let mut rows: Vec<_> = missing
        .by_ref()
        .take(PAGE)
        .map(|(index, h)| MigrationRow {
            index: index as u32,
            title: h.title.clone(),
            available: false,
            bookmarked: false,
            was_read: false,
            notes: 0,
            target_index: None,
            reason: "unmatched".into(),
        })
        .collect();
    let next = missing.next().map(|(index, _)| index as u32);

    // Explicit selections take precedence. Never silently resolve competing
    // assignments or match two equal titles by their list positions.
    let mut assigned = HashSet::new();
    for choice in &draft.choices {
        let row = rows
            .iter_mut()
            .find(|r| r.index == choice.index)
            .ok_or(INVALID)?;
        if row.reason != "unmatched" {
            return Err(INVALID.into());
        }
        if let Some(target) = choice.target_index {
            if target as usize >= provider.len() || !assigned.insert(target) {
                return Err(INVALID.into());
            }
            row.reason = "manual".into();
            row.target_index = Some(target);
        } else {
            row.reason = "skipped".into();
        }
    }
    let urls = unique(
        provider
            .iter()
            .enumerate()
            .filter_map(|(i, h)| Some((h.key.clone()?, i as u32))),
    );
    for row in rows.iter_mut().filter(|r| r.reason == "unmatched") {
        if let Some(index) = local[row.index as usize]
            .key
            .as_ref()
            .and_then(|key| urls.get(key))
        {
            offer(row, *index, &mut assigned, "url");
        }
    }

    // Include headings outside this batch when deciding whether a title is
    // unique. Reserve direct URL matches even for pages already recovered.
    for heading in local {
        if let Some(Some(index)) = heading.key.as_ref().and_then(|key| urls.get(key)) {
            assigned.insert(*index);
        }
    }
    let wanted: HashSet<_> = rows
        .iter()
        .filter(|r| r.reason == "unmatched")
        .map(|r| titles(&r.title))
        .filter(|name| !name.is_empty())
        .collect();
    let matches = |headings: &[Heading]| {
        unique(headings.iter().enumerate().filter_map(|(i, h)| {
            let name = titles(&h.title);
            wanted.contains(&name).then_some((name, i as u32))
        }))
    };
    let local_titles = matches(local);
    let targets = matches(provider);
    for row in &mut rows {
        if row.reason == "unmatched" {
            let title = titles(&row.title);
            if let Some(target) = targets.get(&title) {
                let single = local_titles.get(&title) == Some(&Some(row.index));
                offer(row, target.filter(|_| single), &mut assigned, "title");
            }
        }
        if row
            .target_index
            .is_some_and(|index| !provider[index as usize].available)
        {
            row.target_index = None;
            row.reason = "unavailable".into();
        }
    }
    Ok((rows, next))
}
