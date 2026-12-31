//! Authority for an offline publication description. A provider and any
//! selected extractor keep different grants, revisions and settings.
pub(super) mod book;
mod extractor;

use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmSourceSelection, host, is_valid_source_id,
    map_installed,
    playback_services::{self, Service},
    source_guard, validate_public_https_url,
};
use omnira_source_host::{
    content,
    repository::approve_manifest_origins,
    runtime::{PlaybackAccess, PlaybackIndexSnapshot, PlaybackSession},
};
use omnira_source_sdk::{
    content::{PlaybackContext, PlaybackExchange},
    protocol::ABI_VERSION,
};

use std::{
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const DENIED: &str = "source.permission";
const STALE: &str = "source.stale";
const INVALID: &str = "source.invalid_response";

enum Playback {
    Disabled,
    Delegated(Box<Grant>),
    Index {
        services: Vec<Service>,
        switches: std::collections::BTreeMap<String, String>,
        providers: bool,
        context: bool,
        exchange: bool,
    },
    Selected(Service),
    Provider {
        handle: String,
        title: Option<String>,
        options: Option<PlaybackContext>,
        exchange: Option<Box<PlaybackExchange>>,
        session: OnceLock<PlaybackSession>,
    },
    Media(Option<PlaybackSession>),
}

/// Retain the approved installation fingerprint, never its cookie jar or ordinary settings.
pub(super) struct Grant {
    installer: SourceInstaller,
    pub profile: String,
    pub source_id: String,
    pub policy: NetworkPolicy,
    pub revision: String,
    pub selection_revision: String,
    adult: bool,
    digest: String,
    primary: String,
    playback: Playback,
    extractor: Option<Box<extractor::Scope>>,
    public_extractor: bool,
}

// The host starts a relative timer at invocation. Charge registry, manifest
// and consent preparation to the same absolute cutoff as the preceding hops.
fn cap_resolution(
    ctx: &mut SourceContext,
    deadline: Option<Instant>,
    now: Instant,
) -> Result<(), String> {
    let Some(end) = deadline else { return Ok(()) };
    if ctx.cancelled.load(Ordering::Acquire) {
        return Err("source.cancelled".into());
    }
    ctx.limits.deadline = ctx.limits.deadline.min(end.saturating_duration_since(now));
    if ctx.limits.deadline.is_zero() {
        return Err("source.timeout".into());
    }
    Ok(())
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
        let (revision, selection_revision) = installer
            .media_revisions(&row.id, primary, &row.sha256)
            .map_err(|_| STALE)?;
        Ok(Self {
            installer,
            profile: dir.to_owned(),
            adult: row.nsfw,
            source_id: row.id,
            digest: row.sha256,
            primary: primary.clone(),
            playback: Playback::Disabled,
            extractor: None,
            public_extractor: false,
            policy: NetworkPolicy::strict(row.approved_origins)
                .with_allow_public_https(!cfg!(test)),
            revision,
            selection_revision,
        })
    }

    /// Only negotiated video installations can contribute reader-owned service
    /// settings. Hold the source guard while joining them to this snapshot.
    fn attach_services(
        &mut self,
        selection: &WasmSourceSelection,
        schema: Option<&omnira_source_host::preferences::Schema>,
        providers: bool,
        context: bool,
        exchange: bool,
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
            switches: schema
                .map(|s| s.playback_switches(&data))
                .unwrap_or_default(),
            providers,
            context,
            exchange,
        };
        Ok(())
    }

    pub fn is_playback_service(&self) -> bool {
        matches!(&self.playback, Playback::Selected(_))
    }

    /// Only media destinations the reader reviewed for the selected
    /// account service. The catalog and other services are deliberately absent.
    pub fn reviewed_media_sites(&self) -> &[String] {
        match &self.playback {
            Playback::Selected(service) => &service.media,
            _ => &[],
        }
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

    pub fn can_propose_media(&self) -> bool {
        self.public_extractor
            || matches!(
                &self.playback,
                Playback::Provider { .. } | Playback::Media(_)
            )
    }

    /// A media ticket for one public destination, after the provider's
    /// lookup grant has been discarded. Never inherit its session here.
    pub(super) fn anonymous_media_for(&self, owner: &Self, site: &str) -> bool {
        matches!(self.playback, Playback::Media(None))
            && self.profile == owner.profile
            && self.source_id == owner.source_id
            && self.revision == owner.revision
            && self.policy.approved_origins == [site]
    }

    pub fn playback_session(&self) -> Option<&PlaybackSession> {
        if let Some(scope) = &self.extractor {
            return scope.session.get();
        }
        match &self.playback {
            Playback::Provider { session, .. } => session.get(),
            Playback::Media(session) => session.as_ref(),
            _ => None,
        }
    }

    /// The resolver cache is keyed by profile, approval, provider, installation
    /// revision and exact choice. Never rebuild a cookie jar from guest data.
    pub fn restore_playback(&self, saved: Option<PlaybackSession>) -> Result<(), String> {
        if let Some(scope) = &self.extractor {
            return scope.restore(self, saved.ok_or("video.expired")?);
        }
        match (&self.playback, saved) {
            (
                Playback::Provider {
                    handle,
                    options: Some(_),
                    session,
                    ..
                },
                Some(previous),
            ) if self.policy.approved_origins.first().is_some_and(|site| {
                previous.authorizes(&self.source_id, &self.digest, handle, site)
            }) =>
            {
                session.set(previous).map_err(|_| STALE.to_string())
            }
            (
                Playback::Provider {
                    options: Some(_), ..
                },
                _,
            )
            | (_, Some(_)) => Err("video.expired".into()),
            (_, None) => Ok(()),
        }
    }

    /// Discard the provider's lookup scope before handing off a single
    /// rendition. Opening it still requires the player's exact host consent.
    pub fn bind_playback_media(&mut self, raw: &str) -> Result<(), String> {
        if self.public_extractor {
            // Only the final, selected ticket gets this destination. Keep
            // the delegated parent intact so revocation still propagates.
            if self.policy.validate_cached_response(raw, "").is_err() {
                let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
                let site = NetworkPolicy::reviewable_origin(&url).map_err(|_| DENIED)?;
                self.policy = NetworkPolicy::strict(vec![site])
                    .with_allow_public_https(!cfg!(test));
            }
        } else if matches!(&self.playback, Playback::Provider { .. }) {
            let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
            let site = NetworkPolicy::reviewable_origin(&url).map_err(|_| DENIED)?;
            self.policy = NetworkPolicy::strict(vec![site])
                .with_allow_public_https(!cfg!(test));
            self.playback = Playback::Media(self.playback_session().cloned());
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
            context,
            exchange,
            ..
        } = &self.playback
        else {
            return Ok(None);
        };
        let (playback, origins) = if *providers && handle.starts_with("links.v1.builtin.") {
            // Only the fingerprinted, reader-approved online catalog may
            // propose a resolver. A standalone offline response never can.
            let work = index.ok_or(DENIED)?;
            let (site, title) = playback_services::provider(work, handle)?;
            let key = content::playback_provider_key(handle).ok_or(DENIED)?;
            let service = work
                .metadata
                .get(&PlaybackExchange::key(key))
                .map(|entry| {
                    if !*exchange || !*context || entry.version != 1 {
                        return Err(DENIED);
                    }
                    PlaybackExchange::parse(&entry.values)
                        .map(Box::new)
                        .map_err(|_| DENIED)
                })
                .transpose()?;
            let options = work
                .metadata
                .get(&PlaybackContext::key(key))
                .filter(|entry| *context && entry.version == 1)
                .map(|entry| PlaybackContext::parse(&entry.values).map_err(|_| DENIED))
                .transpose()?
                .or_else(|| service.as_ref().map(|_| PlaybackContext::default()));
            (
                Playback::Provider {
                    handle: handle.to_owned(),
                    title,
                    options,
                    exchange: service,
                    session: OnceLock::new(),
                },
                vec![site],
            )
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
            policy: NetworkPolicy::strict(origins).with_allow_public_https(!cfg!(test)),
            revision: self.revision.clone(),
            selection_revision: self.selection_revision.clone(),
            adult: self.adult,
            digest: self.digest.clone(),
            primary: self.primary.clone(),
            playback,
            extractor: None,
            public_extractor: false,
        }))
    }

    /// Only call after a user has approved all origins on this exact grant.
    /// Catalog credentials and settings never flow to an extractor. A
    /// temporary resolver session always starts empty.
    pub fn selected_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
    ) -> Result<content::Response, String> {
        self.resolve_page(wasm, request, cancelled, None, None, None)
    }

    pub fn selected_illustrated_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
        index_hint: Option<&str>,
    ) -> Result<content::Response, String> {
        self.resolve_page(wasm, request, cancelled, None, None, index_hint)
    }

    pub(super) fn selected_page_until(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
        deadline: Instant,
    ) -> Result<content::Response, String> {
        self.resolve_page(wasm, request, cancelled, None, Some(deadline), None)
    }

    pub fn playback_index_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
        snapshot: &mut PlaybackIndexSnapshot,
        deadline: Instant,
    ) -> Result<content::Response, String> {
        self.resolve_page(
            wasm,
            request,
            cancelled,
            Some(snapshot),
            Some(deadline),
            None,
        )
    }

    fn resolve_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        cancelled: Arc<AtomicBool>,
        playback_index: Option<&mut PlaybackIndexSnapshot>,
        deadline: Option<Instant>,
        index_hint: Option<&str>,
    ) -> Result<content::Response, String> {
        self.current()?;
        let runtime = host().for_source(&self.source_id)?;
        let mut ctx =
            SourceContext::for_resolution(self.policy.clone(), cancelled, Default::default());
        cap_resolution(&mut ctx, deadline, Instant::now())?;
        let (review, features) = runtime.inspect_contract(wasm, &ctx)?;
        if review.manifest.id != self.source_id || review.manifest.nsfw != self.adult {
            return Err(DENIED.into());
        }
        let online = features
            .enabled
            .iter()
            .any(|entry| entry.id == content::RESOLVE_ID && entry.version == content::VERSION);
        if let Some(cursor) = index_hint
            && request.part_key.is_some()
            && omnira_source_host::capabilities::illustrated_index_hint(cursor)
        {
            ctx.settings.insert(
                omnira_source_host::capabilities::ILLUSTRATED_CURSOR.to_owned(),
                cursor.to_owned(),
            );
        }
        let started = Instant::now();
        cap_resolution(&mut ctx, deadline, started)?;
        let result = match (&self.playback, playback_index) {
            (_, None) if self.extractor.is_some() => {
                let scope = self.extractor.as_ref().ok_or(DENIED)?;
                let session = scope.session_for(self, &request.work_key)?;
                cap_resolution(&mut ctx, deadline, Instant::now())?;
                runtime.resolve_playback_extractor(wasm, request, &ctx, session)
            }
            (
                Playback::Index {
                    services, switches, ..
                },
                Some(snapshot),
            ) => {
                ctx.settings.clone_from(switches);
                let names: Vec<_> = services
                    .iter()
                    .map(|s| (s.slot, s.origin.as_str()))
                    .collect();
                runtime.resolve_index_page(wasm, request, &mut ctx, &names, snapshot)
            }
            (Playback::Selected(service), None) => runtime.resolve_playback_service(
                wasm,
                request,
                &ctx,
                PlaybackAccess::Selected {
                    slot: service.slot,
                    manifest: &service.manifest,
                },
            ),
            (
                Playback::Provider {
                    title,
                    handle,
                    options: Some(options),
                    exchange,
                    session,
                },
                None,
            ) => {
                if request.work_key != *handle {
                    return Err(DENIED.into());
                }
                let [site] = self.policy.approved_origins.as_slice() else {
                    return Err(DENIED.into());
                };
                use super::access::{PlaybackPermission, playback_approval};
                let approval = |permission| {
                    playback_approval(
                        &self.profile,
                        &self.source_id,
                        &self.digest,
                        site,
                        permission,
                    )
                    .ok_or(DENIED)
                };
                let consent = options
                    .temporary_cookies
                    .then(|| approval(PlaybackPermission::TemporaryCookies))
                    .transpose()?;
                let mut selected = PlaybackSession::new(
                    &self.source_id,
                    &self.digest,
                    &request.work_key,
                    site,
                    options.clone(),
                    consent,
                )?;
                if let Some(paths) = exchange {
                    selected = selected.with_exchange(
                        (**paths).clone(),
                        approval(PlaybackPermission::Exchange)?,
                    )?;
                }
                cap_resolution(&mut ctx, deadline, Instant::now())?;
                let response = runtime.resolve_playback_provider(
                    wasm,
                    request,
                    &ctx,
                    title.as_deref(),
                    &selected,
                )?;
                session.set(selected).map_err(|_| STALE)?;
                Ok(response)
            }
            (Playback::Provider { handle, .. }, None) if *handle != request.work_key => {
                Err(DENIED.into())
            }
            (Playback::Provider { title, .. }, None) => runtime.resolve_playback_service(
                wasm,
                request,
                &ctx,
                PlaybackAccess::Provider {
                    title: title.as_deref(),
                },
            ),
            (Playback::Selected(_) | Playback::Provider { .. }, Some(_))
            | (Playback::Media(_), _) => Err(DENIED.into()),
            (_, Some(snapshot)) => {
                runtime.resolve_index_page(wasm, request, &mut ctx, &[], snapshot)
            }
            (_, None) if online => runtime.resolve_content(wasm, request, &mut ctx),
            (_, None) => runtime.content(wasm, request, &ctx),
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

    // Borrow proof of the caller's read lock for every link. Reacquiring it
    // inside the chain could deadlock with a waiting installer.
    pub fn current_guarded(
        &self,
        _held: &std::sync::RwLockReadGuard<'_, ()>,
    ) -> Result<(), String> {
        if let Playback::Delegated(parent) = &self.playback {
            parent.current_guarded(_held)?;
        }
        let (now, _) = self
            .installer
            .media_revisions(&self.source_id, &self.primary, &self.digest)
            .map_err(|_| STALE)?;
        if self.playback_session().is_some_and(|scope| !scope.active()) {
            return Err("video.expired".into());
        }
        if now != self.revision {
            return Err(STALE.into());
        }
        Ok(())
    }
}

#[test]
fn extractor_deadline_debits_preparation_without_extending_stricter_limits() {
    let start = Instant::now();
    let end = start + Duration::from_secs(12);
    let mut ctx = SourceContext::for_resolution(
        NetworkPolicy::strict(Vec::new()),
        Arc::new(AtomicBool::new(false)),
        Default::default(),
    );
    // Ordinary calls and index pages still have their own invocation cap.
    cap_resolution(&mut ctx, None, end).expect("no extractor budget");
    assert_eq!(ctx.limits.deadline, Duration::from_secs(45));
    cap_resolution(&mut ctx, Some(end), start + Duration::from_secs(9)).expect("late step");
    assert_eq!(ctx.limits.deadline, Duration::from_secs(3));
    ctx.limits.deadline = Duration::from_millis(250);
    cap_resolution(&mut ctx, Some(end), end - Duration::from_secs(1)).expect("stricter call cap");
    assert_eq!(ctx.limits.deadline, Duration::from_millis(250));
    cap_resolution(&mut ctx, Some(end), end - Duration::from_millis(30)).expect("after consent");
    assert_eq!(ctx.limits.deadline, Duration::from_millis(30));
    assert_eq!(
        cap_resolution(&mut ctx, Some(end), end).err().as_deref(),
        Some("source.timeout")
    );
    ctx.cancelled.store(true, Ordering::Release);
    assert_eq!(
        cap_resolution(&mut ctx, Some(end), end).err().as_deref(),
        Some("source.cancelled")
    );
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
        .attach_services(&selection, None, false, false, false)
        .expect("legacy services");
    assert!(
        owner
            .playback_service(handle, Some(&work))
            .expect("legacy playback lookup")
            .is_none()
    );
    owner
        .attach_services(&selection, None, true, false, false)
        .expect("provider services");
    assert!(owner.playback_service(handle, None).is_err());
    owner
        .attach_services(&selection, None, true, true, false)
        .expect("session context supported");
    work.metadata.insert(
        PlaybackContext::key("example"),
        content::MetadataValue {
            version: 1,
            values: [("accept".into(), "json".into())].into(),
        },
    );
    let scoped = owner
        .playback_service(handle, Some(&work))
        .expect("scoped provider")
        .expect("scoped approval");
    let session = |key: &str| {
        PlaybackSession::new(
            &owner.source_id,
            &owner.digest,
            key,
            resolver,
            PlaybackContext {
                accept: omnira_source_sdk::content::LookupFormat::Json,
                ..Default::default()
            },
            None,
        )
        .expect("scoped context")
    };
    assert!(
        scoped
            .restore_playback(Some(session("links.v1.builtin.example.movie.tt8")))
            .is_err()
    );
    assert!(scoped.playback_session().is_none());
    scoped
        .restore_playback(Some(session(handle)))
        .expect("exact cached selection");
    assert!(scoped.playback_session().is_some());
    work.metadata.remove(&PlaybackContext::key("example"));
    let mut chosen = owner
        .playback_service(handle, Some(&work))
        .expect("provider lookup")
        .expect("selected provider");
    let request = content::Request {
        work_key: handle.to_owned(),
        ..Default::default()
    };
    assert_eq!(
        chosen
            .selected_page_until(
                &fixture(),
                &request,
                Arc::new(AtomicBool::new(false)),
                Instant::now(),
            )
            .err()
            .as_deref(),
        Some("source.timeout")
    );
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
    routing: bool,
    pub choices: bool,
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
        Self::checked(owner, grant, wasm, key, None).map(Some)
    }

    fn checked(
        owner: &Grant,
        mut grant: Grant,
        wasm: Vec<u8>,
        key: String,
        registration: Option<(u32, omnira_source_host::dependencies::ExtractorTarget<'_>)>,
    ) -> Result<Self, String> {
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
        if let Some((version, target)) = registration {
            if review.manifest.version != version {
                return Err(STALE.into());
            }
            let origin = match target {
                omnira_source_host::dependencies::ExtractorTarget::Origin(site) => {
                    approve_manifest_origins(
                        &review.manifest.base_urls,
                        std::slice::from_ref(&site),
                    )
                    .map_err(|_| DENIED)?;
                    site
                }
                omnira_source_host::dependencies::ExtractorTarget::Id(_) => grant.primary.clone(),
            };
            if features.enabled.iter().any(|feature| {
                feature.id == omnira_source_host::capabilities::EXTRACTOR_CONTEXT
                    && feature.version == 1
            }) {
                let cookies = features
                    .enabled
                    .iter()
                    .any(|entry| entry.id == "host.http.cookies" && entry.version == 1);
                grant.extractor = Some(Box::new(extractor::Scope::new(&key, origin, cookies)));
            }
        }
        owner.current()?;
        grant.current()?;
        let network = features
            .enabled
            .iter()
            .any(|entry| entry.id == content::RESOLVE_ID && entry.version == content::VERSION);
        let routing = features.enabled.iter().any(|entry| {
            entry.id == omnira_source_host::capabilities::EXTRACTOR_ROUTING && entry.version == 1
        });
        grant.public_extractor = features.public_stream_extractor();
        Ok(Self {
            grant,
            wasm,
            key,
            network,
            routing,
            choices: features.extractor_choices(),
        })
    }

    /// Non-video consumers require a terminal result from this exact service.
    pub fn selected_page(
        &self,
        cursor: Option<String>,
        cancelled: Arc<AtomicBool>,
    ) -> Result<content::Response, String> {
        let result = self
            .grant
            .selected_page(&self.wasm, &self.request(cursor), cancelled)?;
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
