//! Bind a video reference to one active, reviewed installation. Never merge
//! policies, credentials, request history or settings between modules.
use super::{
    DENIED, Extraction, Grant, Playback, SourceContext, WasmSourceSelection, content, host,
    map_installed, source_guard,
};
use omnira_source_host::runtime::PlaybackSession;
use omnira_source_host::{dependencies::extractor_reference, repository::InstalledWasmSource};
use std::sync::{Arc, OnceLock, atomic::AtomicBool};
use std::time::Instant;

/// One selected opaque key has one bounded, host-only context. A delegated
/// parent is retained for revocation but never supplies request credentials.
pub(super) struct Scope {
    handle: String,
    site: String,
    cookies: bool,
    pub(super) session: OnceLock<PlaybackSession>,
}

impl Scope {
    pub(super) fn new(key: &str, site: String, cookies: bool) -> Self {
        Self {
            handle: key.to_owned(),
            site,
            cookies,
            session: OnceLock::new(),
        }
    }

    pub(super) fn restore(&self, grant: &Grant, saved: PlaybackSession) -> Result<(), String> {
        if !saved.authorizes_extractor(&grant.source_id, &grant.digest, &self.handle, &self.site) {
            return Err("video.expired".into());
        }
        // Two consecutive cursor pages must belong to the same live jar.
        let existing = self.session.get_or_init(|| saved.clone());
        if !existing.same_session(&saved) {
            return Err("video.expired".into());
        }
        Ok(())
    }

    pub(super) fn session_for(&self, grant: &Grant, key: &str) -> Result<&PlaybackSession, String> {
        use super::super::access::{PlaybackPermission, playback_approval};
        if key != self.handle || !grant.policy.approved_origins.contains(&self.site) {
            return Err(DENIED.into());
        }
        if self.session.get().is_none() {
            let consent = if self.cookies {
                Some(
                    playback_approval(
                        &grant.profile,
                        &grant.source_id,
                        &grant.digest,
                        &self.site,
                        PlaybackPermission::TemporaryCookies,
                    )
                    .ok_or(DENIED)?,
                )
            } else {
                None
            };
            let fresh = PlaybackSession::extractor(
                &grant.source_id,
                &grant.digest,
                key,
                &self.site,
                consent,
            )?;
            self.session.set(fresh).map_err(|_| super::STALE)?;
        }
        self.session
            .get()
            .filter(|s| s.active())
            .ok_or_else(|| "video.expired".to_owned())
    }
}

impl Grant {
    pub fn extractor_origins(&self) -> Result<std::collections::HashSet<String>, String> {
        let held = source_guard();
        self.current_guarded(&held)?;
        self.installer.registered_extractor_origins(&self.source_id)
    }

    pub fn extractor_directory(
        &self,
    ) -> Result<omnira_source_host::repository::ExtractorDirectory, String> {
        if self.is_playback_service() {
            return Err(DENIED.into());
        }
        let held = source_guard();
        self.current_guarded(&held)?;
        self.installer.extractor_directory(&self.source_id)
    }

    #[cfg(feature = "cli-dev")]
    pub fn extractor_choices(
        &self,
        references: &[&str],
    ) -> Result<std::collections::HashMap<String, InstalledWasmSource>, String> {
        if self.is_playback_service() {
            return Err(DENIED.into());
        }
        let held = source_guard();
        self.current_guarded(&held)?;
        self.installer
            .registered_extractor_choices(&self.source_id, references)
    }

    pub fn matches_route(&self, row: &InstalledWasmSource) -> bool {
        self.source_id == row.id
            && self.digest == row.sha256
            && self.policy.approved_origins == row.approved_origins
    }

    pub fn uses_source(&self, id: &str) -> bool {
        self.source_id == id
            || matches!(&self.playback, Playback::Delegated(parent) if parent.uses_source(id))
    }
}

impl Extraction {
    pub fn registered(owner: &Grant, reference: &str) -> Result<Self, String> {
        Self::from_choice(owner, reference, None)
    }

    pub fn from_choice(
        owner: &Grant,
        reference: &str,
        selection: Option<&InstalledWasmSource>,
    ) -> Result<Self, String> {
        let (target, key) = extractor_reference(reference)?;
        let row = {
            let held = source_guard();
            owner.current_guarded(&held)?;
            if let Some(chosen) = selection {
                // A hostname choice is still a hostname reference. Never
                // re-encode it as an ID and lose declared origin checks.
                let routes = owner.installer.extractor_directory(&owner.source_id)?;
                routes
                    .candidates(&target)
                    .into_iter()
                    .find(|row| *row == chosen)
                    .cloned()
                    .ok_or(super::STALE)?
            } else {
                owner
                    .installer
                    .registered_extractor(&owner.source_id, &target)?
            }
        };
        if owner.uses_source(&row.id) {
            return Err(DENIED.into());
        }
        let version = row.version;
        let selected = WasmSourceSelection::from(&map_installed(row));
        let (grant, wasm) = Grant::snapshot(&owner.profile, &selected)?;
        Self::checked(owner, grant, wasm, key.to_owned(), Some((version, target)))
    }

    /// Retain the earlier revision for revocation, but drop its WASM and keep
    /// only the destination's own policy for the next lookup and final ticket.
    pub fn delegated(
        parent: Grant,
        reference: &str,
        selection: Option<&InstalledWasmSource>,
    ) -> Result<Self, String> {
        // A reader-configured account service must never forward a private key.
        if parent.is_playback_service() {
            return Err(DENIED.into());
        }
        let mut next = Self::from_choice(&parent, reference, selection)?;
        next.grant.playback = Playback::Delegated(Box::new(parent));
        Ok(next)
    }

    pub fn follow(
        self,
        reference: &str,
        root: &Grant,
        selection: Option<&InstalledWasmSource>,
    ) -> Result<Self, String> {
        // Mixed-role guests can also serve ordinary catalogs, for which
        // direct ID references predate routing. Check the selected role here.
        if !self.routing {
            return Err(super::INVALID.into());
        }
        let next = Self::delegated(self.grant, reference, selection)?;
        if root.uses_source(&next.grant.source_id) {
            return Err(DENIED.into());
        }
        Ok(next)
    }

    pub(super) fn request(&self, cursor: Option<String>) -> content::Request {
        content::Request {
            work_key: self.key.clone(),
            cursor,
            ..Default::default()
        }
    }

    /// Only the video path may accept a single, separately checked handoff.
    /// Attachment and illustrated callers still use terminal selected_page.
    pub fn video_page(
        &self,
        cursor: Option<String>,
        cancelled: Arc<AtomicBool>,
        deadline: Instant,
    ) -> Result<content::Response, String> {
        let request = self.request(cursor);
        if self.network {
            return self
                .grant
                .selected_page_until(&self.wasm, &request, cancelled, deadline);
        }
        // An offline review may inspect a forwarding page. Do not re-dispatch
        // it through an online operation even if the guest changes its reply.
        self.grant.current()?;
        let runtime = host().for_source(&self.grant.source_id)?;
        let mut ctx =
            SourceContext::for_resolution(self.grant.policy.clone(), cancelled, Default::default());
        super::cap_resolution(&mut ctx, Some(deadline), Instant::now())?;
        let page = runtime.content(&self.wasm, &request, &ctx)?;
        self.grant.current()?;
        Ok(page)
    }
}
