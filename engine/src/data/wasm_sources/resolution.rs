//! Authority for an offline publication description. A provider and any
//! selected extractor keep different grants, revisions and settings.
pub(super) mod book;

use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmSourceSelection, host, is_valid_source_id,
    map_installed,
    playback_services::{self, Service},
    source_guard, validate_public_https_url,
};
use omnira_source_host::{content, repository::approve_manifest_origins, runtime::PlaybackAccess};
use omnira_source_sdk::protocol::ABI_VERSION;

use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

const DENIED: &str = "source.permission";
const STALE: &str = "source.stale";
const INVALID: &str = "source.invalid_response";

enum Playback {
    Disabled,
    Index {
        services: Vec<Service>,
        providers: bool,
    },
    Selected(Service),
    Provider {
        title: Option<String>,
    },
    Media,
}

/// Retain the approved installation fingerprint, never its cookie jar or ordinary settings.
pub(super) struct Grant {
    installer: SourceInstaller,
    pub profile: String,
    pub source_id: String,
    pub policy: NetworkPolicy,
    pub revision: String,
    adult: bool,
    digest: String,
    primary: String,
    playback: Playback,
}

impl Grant {
    pub fn snapshot(dir: &str, selected: &WasmSourceSelection) -> Result<(Self, Vec<u8>), String> {
        Self::reader_snapshot(dir, selected, false)
    }

    // Only the explicitly selected chapter can carry the reader's current
    // adult-content consent. Catalog probes and extractors remain restricted.
    pub(super) fn reader_snapshot(
        dir: &str,
        selected: &WasmSourceSelection,
        adult_consent: bool,
    ) -> Result<(Self, Vec<u8>), String> {
        let _guard = source_guard();
        let grant = Self::approved(dir, selected, adult_consent)?;
        let bytes = grant
            .installer
            .read_wasm(&grant.source_id)
            .map_err(|_| STALE)?;
        Ok((grant, bytes))
    }

    pub fn authority(dir: &str, selected: &WasmSourceSelection) -> Result<Self, String> {
        let _guard = source_guard();
        Self::approved(dir, selected, false)
    }

    fn approved(
        dir: &str,
        selected: &WasmSourceSelection,
        adult_consent: bool,
    ) -> Result<Self, String> {
        let installer = SourceInstaller::new(dir);
        let row = installer
            .installed_source_bounded(&selected.source_id, 8 * 1024 * 1024)
            .map_err(|_| STALE)?
            .filter(|row| {
                row.enabled
                    && row.abi == ABI_VERSION
                    && row.sha256 == selected.expected_sha256
                    && row.approved_origins == selected.expected_origins
                    && row.cover_origins == selected.expected_cover_origins
            })
            .ok_or(STALE)?;
        if row.nsfw != adult_consent {
            return Err(DENIED.into());
        }
        let primary = row.approved_origins.first().ok_or(DENIED)?;
        // Reuse the read-only request fingerprint. It binds profile, grants,
        // binary digest and session generation without making a network call.
        let revision = installer
            .webview_revision(&row.id, primary)
            .map_err(|_| STALE)?;
        Ok(Self {
            installer,
            profile: dir.to_owned(),
            adult: row.nsfw,
            source_id: row.id,
            digest: row.sha256,
            primary: primary.clone(),
            playback: Playback::Disabled,
            policy: NetworkPolicy::strict(row.approved_origins),
            revision,
        })
    }

    /// Only negotiated video installations can contribute reader-owned service
    /// settings. Hold the source guard while joining them to this snapshot.
    fn attach_services(
        &mut self,
        selection: &WasmSourceSelection,
        providers: bool,
    ) -> Result<(), String> {
        let guard = source_guard();
        self.current_guarded(&guard)?;
        // inspect_reader has already loaded and negotiated this exact WASM.
        // Do not reopen it or execute guest code while holding the settings lock.
        let data = self
            .installer
            .checked_settings(&self.source_id)
            .map_err(|_| STALE)?;
        self.playback = Playback::Index {
            services: playback_services::configured(&data, &self.profile, selection),
            providers,
        };
        Ok(())
    }

    pub fn is_playback_service(&self) -> bool {
        matches!(&self.playback, Playback::Selected(_))
    }

    pub fn allows_playback_listings(&self) -> bool {
        matches!(&self.playback, Playback::Index { .. })
    }

    pub fn allows_playback_providers(&self) -> bool {
        matches!(
            &self.playback,
            Playback::Index {
                providers: true,
                ..
            }
        )
    }

    pub fn is_playback_provider(&self) -> bool {
        matches!(&self.playback, Playback::Provider { .. } | Playback::Media)
    }

    /// Discard the provider's lookup scope before handing off a single
    /// rendition. Opening it still requires the player's exact host consent.
    pub fn bind_playback_media(&mut self, raw: &str) -> Result<(), String> {
        if matches!(&self.playback, Playback::Provider { .. }) {
            let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
            let site = NetworkPolicy::reviewable_origin(&url).map_err(|_| DENIED)?;
            self.policy = NetworkPolicy::strict(vec![site]);
            self.playback = Playback::Media;
        }
        Ok(())
    }

    /// Keep a second, narrower grant for a selected service. Its network
    /// policy is separate from the catalog, but revocation still follows the
    /// original grant, module and reviewed settings in this profile.
    pub fn playback_service(
        &self,
        handle: &str,
        index: Option<&content::Work>,
    ) -> Result<Option<Self>, String> {
        let Playback::Index {
            services,
            providers,
        } = &self.playback
        else {
            return Ok(None);
        };
        let (playback, origins) = if *providers && handle.starts_with("links.v1.builtin.") {
            // Only the fingerprinted, reader-approved online catalog may
            // propose a resolver. A standalone offline response never can.
            let (site, title) = playback_services::provider(index.ok_or(DENIED)?, handle)?;
            (Playback::Provider { title }, vec![site])
        } else if let Some(target) = handle.strip_prefix("links.v1.svc.") {
            let slot = match target.split_once('.') {
                Some(("1", _)) => 1,
                Some(("2", _)) => 2,
                _ => return Err(DENIED.into()),
            };
            let service = services.iter().find(|s| s.slot == slot).ok_or(DENIED)?;
            let mut origins = vec![service.origin.clone()];
            origins.extend_from_slice(&service.media);
            (Playback::Selected(service.clone()), origins)
        } else {
            return Ok(None);
        };
        Ok(Some(Self {
            installer: SourceInstaller::new(&self.profile),
            profile: self.profile.clone(),
            source_id: self.source_id.clone(),
            policy: NetworkPolicy::strict(origins),
            revision: self.revision.clone(),
            adult: self.adult,
            digest: self.digest.clone(),
            primary: self.primary.clone(),
            playback,
        }))
    }

    /// Only call after a user has approved all origins on this exact grant.
    /// Resolvers are anonymous. No catalog credentials or settings flow from
    /// a metadata provider to an extractor, or back into the playback session.
    pub fn selected_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
    ) -> Result<content::Response, String> {
        self.resolve_page(wasm, request, cancelled, false)
    }

    pub fn playback_index_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
    ) -> Result<content::Response, String> {
        self.resolve_page(wasm, request, cancelled, true)
    }

    fn resolve_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
        playback_index: bool,
    ) -> Result<content::Response, String> {
        self.current()?;
        let runtime = host().for_source(&self.source_id)?;
        let mut ctx =
            SourceContext::for_resolution(self.policy.clone(), cancelled, Default::default());
        let (review, features) = runtime.inspect_contract(wasm, &ctx)?;
        if review.manifest.id != self.source_id || review.manifest.nsfw != self.adult {
            return Err(DENIED.into());
        }
        let online = features
            .enabled
            .iter()
            .any(|entry| entry.id == content::RESOLVE_ID && entry.version == content::VERSION);
        let started = std::time::Instant::now();
        let result = match (&self.playback, playback_index) {
            (Playback::Index { services, .. }, true) if !services.is_empty() => {
                let names: Vec<_> = services
                    .iter()
                    .map(|s| (s.slot, s.origin.as_str()))
                    .collect();
                runtime.resolve_playback_service(wasm, request, &ctx, PlaybackAccess::Index(&names))
            }
            (Playback::Selected(service), false) => runtime.resolve_playback_service(
                wasm,
                request,
                &ctx,
                PlaybackAccess::Selected {
                    slot: service.slot,
                    manifest: &service.manifest,
                },
            ),
            (Playback::Provider { title }, false) => runtime.resolve_playback_service(
                wasm,
                request,
                &ctx,
                PlaybackAccess::Provider {
                    title: title.as_deref(),
                },
            ),
            (Playback::Selected(_) | Playback::Provider { .. }, true) | (Playback::Media, _) => {
                Err(DENIED.into())
            }
            (_, true) => runtime.resolve_playback_index(wasm, request, &mut ctx),
            (_, false) if online => runtime.resolve_content(wasm, request, &mut ctx),
            (_, false) => runtime.content(wasm, request, &ctx),
        };
        if ctx.cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        self.current()?;
        if online {
            self.record(
                "source_resolve",
                result.as_ref().err().map(String::as_str),
                started.elapsed(),
            );
        }
        result
    }

    pub fn record(&self, operation: &str, error: Option<&str>, elapsed: Duration) {
        super::health::record(
            &self.profile,
            &self.source_id,
            &self.digest,
            operation,
            error,
            elapsed,
        );
    }

    pub fn current(&self) -> Result<(), String> {
        self.current_guarded(&source_guard())
    }

    pub fn current_guarded(
        &self,
        _held: &std::sync::RwLockReadGuard<'_, ()>,
    ) -> Result<(), String> {
        let now = self
            .installer
            .webview_revision(&self.source_id, &self.primary)
            .map_err(|_| STALE)?;
        if now != self.revision {
            return Err(STALE.into());
        }
        Ok(())
    }
}

#[test]
fn selected_provider_never_inherits_catalog_or_grants_a_second_media_host() {
    use super::{browser_tests::fixture, install_from_bytes, uninstall_source};
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let catalog = "https://fixture.example.test";
    let resolver = "https://resolver.example.test";
    let media = "https://video.example.test";
    let row =
        install_from_bytes(dir, &fixture(), vec![catalog.into()], vec![]).expect("install fixture");
    let selection = WasmSourceSelection::from(&row);
    let mut owner = Grant::authority(dir, &selection).expect("catalog grant");
    let handle = "links.v1.builtin.example.movie.tt9";
    let mut work = content::Work::default();
    work.metadata.insert(
        "omnira.playback.provider.example".into(),
        content::MetadataValue {
            version: 1,
            values: [("origin".into(), resolver.into())].into(),
        },
    );
    // A legacy installation's opaque link keeps its old interpretation.
    owner
        .attach_services(&selection, false)
        .expect("legacy services");
    assert!(
        owner
            .playback_service(handle, Some(&work))
            .expect("legacy playback lookup")
            .is_none()
    );
    owner
        .attach_services(&selection, true)
        .expect("provider services");
    assert!(owner.playback_service(handle, None).is_err());
    let mut chosen = owner
        .playback_service(handle, Some(&work))
        .expect("provider lookup")
        .expect("selected provider");
    assert!(chosen.policy.validate_cached_response(catalog, "").is_err());
    assert!(chosen.policy.validate_cached_response(resolver, "").is_ok());
    assert!(chosen.policy.validate_cached_response(media, "").is_err());
    assert!(
        chosen
            .bind_playback_media("https://127.0.0.1/main.mp4")
            .is_err()
    );
    chosen
        .bind_playback_media(&format!("{media}/main.mp4"))
        .expect("bind reviewed media origin");
    assert!(chosen.policy.validate_cached_response(media, "").is_ok());
    assert!(
        chosen
            .policy
            .validate_cached_response(resolver, "")
            .is_err()
    );
    assert!(
        chosen
            .policy
            .validate_cached_response("https://cc.example.test/sub.vtt", "")
            .is_err()
    );
    assert!(owner.policy.validate_cached_response(media, "").is_err());
    assert!(owner.policy.validate_cached_response(resolver, "").is_err());
    uninstall_source(dir, &row.id).expect("uninstall fixture");
    assert!(chosen.current().is_err());
}

pub(super) struct Extraction {
    pub grant: Grant,
    wasm: Vec<u8>,
    pub network: bool,
    key: String,
}

impl Extraction {
    /// References carry an opaque asset key only. They are never interpreted
    /// as a URL and cannot provide headers, settings or credentials.
    pub fn grant_for_reference(
        dir: &str,
        owner: &Grant,
        reference: Option<&str>,
    ) -> Result<Option<(Grant, Vec<u8>, String)>, String> {
        let Some(reference) = reference.and_then(|s| s.strip_prefix("extract/")) else {
            return Ok(None);
        };
        let (id, key) = reference.split_once('/').ok_or(INVALID)?;
        if id == owner.source_id || !is_valid_source_id(id) || !content::valid_extractor_key(key) {
            return Err(INVALID.into());
        }
        let current = {
            let _guard = source_guard();
            SourceInstaller::new(dir)
                .installed_source_bounded(id, 8 * 1024 * 1024)
                .map_err(|_| STALE)?
                .filter(|m| m.enabled && !m.nsfw)
                .map(map_installed)
                .ok_or("source.unavailable")?
        };
        let (grant, wasm) = Grant::snapshot(dir, &WasmSourceSelection::from(&current))?;
        Ok(Some((grant, wasm, key.to_owned())))
    }

    pub fn from_reference(
        dir: &str,
        owner: &Grant,
        reference: Option<&str>,
    ) -> Result<Option<Self>, String> {
        let Some((grant, wasm, key)) = Self::grant_for_reference(dir, owner, reference)? else {
            return Ok(None);
        };
        let id = grant.source_id.as_str();
        let ctx = SourceContext::new(grant.policy.clone());
        let (review, features) = host().for_source(id)?.inspect_contract(&wasm, &ctx)?;
        if review.manifest.id != id
            || review.manifest.nsfw
            || !features
                .enabled
                .iter()
                .any(|e| e.id == "source.extractor" && e.version == 1)
        {
            return Err(DENIED.into());
        }
        approve_manifest_origins(
            &review.manifest.base_urls,
            &grant.policy.approved_origins[..1],
        )
        .map_err(|_| DENIED)?;
        owner.current()?;
        grant.current()?;
        let network = features
            .enabled
            .iter()
            .any(|entry| entry.id == content::RESOLVE_ID && entry.version == content::VERSION);
        Ok(Some(Self {
            grant,
            wasm,
            key,
            network,
        }))
    }

    /// The caller can stop between pages, or retain previously emitted pages
    /// after a partial failure. Only this extractor's host can validate its URLs.
    pub fn page(&self, cursor: Option<String>) -> Result<content::Response, String> {
        if self.network {
            return Err(DENIED.into());
        }
        self.selected_page(cursor, Arc::new(AtomicBool::new(false)))
    }

    pub fn selected_page(
        &self,
        cursor: Option<String>,
        cancelled: Arc<AtomicBool>,
    ) -> Result<content::Response, String> {
        let result = self.grant.selected_page(
            &self.wasm,
            &content::Request {
                work_key: self.key.clone(),
                cursor,
                ..Default::default()
            },
            cancelled,
        )?;
        for track in result
            .work
            .parts
            .iter()
            .flat_map(|p| &p.segments)
            .flat_map(|s| &s.tracks)
        {
            if track.deferred_key.is_some() {
                // A selected extension may not silently chain another installation.
                return Err(DENIED.into());
            }
        }
        self.grant.current()?;
        Ok(result)
    }
}
