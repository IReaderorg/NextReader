use super::{Choice, DENIED, INPUT, INVALID, LIMIT, Page, Query, Schema};
use crate::{content::share_path, media::label, policy::NetworkPolicy};
use std::collections::HashSet;

const SECTIONS: &[&str] = &[
    "home",
    "popular",
    "latest",
    "trending",
    "ranking",
    "recommendations",
    "calendar",
    "tags",
    "genres",
    "creator",
    "studio",
    "cast",
    "related",
    "franchise",
    "collection",
    "order",
    "editions",
    "search",
    "suggest",
    "externalId",
    "directLink",
    "groups",
    "servers",
    "author",
    "schedule",
];
const WORKS: &[&str] = &[
    "novel",
    "comic",
    "manga",
    "manhwa",
    "manhua",
    "movie",
    "anime",
    "series",
    "serial",
    "audiobook",
    "podcast",
    "article",
    "rich_article",
    "epub",
    "pdf",
    "cbz",
    "mixed",
    "tv",
    "radio",
    "broadcast",
    "live",
];

fn visible(value: &str, max: usize) -> bool {
    label(value, max)
        && value == value.trim()
        && !value.contains("://")
        && !value.contains(['\u{2028}', '\u{2029}'])
        && !value
            .chars()
            .any(|c| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
}

fn identifier(value: &str, max: usize) -> bool {
    (1..=max).contains(&value.len())
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_'))
}

fn opaque(value: &str, max: usize) -> bool {
    (1..=max).contains(&value.len())
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'/' | b'.' | b'-' | b'_'))
        && !value.split('/').any(|p| matches!(p, "" | "." | ".."))
}

fn choices(values: &[Choice], max: usize, kinds: &[&str]) -> bool {
    let mut keys = HashSet::new();
    values.len() <= max
        && values.iter().all(|v| {
            identifier(&v.key, 96)
                && keys.insert(&v.key)
                && kinds.contains(&v.kind.as_str())
                && visible(&v.label, 256)
        })
}

pub(super) fn schema(s: &Schema) -> Result<(), String> {
    if s.sections.is_empty()
        || !choices(&s.sections, 32, SECTIONS)
        || !choices(&s.facets, 128, &["genre", "tag", "filter"])
        || !choices(&s.sorts, 32, &["sort"])
        || !choices(
            &s.variants,
            32,
            &["variant", "group", "language", "quality", "server"],
        )
        || !choices(&s.editions, 32, &["edition"])
    {
        return Err(INVALID.into());
    }
    Ok(())
}

// The linked catalog accepts the source's primary origin only. Public cover
// artwork may live on any public HTTPS CDN (including query-parameterized URLs).
fn public(raw: &str, policy: &NetworkPolicy, cover: bool) -> Result<(), String> {
    if cover {
        let upgraded;
        let candidate = if !policy.allow_loopback
            && raw
                .get(..7)
                .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
        {
            upgraded = format!("https://{}", &raw[7..]);
            upgraded.as_str()
        } else {
            raw
        };
        policy
            .validate_cached_url(candidate, true)
            .map_err(|_| DENIED)?;
        return Ok(());
    }
    let url = policy.validate_cached_url(raw, false).map_err(|_| DENIED)?;
    if url.scheme() != "https"
        || url.as_str() != raw
        || url.query().is_some()
        || url.fragment().is_some()
        || !share_path(url.path())
    {
        return Err(DENIED.into());
    }
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED)?;
    if policy
        .approved_origins
        .first()
        .is_none_or(|o| !o.eq_ignore_ascii_case(&origin))
    {
        return Err(DENIED.into());
    }
    Ok(())
}

/// A public cover is only a suggestion. Check the *current* grant without
/// DNS or HTTP and never turn a denied image into a catalog request.
pub(crate) fn retain_cover(cover: &mut Option<String>, policy: &NetworkPolicy) {
    if cover
        .as_deref()
        .is_some_and(|url| public(url, policy, true).is_err())
    {
        *cover = None;
    }
}

fn declared(key: &str, values: &[Choice]) -> bool {
    values.iter().any(|choice| choice.key == key)
}

fn section<'a>(schema: &'a Schema, key: &str) -> Option<&'a str> {
    schema
        .sections
        .iter()
        .find(|s| s.key == key)
        .map(|s| s.kind.as_str())
}

fn takes_input(kind: &str) -> bool {
    matches!(kind, "search" | "suggest" | "externalId" | "directLink")
}

fn has_context(kind: &str, book: bool) -> bool {
    match kind {
        "author" | "related" | "franchise" | "order" | "editions" | "groups" | "servers"
        | "schedule" => book,
        "creator" | "studio" | "cast" | "collection" => true,
        _ => !book,
    }
}

pub(super) fn query(s: &Schema, q: &Query, policy: &NetworkPolicy) -> Result<(), String> {
    if q.include.len().saturating_add(q.exclude.len()) > 32 {
        return Err(LIMIT.into());
    }
    let kind = section(s, &q.section).ok_or(INPUT)?;
    let mut facets = HashSet::new();
    if !has_context(kind, q.book_url.is_some())
        || takes_input(kind) != q.query.is_some()
        || q.target
            .as_deref()
            .is_some_and(|t| takes_input(kind) || !opaque(t, 256))
        || q.cursor
            .as_deref()
            .is_some_and(|c| kind == "suggest" || !opaque(c, 512))
        || q.include
            .iter()
            .chain(&q.exclude)
            .any(|k| !declared(k, &s.facets) || !facets.insert(k))
        || q.sort.as_ref().is_some_and(|v| !declared(v, &s.sorts))
        || q.variant
            .as_ref()
            .is_some_and(|v| !declared(v, &s.variants))
        || q.preferred_edition
            .as_ref()
            .is_some_and(|v| !declared(v, &s.editions))
    {
        return Err(INPUT.into());
    }
    if let Some(url) = &q.book_url {
        public(url, policy, false)?;
    }
    if let Some(text) = &q.query {
        match kind {
            "directLink" => public(text, policy, false)?,
            "externalId"
                if text.split_once(':').is_some_and(|(namespace, value)| {
                    identifier(namespace, 32) && opaque(value, 192)
                }) => {}
            "search" | "suggest" if visible(text, 256) && !text.starts_with("//") => (),
            _ => return Err(INPUT.into()),
        }
    }
    Ok(())
}

pub(super) fn page(
    page: &mut Page,
    schema: &Schema,
    query: &Query,
    policy: &NetworkPolicy,
    optional_covers: bool,
) -> Result<(), String> {
    let kind = section(schema, &query.section).ok_or(INPUT)?;
    if page.suggestions.len() > 16 {
        return Err(LIMIT.into());
    }
    if kind == "suggest"
        && (!page.items.is_empty() || !page.actions.is_empty() || page.next_cursor.is_some())
        || !matches!(kind, "suggest" | "search") && !page.suggestions.is_empty()
        || page.next_cursor.as_ref().is_some_and(|cursor| {
            !opaque(cursor, 512)
                || Some(cursor) == query.cursor.as_ref()
                || page.items.is_empty() && page.actions.is_empty()
        })
    {
        return Err(INVALID.into());
    }
    let mut suggestions = HashSet::new();
    for suggestion in &page.suggestions {
        if !visible(suggestion, 256) || !suggestions.insert(suggestion) {
            return Err(INVALID.into());
        }
    }
    let mut keys = HashSet::new();
    for item in &mut page.items {
        if !opaque(&item.key, 256)
            || !keys.insert(&item.key)
            || !WORKS.contains(&item.kind.as_str())
            || !visible(&item.title, 512)
            || item.author.as_ref().is_some_and(|s| !visible(s, 256))
            || item.summary.as_ref().is_some_and(|s| !visible(s, 2048))
            || item
                .edition
                .as_ref()
                .is_some_and(|e| !declared(e, &schema.editions))
            || item
                .release_at_ms
                .is_some_and(|t| !(1..=253_402_300_799_999).contains(&t))
            || item.position.is_some_and(|n| !(1..=1_000_000).contains(&n))
            || item
                .mapping
                .as_ref()
                .is_some_and(|m| item.chapter_url.is_none() || !opaque(&m.episode_key, 256))
        {
            return Err(INVALID.into());
        }
        public(&item.book_url, policy, false)?;
        if let Some(url) = &item.chapter_url {
            if url == &item.book_url {
                return Err(INVALID.into());
            }
            public(url, policy, false)?;
        }
        if optional_covers {
            retain_cover(&mut item.cover_url, policy);
        } else if let Some(url) = &item.cover_url {
            public(url, policy, true)?;
        }
    }
    let mut actions = HashSet::new();
    for action in &page.actions {
        let section = section(schema, &action.section).ok_or(INVALID)?;
        if takes_input(section)
            || !has_context(section, action.book_url.is_some())
            || !visible(&action.label, 256)
            || action.target.as_deref().is_some_and(|t| !opaque(t, 256))
            || !actions.insert((&action.section, &action.target, &action.book_url))
        {
            return Err(INVALID.into());
        }
        if let Some(url) = &action.book_url {
            public(url, policy, false)?;
        }
    }
    Ok(())
}
