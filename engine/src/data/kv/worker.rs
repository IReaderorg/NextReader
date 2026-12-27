//! Same-process Android work reads the authoritative profile at admission.
//! A worker must not finish in a later session, even after private mode is
//! switched back off. Its hot cancellation path never opens the database.
use super::{Connection, LegacySource, completed, db_error};
use rusqlite::OptionalExtension;
use std::sync::{Mutex, MutexGuard};

pub(crate) const PRIVATE: &str = "flutter.incognito";
const ALERTS: &str = "flutter.platform.automation.v1";
const DENIED: &str = "settings.unavailable";

static SESSION: Mutex<i64> = Mutex::new(1);

/// Invalidate workers before a change and exclude new admissions until
/// SQLite finishes. A reader never waits for a writer holding a database.
pub(crate) fn changing() -> Result<MutexGuard<'static, i64>, String> {
    let mut epoch = SESSION.lock().map_err(|_| DENIED)?;
    *epoch = epoch.checked_add(1).ok_or(DENIED)?;
    Ok(epoch)
}

pub(crate) fn current(epoch: i64) -> bool {
    SESSION.try_lock().is_ok_and(|value| *value == epoch)
}

pub(crate) fn admit(conn: &Connection) -> Result<i64, String> {
    let epoch = *SESSION.try_lock().map_err(|_| DENIED)?;
    // An incomplete migration can still have an OS-only privacy choice.
    if !completed(conn, LegacySource::Native)? {
        return Err(DENIED.into());
    }
    let public = conn
        .query_row(
            "SELECT value_type='Bool' AND value_json='false' FROM app_kv WHERE key=?1",
            [PRIVATE],
            |row| row.get::<_, bool>(0),
        )
        .optional()
        .map_err(db_error)?
        .unwrap_or(true);
    if !public || !current(epoch) {
        return Err(DENIED.into());
    }
    Ok(epoch)
}

/// Empty means quiet hours are off. Errors suppress optional notifications.
pub(crate) fn quiet_hours(conn: &Connection) -> Result<Vec<i32>, String> {
    let epoch = admit(conn)?;
    let raw = conn
        .query_row(
            "SELECT CASE WHEN value_type='String' AND length(CAST(value_json AS BLOB))<=16384
                     THEN value_json END FROM app_kv WHERE key=?1",
            [ALERTS],
            |row| row.get::<_, String>(0),
        )
        .optional()
        .map_err(db_error)?;
    let mut minutes = Vec::new();
    if let Some(raw) = raw {
        let json = serde_json::from_str::<String>(&raw).map_err(|_| DENIED)?;
        let policy = serde_json::from_str::<serde_json::Map<String, serde_json::Value>>(&json)
            .map_err(|_| DENIED)?;
        let number = |name: &str, fallback, limit| match policy.get(name) {
            None => Ok(fallback),
            Some(value) => value.as_u64().filter(|n| *n < limit).ok_or(DENIED),
        };
        match policy.get("quietHoursEnabled") {
            None | Some(serde_json::Value::Bool(false)) => {}
            Some(serde_json::Value::Bool(true)) => {
                let start =
                    60 * number("quietStartHour", 22, 24)? + number("quietStartMinute", 0, 60)?;
                let end = 60 * number("quietEndHour", 8, 24)? + number("quietEndMinute", 0, 60)?;
                minutes.extend([start as i32, end as i32]);
            }
            _ => return Err(DENIED.into()),
        }
    }
    if !current(epoch) {
        return Err(DENIED.into());
    }
    Ok(minutes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::kv::{clear, import_legacy, remove, set};
    use crate::data::sqlite::SqliteLibrary;

    #[test]
    fn workers_use_imported_settings_and_never_rejoin_a_changed_session() {
        let dir = tempfile::tempdir().expect("private worker directory");
        let db = dir.path().join("library.sqlite3");
        let db = db.to_str().expect("UTF-8 database path");
        drop(SqliteLibrary::open(db).expect("initialize the profile"));
        let reader = Connection::open_with_flags(db, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
            .expect("open a worker reader");
        assert!(admit(&reader).is_err());
        assert!(quiet_hours(&reader).is_err());
        import_legacy(db, LegacySource::Native, vec![]).expect("complete migration");
        let first = admit(&reader).expect("fresh public profile");
        assert!(quiet_hours(&reader).expect("no schedule").is_empty());

        let write = |key: &str, ty: &str, raw: &str| {
            set(db, key.into(), ty.into(), raw.into()).expect("persist worker preference")
        };
        let editor = |raw: &str| {
            write(
                ALERTS,
                "String",
                &serde_json::to_string(raw).expect("encode automation settings"),
            )
        };
        editor(r#"{"quietHoursEnabled":true, "quietStartMinute":15, "quietEndHour":7}"#);
        assert_eq!(quiet_hours(&reader).expect("configured hours"), [1335, 420]);
        assert!(current(first));
        editor(r#"{"quietHoursEnabled":true,"quietStartHour":24}"#);
        assert!(quiet_hours(&reader).is_err());
        editor("broken");
        assert!(quiet_hours(&reader).is_err());
        editor(&" ".repeat(16385));
        assert!(quiet_hours(&reader).is_err());
        editor(r#"{"quietHoursEnabled":false}"#);

        write(PRIVATE, "Bool", "true");
        assert!(!current(first));
        assert!(admit(&reader).is_err());
        assert!(quiet_hours(&reader).is_err());
        write(PRIVATE, "Bool", "false");
        assert!(!current(first));
        let next = admit(&reader).expect("private mode ended");
        assert!(
            quiet_hours(&reader)
                .expect("quiet hours disabled")
                .is_empty()
        );
        write(PRIVATE, "String", r#""false""#);
        assert!(!current(next));
        assert!(admit(&reader).is_err());
        remove(db, PRIVATE.into()).expect("remove malformed setting");
        let reopened = admit(&reader).expect("restored default");
        clear(db, "flutter.".into(), Some(vec![ALERTS.into()])).expect("clear schedule settings");
        assert!(current(reopened));
        clear(db, "flutter.".into(), None).expect("clear privacy settings");
        assert!(!current(reopened));
        let guard = changing().expect("begin a privacy update");
        assert!(admit(&reader).is_err());
        assert!(!current(*guard));
    }
}
