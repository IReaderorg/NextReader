//! A bundle has one digest, many identities and no implicit default source.
//! Directory discovery always runs offline. The selected manifest must match
//! its directory row exactly before any routed operation can use a session.
use super::{MAX_GUEST_PAYLOAD, ManifestReview, Module, Negotiation, SourceContext, WasmSourceHost};
use crate::media;
use crate::protocol::{SourceManifest, SourceRequest};
use crate::repository::{SOURCE_ID_MISMATCH, check_bundle_grants, is_valid_source_id};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::sync::Arc;

const INVALID: &str = "source.invalid_response";
const REQUIRED: &str = "source.selection_required";
const UNSUPPORTED: &str = "source.unsupported";
const MAX_DIRECTORY: usize = 64 * 1024;
const MAX_VARIANTS: usize = 32;

pub(super) enum Directory {
    Single(String),
    Bundle(Vec<SourceManifest>),
}

impl Directory {
    fn select(&self, id: &str) -> Result<Option<&SourceManifest>, String> {
        match self {
            Self::Single(only) if only == id => Ok(None),
            Self::Single(_) => Err(SOURCE_ID_MISMATCH.into()),
            Self::Bundle(rows) => rows.iter().find(|row| row.id == id)
                .map(Some).ok_or_else(|| SOURCE_ID_MISMATCH.into()),
        }
    }
}

#[derive(Serialize)]
struct Wrapped<'a, T> {
    op: &'static str,
    version: u32,
    source_id: &'a str,
    request: &'a T,
}

fn wrapped<'a, T>(source_id: &'a str, request: &'a T) -> Wrapped<'a, T> {
    Wrapped { op: "variant", version: 1, source_id, request }
}

fn check_policy(manifest: &SourceManifest, ctx: &SourceContext) -> Result<(), String> {
    // An empty policy is used for discovery and offline manifest review.
    // The guest cannot add any of its declared URLs to that policy.
    if ctx.policy.approved_origins.is_empty() {
        return Ok(());
    }
    check_bundle_grants(
        &manifest.base_urls,
        &ctx.policy.approved_origins,
        ctx.policy.allow_loopback,
    )
}

fn decode(bytes: &[u8]) -> Result<Directory, String> {
    #[derive(Deserialize)]
    struct Object(#[serde(deserialize_with = "crate::media::object")] Envelope);
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Envelope {
        kind: String,
        version: u32,
        sources: Vec<Row>,
    }
    #[derive(Deserialize)]
    struct Row(#[serde(deserialize_with = "crate::media::object")] SourceManifest);
    let Object(reply) = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if reply.kind != "variants" || reply.version != 1 {
        return Err(UNSUPPORTED.into());
    }
    if !(1..=MAX_VARIANTS).contains(&reply.sources.len()) {
        return Err("source.limit".into());
    }
    let mut ids = HashSet::new();
    let mut sources = Vec::with_capacity(reply.sources.len());
    for Row(row) in reply.sources {
        if !is_valid_source_id(&row.id)
            || !row.id.starts_with(|c: char| c.is_ascii_alphanumeric())
            || !ids.insert(row.id.to_ascii_lowercase())
            || !media::label(&row.name, 120)
            || !media::label(&row.lang, 64)
            || row.version == 0
            || row.description.len() > 4096
            || row.base_urls.len() > 32
            || row.base_urls.iter().any(|raw| {
                !media::label(raw, 4096) || raw.contains(char::is_whitespace)
                    || raw.contains(['?', '#', '\\'])
                    || !url::Url::parse(raw).is_ok_and(|url| {
                        matches!(url.scheme(), "https" | "http") && url.host().is_some()
                            && url.username().is_empty() && url.password().is_none()
                    })
            })
        {
            return Err(INVALID.into());
        }
        sources.push(row);
    }
    sources.sort_unstable_by(|a, b| a.id.cmp(&b.id));
    Ok(Directory::Bundle(sources))
}

impl WasmSourceHost {
    /// Pin the exact source chosen by the app or installer. A scoped handle
    /// cannot be redirected into a sibling, including one in the same file.
    pub fn for_source(&self, id: &str) -> Result<Self, String> {
        if !is_valid_source_id(id) || self.source_id.as_deref().is_some_and(|pinned| pinned != id) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        Ok(Self { source_id: Some(Arc::from(id)), ..self.clone() })
    }

    /// Empty for a regular ABI 1 module. Inspect each candidate's negotiated
    /// contract on its own pinned handle before enabling the installation.
    pub fn inspect_variants(
        &self,
        wasm_bytes: &[u8],
        ctx: &SourceContext,
    ) -> Result<Vec<SourceManifest>, String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        match self.directory(&module, Some(&digest), ctx)?.as_ref() {
            Directory::Single(_) => Ok(Vec::new()),
            Directory::Bundle(rows) => Ok(rows.clone()),
        }
    }

    pub(crate) fn installation_manifest(&self, wasm_bytes: &[u8]) -> Result<(SourceManifest, bool), String> {
        let closed = SourceContext::new(crate::policy::NetworkPolicy::strict(Vec::new()));
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        let (review, contract) = self.review(&module, &closed, Some(&digest))?;
        if contract.enabled.iter().any(|c| c.id == crate::preferences::ID) {
            self.schema(&module, &digest, &closed)?;
        }
        if contract.enabled.iter().any(|entry| entry.id == crate::accounts::ID) {
            self.accounts(wasm_bytes, &closed)?;
        }
        if contract.enabled.iter().any(|entry| entry.id == crate::discovery::ID) {
            self.discovery(wasm_bytes, &crate::discovery::Request::schema(), &mut closed.without_session())?;
        }
        let bundled = self.source_id.is_some()
            && matches!(&*self.directory(&module, Some(&digest), &closed)?, Directory::Bundle(_));
        Ok((review.manifest, bundled))
    }

    fn cached_directory(&self, digest: Option<&str>) -> Option<Arc<Directory>> {
        self.cache.lock().ok()?.get(digest?)?.directory.clone()
    }

    fn directory(
        &self,
        module: &Module,
        digest: Option<&str>,
        ctx: &SourceContext,
    ) -> Result<Arc<Directory>, String> {
        if let Some(directory) = self.cached_directory(digest) {
            return Ok(directory);
        }
        let bytes = self.invoke_raw(
            module, &SourceRequest::Manifest, &mut ctx.without_session(), MAX_GUEST_PAYLOAD, None,
        )?;
        let directory = match media::decode_contract(&bytes) {
            Ok((review, _)) if is_valid_source_id(&review.manifest.id) => {
                Directory::Single(review.manifest.id)
            }
            Ok(_) => return Err(INVALID.into()),
            Err(error) if error == UNSUPPORTED => {
                let command = serde_json::json!({ "op": "variants", "version": 1 });
                let bytes = self.invoke_raw(
                    module, &command, &mut ctx.without_session(), MAX_DIRECTORY, None,
                ).map_err(|e| if e == media::LIMIT { "source.limit".to_owned() } else { e })?;
                decode(&bytes)?
            }
            Err(error) => return Err(error),
        };
        let directory = Arc::new(directory);
        if let Some(key) = digest
            && let Ok(mut cache) = self.cache.lock()
            && let Some(row) = cache.get_mut(key)
        {
            row.directory = Some(Arc::clone(&directory));
        }
        Ok(directory)
    }

    pub(super) fn review(
        &self,
        module: &Module,
        ctx: &SourceContext,
        digest: Option<&str>,
    ) -> Result<(ManifestReview, Negotiation), String> {
        let owner = ctx.http_cache.owner();
        if owner.is_some_and(|(id, sha)| digest != Some(sha)
            || self.source_id.as_deref().is_some_and(|target| id != target))
        {
            return Err("source.stale".into());
        }
        let directory = self.source_id.as_ref()
            .map(|_| self.directory(module, digest, ctx)).transpose()?;
        let expected = match (&directory, self.source_id.as_deref()) {
            (Some(directory), Some(id)) => directory.select(id)?,
            _ => None,
        };
        let mut closed = ctx.without_session();
        let bytes = if let Some(row) = expected {
            check_policy(row, ctx)?;
            self.invoke_raw(module, &wrapped(&row.id, &SourceRequest::Manifest), &mut closed, MAX_GUEST_PAYLOAD, None)?
        } else {
            self.invoke_raw(module, &SourceRequest::Manifest, &mut closed, MAX_GUEST_PAYLOAD, None)?
        };
        let (review, features) = match media::decode_contract(&bytes) {
            Err(error) if error == UNSUPPORTED && self.source_id.is_none() => {
                return Err(self.bare_error(module, digest, ctx));
            }
            reply => reply?,
        };
        if expected.is_some_and(|manifest| manifest != &review.manifest)
            || self.source_id.as_deref().is_some_and(|id| id != review.manifest.id)
            || owner.is_some_and(|(id, _)| id != review.manifest.id)
        {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        self.remember_http_contract(digest, &review, &features)?;
        Ok((review, features))
    }

    pub(super) fn bare_error(
        &self,
        module: &Module,
        digest: Option<&str>,
        ctx: &SourceContext,
    ) -> String {
        if self.directory(module, digest, ctx).is_ok_and(|d| matches!(&*d, Directory::Bundle(_))) {
            REQUIRED.into()
        } else {
            UNSUPPORTED.into()
        }
    }

    pub(super) fn invoke(
        &self,
        module: &Module,
        request: &impl Serialize,
        ctx: &mut SourceContext,
        max_reply: usize,
        digest: Option<&str>,
    ) -> Result<Vec<u8>, String> {
        if let Some(id) = self.source_id.as_deref() {
            let directory = self.directory(module, digest, ctx)?;
            if let Some(candidate) = directory.select(id)? {
                check_policy(candidate, ctx)?;
                if self.cached_contract(digest).is_none() {
                    self.review(module, ctx, digest)?;
                }
                return self.invoke_raw(module, &wrapped(id, request), ctx, max_reply, digest);
            }
        } else if self.cached_directory(digest).is_some_and(|d| matches!(&*d, Directory::Bundle(_))) {
            return Err(REQUIRED.into());
        }
        self.invoke_raw(module, request, ctx, max_reply, digest)
    }
}
