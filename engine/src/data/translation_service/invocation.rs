//! A durable translation ID survives retries. A terminal request ID grants
//! control of one attempt only, including the interval before its receipt.
//! Neither that ID nor the cancellation callback goes to SQLite or the provider.
use super::{
    Action, Connection, Exclusive, Issue, Ordering, Request, Session, State, access, checked_id,
    control_inner, queue, submit,
};

#[derive(Clone, Copy)]
pub struct Invocation<'a> {
    pub request_id: &'a str,
    pub replace_existing: bool,
    pub cancelled: &'a dyn Fn() -> bool,
}

impl Invocation<'_> {
    pub fn start(self, db: &str, request: Request) -> Result<State, String> {
        submit(
            db,
            request,
            Some(Exclusive::Single(self.replace_existing)),
            Some(self),
        )
    }

    pub fn retry(self, db: &str, job: String, key: Option<String>) -> Result<State, String> {
        control_inner(db, Action::Retry, Some(job), key, Some(self))
    }

    pub(super) fn check(self, local: &Session) -> Result<(), Issue> {
        checked_id(Some(self.request_id))?;
        if (self.cancelled)() {
            return Err(Issue::Cancelled);
        }
        if lookup(local, self.request_id).is_some() {
            return Err(Issue::Busy);
        }
        Ok(())
    }

    // Still holding the session guard. The worker cannot claim this row until
    // we release the guard, even if the socket closed during SQLite commit.
    pub(super) fn acknowledge(
        self,
        conn: &Connection,
        local: &mut Session,
        mut state: State,
    ) -> Result<State, Issue> {
        if (self.cancelled)() {
            cancel(conn, local, self.request_id)?;
            return Err(Issue::Cancelled);
        }
        // Keep unrelated jobs and source-supplied chapter titles out of the receipt.
        state
            .tasks
            .retain(|task| state.submitted.contains(&task.id));
        for task in &mut state.tasks {
            task.title.clear();
        }
        Ok(state)
    }
}

fn lookup<'a>(local: &'a Session, request: &str) -> Option<&'a str> {
    local
        .invocations
        .iter()
        .find_map(|(job, owner)| (owner == request).then_some(job.as_str()))
}

pub fn poll_invocation(db: &str, request: &str) -> Result<State, String> {
    checked_id(Some(request)).map_err(Issue::public)?;
    access(db, |conn, _, local| {
        let id = lookup(local, request).ok_or(Issue::Interrupted)?;
        let tx = conn.transaction()?;
        let mut job = queue::job(&tx, id)?;
        if job.owner != local.owner || job.task.foreground {
            return Err(Issue::Interrupted);
        }
        job.task.title.clear();
        let paused = queue::paused(&tx)?;
        tx.commit()?;
        Ok(State {
            paused,
            tasks: vec![job.task],
            submitted: vec![],
        })
    })
}

pub fn cancel_invocation(db: &str, request: &str) -> Result<bool, String> {
    checked_id(Some(request)).map_err(Issue::public)?;
    access(db, |conn, _, local| cancel(conn, local, request))
}

fn cancel(conn: &Connection, local: &mut Session, request: &str) -> Result<bool, Issue> {
    let Some(id) = lookup(local, request).map(str::to_owned) else {
        return Ok(false);
    };
    if let Some(permit) = local.permits.remove(&id) {
        permit.cancelled.store(true, Ordering::Release);
    }
    queue::cancel(conn, &id, Some(&local.owner))
}
