//! Translate a fetched ABI 1 chapter for the existing illustrated reader.
//! No guest call, grant, deferred resolution or offline recipe is created here.
use super::super::{
    WasmChapterPageContent,
    attachments::public_label,
    parts::{self, Failure, Piece},
};
use super::{
    INVALID, LIMIT, MAX_PAGES, Part, Segment, Track, download::MAX_TEXT, sha256_hex,
};
use std::collections::HashMap;

// Query credentials and a rotating CDN must not change a reading position.
// For an empty or parameterized path, count occurrences of the fallback
// instead of treating temporary data as an identity.
fn path_key(path: &str) -> String {
    if path.trim_matches('/').is_empty()
        || path.contains([';', '=', ':'])
        || path.split('%').skip(1).any(|s| {
            s.get(..2)
                .and_then(|pair| u8::from_str_radix(pair, 16).ok())
                .is_none_or(|b| b.is_ascii() && b != b' ')
        })
    {
        return "ordered".into();
    }
    sha256_hex(path.as_bytes())
}

pub(super) fn part(
    pages: Vec<WasmChapterPageContent>,
    key: String,
    title: String,
) -> Result<Part, String> {
    // Avoid allocating illustrated segments for an ordinary prose chapter.
    if !pages.is_empty()
        && pages.len() <= parts::MAX_PARTS
        && pages.iter().all(|p| {
            matches!(p.kind.as_str(), "text" | "html") && p.url.is_none() && p.alt.is_none()
        })
    {
        return Err("source.text_chapter".into());
    }
    if key.is_empty()
        || key.len() > 256
        || key.trim() != key
        || key.contains(['?', '#'])
        || !public_label(&key)
        || title.trim().is_empty()
        || title.len() > 512
        || !public_label(&title)
    {
        return Err(INVALID.into());
    }

    let mut segments = Vec::new();
    let mut occurrences = HashMap::<String, usize>::new();
    let mut images = 0;
    let mut text_left = MAX_TEXT;
    // Bound the inputs here, before describe charges the encoded descriptors.
    let mut references_left = 2 * 1024 * 1024usize;
    parts::visit(pages, MAX_PAGES, |sequence, piece| {
        if segments.len() >= 4096 {
            return Err(Failure::Limit);
        }
        segments.push(match piece {
            Piece::Text { value, html } => {
                text_left = text_left.checked_sub(value.len()).ok_or(Failure::Limit)?;
                if value.contains('\0') {
                    return Err(Failure::Invalid);
                }
                // Passages uses the host's inert HTML projection for this
                // format. Never join markup into a plain text segment.
                Segment {
                    key: format!("legacy/text/{sequence}"),
                    kind: "text".into(),
                    text: Some(value.to_owned()),
                    format: Some((if html { "html" } else { "plain" }).into()),
                    ..Default::default()
                }
            }
            Piece::Image { url, path, alt } => {
                if url.contains('\\')
                    || url.contains(char::is_whitespace)
                    || url.contains(char::is_control)
                {
                    return Err(Failure::Invalid);
                }
                let alt = alt.filter(|s| {
                    s.len() <= 1024
                        && public_label(s)
                        && !s.contains(['<', '>', '='])
                        && !s.trim_start().starts_with('/')
                });
                references_left = references_left
                    .checked_sub(url.len() + alt.as_ref().map_or(0, String::len))
                    .ok_or(Failure::Limit)?;
                images += 1;
                let path = path_key(path);
                let occurrence = occurrences.entry(path.clone()).or_default();
                *occurrence += 1;
                let segment = format!("legacy/page/{path}/{occurrence}");
                Segment {
                    tracks: vec![Track {
                        key: format!("{segment}/image"),
                        kind: "image".into(),
                        label: images.to_string(),
                        url: Some(url),
                        download: false,
                        ..Default::default()
                    }],
                    key: segment,
                    kind: "image".into(),
                    alt,
                    ..Default::default()
                }
            }
        });
        Ok(())
    })
    .map_err(|failure| match failure {
        Failure::Limit => LIMIT,
        _ => INVALID,
    })?;
    Ok(Part {
        key,
        title,
        kind: "chapter".into(),
        segments,
        ..Default::default()
    })
}
