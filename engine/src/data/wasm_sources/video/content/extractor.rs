//! Resolve one selected reference. Each network step has its own approval.
//! Only previously reviewed redirects may be replayed on the way to a new plan.
use super::super::super::{jobs, resolution::Extraction};
use super::super::{DENIED, Lookup, sha256_hex};
use super::{
    Grant, INVALID, LIMIT, OriginalTrack, Picked, Request, Response, STALE, VideoQualityPage,
    broadcast, extract_choice,
};
use omnira_source_host::{
    dependencies::{MAX_EXTRACTORS, delegation, extractor_menu, extractor_reference},
    repository::{ExtractorDirectory, InstalledWasmSource},
};

mod menu;
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

pub(super) enum Step<'a> {
    Links {
        wasm: &'a [u8],
        handle: &'a str,
        service: Option<Grant>,
        choices: bool,
    },
    // Bind cached as well as fresh menus to the exact opaque request.
    Module(Extraction, String),
}

impl Step<'_> {
    pub(super) fn registered(
        owner: &Grant,
        key: &str,
        choice: Option<&InstalledWasmSource>,
    ) -> Result<Self, String> {
        let (_, request) = extractor_reference(key)?;
        match choice {
            Some(row) => Extraction::from_choice(owner, key, Some(row)),
            None => Extraction::registered(owner, key),
        }
        .map(|module| Self::Module(module, request.to_owned()))
    }

    fn request_key(&self) -> &str {
        match self {
            Self::Links { handle, .. } => handle,
            Self::Module(_, request) => request,
        }
    }

    pub(super) fn grant<'a>(&'a self, owner: &'a Grant) -> &'a Grant {
        match self {
            Self::Links { service, .. } => service.as_ref().unwrap_or(owner),
            Self::Module(module, _) => &module.grant,
        }
    }

    /// A new guest may return one host with several matching installs.
    /// Only an explicit choice can break that tie. A single match retains
    /// the original handoff semantics and permission boundary.
    fn directory(
        &self,
        owner: &Grant,
        reply: &Response,
    ) -> Result<Option<ExtractorDirectory>, String> {
        let many = extractor_menu(reply, true)?;
        let supports_choices = match self {
            Self::Links { choices, .. } => *choices,
            Self::Module(module, _) => module.choices,
        };
        let grant = self.grant(owner);
        if !supports_choices || grant.is_playback_service() {
            return if many { Err(DENIED.into()) } else { Ok(None) };
        }
        if many {
            // An unavailable registry must not discard playable direct siblings.
            return Ok(Some(grant.extractor_directory().unwrap_or_default()));
        }
        if let Some(track) = delegation(reply, true)?
            && let Some(handle) = track.deferred_key.as_deref()
            && matches!(
                extractor_reference(handle)?.0,
                omnira_source_host::dependencies::ExtractorTarget::Origin(_)
            )
        {
            // Only host discovery resolves installation ties. A single
            // candidate still goes through the existing delegation path.
            return grant.extractor_directory().map(Some);
        }
        Ok(None)
    }

    fn online(&self) -> bool {
        match self {
            Self::Links { .. } => true,
            Self::Module(module, _) => module.network,
        }
    }

    fn follow(
        self,
        owner: &Grant,
        key: &str,
        selection: Option<&InstalledWasmSource>,
    ) -> Result<Self, String> {
        let (_, request) = extractor_reference(key)?;
        let next = match self {
            Self::Module(module, _) => module.follow(key, owner, selection),
            Self::Links {
                service: Some(service),
                ..
            } => Extraction::delegated(service, key, selection),
            Self::Links { .. } => Extraction::from_choice(owner, key, selection),
        }?;
        Ok(Self::Module(next, request.to_owned()))
    }
}

struct Budget {
    deadline: Instant,
    stop: Arc<AtomicBool>,
}

impl Budget {
    fn new(lookup: &Lookup) -> Self {
        let (start, stop) = if let Lookup::Approved {
            started, cancelled, ..
        } = lookup
        {
            (*started, Arc::clone(cancelled))
        } else {
            (Instant::now(), Arc::new(AtomicBool::new(false)))
        };
        Self {
            deadline: start + Duration::from_secs(12),
            stop,
        }
    }

    fn check(&self) -> Result<(), String> {
        if self.stop.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        if Instant::now() >= self.deadline {
            return Err("source.timeout".into());
        }
        Ok(())
    }
}

fn load(
    lookup: &Lookup,
    owner: &Grant,
    step: &Step<'_>,
    binding: &str,
    budget: &Budget,
    page: u32,
    cursor: Option<String>,
) -> Result<Response, String> {
    budget.check()?;
    let grant = step.grant(owner);
    let read = |stop| match step {
        Step::Module(module, _) => module.video_page(cursor.clone(), stop, budget.deadline),
        Step::Links { wasm, handle, .. } => grant.selected_page_until(
            wasm,
            &Request {
                work_key: (*handle).to_owned(),
                cursor: cursor.clone(),
                ..Default::default()
            },
            stop,
            budget.deadline,
        ),
    };
    let result = if step.online() {
        lookup.load(owner, grant, binding, page, cursor.as_deref(), |stop| {
            let reply = read(stop)?;
            budget.check()?;
            Ok(reply)
        })?
    } else {
        read(Arc::clone(&budget.stop))?
    };
    budget.check()?;
    Ok(result)
}

pub(super) fn resolve(
    owner: &Grant,
    mut step: Step<'_>,
    original: OriginalTrack<'_>,
    selected: &str,
    mut previews: Option<(u32, &mut VideoQualityPage)>,
    lookup: &mut Lookup,
) -> Result<Option<Picked>, String> {
    let budget = Budget::new(lookup);
    let mut rights = original.rights.clone();
    let mut binding = rights.id.clone();
    let mut spent = false;
    let mut trail = Vec::with_capacity(MAX_EXTRACTORS);
    for depth in 0..MAX_EXTRACTORS {
        budget.check()?;
        broadcast::valid(&rights)?;
        let grant = step.grant(owner);
        trail.push(grant.source_id.clone());
        if matches!(lookup, Lookup::Approved { .. }) {
            jobs::using_video_extractor(&budget.stop, &grant.source_id)?;
        }
        owner.current()?;
        grant.current()?;
        let mut cached = None;
        if step.online() {
            if spent {
                // Another server was learned only after the approved call.
                // Re-opening the review will now name that server separately.
                return Err(DENIED.into());
            }
            let plan = lookup.inspect(owner, grant, &binding, true);
            if matches!(&plan, Ok(true)) || matches!(&plan, Err(e) if e == STALE) {
                // A token for a later step may cross only a still-current
                // handoff, never a terminal rendition or an unreviewed GET.
                if let Some(page) = Lookup::cached_first(owner, grant, &binding)? {
                    let onward = if extractor_menu(&page, true)? {
                        // Explicit child selection only. Tapping the parent
                        // refreshes its own menu under its own consent.
                        selected != rights.id
                    } else {
                        delegation(&page, true)?.is_some_and(|track| {
                            track.expires_at.is_none_or(|until| !expired(until))
                        })
                    };
                    if onward {
                        cached = Some(page);
                    }
                }
                if cached.is_none() {
                    plan?;
                    if selected != rights.id {
                        // Never present the parent's authority as a plan
                        // for a vanished or expired child.
                        return Err(super::super::EXPIRED.into());
                    }
                    return Ok(None);
                }
            } else {
                plan?;
                spent = matches!(lookup, Lookup::Approved { .. });
            }
        }
        let first = match cached {
            Some(page) => page,
            None => load(lookup, owner, &step, &binding, &budget, 0, None)?,
        };
        let directory = step.directory(owner, &first)?;
        let projected = if let Some(directory) = directory.as_ref() {
            menu::Menu {
                root: owner,
                grant,
                directory,
                binding: &binding,
                request_key: step.request_key(),
                trail: &trail,
                rights: &rights,
                guide: original.guide,
            }
            .project(&first, selected, previews.as_mut())?
        } else {
            menu::Projection::Single
        };
        let menu = matches!(&projected, menu::Projection::Explicit(_));
        if menu
            && selected == rights.id
            && previews.is_none()
            && !matches!(lookup, Lookup::Review(_))
        {
            return Err(STALE.into());
        }
        let branch = match &projected {
            menu::Projection::Explicit(choice) => choice.as_deref(),
            menu::Projection::Single => None,
        };
        let onward = if menu {
            branch.map(|candidate| &candidate.track)
        } else {
            delegation(&first, true)?
        };
        if let Some(track) = onward {
            if depth + 1 == MAX_EXTRACTORS {
                return Err(LIMIT.into());
            }
            let guide = broadcast::Guide::read(&first.work, &first.work.parts[0])?;
            if !broadcast::same(original.guide, guide.as_ref())
                || rights.audio_only != (track.kind == "audio")
            {
                return Err(INVALID.into());
            }
            rights.download_allowed &= track.download;
            rights.cast_allowed &= track.cast && !track.adaptive;
            rights.seekable &= track.seekable;
            rights.expires_at = rights
                .expires_at
                .into_iter()
                .chain(track.expires_at.and_then(|n| i64::try_from(n).ok()))
                .min();
            broadcast::valid(&rights)?;
            let next = track.deferred_key.as_deref().ok_or(INVALID)?;
            if let Some(choice) = branch {
                binding.clone_from(&choice.binding);
                rights.id.clone_from(&choice.id);
                rights.server = track.server.clone().or_else(|| Some(track.label.clone()));
                if track.language.is_some() {
                    rights.language.clone_from(&track.language);
                }
                if track.edition.is_some() {
                    rights.edition.clone_from(&track.edition);
                }
                step = step.follow(owner, next, Some(&choice.install))?;
                if !step.grant(owner).matches_route(&choice.install) {
                    return Err(STALE.into());
                }
                if let Lookup::Review(plan) = lookup {
                    // An offline child needs no parent token. An online
                    // child will produce its own scoped plan on the next hop.
                    *plan = None;
                }
                continue;
            }
            binding = broadcast::selection(
                &(
                    "extract/v1",
                    &binding,
                    &grant.source_id,
                    &grant.selection_revision,
                    &first.work.parts[0].key,
                    &first.work.parts[0].segments[0].key,
                    (
                        &track.key,
                        &track.kind,
                        &track.label,
                        &track.language,
                        &track.edition,
                        &track.server,
                    ),
                    next,
                ),
                guide.as_ref(),
                track,
            )?;
            step = step.follow(owner, next, None)?;
            continue;
        }
        if matches!(lookup, Lookup::Review(_)) {
            if menu && selected != rights.id {
                return Err(STALE.into());
            }
            return Ok(None);
        }
        if matches!(lookup, Lookup::Approved { .. }) && !spent {
            return Err(STALE.into());
        }
        let revision = if depth == 0 {
            grant.selection_revision.clone()
        } else {
            sha256_hex(format!("{binding}{}", grant.selection_revision).as_bytes())
        };
        let service = match &step {
            Step::Links { service, .. } => service.as_ref(),
            Step::Module(module, _) if module.grant.can_propose_media() => Some(&module.grant),
            Step::Module(..) => None,
        };
        let mut head = Some(first);
        let result = extract_choice(
            &revision,
            OriginalTrack {
                rights: &rights,
                service,
                forwarded: depth != 0,
                ..original
            },
            selected,
            previews,
            |page, cursor| {
                if let Some(response) = head.take() {
                    return Ok(response);
                }
                let response = load(lookup, owner, &step, &binding, &budget, page, cursor)?;
                delegation(&response, false)?;
                Ok(response)
            },
        )?;
        budget.check()?;
        owner.current()?;
        grant.current()?;
        let mut chosen = match step {
            Step::Module(module, _) => Some(module.grant),
            Step::Links { service, .. } => service,
        };
        if let (Some(track), Some(service)) = (&result, &mut chosen) {
            service.bind_playback_media(&track.choice.url)?;
        }
        return Ok(result.map(|track| (track, chosen)));
    }
    Err(LIMIT.into())
}

fn unix_seconds() -> Result<u64, String> {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|now| now.as_secs())
        .map_err(|_| super::super::EXPIRED.to_owned())
}

pub(super) fn expired(until: u64) -> bool {
    unix_seconds().map_or(true, |now| now >= until)
}

#[cfg(test)]
mod tests;
