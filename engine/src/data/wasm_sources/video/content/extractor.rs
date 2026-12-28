//! Resolve one selected reference. Each network step has its own approval.
//! Only previously reviewed redirects may be replayed on the way to a new plan.
use super::super::super::{jobs, resolution::Extraction};
use super::super::{DENIED, Lookup, sha256_hex};
use super::{
    Grant, INVALID, LIMIT, OriginalTrack, Picked, Request, Response, STALE, VideoQualityPage,
    broadcast, extract_choice,
};
use omnira_source_host::dependencies::{MAX_EXTRACTORS, delegation};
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
    },
    Module(Extraction),
}

impl Step<'_> {
    pub(super) fn registered(owner: &Grant, key: &str) -> Result<Self, String> {
        Extraction::registered(owner, key).map(Self::Module)
    }

    fn grant<'a>(&'a self, owner: &'a Grant) -> &'a Grant {
        match self {
            Self::Links { service, .. } => service.as_ref().unwrap_or(owner),
            Self::Module(module) => &module.grant,
        }
    }

    fn online(&self) -> bool {
        match self {
            Self::Links { .. } => true,
            Self::Module(module) => module.network,
        }
    }

    fn follow(self, owner: &Grant, key: &str) -> Result<Self, String> {
        match self {
            Self::Module(module) => module.follow(key, owner).map(Self::Module),
            Self::Links {
                service: Some(service),
                ..
            } => Extraction::delegated(service, key).map(Self::Module),
            Self::Links { .. } => Self::registered(owner, key),
        }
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
        Step::Module(module) => module.video_page(cursor.clone(), stop, budget.deadline),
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
    previews: Option<(u32, &mut VideoQualityPage)>,
    lookup: &mut Lookup,
) -> Result<Option<Picked>, String> {
    let budget = Budget::new(lookup);
    let mut rights = original.rights.clone();
    let mut binding = rights.id.clone();
    let mut spent = false;
    for depth in 0..MAX_EXTRACTORS {
        budget.check()?;
        broadcast::valid(&rights)?;
        let grant = step.grant(owner);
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
                if let Some(page) = Lookup::cached_first(owner, grant, &binding)?
                    && let Some(track) = delegation(&page, true)?
                    && track.expires_at.is_none_or(|until| !expired(until))
                {
                    cached = Some(page);
                } else {
                    plan?;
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
        if let Some(track) = delegation(&first, true)? {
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
            binding = broadcast::selection(
                &(
                    "extract/v1",
                    &binding,
                    &grant.source_id,
                    &grant.revision,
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
            step = step.follow(owner, next)?;
            continue;
        }
        if matches!(lookup, Lookup::Review(_)) {
            return Ok(None);
        }
        if matches!(lookup, Lookup::Approved { .. }) && !spent {
            return Err(STALE.into());
        }
        let revision = if depth == 0 {
            grant.revision.clone()
        } else {
            sha256_hex(format!("{binding}{}", grant.revision).as_bytes())
        };
        let service = match &step {
            Step::Links { service, .. } => service.as_ref(),
            Step::Module(_) => None,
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
            Step::Module(module) => Some(module.grant),
            Step::Links { service, .. } => service,
        };
        if let (Some(track), Some(service)) = (&result, &mut chosen) {
            service.bind_playback_media(&track.choice.url)?;
        }
        return Ok(result.map(|track| (track, chosen)));
    }
    Err(LIMIT.into())
}

pub(super) fn expired(until: u64) -> bool {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(true, |now| now.as_secs() >= until)
}

#[cfg(test)]
mod tests;
