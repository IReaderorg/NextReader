//! SQLite metadata and snapshot checks. Public state never includes a
//! credential, checkpoint, original text, or the provider's error body.
use super::{Issue, MAX_TASKS, Request, State, Status, Task};
use crate::{
    data::{reading_rules, translations},
    domain::{
        reading_preferences::ReadingServer,
        translation_service::{MAX_INPUT_BYTES, validate_input},
        translations::{TranslationRecord, source_hash},
    },
};
use rusqlite::{Connection, OptionalExtension, Row, params};
use serde::Deserialize;
use std::collections::HashSet;

const FIELDS: &str =
    "id,book_id,ordinal,title,status,done,total,issue,foreground,saved,glossary,revision";
const GROUP_BYTES: usize = 32 * 1024 * 1024;

pub(super) fn paused(conn: &Connection) -> Result<bool, Issue> {
    Ok(conn.query_row(
        "SELECT paused FROM translation_queue WHERE singleton=1",
        [],
        |r| r.get(0),
    )?)
}

fn row(row: &Row<'_>) -> rusqlite::Result<Task> {
    fn parse<'a, T: Deserialize<'a>>(key: &'a str) -> rusqlite::Result<T> {
        T::deserialize(serde::de::value::StrDeserializer::<serde::de::value::Error>::new(key))
            .map_err(|_| rusqlite::Error::InvalidQuery)
    }
    Ok(Task {
        id: row.get(0)?,
        book_id: row.get(1)?,
        chapter_index: row.get(2)?,
        title: row.get(3)?,
        status: parse(row.get_ref(4)?.as_str()?)?,
        done: row.get(5)?,
        total: row.get(6)?,
        issue: row.get_ref(7)?.as_str_or_null()?.map(parse).transpose()?,
        foreground: row.get(8)?,
        saved: row.get(9)?,
        use_glossary: row.get(10)?,
        revision: row.get(11)?,
        http_status: None,
        detail: None,
    })
}

pub(super) fn snapshot(
    conn: &Connection,
    owner: &str,
    submitted: Vec<String>,
) -> Result<State, Issue> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {FIELDS},owner=?1 FROM translation_jobs WHERE foreground=0 OR owner=?1 ORDER BY sequence LIMIT ?2"
    ))?;
    let tasks = stmt
        .query_map(params![owner, MAX_TASKS as u32 + 1], |r| {
            let mut task = row(r)?;
            // A read may come from another live process. Never take over
            // work until that user explicitly retries it in this session.
            if !r.get::<_, bool>(12)? && matches!(task.status, Status::Queued | Status::Running) {
                task.status = Status::Failed;
                task.issue = Some(Issue::Interrupted);
            }
            Ok(task)
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if tasks.len() > MAX_TASKS {
        return Err(Issue::TooLarge);
    }
    Ok(State {
        paused: paused(conn)?,
        tasks,
        submitted,
    })
}

/// Compare the real stored rows, never the interrupted projection of work
/// running under another owner. Any mismatch rolls back the entire selection.
pub(super) fn remove_reviewed(tx: &rusqlite::Transaction<'_>, tasks: &[Task]) -> Result<(), Issue> {
    let mut remove = tx.prepare(&format!(
        "DELETE FROM translation_jobs WHERE id=?1 AND foreground=0
         AND status IN ('completed','failed','cancelled') AND issue IS NOT 'interrupted'
         RETURNING {FIELDS}"
    ))?;
    for expected in tasks {
        let mut normalized = expected.clone();
        normalized.http_status = None;
        normalized.detail = None;
        if remove.query_row([&expected.id], row).optional()?.as_ref() != Some(&normalized) {
            return Err(Issue::Stale);
        }
    }
    Ok(())
}

pub(super) struct Job {
    pub task: Task,
    pub owner: String,
    pub source_hash: String,
    pub(super) provider_hash: String,
    prior_stamp: Option<i64>,
    pub plan_hash: Option<String>,
}

pub(super) fn job(conn: &Connection, id: &str) -> Result<Job, Issue> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {FIELDS},source_hash,provider_hash,prior_stamp,plan_hash,owner FROM translation_jobs WHERE id=?1"
    ))?;
    stmt.query_row([id], |r| {
        Ok(Job {
            task: row(r)?,
            source_hash: r.get(12)?,
            provider_hash: r.get(13)?,
            prior_stamp: r.get(14)?,
            plan_hash: r.get(15)?,
            owner: r.get(16)?,
        })
    })
    .optional()?
    .ok_or(Issue::Stale)
}

pub(super) fn settings(conn: &Connection, revision: i64) -> Result<(ReadingServer, String), Issue> {
    if reading_rules::revision_in(conn).map_err(|_| Issue::Storage)? != revision {
        return Err(Issue::Stale);
    }
    let server = reading_rules::server_in(conn)
        .map_err(|error| {
            if error == "rules.server" {
                Issue::Rejected
            } else {
                Issue::Storage
            }
        })?
        .ok_or(Issue::Rejected)?;
    let canonical = serde_json::to_string(&server).map_err(|_| Issue::Storage)?;
    Ok((server, source_hash(&canonical)))
}

fn previous(conn: &Connection, book: u32, chapter: u32) -> Result<Option<i64>, Issue> {
    Ok(conn
        .query_row(
            "SELECT updated_at_ms FROM saved_translations WHERE book_id=?1 AND ordinal=?2",
            params![book, chapter],
            |r| r.get(0),
        )
        .optional()?)
}

// Equal timestamps are valid for manual saves. Bind replacement approval to
// the saved content too, keeping the chapter hash and public records unchanged.
fn approval(provider: &str, prior: Option<&TranslationRecord>) -> Result<String, Issue> {
    let Some(prior) = prior else {
        return Ok(provider.to_owned());
    };
    let fields = serde_json::to_string(&(
        provider,
        prior.updated_at_ms,
        &prior.title,
        &prior.source_lang,
        &prior.target_lang,
        &prior.source_hash,
        source_hash(&prior.text),
    ))
    .map_err(|_| Issue::Storage)?;
    Ok(source_hash(&fields))
}

pub(super) struct Inputs {
    pub server: ReadingServer,
    pub original: String,
    prior: Option<TranslationRecord>,
}

impl Inputs {
    // Compare the borrowed values in SQLite. Avoid hashing a large saved
    // translation again before every provider request and during publication.
    fn unchanged(&self, conn: &Connection, book: u32, index: u32) -> Result<bool, Issue> {
        let Some(prior) = &self.prior else {
            return Ok(previous(conn, book, index)?.is_none());
        };
        Ok(conn
            .prepare_cached(
                "SELECT 1 FROM saved_translations WHERE book_id=?1 AND ordinal=?2
                 AND updated_at_ms=?3 AND title=?4 AND source_lang=?5 AND target_lang=?6
                 AND source_hash=?7 AND text=?8",
            )?
            .exists(params![
                book,
                index,
                prior.updated_at_ms,
                prior.title,
                prior.source_lang,
                prior.target_lang,
                prior.source_hash,
                prior.text
            ])?)
    }
}

pub(super) fn chapter(conn: &Connection, book: u32, index: u32) -> Result<(String, String), Issue> {
    let mut stmt = conn.prepare_cached(
        "SELECT CASE WHEN octet_length(title)<=2048 THEN title END,
                CASE WHEN octet_length(body)<=?3 THEN body END
         FROM chapters WHERE book_id=?1 AND ordinal=?2 AND available=1",
    )?;
    let mut rows = stmt.query(params![book, index, MAX_INPUT_BYTES as u32])?;
    let row = rows.next()?.ok_or(Issue::Stale)?;
    let title: String = row.get::<_, Option<String>>(0)?.ok_or(Issue::TooLarge)?;
    let text: String = row.get::<_, Option<String>>(1)?.ok_or(Issue::TooLarge)?;
    if title.contains('\0') {
        return Err(Issue::Rejected);
    }
    validate_input(&text)?;
    Ok((title, text))
}

impl Job {
    pub(super) fn load(&self, conn: &Connection, speech: Option<&str>) -> Result<Inputs, Issue> {
        let task = &self.task;
        let (server, fingerprint) = settings(conn, task.revision)?;
        let mut prior = None;
        let source = if let Some(index) = task.chapter_index {
            let (title, body) = chapter(conn, task.book_id, index)?;
            prior = translations::get_in(conn, task.book_id, index, false)
                .map_err(|_| Issue::Storage)?;
            if title != task.title
                || prior.as_ref().map(|row| row.updated_at_ms) != self.prior_stamp
            {
                return Err(Issue::Stale);
            }
            body
        } else {
            speech.ok_or(Issue::Interrupted)?.to_owned()
        };
        let approval = approval(&fingerprint, prior.as_ref())?;
        // A provider-only fingerprint cannot prove which earlier text
        // was approved for replacement. Old replacements need fresh approval.
        if approval != self.provider_hash || source_hash(&source) != self.source_hash {
            return Err(Issue::Stale);
        }
        Ok(Inputs {
            server,
            original: source,
            prior,
        })
    }

    /// Check the exact source even after a download, provider change or a
    /// simultaneous manual translation. SQLite borrows the prepared parameter
    /// while doing the comparison, so no full chapter comes back to the worker.
    pub(super) fn current(&self, conn: &Connection, inputs: &Inputs) -> Result<(), Issue> {
        let task = &self.task;
        if !conn
            .prepare_cached(
                "SELECT 1 FROM translation_jobs WHERE id=?1 AND owner=?2 AND status='running'",
            )?
            .exists(params![task.id, self.owner])?
        {
            return Err(Issue::Cancelled);
        }
        if settings(conn, task.revision)?.0 != inputs.server {
            return Err(Issue::Stale);
        }
        if let Some(index) = task.chapter_index {
            let matches: bool = conn
                .prepare_cached(
                    "SELECT EXISTS(SELECT 1 FROM chapters WHERE book_id=?1 AND ordinal=?2
                 AND available=1 AND title=?3 AND body=?4)",
                )?
                .query_row(
                    params![task.book_id, index, task.title, inputs.original],
                    |r| r.get(0),
                )?;
            if !matches || !inputs.unchanged(conn, task.book_id, index)? {
                return Err(Issue::Stale);
            }
        }
        Ok(())
    }
}

pub(super) struct Submitted {
    pub ids: Vec<String>,
    pub added: Vec<String>,
}

fn active(conn: &Connection, book: u32, ordinal: Option<u32>) -> Result<Option<String>, Issue> {
    Ok(conn.prepare_cached(
        "SELECT id FROM translation_jobs WHERE book_id=?1 AND ordinal=?2 AND status IN ('queued','running')"
    )?.query_row(params![book,ordinal],|r|r.get(0)).optional()?)
}

pub(super) fn exclusive_slot(
    conn: &Connection,
    book: u32,
    chapter_index: u32,
    replace: bool,
) -> Result<(), Issue> {
    if paused(conn)? || (!replace && previous(conn, book, chapter_index)?.is_some()) {
        return Err(Issue::Busy);
    }
    Ok(())
}

pub(super) fn preview(
    conn: &Connection,
    book: u32,
    index: u32,
    replace: bool,
) -> Result<(String, String), Issue> {
    exclusive_slot(conn, book, index, replace)?;
    if active(conn, book, Some(index))?.is_some() {
        return Err(Issue::Busy);
    }
    chapter(conn, book, index)
}

pub(super) fn enqueue(
    conn: &Connection,
    owner: &str,
    request: &Request,
) -> Result<Submitted, Issue> {
    let (_, fingerprint) = settings(conn, request.revision)?;
    let book = request.book_id;
    if !conn
        .prepare_cached("SELECT 1 FROM books WHERE id=?")?
        .exists([book])?
    {
        return Err(Issue::Stale);
    }
    let foreground = request.text.is_some();
    conn.execute("DELETE FROM translation_jobs WHERE foreground=1 AND owner<>?1 AND touched_at<unixepoch()-?2",
        params![owner, super::RESULT_LIFETIME.as_secs() as i64])?;
    let mut count: u32 =
        conn.query_row("SELECT count(*) FROM translation_jobs", [], |r| r.get(0))?;
    let mut entries = Submitted {
        ids: vec![],
        added: vec![],
    };
    let mut seen = HashSet::new();
    let mut budget = GROUP_BYTES;
    let indices = request
        .chapter_indices
        .iter()
        .copied()
        .map(Some)
        .chain(request.chapter_indices.is_empty().then_some(None));
    for ordinal in indices {
        if !seen.insert(ordinal) {
            continue;
        }
        let (title, hash, prior) = match ordinal {
            Some(index) => {
                let (title, source) = chapter(conn, book, index)?;
                budget = budget.checked_sub(source.len()).ok_or(Issue::TooLarge)?;
                if request.text.as_ref().is_some_and(|text| *text != source) {
                    return Err(Issue::Stale);
                }
                let prior =
                    translations::get_in(conn, book, index, false).map_err(|_| Issue::Storage)?;
                if let Some(entry) = &prior {
                    budget = budget
                        .checked_sub(entry.text.len())
                        .ok_or(Issue::TooLarge)?;
                }
                (title, source_hash(&source), prior)
            }
            None => (
                String::new(),
                source_hash(request.text.as_deref().ok_or(Issue::Empty)?),
                None,
            ),
        };
        let approved = approval(&fingerprint, prior.as_ref())?;
        let stamp = prior.as_ref().map(|entry| entry.updated_at_ms);
        let existing = active(conn, book, ordinal)?;
        if let Some(id) = existing {
            let previous = job(conn, &id)?;
            if foreground
                || previous.task.foreground
                || previous.task.use_glossary != request.use_glossary
                || previous.task.revision != request.revision
                || previous.prior_stamp != stamp
                || previous.provider_hash != approved
                || previous.source_hash != hash
            {
                return Err(Issue::Busy);
            }
            entries.ids.push(id);
            continue;
        }
        if count >= MAX_TASKS as u32 {
            return Err(Issue::TooLarge);
        }
        count += 1;
        let id: String = conn.prepare_cached(
            "INSERT INTO translation_jobs(id,book_id,ordinal,title,foreground,glossary,revision,
                     provider_hash,source_hash,prior_stamp,status,owner)
             VALUES(lower(hex(randomblob(16))),?1,?2,?3,?4,?5,?6,?7,?8,?9,'queued',?10) RETURNING id"
        )?.query_row(
            params![book, ordinal, title, foreground, request.use_glossary, request.revision,
                    approved, hash, stamp,owner],
            |r| r.get(0)
        )?;
        entries.ids.push(id.clone());
        entries.added.push(id);
    }
    Ok(entries)
}

pub(super) fn cancel(conn: &Connection, id: &str, owner: Option<&str>) -> Result<bool, Issue> {
    Ok(conn.execute(
        "UPDATE translation_jobs SET status='cancelled',issue='cancelled'
         WHERE id=?1 AND status IN ('queued','running') AND (?2 IS NULL OR owner=?2)",
        params![id, owner],
    )? == 1)
}

pub(super) fn retry(
    conn: &Connection,
    owner: &str,
    id: &str,
    speech: Option<&str>,
    replace_existing: Option<bool>,
) -> Result<bool, Issue> {
    let job = job(conn, id)?;
    let task = &job.task;
    let interrupted = !task.foreground
        && job.owner != owner
        && matches!(task.status, Status::Queued | Status::Running);
    if let Some(replace) = replace_existing {
        // The queue or previous slot may have changed during key input.
        if task.foreground || (interrupted && !replace) {
            return Err(Issue::Busy);
        }
        exclusive_slot(
            conn,
            task.book_id,
            task.chapter_index.ok_or(Issue::Stale)?,
            replace,
        )?;
    }
    if task.foreground && job.owner != owner {
        return Err(Issue::Interrupted);
    }
    if !interrupted && !matches!(task.status, Status::Failed | Status::Cancelled) {
        return Err(Issue::Busy);
    }
    job.load(conn, speech)?;
    let changed = conn.execute(
        "UPDATE OR IGNORE translation_jobs SET status='queued',issue=NULL,owner=?2,touched_at=unixepoch() WHERE id=?1",
        params![id,owner],
    )?;
    if changed == 0 {
        return Err(Issue::Busy);
    }
    Ok(task.foreground)
}
