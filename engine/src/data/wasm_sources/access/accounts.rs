//! Reader-initiated OAuth device authorization. The guest supplies public
//! configuration only. A single foreground click makes one bounded request.
mod exchange;
use super::{
    DENIED, Grant, LIFETIME, NetworkPolicy, SourceContext, SourceInstaller, WasmSourceSelection,
    Website, grants, host, source_guard, website,
};
use crate::domain::source_accounts::{SourceAccountInfo, SourceAccountPrompt, SourceAccountResult};
use omnira_source_host::{accounts::DeviceAccount, runtime::sha256_hex};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const STALE: &str = "source.stale";
const BUSY: &str = "source.rate_limited";
const EXPIRED: &str = "source.expired";
const AUTH: &str = "source.authentication";
const INVALID: &str = "source.invalid_response";
const CANCELLED: &str = "source.cancelled";

pub(super) struct Session {
    token: Zeroizing<String>,
    refresh: Option<Zeroizing<String>>,
    expires: Instant,
    limit: Instant,
    review: String,
}

impl Session {
    pub(super) fn valid(&self) -> bool {
        Instant::now() < self.expires.min(self.limit)
    }
    pub(super) fn renewable(&self) -> bool {
        self.refresh.is_some() && Instant::now() < self.limit
    }
    pub(super) fn bearer(&self) -> Option<String> {
        self.valid().then(|| self.token.to_string())
    }
}

pub(super) fn info(
    installer: &SourceInstaller,
    id: &str,
    config: &DeviceAccount,
) -> Result<SourceAccountInfo, String> {
    let revision = installer.webview_revision(id, &config.origin)?;
    let selection =
        serde_json::to_vec(&("source.accounts/v1", revision, config)).map_err(|_| INVALID)?;
    Ok(SourceAccountInfo {
        review: sha256_hex(&selection),
        client_id: config.client_id.clone(),
        scopes: config.scopes.clone(),
        connected: false,
        can_renew: false,
    })
}

struct Selected {
    site: Website,
    client: DeviceAccount,
    review: String,
}

fn selected(
    dir: &str,
    selection: &WasmSourceSelection,
    origin: &str,
    review: &str,
) -> Result<Selected, String> {
    if review.len() != 64 || origin.len() > 4096 {
        return Err(DENIED.into());
    }
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let row = installer
        .installed_source_bounded(&selection.source_id, 8 * 1024 * 1024)
        .map_err(|_| STALE)?
        .filter(|m| {
            m.enabled
                && m.abi == 1
                && m.sha256 == selection.expected_sha256
                && m.approved_origins == selection.expected_origins
                && m.cover_origins == selection.expected_cover_origins
                && m.approved_origins.iter().any(|entry| entry == origin)
        })
        .ok_or(STALE)?;
    let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let wasm = installer.read_wasm(&row.id).map_err(|_| STALE)?;
    let client = host()
        .for_source(&row.id)?
        .accounts(&wasm, &ctx)?
        .into_iter()
        .find(|c| c.origin == origin)
        .ok_or(DENIED)?;
    if info(&installer, &row.id, &client)?.review != review {
        return Err(STALE.into());
    }
    let site = website(dir, &row.id, &row.sha256, origin);
    Ok(Selected {
        site,
        client,
        review: review.into(),
    })
}

struct Device {
    code: Zeroizing<String>,
    next: Instant,
    interval: Duration,
    allow_renewal: bool,
}

struct Attempt {
    site: Website,
    id: String,
    review: String,
    deadline: Instant,
    cancelled: Arc<AtomicBool>,
    // Only a waiting, user-visible code may outlive covering the reader.
    waiting: Option<Device>,
}

static PENDING: Mutex<Vec<Attempt>> = Mutex::new(Vec::new());

fn pending() -> std::sync::MutexGuard<'static, Vec<Attempt>> {
    let mut list = PENDING.lock().unwrap_or_else(|e| e.into_inner());
    list.retain(|entry| {
        if entry.deadline > Instant::now() {
            return true;
        }
        entry.cancelled.store(true, Ordering::Release);
        false
    });
    list
}

fn discard(mut remove: impl FnMut(&Attempt) -> bool) {
    pending().retain(|entry| {
        if !remove(entry) {
            return true;
        }
        entry.cancelled.store(true, Ordering::Release);
        false
    });
}

pub(super) fn cancel_for(dir: &str, id: Option<&str>, keep_waiting: bool) {
    discard(|a| {
        a.site.profile == dir
            && id.is_none_or(|id| a.site.id == id)
            && (!keep_waiting || a.waiting.is_none())
    });
}

pub(super) fn changed(site: &Website) {
    discard(|a| &a.site == site);
}

pub fn cancel(dir: &str, selection: &WasmSourceSelection, attempt: &str) -> Result<(), String> {
    if attempt.len() != 64 {
        return Err(INVALID.into());
    }
    discard(|a| {
        a.site.profile == dir
            && a.site.id == selection.source_id
            && a.site.digest == selection.expected_sha256
            && a.id == attempt
    });
    Ok(())
}

struct Flight {
    id: String,
    cancelled: Arc<AtomicBool>,
    retained: bool,
}

impl Flight {
    fn new(target: &Selected) -> Result<Self, String> {
        let mut random = [0; 24];
        getrandom::fill(&mut random).map_err(|_| AUTH)?;
        let mut list = pending();
        if list.len() >= 8 || list.iter().any(|a| a.site == target.site) {
            return Err(BUSY.into());
        }
        let id = sha256_hex(&random);
        let cancelled = Arc::new(AtomicBool::new(false));
        list.push(Attempt {
            site: target.site.clone(),
            id: id.clone(),
            review: target.review.clone(),
            deadline: Instant::now() + Duration::from_secs(30),
            cancelled: Arc::clone(&cancelled),
            waiting: None,
        });
        Ok(Self {
            id,
            cancelled,
            retained: false,
        })
    }

    fn wait(&mut self, device: Device, deadline: Option<Instant>) -> Result<(), String> {
        let mut list = pending();
        let attempt = list.iter_mut().find(|a| a.id == self.id).ok_or(EXPIRED)?;
        if let Some(deadline) = deadline {
            attempt.deadline = deadline;
        }
        if device.next >= attempt.deadline {
            return Err(EXPIRED.into());
        }
        attempt.waiting = Some(device);
        self.retained = true;
        Ok(())
    }

    fn save(&self, selected: &Selected, session: Session, renewing: bool) -> Result<(), String> {
        let _guard = source_guard();
        let site = &selected.site;
        let installer = SourceInstaller::new(&site.profile);
        if info(&installer, &site.id, &selected.client)?.review != selected.review {
            return Err(STALE.into());
        }
        let list = pending();
        if !list.iter().any(|a| a.site == *site && a.id == self.id)
            || self.cancelled.load(Ordering::Acquire)
        {
            return Err(CANCELLED.into());
        }
        let mut grants = grants();
        if !grants.contains_key(site) && (renewing || grants.len() >= 64) {
            return Err(DENIED.into());
        }
        let grant = grants.entry(site.clone()).or_insert_with(|| Grant {
            bearer_generation: Arc::new(()),
            since: Instant::now(),
            writes: false,
            events: false,
            sockets: false,
            jar: None,
            interactive: false,
            bearer: Zeroizing::new(String::new()),
            replacement: Zeroizing::new(String::new()),
            account: None,
        });
        if renewing
            && !grant.account.as_ref().is_some_and(|s| {
                s.renewable() && s.review == selected.review && s.limit == session.limit
            })
        {
            return Err(STALE.into());
        }
        // Do not renew independent cookie, write or event grants.
        grant.retire_bearer();
        grant.bearer = Zeroizing::new(String::new());
        grant.replacement = Zeroizing::new(String::new());
        grant.account = Some(session);
        super::super::pagination::clear(&site.profile, Some(&site.id));
        Ok(())
    }
}

impl Drop for Flight {
    fn drop(&mut self) {
        if !self.retained {
            discard(|a| a.id == self.id);
        }
    }
}

pub fn begin(
    dir: &str,
    selection: &WasmSourceSelection,
    origin: &str,
    review: &str,
    allow_renewal: bool,
    consent: bool,
) -> Result<SourceAccountPrompt, String> {
    if !consent {
        return Err(DENIED.into());
    }
    let selected = selected(dir, selection, origin, review)?;
    let mut flight = Flight::new(&selected)?;
    let prompt = exchange::begin(&selected.client, &flight.cancelled)?;
    let now = Instant::now();
    flight.wait(
        Device {
            code: prompt.device,
            next: now + prompt.interval,
            interval: prompt.interval,
            allow_renewal,
        },
        Some(now + prompt.lifetime),
    )?;
    Ok(SourceAccountPrompt {
        attempt: flight.id.clone(),
        code: prompt.code,
        website: prompt.website,
        wait_seconds: prompt.interval.as_secs() as u32,
        expires_seconds: prompt.lifetime.as_secs() as u32,
    })
}

fn wait(seconds: u32) -> SourceAccountResult {
    SourceAccountResult {
        connected: false,
        wait_seconds: seconds.max(1),
    }
}

pub fn finish(
    dir: &str,
    selection: &WasmSourceSelection,
    origin: &str,
    review: &str,
    attempt: &str,
    consent: bool,
) -> Result<SourceAccountResult, String> {
    if !consent || attempt.len() != 64 {
        return Err(DENIED.into());
    }
    let target = selected(dir, selection, origin, review)?;
    let (mut flight, mut device) = {
        let mut list = pending();
        let item = list
            .iter_mut()
            .find(|a| a.id == attempt && a.site == target.site && a.review == target.review)
            .ok_or(EXPIRED)?;
        let device = item.waiting.as_ref().ok_or(BUSY)?;
        if let Some(remaining) = device.next.checked_duration_since(Instant::now()) {
            return Ok(wait(remaining.as_secs() as u32 + 1));
        }
        let flight = Flight {
            id: item.id.clone(),
            cancelled: Arc::clone(&item.cancelled),
            retained: false,
        };
        (flight, item.waiting.take().ok_or(BUSY)?)
    };
    let reply = exchange::exchange(&target.client, &device.code, false, &flight.cancelled)?;
    match reply {
        exchange::Outcome::Pending(slow) => {
            if slow {
                device.interval += Duration::from_secs(5);
            }
            device.next = Instant::now() + device.interval;
            let seconds = device.interval.as_secs() as u32;
            flight.wait(device, None)?;
            Ok(wait(seconds))
        }
        exchange::Outcome::Access(tokens) => {
            flight.save(
                &target,
                Session {
                    token: tokens.access,
                    refresh: tokens.refresh.filter(|_| device.allow_renewal),
                    expires: tokens.deadline,
                    limit: Instant::now() + LIFETIME,
                    review: target.review.clone(),
                },
                false,
            )?;
            Ok(SourceAccountResult {
                connected: true,
                wait_seconds: 0,
            })
        }
    }
}

pub fn renew(
    dir: &str,
    selection: &WasmSourceSelection,
    origin: &str,
    review: &str,
    consent: bool,
) -> Result<(), String> {
    if !consent {
        return Err(DENIED.into());
    }
    let target = selected(dir, selection, origin, review)?;
    let flight = Flight::new(&target)?;
    let (credential, limit) = {
        let grants = grants();
        let session = grants
            .get(&target.site)
            .and_then(|entry| entry.account.as_ref())
            .filter(|s| s.review == review && s.renewable())
            .ok_or(EXPIRED)?;
        (session.refresh.clone().ok_or(EXPIRED)?, session.limit)
    };
    let exchange::Outcome::Access(tokens) =
        exchange::exchange(&target.client, &credential, true, &flight.cancelled)?
    else {
        return Err(AUTH.into());
    };
    flight.save(
        &target,
        Session {
            token: tokens.access,
            refresh: tokens.refresh.or(Some(credential)),
            expires: tokens.deadline,
            limit,
            review: target.review.clone(),
        },
        true,
    )
}

pub fn forget(
    dir: &str,
    selection: &WasmSourceSelection,
    origin: &str,
    review: &str,
    consent: bool,
) -> Result<(), String> {
    if !consent {
        return Err(DENIED.into());
    }
    let target = selected(dir, selection, origin, review)?;
    changed(&target.site);
    if let Some(grant) = grants().get_mut(&target.site)
        && grant.account.take().is_some()
    {
        grant.retire_bearer();
    }
    Ok(())
}
