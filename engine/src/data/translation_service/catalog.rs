//! Separate, revocable permissions for public catalog fields and subtitles.
//! Tokens, credentials, inputs and outputs remain in memory only.
use super::{Issue, access, checked_id, provider, queue, secret, session};
use crate::domain::reading_preferences::ReadingServer;
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const LIFETIME: Duration = Duration::from_secs(30 * 60);
const MAX_GRANTS: usize = 4;
const MAX_TITLES: usize = 24;
const MAX_INPUT: usize = 16 * 1024;

enum Purpose {
    Catalog { titles: bool, descriptions: bool },
    Subtitles,
}

enum Field {
    Title,
    Description,
    Subtitle,
}

pub(super) struct Grant {
    revision: i64,
    server: ReadingServer,
    key: Arc<Zeroizing<String>>,
    purpose: Purpose,
    started: Instant,
    cancelled: AtomicBool,
    active: Mutex<()>,
}

impl Grant {
    pub(super) fn valid(&self) -> bool {
        self.started.elapsed() < LIFETIME && !self.cancelled.load(Ordering::Acquire)
    }

    fn current(&self, conn: &rusqlite::Connection) -> Result<(), Issue> {
        if !self.valid() {
            return Err(Issue::Cancelled);
        }
        if queue::settings(conn, self.revision)?.0 != self.server {
            self.cancelled.store(true, Ordering::Release);
            return Err(Issue::Stale);
        }
        Ok(())
    }
}

pub fn approve(
    db: &str,
    revision: i64,
    titles: bool,
    descriptions: bool,
    api_key: String,
) -> Result<String, String> {
    issue(
        db,
        revision,
        Purpose::Catalog {
            titles,
            descriptions,
        },
        api_key,
    )
}

pub fn approve_subtitles(db: &str, revision: i64, api_key: String) -> Result<String, String> {
    issue(db, revision, Purpose::Subtitles, api_key)
}

fn issue(db: &str, revision: i64, purpose: Purpose, api_key: String) -> Result<String, String> {
    let key = secret(api_key).map_err(Issue::public)?;
    access(db, |conn, _, local| {
        if matches!(
            purpose,
            Purpose::Catalog {
                titles: false,
                descriptions: false
            }
        ) {
            return Err(Issue::Rejected);
        }
        if local.catalog.len() >= MAX_GRANTS {
            return Err(Issue::Busy);
        }
        let tx = conn.transaction()?;
        let (server, _) = queue::settings(&tx, revision)?;
        provider::check_key(&server, &key)?;
        let token: String =
            tx.query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))?;
        tx.commit()?;
        local.catalog.insert(
            token.clone(),
            Arc::new(Grant {
                revision,
                server,
                key,
                purpose,
                started: Instant::now(),
                cancelled: AtomicBool::new(false),
                active: Mutex::new(()),
            }),
        );
        Ok(token)
    })
}

pub fn revoke(db: &str, token: &str) -> Result<(), String> {
    checked_id(Some(token)).map_err(Issue::public)?;
    let shared = session(db).map_err(Issue::public)?;
    let mut local = shared.lock().map_err(|_| Issue::Storage.public())?;
    if let Some(grant) = local.catalog.remove(token) {
        grant.cancelled.store(true, Ordering::Release);
    }
    Ok(())
}

pub fn translate(
    db: &str,
    token: &str,
    description: bool,
    texts: Vec<String>,
) -> Result<Vec<String>, String> {
    let field = if description {
        Field::Description
    } else {
        Field::Title
    };
    translate_field(db, token, field, texts)
}

pub fn translate_subtitles(
    db: &str,
    token: &str,
    texts: Vec<String>,
) -> Result<Vec<String>, String> {
    translate_field(db, token, Field::Subtitle, texts)
}

fn translate_field(
    db: &str,
    token: &str,
    field: Field,
    texts: Vec<String>,
) -> Result<Vec<String>, String> {
    checked_id(Some(token)).map_err(Issue::public)?;
    let description = matches!(field, Field::Description);
    if texts.is_empty()
        || texts.len() > MAX_TITLES
        || (description && texts.len() != 1)
        || texts
            .iter()
            .any(|text| text.trim().is_empty() || text.contains('\0'))
    {
        return Err(Issue::Rejected.public());
    }
    let item_limit = match field {
        Field::Title => 1024,
        Field::Description => MAX_INPUT,
        Field::Subtitle => crate::domain::video::subtitles::MAX_CUE_BYTES,
    };
    if texts.iter().any(|text| text.len() > item_limit)
        || texts.iter().map(String::len).sum::<usize>() > MAX_INPUT
    {
        return Err(Issue::TooLarge.public());
    }
    let grant = access(db, |conn, _, local| {
        let grant = local.catalog.get(token).ok_or(Issue::Stale)?;
        let allowed = match (&grant.purpose, field) {
            (Purpose::Catalog { titles, .. }, Field::Title) => *titles,
            (Purpose::Catalog { descriptions, .. }, Field::Description) => *descriptions,
            (Purpose::Subtitles, Field::Subtitle) => true,
            _ => false,
        };
        if !allowed {
            return Err(Issue::Rejected);
        }
        let tx = conn.transaction()?;
        grant.current(&tx)?;
        tx.commit()?;
        Ok(grant.clone())
    })?;
    let _active = grant.active.try_lock().map_err(|_| Issue::Busy.public())?;
    let output = if grant.server.on_device()
        || matches!(
            grant.server.provider.as_str(),
            "googleTranslate" | "huggingFace"
        ) {
        let mut results = Vec::with_capacity(texts.len());
        for text in &texts {
            let mut plan =
                crate::domain::translation_service::Plan::for_server(text.clone(), &grant.server)
                    .map_err(Issue::public)?;
            while let Some(inputs) = plan.next() {
                let values = translate_checked(db, &grant, &inputs)?;
                plan.accept(values).map_err(Issue::public)?;
            }
            results.push(plan.finish().map_err(Issue::public)?);
        }
        results
    } else {
        let values = texts.iter().map(String::as_str).collect::<Vec<_>>();
        translate_checked(db, &grant, &values)?
    };
    if output.len() != texts.len()
        || output.iter().any(|value| {
            value.trim().is_empty()
                || value.contains('\0')
                || value.len() > if description { 64 * 1024 } else { 4096 }
        })
    {
        return Err(Issue::BadResponse.public());
    }
    Ok(output)
}

fn translate_checked(db: &str, grant: &Grant, values: &[&str]) -> Result<Vec<String>, String> {
    if grant.server.on_device() {
        let current = || access(db, |conn, _, _| grant.current(conn));
        current()?;
        let output = provider::translate(&grant.server, values, &grant.key, &grant.cancelled)
            .map_err(|error| error.issue.public())?;
        current()?;
        return Ok(output);
    }
    let delay = Duration::from_millis(
        grant
            .server
            .tuning
            .as_ref()
            .map_or(3000, |t| u64::from(t.delay_ms)),
    );
    let shared = session(db).map_err(Issue::public)?;
    let start = Instant::now();
    loop {
        if !grant.valid() {
            return Err(Issue::Cancelled.public());
        }
        let mut local = shared.lock().map_err(|_| Issue::Storage.public())?;
        let remaining = local
            .last_request
            .map_or(Duration::ZERO, |last| delay.saturating_sub(last.elapsed()));
        // Yield to interactive chapter translation. Do not retry failed HTTP requests.
        if !local.active[1] && remaining.is_zero() {
            local.last_request = Some(Instant::now());
            break;
        }
        drop(local);
        if start.elapsed() > delay + Duration::from_secs(3) {
            return Err(Issue::Busy.public());
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    let current = || {
        access(db, |conn, _, _| {
            let tx = conn.transaction()?;
            grant.current(&tx)?;
            tx.commit()?;
            Ok(())
        })
    };
    current()?;
    let output = provider::translate(&grant.server, values, &grant.key, &grant.cancelled)
        .map_err(|error| error.issue.public())?;
    current()?;
    Ok(output)
}
