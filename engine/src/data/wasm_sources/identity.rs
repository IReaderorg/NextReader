//! Optional edition hints. Never request chapters, perform lookups, transfer
//! settings or persist an identity based on an unreviewed content descriptor.
use super::{
    SourceContext, WasmSourceSelection, attachments::public_label, host,
    resolution::book::BookSource, validate_public_https_url, video::work_key,
};
use crate::domain::migration::{ProviderIdentity, provider_links::external};
use nextreader_source_host::content::Request;
use std::time::Duration;

pub(super) fn declaration(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<
    Option<(
        super::resolution::Grant,
        nextreader_source_host::content::Work,
    )>,
    String,
> {
    // Relative work keys cannot identify books distinguished only by query.
    if book_url.len() > 4096 || book_url.contains(['?', '#']) {
        return Ok(None);
    }
    let Some(source) = BookSource::open(dir, selection, book_url)? else {
        return Ok(None);
    };
    let mut context = SourceContext::new(source.grant.policy.clone());
    context.limits.max_requests = 0;
    context.limits.deadline = Duration::from_secs(3);
    let request = Request {
        work_key: source.work.clone(),
        ..Default::default()
    };
    let response =
        host()
            .for_source(&source.grant.source_id)?
            .content(&source.wasm, &request, &context);
    let work = match response {
        Ok(page) => page.work,
        Err(error) if error == "source.unsupported" => return Ok(None),
        Err(error) => return Err(error),
    };
    source.grant.current()?;
    Ok(Some((source.grant, work)))
}

pub fn suggestions(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<Option<ProviderIdentity>, String> {
    let Some((grant, work)) = declaration(dir, selection, book_url)? else {
        return Ok(None);
    };
    let titles = std::iter::once(work.title)
        .chain(work.titles)
        .filter(|s| public_label(s) && !s.trim().is_empty() && s.len() <= 512)
        .take(9)
        .collect();
    let mut external_ids = Vec::new();
    for (scheme, value) in work.external_ids {
        if let Ok(identifier) = external(&scheme, &value)
            && !external_ids.contains(&identifier)
        {
            external_ids.push(identifier);
            if external_ids.len() == 8 {
                break;
            }
        }
    }
    // A public share link can act as an alias only when it represents this
    // work or a declared stable key on the same origin. No temporary URLs.
    let alias = work.share_url.filter(|raw| {
        if raw == book_url
            || raw.contains(['?', '#'])
            || !raw.strip_prefix("https://").is_some_and(public_label)
        {
            return false;
        }
        let Ok(url) = validate_public_https_url(raw) else {
            return false;
        };
        let Ok(book) = validate_public_https_url(book_url) else {
            return false;
        };
        if url.origin() != book.origin() {
            return false;
        }
        work_key(raw, &grant.policy.approved_origins)
            .is_ok_and(|key| key == work.key || work.aliases.contains(&key))
    });
    let language = work.language.filter(|tag| {
        tag.len() <= 35
            && tag.split(['_', '-']).enumerate().all(|(index, part)| {
                (1..=8).contains(&part.len())
                    && part.bytes().all(|byte| {
                        byte.is_ascii_alphabetic() || index > 0 && byte.is_ascii_digit()
                    })
            })
    });
    Ok(Some(ProviderIdentity {
        kind: work.kind,
        titles,
        language,
        alias,
        external_ids,
    }))
}
