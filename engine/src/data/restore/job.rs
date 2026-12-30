//! A restore runs on one engine worker. Only its cancellation flag and a
//! coarse percentage are shared with the foreground session.
use std::{
    cell::RefCell,
    collections::HashMap,
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicU32, Ordering},
    },
};

type Counter = Arc<AtomicU32>;
type ActiveJobs = HashMap<String, (String, Counter)>;
static ACTIVE: LazyLock<Mutex<ActiveJobs>> = LazyLock::new(Default::default);
thread_local! {
    static CURRENT: RefCell<Option<Counter>> = const { RefCell::new(None) };
}
const COMMITTING: u32 = 99;
const CANCELLED: u32 = u32::MAX;

fn validate_operation(id: &str) -> Result<(), String> {
    if id.len() != 32
        || !id
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
    {
        return Err("restore.invalid".into());
    }
    Ok(())
}

struct Running<'a>(&'a str);

impl Drop for Running<'_> {
    fn drop(&mut self) {
        CURRENT.with_borrow_mut(Option::take);
        if let Ok(mut active) = ACTIVE.lock() {
            active.remove(self.0);
        }
    }
}

/// Scope the job to this process, database and opaque picker attempt. Do not
/// accept a path or profile from a browser or retain tokens after the call.
pub fn run<T>(db: &str, id: &str, task: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    validate_operation(id)?;
    let counter = Arc::new(AtomicU32::new(1));
    {
        let mut active = ACTIVE.lock().map_err(|_| "profile.busy")?;
        if active.contains_key(db) || CURRENT.with_borrow(Option::is_some) {
            return Err("profile.busy".into());
        }
        active.insert(db.to_owned(), (id.to_owned(), Arc::clone(&counter)));
    }
    let _running = Running(db);
    CURRENT.set(Some(counter));
    let result = task();
    check()?;
    result
}

/// Zero means the attempt is no longer active or hasn't started, 1–98 can
/// still roll back, and 99 has passed the final cancellation boundary.
pub fn status(db: &str, id: &str, cancel: bool) -> Result<u32, String> {
    validate_operation(id)?;
    let active = ACTIVE.lock().map_err(|_| "profile.busy")?;
    let Some((_, counter)) = active.get(db).filter(|(token, _)| token == id) else {
        return Ok(0);
    };
    if cancel {
        let _ = counter.fetch_update(Ordering::AcqRel, Ordering::Acquire, |current| {
            (current < COMMITTING).then_some(CANCELLED)
        });
    }
    Ok(match counter.load(Ordering::Acquire) {
        CANCELLED => 0,
        percent => percent,
    })
}

/// Stop staging a framed browser upload as soon as its foreground owner cancels.
pub fn upload(done: u64, length: u64) -> Result<(), String> {
    progress(1, 12, done, length)
}

pub(crate) fn check() -> Result<(), String> {
    CURRENT.with_borrow(|current| {
        if current
            .as_ref()
            .is_some_and(|value| value.load(Ordering::Acquire) == CANCELLED)
        {
            Err("restore.cancelled".into())
        } else {
            Ok(())
        }
    })
}

pub(crate) fn progress(start: u32, end: u32, done: u64, total: u64) -> Result<(), String> {
    CURRENT.with_borrow(|current| {
        if let Some(counter) = current {
            let fraction = u64::from(end - start) * done.min(total) / total.max(1);
            if counter.fetch_max(start + fraction as u32, Ordering::AcqRel) == CANCELLED {
                return Err("restore.cancelled".into());
            }
        }
        Ok(())
    })
}

pub(super) fn before_commit() -> Result<(), String> {
    progress(COMMITTING, COMMITTING, 0, 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancellation_is_scoped_and_cannot_report_a_committed_restore_as_cancelled() {
        let id = "a".repeat(32);
        let other = "b".repeat(32);
        run("restore-db", &id, || {
            progress(5, 35, 1, 2)?;
            assert_eq!(status("restore-db", &other, true)?, 0);
            assert_eq!(status("other-db", &id, true)?, 0);
            assert_eq!(status("restore-db", &id, false)?, 20);
            before_commit()?;
            assert_eq!(status("restore-db", &id, true)?, COMMITTING);
            Ok(())
        })
        .expect("restore cancellation is fenced");
        assert_eq!(status("restore-db", &id, true).expect("expired job"), 0);
        let result = run("restore-db", &id, || {
            status("restore-db", &id, true)?;
            before_commit()
        });
        assert_eq!(
            result.expect_err("restore interrupted"),
            "restore.cancelled"
        );
    }
}
