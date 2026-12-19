//! One-time whole-preference migration. Diagnostics, OAuth callback state,
//! credentials and arbitrary unknown fields are never copied into live rows.
use super::{
    MAX_CHANGES, MAX_DATA, MAX_DEVICES, MAX_TIME, db_error, drive, strategy_from_key, valid_device,
    valid_id, valid_text,
};
use crate::data::feature_preferences::LegacyRows;
use crate::domain::cloud_sync::{CloudDevice, CloudDrive};
use rusqlite::{Connection, params};
use serde::{Deserialize, Deserializer};
use serde_json::{Value, value::RawValue};
use std::borrow::Cow;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot<'a> {
    #[serde(borrow)]
    queue: Option<&'a RawValue>,
    #[serde(borrow)]
    conflicts: Option<&'a RawValue>,
    #[serde(borrow)]
    devices: Option<&'a RawValue>,
    #[serde(borrow)]
    conflict_strategy: Option<&'a RawValue>,
    #[serde(borrow)]
    last_synced_at_ms: Option<&'a RawValue>,
    #[serde(borrow)]
    oauth: Option<&'a RawValue>,
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
struct OAuth {
    google_client_id: String,
    google_account_label: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct OldChange {
    id: String,
    entity_type: String,
    entity_id: String,
    #[serde(default)]
    title: String,
    #[serde(alias = "localSummary")]
    summary: String,
    #[serde(alias = "localUpdatedAtMs")]
    updated_at_ms: i64,
    remote_summary: Option<String>,
    remote_updated_at_ms: Option<i64>,
    #[serde(default)]
    attempts: u32,
}

impl OldChange {
    fn valid(&self, conflict: bool) -> bool {
        let entity = match self.entity_type.as_str() {
            "book" => {
                valid_id(&self.entity_id)
                    && self.entity_id != "library"
                    && !self.entity_id.starts_with("nr1-")
            }
            "library_snapshot" => self.entity_id == "library",
            _ => false,
        };
        entity
            && valid_id(&self.id)
            && valid_text(&self.title, 4096)
            && valid_text(&self.summary, 2048)
            && !self.summary.is_empty()
            && (0..=MAX_TIME).contains(&self.updated_at_ms)
            && self.remote_summary.is_some() == conflict
            && self.remote_updated_at_ms.is_some() == conflict
            && self
                .remote_summary
                .as_deref()
                .is_none_or(|s| !s.is_empty() && valid_text(s, 2048))
            && self
                .remote_updated_at_ms
                .is_none_or(|s| (0..=MAX_TIME).contains(&s))
    }
}

fn array<'a>(raw: Option<&'a RawValue>, complete: &mut bool) -> Vec<&'a RawValue> {
    let Some(value) = raw else { return Vec::new() };
    match serde_json::Deserializer::from_str(value.get()).deserialize_seq(LegacyRows) {
        Ok(rows) => rows,
        Err(_) => {
            *complete = false;
            Vec::new()
        }
    }
}

fn import_changes(
    conn: &Connection,
    snapshot: &Snapshot<'_>,
    complete: &mut bool,
) -> Result<(), String> {
    let mut insert=conn.prepare_cached(
        "INSERT INTO cloud_changes(id,kind,entity_id,title,local_summary,local_updated,remote_summary,remote_updated,attempts,failure)
         VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) ON CONFLICT DO NOTHING"
    ).map_err(db_error)?;
    let mut count = 0;
    // Prefer an unresolved decision over a second, stale queued copy.
    for (conflict, raw) in [(true, snapshot.conflicts), (false, snapshot.queue)] {
        for row in array(raw, complete) {
            let Ok(entry) = serde_json::from_str::<OldChange>(row.get()) else {
                *complete = false;
                continue;
            };
            if count == MAX_CHANGES || !entry.valid(conflict) {
                *complete = false;
                continue;
            }
            let failure = (entry.attempts > 0).then_some("network");
            let inserted = insert
                .execute(params![
                    entry.id,
                    entry.entity_type,
                    entry.entity_id,
                    entry.title,
                    entry.summary,
                    entry.updated_at_ms,
                    entry.remote_summary,
                    entry.remote_updated_at_ms,
                    entry.attempts,
                    failure
                ])
                .map_err(db_error)?;
            count += inserted;
            *complete &= inserted != 0;
        }
    }
    Ok(())
}

fn import_devices(
    conn: &Connection,
    raw: Option<&RawValue>,
    complete: &mut bool,
) -> Result<(), String> {
    let mut devices = Vec::new();
    for row in array(raw, complete) {
        let Ok(mut device) = serde_json::from_str::<CloudDevice>(row.get()) else {
            *complete = false;
            continue;
        };
        if !valid_device(&device)
            || devices
                .iter()
                .any(|d: &CloudDevice| d.id == device.id || (d.is_current && device.is_current))
        {
            *complete = false;
            continue;
        }
        if device.is_current && device.name == format!("This {}", device.platform) {
            device.name.clear();
        }
        if devices.len() >= MAX_DEVICES
            || (!device.is_current
                && devices.iter().filter(|d| !d.is_current).count() >= MAX_DEVICES - 1)
        {
            *complete = false;
            continue;
        }
        devices.push(device);
    }
    if devices.iter().any(|d| d.is_current) {
        // Replace the provisional identity created by an early read, never a
        // device that has been edited or revoked after the migration marker.
        conn.execute("DELETE FROM cloud_devices WHERE is_current=1", [])
            .map_err(db_error)?;
    }
    for device in devices {
        let inserted=conn.execute(
            "INSERT INTO cloud_devices(id,name,platform,fingerprint,added_at,last_active_at,is_current,revoked)
             VALUES(?1,?2,?3,?4,?5,?6,?7,?8) ON CONFLICT DO NOTHING",
            params![device.id,device.name,device.platform,device.fingerprint,device.added_at_ms,
                device.last_active_at_ms,device.is_current,device.revoked]).map_err(db_error)?;
        *complete &= inserted != 0;
    }
    Ok(())
}

pub(in crate::data) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    if raw.len() > MAX_DATA {
        return Ok(false);
    }
    let Ok(old) = serde_json::from_str::<Snapshot<'_>>(raw) else {
        return Ok(false);
    };
    if conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM feature_imports WHERE name=?1 AND from_sqlite=1)",
            [super::FEATURE_KEY],
            |r| r.get::<_, bool>(0),
        )
        .map_err(db_error)?
    {
        return Ok(false);
    }
    let mut complete = true;
    let strategy = old
        .conflict_strategy
        .and_then(|raw| serde_json::from_str::<String>(raw.get()).ok())
        .filter(|key| strategy_from_key(key).is_some());
    let stamp = old
        .last_synced_at_ms
        .and_then(|v| serde_json::from_str::<i64>(v.get()).ok())
        .filter(|time| (0..=MAX_TIME).contains(time));
    if strategy.is_none() && old.conflict_strategy.is_some()
        || stamp.is_none() && old.last_synced_at_ms.is_some()
    {
        complete = false;
    }
    // The old adapter always serialized the default, including untouched settings.
    let strategy = strategy.filter(|key| key != "mergeLatest");
    conn.execute(
        "UPDATE cloud_state SET strategy=coalesce(?1,strategy),synced_at=?2,revision=revision+1",
        params![strategy, stamp.unwrap_or_default()],
    )
    .map_err(db_error)?;
    import_devices(conn, old.devices, &mut complete)?;
    import_changes(conn, &old, &mut complete)?;
    if let Some(oauth) = old.oauth {
        match serde_json::from_str::<OAuth>(oauth.get()) {
            Ok(old) => {
                let drive = CloudDrive {
                    client_id: old.google_client_id.trim().to_owned(),
                    account_label: old.google_account_label.trim().to_owned(),
                    // No legacy browser verifier or callback listener survives.
                    ..CloudDrive::default()
                };
                if let Err(error) = drive::write_metadata(conn, &drive) {
                    if error != super::INVALID {
                        return Err(error);
                    }
                    complete = false;
                }
            }
            Err(_) => complete = false,
        }
    }
    Ok(complete)
}

/// Recovery keeps only known local fields. Never preserve a raw OAuth state,
/// provider failure, credential or callback URI in a plain-text tombstone.
pub(in crate::data) fn recovery_json(json: &str) -> Cow<'_, str> {
    let sanitized = serde_json::from_str::<String>(json)
        .ok()
        .filter(|raw| raw.len() <= MAX_DATA)
        .and_then(|raw| {
            let legacy = serde_json::from_str::<Snapshot<'_>>(&raw).ok()?;
            let mut safe = serde_json::Map::new();
            for (key, input) in [
                ("queue", legacy.queue),
                ("conflicts", legacy.conflicts),
                ("devices", legacy.devices),
            ] {
                let mut valid = true;
                let list = array(input, &mut valid)
                    .into_iter()
                    .filter_map(|row| {
                        if row.get().len() > 16384 {
                            return None;
                        }
                        let Value::Object(mut data) =
                            serde_json::from_str::<Value>(row.get()).ok()?
                        else {
                            return None;
                        };
                        data.retain(|name, value| {
                            matches!(
                                name.as_str(),
                                "id" | "entityType"
                                    | "entityId"
                                    | "summary"
                                    | "title"
                                    | "updatedAtMs"
                                    | "localSummary"
                                    | "remoteSummary"
                                    | "localUpdatedAtMs"
                                    | "remoteUpdatedAtMs"
                                    | "attempts"
                                    | "name"
                                    | "platform"
                                    | "fingerprint"
                                    | "addedAtMs"
                                    | "lastActiveAtMs"
                                    | "isCurrent"
                                    | "revoked"
                            ) && !value.is_array()
                                && !value.is_object()
                        });
                        Some(Value::Object(data))
                    })
                    .collect();
                safe.insert(key.into(), Value::Array(list));
            }
            serde_json::to_string(&Value::Object(safe).to_string()).ok()
        });
    Cow::Owned(sanitized.unwrap_or_else(|| "\"{}\"".into()))
}
