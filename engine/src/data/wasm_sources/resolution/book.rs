//! Capability hints for optional book actions. Several controls open at once.
//! Only the first probe reads an ordinary novel module. A hint can suppress
//! unsupported controls, never authorize use of a supported capability.
use super::super::video::work_key;
use super::{
    DENIED, Grant, INVALID, STALE, SourceContext, WasmSourceSelection, host, is_valid_source_id,
};
use nextreader_source_host::{
    capabilities::Negotiation,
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
    let (grant, wasm) = Grant::snapshot(dir, selection)?;
    let (review, features) = host()
        .for_source(&grant.source_id)?
        .inspect_contract(&wasm, &SourceContext::new(grant.policy.clone()))
        .map_err(|_| INVALID)?;
    if review.manifest.id != grant.source_id || review.manifest.nsfw {
        return Err(DENIED.into());
    }
    let primary = grant.policy.approved_origins.first().ok_or(DENIED)?;
    approve_manifest_origins(&review.manifest.base_urls, std::slice::from_ref(primary))
        .map_err(|_| DENIED)?;
    let known = SourceFeatures::from_review(&review, &features);
    let supported = area.supported(&known);
    if let Some(mut slot) = pending {
        *slot = Some(known);
    }
    if !supported {
        return Ok(None);
    }
    Ok(Some(Snapshot {
        grant,
        wasm,
        review,
        features,
    }))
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
        let Snapshot {
            grant,
            wasm,
            features,
            ..
        } = snapshot;
        let work = work_key(book_url, &grant.policy.approved_origins).map_err(|_| DENIED)?;
        let metadata_only = features.enabled.iter().any(|f| f.id == "source.metadata");
        Ok(Some(Self {
            grant,
            wasm,
            work,
            metadata_only,
        }))
    }
}
