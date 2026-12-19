//! Pull, validate the complete plan, then conditionally write each previously
//! observed remote version. An interrupted run can replay the same snapshot.
use super::{BATCH, Client, NETWORK, PAGE, REMOTE, Reply, STORAGE, transaction, valid_text};
use crate::data::cloud_sync::{
    MAX_TIME,
    changes::{self, Change, Version},
    db_error, strategy_from_key,
};
use crate::domain::cloud_sync::{CloudFailure, CloudStrategy, CloudSyncState};
use rusqlite::{Connection, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Value, json};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

#[derive(Deserialize)]
#[serde(untagged)]
enum Timestamp {
    Epoch(i64),
    Iso(String),
}

#[derive(Deserialize)]
struct Row {
    user_id: String,
    book_id: String,
    last_chapter_slug: Option<String>,
    last_scroll_position: Option<f64>,
    updated_at: Option<Timestamp>,
}

pub(super) struct Record {
    summary: String,
    scroll: f64,
    stamp: i64,
    filter: String,
    iso: bool,
}

pub(super) fn decode(
    bytes: &[u8],
    user: &str,
    library: bool,
) -> Result<Vec<(String, Record)>, String> {
    let rows: Vec<&serde_json::value::RawValue> =
        serde_json::from_slice(bytes).map_err(|_| REMOTE)?;
    if rows.len() > PAGE {
        return Err(REMOTE.into());
    }
    let mut records = Vec::new();
    for raw in rows {
        let row: Row = serde_json::from_str(raw.get()).map_err(|_| REMOTE)?;
        if row.user_id != user || !valid_text(&row.book_id, 512) || row.book_id.is_empty() {
            return Err(REMOTE.into());
        }
        let (stamp, filter, iso) = match row.updated_at {
            Some(Timestamp::Epoch(ms)) => (ms, ms.to_string(), false),
            Some(Timestamp::Iso(text)) => {
                let time = OffsetDateTime::parse(&text, &Rfc3339).map_err(|_| REMOTE)?;
                let stamp =
                    i64::try_from(time.unix_timestamp_nanos() / 1_000_000).map_err(|_| REMOTE)?;
                (stamp, text, true)
            }
            None if library => (0, String::new(), false),
            None => return Err(REMOTE.into()),
        };
        let scroll = row.last_scroll_position.unwrap_or_default();
        let summary = row.last_chapter_slug.unwrap_or_default();
        if !(0..=MAX_TIME).contains(&stamp)
            || !(0.0..=1.0).contains(&scroll)
            || (!library && (summary.is_empty() || !valid_text(&summary, 2048)))
        {
            return Err(REMOTE.into());
        }
        records.push((
            row.book_id,
            Record {
                summary,
                scroll,
                stamp,
                filter,
                iso,
            },
        ));
    }
    Ok(records)
}

fn wire_time(stamp: i64, iso: bool) -> Result<Value, String> {
    if !(0..=MAX_TIME).contains(&stamp) {
        return Err(REMOTE.into());
    }
    if !iso {
        return Ok(Value::from(stamp));
    }
    let dt = OffsetDateTime::from_unix_timestamp_nanos(i128::from(stamp) * 1_000_000)
        .map_err(|_| REMOTE)?;
    Ok(Value::String(format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        dt.year(),
        dt.month() as u8,
        dt.day(),
        dt.hour(),
        dt.minute(),
        dt.second(),
        dt.millisecond()
    )))
}

enum Decision {
    Acknowledge,
    Conflict(Version),
    Push(Option<Record>),
    Failed(CloudFailure),
}

struct Plan {
    row: Change,
    decision: Decision,
}

impl Plan {
    fn prepare(
        conn: &Connection,
        row: Change,
        record: Option<Record>,
        strategy: CloudStrategy,
    ) -> Result<Self, String> {
        row.check_local(conn)?;
        let decision = if let Some(observed) = record {
            let remote = row.remote_version(
                conn,
                observed.summary.clone(),
                observed.stamp,
                observed.scroll,
            )?;
            let local_wins = if row.keep_local {
                row.remote.as_ref() == Some(&remote)
            } else {
                strategy.local_wins(row.local.stamp, remote.stamp)
            };
            if row.local.same_content(&remote) {
                Decision::Acknowledge
            } else if local_wins {
                Decision::Push(Some(observed))
            } else {
                Decision::Conflict(remote)
            }
        } else {
            Decision::Push(None)
        };
        Ok(Self { row, decision })
    }

    fn payload(&self, user: &str, iso: bool) -> Result<Value, String> {
        let local = &self.row.local;
        let stamp = match &self.decision {
            Decision::Push(Some(record)) => local.stamp.max(record.stamp + 1),
            _ => local.stamp,
        };
        Ok(
            json!({"user_id":user,"book_id":self.row.entity_id,"last_chapter_slug":local.summary,
            "last_scroll_position":local.progress.unwrap_or_default(),"updated_at":wire_time(stamp,iso)?}),
        )
    }

    fn apply(&self, conn: &Connection, scope: &[u8; 32]) -> Result<(), String> {
        self.row.check_local(conn)?;
        let id = &self.row.id;
        let changed = match &self.decision {
            Decision::Acknowledge => conn.execute("DELETE FROM cloud_changes WHERE id=?1", [id]),
            Decision::Conflict(remote) => conn.execute(
                "UPDATE cloud_changes SET remote_summary=?1,remote_updated=?2,
                 remote_chapter=?3,remote_progress=?4,keep_local=0,failure=NULL,
                 scope=?5 WHERE id=?6",
                params![
                    remote.summary,
                    remote.stamp,
                    remote.chapter,
                    remote.progress,
                    scope,
                    id
                ],
            ),
            Decision::Failed(failure) => {
                let reason = if *failure == CloudFailure::Network {
                    "network"
                } else {
                    "rejected"
                };
                conn.execute(
                    "UPDATE cloud_changes SET attempts=min(4294967295,attempts+1),
                     failure=?1,scope=?2 WHERE id=?3",
                    params![reason, scope, id],
                )
            }
            Decision::Push(_) => return Err(STORAGE.into()),
        }
        .map_err(db_error)?;
        if changed != 1 {
            return Err(super::super::STALE.into());
        }
        Ok(())
    }
}

fn timestamp_mismatch(reply: &Reply) -> bool {
    if reply.status != 400 {
        return false;
    }
    let Ok(error) = serde_json::from_slice::<Value>(&reply.bytes) else {
        return false;
    };
    matches!(
        error.get("code").and_then(Value::as_str),
        Some("22007" | "22008" | "42804")
    )
}

fn outcome(
    result: Result<Reply, String>,
    updated: Option<&str>,
) -> Result<Option<CloudFailure>, String> {
    let reply = match result {
        Ok(value) => value,
        Err(e) if e == NETWORK => return Ok(Some(CloudFailure::Network)),
        Err(e) => return Err(e),
    };
    if reply.success().is_err() {
        return Ok(Some(CloudFailure::Rejected));
    }
    if let Some(id) = updated {
        // A conditional PATCH can succeed with zero affected rows. The scope
        // and timestamp predicate must match exactly one reviewed book.
        #[derive(Deserialize)]
        struct Affected {
            book_id: String,
        }
        let rows: Vec<Affected> = serde_json::from_slice(&reply.bytes).map_err(|_| REMOTE)?;
        if rows.len() != 1 || rows[0].book_id != id {
            return Ok(Some(CloudFailure::Rejected));
        }
    }
    Ok(None)
}

impl Client<'_> {
    fn create(&self, plans: &[Plan], batch: &[usize], iso: bool) -> Result<Reply, String> {
        let items = batch
            .iter()
            .map(|i| plans[*i].payload(&self.account.user, iso))
            .collect::<Result<Vec<_>, _>>()?;
        let body = if items.len() == 1 {
            serde_json::to_vec(&items[0])
        } else {
            serde_json::to_vec(&items)
        }
        .map_err(|_| STORAGE)?;
        // Plain INSERT rejects concurrent creations instead of silently
        // replacing a row added after our initial pull.
        self.send(
            "POST",
            &self.url("reading_progress")?,
            "return=minimal",
            Some(body),
            64 * 1024,
        )
    }

    fn update(&self, plan: &Plan, prior: &Record) -> Result<Reply, String> {
        let mut url = self.url("reading_progress")?;
        url.query_pairs_mut()
            .append_pair("user_id", &format!("eq.{}", self.account.user))
            .append_pair("book_id", &format!("eq.{}", plan.row.entity_id))
            .append_pair("updated_at", &format!("eq.{}", prior.filter))
            .append_pair("select", "book_id");
        let body = serde_json::to_vec(&plan.payload(&self.account.user, prior.iso)?)
            .map_err(|_| STORAGE)?;
        self.send(
            "PATCH",
            &url,
            "return=representation",
            Some(body),
            64 * 1024,
        )
    }

    pub(super) fn queue(&self) -> Result<CloudSyncState, String> {
        // Resolve the local actor before any request. Legacy text summaries
        // have no verifiable project, book or subject and stay on this device.
        let pending = transaction(self.db, TransactionBehavior::Deferred, |conn| {
            self.account.check(conn, self.revision)?;
            let pending: Vec<_> = changes::rows(conn)?
                .into_iter()
                .filter(Change::pending)
                .collect();
            if pending.is_empty() {
                return Err("cloud.empty".into());
            }
            for row in &pending {
                if row.book_id.is_none() || !self.account.accepts(row.scope) {
                    return Err("cloud.requeue".into());
                }
                row.check_local(conn).map_err(|error| {
                    if error == super::super::STALE {
                        "cloud.requeue".into()
                    } else {
                        error
                    }
                })?;
            }
            Ok(pending)
        })?;
        let mut remote = self.pull(false)?;
        let pulled = remote.len() as u32;
        let mut iso = remote.values().any(|record| record.iso);
        let mut plans = transaction(self.db, TransactionBehavior::Deferred, |conn| {
            self.account.check(conn, self.revision)?;
            let strategy = conn
                .query_row("SELECT strategy FROM cloud_state", [], |r| {
                    r.get::<_, Option<String>>(0)
                })
                .map_err(db_error)?
                .as_deref()
                .and_then(strategy_from_key)
                .unwrap_or(CloudStrategy::MergeLatest);
            let mut plans = Vec::new();
            for row in pending {
                let record = remote.remove(&row.entity_id);
                plans.push(Plan::prepare(conn, row, record, strategy)?);
            }
            Ok(plans)
        })?;
        let mut new = Vec::new();
        let mut pushed = 0;
        let mut failed = 0;
        for (i, plan) in plans.iter_mut().enumerate() {
            match &plan.decision {
                Decision::Push(Some(record)) => {
                    if let Some(failure) =
                        outcome(self.update(plan, record), Some(&plan.row.entity_id))?
                    {
                        plan.decision = Decision::Failed(failure);
                        failed += 1;
                    } else {
                        plan.decision = Decision::Acknowledge;
                        pushed += 1;
                    }
                }
                Decision::Push(None) => new.push(i),
                _ => {}
            }
        }
        for batch in new.chunks(BATCH) {
            let mut reply = self.create(&plans, batch, iso);
            if !iso && reply.as_ref().is_ok_and(timestamp_mismatch) {
                // The split-project schema uses TIMESTAMPTZ; unified installs
                // use millisecond BIGINT. Retry only a rejected time encoding.
                iso = true;
                reply = self.create(&plans, batch, true);
            }
            let failure = outcome(reply, None)?;
            for index in batch {
                plans[*index].decision = if let Some(reason) = failure {
                    failed += 1;
                    Decision::Failed(reason)
                } else {
                    pushed += 1;
                    Decision::Acknowledge
                };
            }
        }
        self.finish("queue", pushed, pulled, failed, |conn| {
            for plan in plans {
                plan.apply(conn, &self.account.scope)?;
            }
            Ok(())
        })
    }
}
