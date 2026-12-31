//! Capability hints for optional book actions. Several controls open at once.
//! Only the first probe reads an ordinary novel module. A hint can suppress
//! unsupported controls, never authorize use of a supported capability.
use super::super::illustrated::work_key;
use super::{
    DENIED, Grant, INVALID, STALE, SourceContext, WasmSourceSelection, host, is_valid_source_id,
};
use omnira_source_host::{
    capabilities::{
        ILLUSTRATED_LANGUAGE, Negotiation, PLAYBACK_CONTEXT, PLAYBACK_EXCHANGE, PLAYBACK_PROVIDERS,
        PLAYBACK_SERVICES, PLAYBACK_SWITCHES,
    },
    media::ManifestReview,
    repository::{SourceFeatures, approve_manifest_origins},
};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex},
};

#[derive(Clone, Copy)]
pub enum Area {
    Content,
    Video,
    Discovery,
}

impl Area {
    fn supported(self, hints: &SourceFeatures) -> bool {
        !hints.extractor_only
            && match self {
                Self::Content => hints.content,
                Self::Video => hints.playback,
                Self::Discovery => hints.discovery,
            }
    }
}

type Hint = Arc<Mutex<Option<SourceFeatures>>>;
static HINTS: Mutex<VecDeque<(String, String, Hint)>> = Mutex::new(VecDeque::new());

fn hint(selection: &WasmSourceSelection) -> Result<Hint, String> {
    let source = &selection.source_id;
    let digest = &selection.expected_sha256;
    if !is_valid_source_id(source)
        || digest.len() != 64
        || !digest.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(STALE.into());
    }
    let mut hints = HINTS.lock().map_err(|_| STALE)?;
    if let Some((_, _, shared)) = hints
        .iter()
        .find(|(id, sha, _)| id == source && sha == digest)
    {
        return Ok(Arc::clone(shared));
    }
    if hints.len() >= 32 {
        hints.pop_front();
    }
    let shared = Arc::new(Mutex::new(None));
    hints.push_back((source.clone(), digest.clone(), Arc::clone(&shared)));
    Ok(shared)
}

pub struct Snapshot {
    pub grant: Grant,
    pub wasm: Vec<u8>,
    pub review: ManifestReview,
    pub features: Negotiation,
}

pub fn inspect(
    dir: &str,
    selection: &WasmSourceSelection,
    area: Area,
) -> Result<Option<Snapshot>, String> {
    let shared = hint(selection)?;
    let first = shared.lock().map_err(|_| STALE)?;
    let pending = match first.as_ref() {
        Some(known) if !area.supported(known) => return Ok(None),
        Some(_) => {
            drop(first);
            None
        }
        None => Some(first),
    };
    let mut snapshot = inspect_reader(dir, selection, false)?;
    let known = SourceFeatures::from_review(&snapshot.review, &snapshot.features);
    let supported = area.supported(&known);
    if let Some(mut slot) = pending {
        *slot = Some(known);
    }
    if supported
        && matches!(area, Area::Video)
        && snapshot
            .features
            .enabled
            .iter()
            .any(|entry| entry.id == PLAYBACK_SERVICES && entry.version == 1)
    {
        let supports = |name: &str| {
            snapshot
                .features
                .enabled
                .iter()
                .any(|entry| entry.id == name && entry.version == 1)
        };
        // Schema inspection can execute guest code. Complete it before
        // taking the settings lock, and only for installations that opt in.
        let schema = if supports(PLAYBACK_SWITCHES) {
            host().for_source(&snapshot.grant.source_id)?.preferences(
                &snapshot.wasm,
                &SourceContext::new(snapshot.grant.policy.clone()),
            )?
        } else {
            None
        };
        snapshot.grant.attach_services(
            selection,
            schema.as_deref(),
            supports(PLAYBACK_PROVIDERS),
            supports(PLAYBACK_CONTEXT),
            supports(PLAYBACK_EXCHANGE),
        )?;
    }
    Ok(supported.then_some(snapshot))
}

pub(in crate::data::wasm_sources) fn inspect_reader(
    dir: &str,
    selection: &WasmSourceSelection,
    adult_consent: bool,
) -> Result<Snapshot, String> {
    let (grant, wasm) = Grant::reader_snapshot(dir, selection, adult_consent)?;
    let (review, features) = host()
        .for_source(&grant.source_id)?
        .inspect_contract(&wasm, &SourceContext::new(grant.policy.clone()))
        .map_err(|_| INVALID)?;
    #[cfg(test)]
    {
        if review.manifest.id != grant.source_id || review.manifest.nsfw != adult_consent {
            return Err(DENIED.into());
        }
        let primary = grant.policy.approved_origins.first().ok_or(DENIED)?;
        approve_manifest_origins(&review.manifest.base_urls, std::slice::from_ref(primary))
            .map_err(|_| DENIED)?;
    }
    #[cfg(not(test))]
    {
        if review.manifest.id != grant.source_id {
            return Err(DENIED.into());
        }
        let _ = approve_manifest_origins;
    }
    Ok(Snapshot {
        grant,
        wasm,
        review,
        features,
    })
}

pub struct BookSource {
    pub grant: Grant,
    pub wasm: Vec<u8>,
    pub work: String,
    pub metadata_only: bool,
}

impl BookSource {
    pub fn open(
        dir: &str,
        selection: &WasmSourceSelection,
        book_url: &str,
    ) -> Result<Option<Self>, String> {
        let Some(snapshot) = inspect(dir, selection, Area::Content)? else {
            return Ok(None);
        };
        Self::from_snapshot(snapshot, book_url).map(Some)
    }

    pub(in crate::data::wasm_sources) fn from_snapshot(
        snapshot: Snapshot,
        book_url: &str,
    ) -> Result<Self, String> {
        let Snapshot {
            grant,
            wasm,
            features,
            ..
        } = snapshot;
        let mut work =
            work_key(book_url, &grant.policy.approved_origins).map_err(|_| "source.unsupported")?;
        if features
            .enabled
            .iter()
            .any(|f| f.id == ILLUSTRATED_LANGUAGE && f.version == 1)
        {
            work = edition_key(work, book_url)?;
            if book_url.contains('?') {
                let (_, language) = work.rsplit_once('/').ok_or(DENIED)?;
                if !super::super::filters::offers_language(&grant.source_id, &wasm, language)? {
                    return Err(DENIED.into());
                }
            }
        }
        let metadata_only = features.enabled.iter().any(|f| f.id == "source.metadata");
        Ok(Self {
            grant,
            wasm,
            work,
            metadata_only,
        })
    }
}

pub(in crate::data::wasm_sources) fn language(value: &str) -> bool {
    let lower = |text: &str| text.bytes().all(|b| b.is_ascii_lowercase());
    let (code, region) = value
        .split_once('-')
        .map_or((value, None), |(code, region)| (code, Some(region)));
    (2..=3).contains(&code.len())
        && lower(code)
        && region.is_none_or(|region| region.len() == 2 && lower(region))
}

// The library keeps the exact provider key. A media guest receives only the
// normal validated path plus one canonical language, never a query or fragment.
fn edition_key(mut work: String, book_url: &str) -> Result<String, String> {
    if book_url.contains('#') {
        return Err(DENIED.into());
    }
    let Some((_, query)) = book_url.split_once('?') else {
        return Ok(work);
    };
    let choice = query
        .strip_prefix("lang=")
        .filter(|v| language(v))
        .ok_or(DENIED)?;
    if work.ends_with('/')
        || work
            .rsplit_once('/')
            .is_some_and(|(_, tail)| language(tail))
        || work.len() + 1 + choice.len() > 256
    {
        return Err(DENIED.into());
    }
    work.push('/');
    work.push_str(choice);
    Ok(work)
}

#[cfg(test)]
mod edition_key_tests {
    use super::edition_key;

    fn key(path: &str, suffix: &str) -> Result<String, String> {
        let url = format!("https://fixture.invalid/{path}{suffix}");
        edition_key(path.to_owned(), &url)
    }

    #[test]
    fn clean_paths_and_exact_language_suffixes_agree() {
        assert_eq!(key("title/42", "").expect("original path"), "title/42");
        for lang in ["es", "eng", "es-la", "pt-br", "eng-us"] {
            let path = format!("title/42/{lang}");
            assert_eq!(key(&path, "").expect("path edition"), path);
            assert_eq!(
                key("title/42", &format!("?lang={lang}")).expect("query edition"),
                path
            );
        }
    }

    #[test]
    fn ambiguous_or_noncanonical_editions_are_rejected() {
        for suffix in [
            "?",
            "?other=es",
            "?other=x&lang=es",
            "?lang=es&other=x",
            "?lang=es&lang=es",
            "?lang=es&lang=en",
            "?lang=es&",
            "?lang=es?lang=en",
            "#part",
            "#part?lang=es",
            "?lang=es#part",
            "?lang=es#",
            "?lang",
            "?lang=",
            "?lang=e",
            "?lang=engl",
            "?lang=ES",
            "?lang=es-LA",
            "?lang=es-",
            "?lang=es-l",
            "?lang=es-lat",
            "?lang=es-la-mx",
            "?lang=es_la",
            "?lang=e1",
            "?lang=éa",
            "?lang=es/x",
            "?lang=es+",
            "?lang=es ",
            "?l%61ng=es",
            "?lang=%65s",
            "?lang=es%2Dla",
            "?lang=es%26x",
            "?lang=e\ts",
            "?lang=es\n",
            "?lang=es\0",
        ] {
            assert!(key("title/42", suffix).is_err(), "{suffix:?}");
        }
        for path in ["title/42/", "title/42/en", "title/42/es"] {
            assert!(key(path, "?lang=es").is_err(), "{path}");
        }
    }

    #[test]
    fn work_key_limit_includes_the_separator_and_edition() {
        let path = format!("title/{}", "a".repeat(247));
        assert_eq!(key(&path, "?lang=es").expect("256-byte key").len(), 256);
        assert!(key(&format!("{path}a"), "?lang=es").is_err());
    }
}
