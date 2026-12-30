//! A bundle has one digest, many identities and no implicit default source.
//! Directory discovery always runs offline. The selected manifest must match
//! its directory row exactly before any routed operation can use a session.
use super::{
    ExecutionLimits, InstallationReview, MAX_GUEST_PAYLOAD, ManifestReview, Module, Negotiation,
    SourceContext, WasmSourceHost,
};
use crate::protocol::{SourceManifest, SourceRequest};
use crate::repository::{SOURCE_ID_MISMATCH, check_bundle_grants, is_valid_source_id};
use crate::{accounts, dependencies, discovery, media, preferences};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::mem::{size_of, size_of_val};
use std::sync::{Arc, Mutex};
use std::time::Instant;

const INVALID: &str = "source.invalid_response";
const REQUIRED: &str = "source.selection_required";
const UNSUPPORTED: &str = "source.unsupported";
const MAX_DIRECTORY: usize = 64 * 1024;
const MAX_VARIANTS: usize = 32;
const MAX_CACHED_REVIEW: usize = 16 * 1024;
const MAX_REVIEW_BYTES: usize = 64 * 1024;

type Contract = (ManifestReview, Negotiation);

struct CachedReview {
    contract: Contract,
    limits: ExecutionLimits,
    bytes: usize,
}

/// One verified digest. The bare command and every wrapped variant have
/// separate keys. Never retain profile settings or an active SourceContext.
#[derive(Default)]
pub(super) struct Declarations {
    directory: Option<(Arc<Directory>, ExecutionLimits)>,
    reviews: HashMap<String, CachedReview>,
    bytes: usize,
}

fn within(saved: &ExecutionLimits, current: &ExecutionLimits) -> bool {
    // Both invocations run without_session(), which forces zero requests.
    saved.max_memory_bytes <= current.max_memory_bytes
        && saved.max_fuel <= current.max_fuel
        && saved.deadline <= current.deadline
        && saved.max_response_bytes <= current.max_response_bytes
        && saved.max_redirects <= current.max_redirects
}

impl Declarations {
    fn remember(&mut self, key: &str, contract: &Contract, limits: &ExecutionLimits, wire: usize) {
        // The serialized size bounds string contents, but short strings
        // still need vector slots. Include those in the retention budget.
        let (review, features) = contract;
        let media = review
            .media
            .as_ref()
            .map_or(0, |ad| ad.kinds.len() + ad.capabilities.len());
        let bytes = wire
            + key.len()
            + size_of::<CachedReview>()
            + (review.manifest.base_urls.len() + media) * size_of::<String>()
            + size_of_val(review.page_actions.as_slice())
            + size_of_val(features.enabled.as_slice())
            + size_of_val(features.skipped.as_slice());
        let other = self.bytes - self.reviews.get(key).map_or(0, |old| old.bytes);
        if bytes > MAX_CACHED_REVIEW || bytes + other > MAX_REVIEW_BYTES {
            return;
        }
        self.reviews.insert(
            key.to_owned(),
            CachedReview {
                contract: contract.clone(),
                limits: limits.clone(),
                bytes,
            },
        );
        self.bytes = other + bytes;
    }
}

pub(super) enum Directory {
    Single(String),
    Bundle(Vec<SourceManifest>),
}

impl Directory {
    fn select(&self, id: &str) -> Result<Option<&SourceManifest>, String> {
        match self {
            Self::Single(only) if only == id => Ok(None),
            Self::Single(_) => Err(SOURCE_ID_MISMATCH.into()),
            Self::Bundle(rows) => rows
                .iter()
                .find(|row| row.id == id)
                .map(Some)
                .ok_or_else(|| SOURCE_ID_MISMATCH.into()),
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
    Wrapped {
        op: "variant",
        version: 1,
        source_id,
        request,
    }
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
                !media::label(raw, 4096)
                    || raw.contains(char::is_whitespace)
                    || raw.contains(['?', '#', '\\'])
                    || !url::Url::parse(raw).is_ok_and(|url| {
                        matches!(url.scheme(), "https" | "http")
                            && url.host().is_some()
                            && url.username().is_empty()
                            && url.password().is_none()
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
        Ok(Self {
            source_id: Some(Arc::from(id)),
            ..self.clone()
        })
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

    /// Validate each active declaration offline, in installation order.
    /// Errors pair the failing operation with the unchanged runtime failure.
    /// Callers may name the operation without publishing guest error text.
    pub fn installation_review(
        &self,
        wasm_bytes: &[u8],
    ) -> Result<InstallationReview, (&'static str, String)> {
        let manifest_error = |error| ("manifest", error);
        let closed = SourceContext::new(crate::policy::NetworkPolicy::strict(Vec::new()));
        let (digest, module) = self.compile_cached(wasm_bytes).map_err(manifest_error)?;
        let (review, features) = self
            .review(&module, &closed, Some(&digest))
            .map_err(manifest_error)?;
        let enabled = |id: &str| features.enabled.iter().any(|entry| entry.id == id);
        // Read static feeds once without a network or settings session. A
        // dynamic legacy declaration may be unavailable in the closed host.
        let listings = if features.extractor_only() {
            Some(Vec::new())
        } else {
            self.listings(wasm_bytes, &mut closed.without_session()).ok().filter(|rows| {
                let mut seen = HashSet::new();
                rows.len() <= 64 && rows.iter().all(|row| {
                    (1..=64).contains(&row.id.len()) && seen.insert(&row.id)
                        && row.id.bytes().all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
                        && !row.label.trim().is_empty() && row.label.len() <= 256
                        && !row.label.chars().any(|c| c.is_control() ||
                            matches!(c, '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
                })
            })
        };
        let ireader_ids = if enabled("source.ireader") {
            self.ireader_ids(&module, &digest, &closed)
                .map_err(|e| ("source.ireader", e))?
        } else {
            Vec::new()
        };
        let dependencies = if enabled(dependencies::ID) {
            self.dependency_rows(&module, &digest, &closed, &review.manifest.id)
                .map_err(|e| (dependencies::ID, e))?
        } else {
            Vec::new()
        };
        let settings = if enabled(preferences::ID) {
            self.schema(&module, &digest, &closed)
                .map_err(|e| (preferences::ID, e))?
        } else {
            None
        };
        let accounts = if enabled(accounts::ID) {
            self.accounts(wasm_bytes, &closed)
                .map_err(|e| (accounts::ID, e))?
        } else {
            Vec::new()
        };
        let discovery = if enabled(discovery::ID) {
            let response = self
                .discovery(
                    wasm_bytes,
                    &discovery::Request::schema(),
                    &mut closed.without_session(),
                )
                .map_err(|e| (discovery::ID, e))?;
            let discovery::Response::Schema(schema) = response else {
                return Err((discovery::ID, INVALID.into()));
            };
            Some(schema)
        } else {
            None
        };
        let bundled = self.source_id.is_some()
            && matches!(
                &*self
                    .directory(&module, Some(&digest), &closed)
                    .map_err(manifest_error)?,
                Directory::Bundle(_)
            );
        // Review the actual package labels even when the entry cannot be
        // browsed. A repository must match what the author shipped.
        let types = media::PackageTypes::read(&module).map_err(manifest_error)?;
        let supported_types = if features.extractor_only() {
            types.for_extractor(&review.manifest.id)
        } else {
            types.for_source(&review.manifest.id, review.media.as_ref())
        };
        Ok(InstallationReview {
            supported_types,
            listings,
            ireader_ids,
            review,
            features,
            settings,
            accounts,
            dependencies,
            discovery,
            bundled,
        })
    }

    fn ireader_ids(
        &self,
        module: &Module,
        digest: &str,
        ctx: &SourceContext,
    ) -> Result<Vec<i64>, String> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Aliases {
            kind: String,
            version: u32,
            ids: Vec<i64>,
        }
        let request = serde_json::json!({"op":"ireader","version":1});
        let bytes = self.invoke(
            module,
            &request,
            &mut ctx.without_session(),
            512,
            Some(digest),
        )?;
        let aliases: Aliases = serde_json::from_slice(&bytes).map_err(|_| INVALID)?;
        if aliases.kind != "ireader"
            || aliases.version != 1
            || !(1..=8).contains(&aliases.ids.len())
            || aliases
                .ids
                .iter()
                .enumerate()
                .any(|(i, id)| *id <= 0 || aliases.ids[..i].contains(id))
        {
            return Err(INVALID.into());
        }
        Ok(aliases.ids)
    }

    fn declarations(&self, digest: Option<&str>) -> Option<Arc<Mutex<Declarations>>> {
        Some(Arc::clone(
            &self.cache.lock().ok()?.get(digest?)?.declarations,
        ))
    }

    fn cached_directory(&self, digest: Option<&str>) -> Option<Arc<Directory>> {
        let cache = self.declarations(digest)?;
        let state = cache.lock().ok()?;
        state
            .directory
            .as_ref()
            .map(|(directory, _)| Arc::clone(directory))
    }

    fn with_declarations<T>(
        &self,
        digest: Option<&str>,
        ctx: &SourceContext,
        read: impl FnOnce(&mut Declarations) -> Result<T, String>,
    ) -> Result<T, String> {
        let started = Instant::now();
        ctx.check_alive(started)?;
        // Release the global lock before waiting on a digest. Only the
        // offline manifest and directory paths use this local lock, and
        // neither can recurse through session HTTP. Unbound modules and
        // evicted prepared instances never populate another module's entry.
        let shared = self.declarations(digest);
        let mut guard = shared.as_ref().and_then(|cache| cache.lock().ok());
        ctx.check_alive(started)?;
        let result = match guard.as_deref_mut() {
            Some(state) => read(state),
            None => read(&mut Declarations::default()),
        };
        ctx.check_alive(started)?;
        result
    }

    fn declaration(
        &self,
        module: &Module,
        ctx: &SourceContext,
        state: &mut Declarations,
        expected: Option<&SourceManifest>,
    ) -> Result<Contract, String> {
        let key = expected.map_or("", |row| row.id.as_str());
        if let Some(saved) = state.reviews.get(key)
            && within(&saved.limits, &ctx.limits)
        {
            return Ok(saved.contract.clone());
        }
        let mut closed = ctx.without_session();
        let bytes = if let Some(row) = expected {
            self.invoke_raw(
                module,
                &wrapped(&row.id, &SourceRequest::Manifest),
                &mut closed,
                MAX_GUEST_PAYLOAD,
                None,
            )?
        } else {
            self.invoke_raw(
                module,
                &SourceRequest::Manifest,
                &mut closed,
                MAX_GUEST_PAYLOAD,
                None,
            )?
        };
        let contract = media::decode_contract(&bytes)?;
        if expected.is_some_and(|row| row != &contract.0.manifest) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        if !is_valid_source_id(&contract.0.manifest.id) {
            return Err(INVALID.into());
        }
        state.remember(key, &contract, &closed.limits, bytes.len());
        Ok(contract)
    }

    fn directory(
        &self,
        module: &Module,
        digest: Option<&str>,
        ctx: &SourceContext,
    ) -> Result<Arc<Directory>, String> {
        self.with_declarations(digest, ctx, |state| {
            if let Some((directory, limits)) = &state.directory
                && within(limits, &ctx.limits)
            {
                return Ok(Arc::clone(directory));
            }
            let directory = match self.declaration(module, ctx, state, None) {
                Ok((review, _)) => Directory::Single(review.manifest.id),
                Err(error) if error == UNSUPPORTED => {
                    let command = serde_json::json!({ "op": "variants", "version": 1 });
                    let bytes = self
                        .invoke_raw(
                            module,
                            &command,
                            &mut ctx.without_session(),
                            MAX_DIRECTORY,
                            None,
                        )
                        .map_err(|e| {
                            if e == media::LIMIT {
                                "source.limit".to_owned()
                            } else {
                                e
                            }
                        })?;
                    decode(&bytes)?
                }
                Err(error) => return Err(error),
            };
            let directory = Arc::new(directory);
            state.directory = Some((Arc::clone(&directory), ctx.limits.clone()));
            Ok(directory)
        })
    }

    pub(super) fn review(
        &self,
        module: &Module,
        ctx: &SourceContext,
        digest: Option<&str>,
    ) -> Result<(ManifestReview, Negotiation), String> {
        let owner = ctx.http_cache.owner();
        if owner.is_some_and(|(id, sha)| {
            digest != Some(sha) || self.source_id.as_deref().is_some_and(|target| id != target)
        }) {
            return Err("source.stale".into());
        }
        let directory = self
            .source_id
            .as_ref()
            .map(|_| self.directory(module, digest, ctx))
            .transpose()?;
        let expected = match (&directory, self.source_id.as_deref()) {
            (Some(directory), Some(id)) => directory.select(id)?,
            _ => None,
        };
        if let Some(row) = expected {
            check_policy(row, ctx)?;
        }
        let result = self.with_declarations(digest, ctx, |state| {
            self.declaration(module, ctx, state, expected)
        });
        let (review, features) = match result {
            Err(error) if error == UNSUPPORTED && self.source_id.is_none() => {
                return Err(self.bare_error(module, digest, ctx));
            }
            reply => reply?,
        };
        if expected.is_some_and(|manifest| manifest != &review.manifest)
            || self
                .source_id
                .as_deref()
                .is_some_and(|id| id != review.manifest.id)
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
        if self
            .directory(module, digest, ctx)
            .is_ok_and(|d| matches!(&*d, Directory::Bundle(_)))
        {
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
        } else if self
            .cached_directory(digest)
            .is_some_and(|d| matches!(&*d, Directory::Bundle(_)))
        {
            return Err(REQUIRED.into());
        }
        self.invoke_raw(module, request, ctx, max_reply, digest)
    }
}
