//! Optional edition hints. Never request chapters, perform lookups, transfer
//! settings or persist an identity based on an unreviewed content descriptor.
use super::{
    SourceContext, WasmSourceSelection, attachments::public_label, host,
    resolution::book::BookSource, validate_public_https_url, video::work_key,
};
use crate::domain::migration::{ProviderIdentity, provider_links::external};
use nextreader_source_host::content::Request;
use nextreader_source_host::repository::{InstalledWasmSource, SourceFeatures};
use std::time::Duration;

/// Different IReader extensions can share an ID and language. Only a
/// unique primary origin with a reviewed, enabled module can disambiguate it.
pub(super) fn legacy_selection(
    id: i64,
    origin: &str,
    installed: Vec<(InstalledWasmSource, Option<SourceFeatures>)>,
) -> Option<WasmSourceSelection> {
    let mut matched = None;
    for (row, hints) in installed {
        if row.nsfw
            || !row.enabled
            || !hints.is_some_and(|p| !p.extractor_only && p.ireader_ids.contains(&id))
            || row
                .approved_origins
                .first()
                .is_none_or(|o| o.trim_end_matches('/') != origin)
        {
            continue;
        }
        if matched.is_some() {
            return None;
        }
        matched = Some(WasmSourceSelection {
            source_id: row.id,
            expected_sha256: row.sha256,
            expected_origins: row.approved_origins,
            expected_cover_origins: row.cover_origins,
        });
    }
    matched
}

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

#[cfg(test)]
mod legacy_selection_tests {
    use super::*;

    fn source(name: &str, origin: &str) -> (InstalledWasmSource, Option<SourceFeatures>) {
        let row = InstalledWasmSource {
            id: name.into(),
            name: name.into(),
            lang: "en".into(),
            version: 1,
            abi: 1,
            nsfw: false,
            enabled: true,
            sha256: "a".repeat(64),
            approved_origins: vec![origin.into(), "https://shared.example.test".into()],
            cover_origins: vec!["https://art.example.test".into()],
            repository_url: None,
            wasm_filename: format!("{name}.wasm"),
            description: String::new(),
        };
        let hints = SourceFeatures {
            ireader_ids: [78, 1002, 0, 0, 0, 0, 0, 0],
            ..SourceFeatures::default()
        };
        (row, Some(hints))
    }

    #[test]
    fn repeated_legacy_numbers_require_one_primary_origin_and_keep_its_grants() {
        let one = "https://one.example.test";
        let two = "https://two.example.test";
        let choices = || vec![source("first", one), source("second", two)];
        for id in [78, 1002] {
            let selection = legacy_selection(id, two, choices()).expect("one origin");
            assert_eq!(selection.source_id, "second");
            assert_eq!(
                selection.expected_origins,
                [two, "https://shared.example.test"]
            );
            assert_eq!(
                selection.expected_cover_origins,
                ["https://art.example.test"]
            );
            for origin in ["https://shared.example.test", "https://art.example.test"] {
                assert!(legacy_selection(id, origin, choices()).is_none());
            }
            let mut ambiguous = choices();
            ambiguous.push(source("third", two));
            assert!(legacy_selection(id, two, ambiguous).is_none());
        }
        assert!(legacy_selection(9, one, choices()).is_none());
    }

    #[test]
    fn a_stale_disabled_adult_or_extractor_profile_cannot_claim_a_restored_book() {
        let origin = "https://one.example.test";
        let (row, hints) = source("first", origin);
        let mut disabled = row.clone();
        disabled.enabled = false;
        let mut adult = row.clone();
        adult.nsfw = true;
        let extractor = SourceFeatures {
            extractor_only: true,
            ..hints.clone().expect("declared")
        };
        for entry in [
            (row.clone(), None),
            (disabled, hints.clone()),
            (adult, hints),
            (row, Some(extractor)),
        ] {
            assert!(legacy_selection(78, origin, vec![entry]).is_none());
        }
    }
}
