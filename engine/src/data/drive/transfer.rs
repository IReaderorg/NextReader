//! Track bounded foreground work. A restore owns an anonymous file handle,
//! never a path supplied by the client or a second download from the provider.
use super::{BUSY, DrivePreview, INVALID, LIMIT, STORAGE, account::Session, identifier, random_id};
use crate::data::{
    backup,
    restore::{PreparedRestore, RestoreReport},
};
use crate::domain::drive::DriveProgress;
use std::fs::File;
use std::io::{self, Read, Seek};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU32, Ordering},
};
use std::time::{Duration, Instant};

const CANCELLED: &str = "drive.cancelled";
const PREVIEW: &str = "drive.preview";
const MAX_ACTIVE: usize = 4;
const EXPIRY: Duration = Duration::from_secs(10 * 60);
const MAX_RETAINED: u64 = 256 * 1024 * 1024;

struct Ticket {
    db: String,
    key: String,
    token: String,
    fingerprint: String,
    preview_id: String,
    expires: Instant,
    file: File,
    length: u64,
}

struct Job {
    db: String,
    key: String,
    cancelled: AtomicBool,
    total: AtomicU32,
    bytes: AtomicU32,
}

struct Registry {
    jobs: Vec<Arc<Job>>,
    tickets: Vec<Ticket>,
    // An RPC can overtake the worker it cancels on a busy server.
    cancelled: Vec<(String, String, Instant)>,
    pruning: bool,
}

static REGISTRY: Mutex<Registry> = Mutex::new(Registry {
    jobs: Vec::new(),
    tickets: Vec::new(),
    cancelled: Vec::new(),
    pruning: false,
});

pub(super) struct Transfer(Arc<Job>);

impl Transfer {
    pub fn start(db: &str, key: &str) -> Result<Self, String> {
        if !identifier(key, 64) {
            return Err(INVALID.into());
        }
        let mut current = REGISTRY.lock().map_err(|_| STORAGE)?;
        current
            .cancelled
            .retain(|(_, _, deadline)| *deadline > Instant::now());
        if current
            .cancelled
            .iter()
            .any(|(owner, id, _)| owner == db && id == key)
        {
            return Err(CANCELLED.into());
        }
        if current.jobs.len() >= MAX_ACTIVE || current.jobs.iter().any(|active| active.db == db) {
            return Err(BUSY.into());
        }
        let job = Arc::new(Job {
            db: db.to_owned(),
            key: key.to_owned(),
            cancelled: AtomicBool::new(false),
            total: AtomicU32::new(0),
            bytes: AtomicU32::new(0),
        });
        current.jobs.push(Arc::clone(&job));
        Ok(Self(job))
    }

    pub fn check(&self) -> Result<(), String> {
        if self.0.cancelled.load(Ordering::Acquire) {
            Err(CANCELLED.into())
        } else {
            Ok(())
        }
    }

    pub fn reader<R: Read + Send + 'static>(
        &self,
        source: R,
        length: Option<u64>,
    ) -> Result<Box<dyn Read + Send>, String> {
        self.check()?;
        let total = length.unwrap_or_default();
        if total > backup::MAX_FILE as u64 {
            return Err(LIMIT.into());
        }
        self.0.total.store(total as u32, Ordering::Relaxed);
        Ok(Box::new(Meter {
            job: Arc::clone(&self.0),
            source,
        }))
    }

    pub fn stage(&self, mut file: File, session: Session) -> Result<DrivePreview, String> {
        self.check()?;
        let db = &self.0.db;
        let length = file.metadata().map_err(|_| STORAGE)?.len();
        if length == 0 || length > backup::MAX_FILE as u64 {
            return Err(LIMIT.into());
        }
        let snapshot = file.try_clone().map_err(|_| STORAGE)?;
        let plan = PreparedRestore::read(snapshot, false)
            .and_then(|input| input.preview(db))
            .map_err(|_| PREVIEW)?;
        file.rewind().map_err(|_| STORAGE)?;
        Session::verify(db, &session.fingerprint)?;
        let token = random_id()?;
        let mut current = REGISTRY.lock().map_err(|_| STORAGE)?;
        self.check()?;
        current
            .tickets
            .retain(|ticket| ticket.expires > Instant::now());
        let bytes: u64 = current.tickets.iter().map(|ticket| ticket.length).sum();
        if current.tickets.len() >= MAX_ACTIVE || bytes + length > MAX_RETAINED {
            return Err(BUSY.into());
        }
        if !current.pruning {
            std::thread::Builder::new()
                .name("drive-preview".into())
                .spawn(prune)
                .map_err(|_| STORAGE)?;
            current.pruning = true;
        }
        current.tickets.push(Ticket {
            db: db.clone(),
            key: self.0.key.clone(),
            token: token.clone(),
            fingerprint: session.fingerprint,
            preview_id: plan.preview_id,
            expires: Instant::now() + EXPIRY,
            file,
            length,
        });
        Ok(DrivePreview {
            token,
            report: plan.report,
        })
    }
}

impl Drop for Transfer {
    fn drop(&mut self) {
        if let Ok(mut current) = REGISTRY.lock() {
            current.jobs.retain(|job| !Arc::ptr_eq(job, &self.0));
        }
    }
}

fn prune() {
    loop {
        std::thread::sleep(Duration::from_secs(10));
        let Ok(mut current) = REGISTRY.lock() else {
            return;
        };
        current
            .tickets
            .retain(|ticket| ticket.expires > Instant::now());
        if current.tickets.is_empty() {
            current.pruning = false;
            return;
        }
    }
}

struct Meter<R> {
    job: Arc<Job>,
    source: R,
}

impl<R: Read> Read for Meter<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.job.cancelled.load(Ordering::Acquire) {
            return Err(io::Error::other(CANCELLED));
        }
        let n = self.source.read(buf)?;
        if self.job.cancelled.load(Ordering::Acquire) {
            return Err(io::Error::other(CANCELLED));
        }
        self.job.bytes.fetch_add(n as u32, Ordering::Relaxed);
        Ok(n)
    }
}

pub fn progress(db: &str, transfer: &str) -> Result<Option<DriveProgress>, String> {
    if !identifier(transfer, 64) {
        return Err(INVALID.into());
    }
    let current = REGISTRY.lock().map_err(|_| STORAGE)?;
    Ok(current
        .jobs
        .iter()
        .find(|job| job.db == db && job.key == transfer)
        .map(|job| {
            let total = job.total.load(Ordering::Relaxed);
            DriveProgress {
                bytes: job.bytes.load(Ordering::Relaxed),
                total: (total > 0).then_some(total),
            }
        }))
}

fn stop(db: &str, key: Option<&str>) -> Result<(), String> {
    let mut current = REGISTRY.lock().map_err(|_| STORAGE)?;
    if let Some(key) = key {
        if current.cancelled.len() >= 128 {
            current.cancelled.remove(0);
        }
        current.cancelled.push((
            db.to_owned(),
            key.to_owned(),
            Instant::now() + Duration::from_secs(30),
        ));
    }
    let matches = |owner: &str, id: &str| owner == db && key.is_none_or(|k| k == id);
    for job in current.jobs.iter().filter(|job| matches(&job.db, &job.key)) {
        job.cancelled.store(true, Ordering::Release);
    }
    current
        .tickets
        .retain(|ticket| !matches(&ticket.db, &ticket.key));
    Ok(())
}

pub fn cancel(db: &str, transfer: &str) -> Result<(), String> {
    if !identifier(transfer, 64) {
        return Err(INVALID.into());
    }
    stop(db, Some(transfer))
}

pub(super) fn revoke(db: &str) {
    let _ = stop(db, None);
}

pub fn discard(db: &str, token: &str) -> Result<(), String> {
    if !identifier(token, 64) {
        return Err(INVALID.into());
    }
    let mut current = REGISTRY.lock().map_err(|_| STORAGE)?;
    current
        .tickets
        .retain(|ticket| ticket.token != token || ticket.db != db);
    Ok(())
}

pub fn apply(db: &str, token: &str) -> Result<RestoreReport, String> {
    if !identifier(token, 64) {
        return Err(PREVIEW.into());
    }
    let ticket = {
        let mut current = REGISTRY.lock().map_err(|_| STORAGE)?;
        let index = current
            .tickets
            .iter()
            .position(|item| item.db == db && item.token == token)
            .ok_or(PREVIEW)?;
        current.tickets.swap_remove(index)
    };
    if ticket.expires <= Instant::now() {
        return Err(PREVIEW.into());
    }
    Session::verify(db, &ticket.fingerprint)?;
    PreparedRestore::read(ticket.file, false)
        .and_then(|input| input.confirm(db, &ticket.preview_id))
        .and_then(|approved| approved.apply())
        .map_err(|_| PREVIEW.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_owner_can_cancel_an_active_transfer_and_progress_tracks_content() {
        let db = "unit-transfer-owner";
        cancel(db, "early").expect("fast cancellation");
        assert!(matches!(Transfer::start(db,"early"),Err(error) if error==CANCELLED));
        let work = Transfer::start(db, "one").expect("task");
        assert!(Transfer::start(db, "two").is_err());
        let mut source = work
            .reader(io::Cursor::new([1u8; 1024]), Some(1024))
            .expect("meter");
        assert!(progress("other", "one").expect("scope").is_none());
        cancel("other", "one").expect("foreign cancel");
        let mut bytes = [0; 32];
        source.read_exact(&mut bytes).expect("chunk");
        assert_eq!(
            progress(db, "one").expect("read"),
            Some(DriveProgress {
                bytes: 32,
                total: Some(1024)
            })
        );
        cancel(db, "one").expect("cancel");
        assert!(source.read_exact(&mut bytes).is_err());
        assert_eq!(work.check().expect_err("cancelled"), "drive.cancelled");
        drop(work);
        assert!(progress(db, "one").expect("finished").is_none());
        Transfer::start(db, "retry").expect("retry");
    }

    #[test]
    fn a_ticket_expires_before_approval_and_is_forgotten_on_discard_or_logout() {
        let db = "unit-ticket-owner";
        let register = |token: &str, expired: bool| {
            let mut state = REGISTRY.lock().expect("registry");
            let expires = if expired {
                Instant::now()
            } else {
                Instant::now() + EXPIRY
            };
            state.tickets.push(Ticket {
                db: db.into(),
                key: "sample".into(),
                token: token.into(),
                fingerprint: "bound".into(),
                preview_id: "expired".into(),
                expires,
                file: tempfile::tempfile().expect("preview"),
                length: 1,
            });
        };
        register("old", true);
        assert_eq!(apply(db, "old").expect_err("expired"), PREVIEW);
        register("cancelled", false);
        discard(db, "cancelled").expect("discard");
        assert_eq!(apply(db, "cancelled").expect_err("discarded"), PREVIEW);
        register("logout", false);
        revoke(db);
        assert_eq!(apply(db, "logout").expect_err("revoked"), PREVIEW);
        let state = REGISTRY.lock().expect("registry");
        assert!(state.tickets.iter().all(|ticket| ticket.db != db));
    }
}
