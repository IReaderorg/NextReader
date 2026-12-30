//! Android private, same-process JNI entry points. Android owns the clock,
//! network availability and stop callback. No WorkRequest carries a path,
//! chapter, source, credential or installation identity.
use super::{
    NoticeAction, Plan, Step, periodic,
    slice::{Slice, download_batch},
};
use crate::data::{
    downloads::{STORAGE, registry, session, worker::source},
    kv::worker,
    ownership,
    sqlite::SCHEMA_VERSION,
    wasm_sources,
};
use jni::{
    JNIEnv,
    objects::{JObject, JString},
    sys::{jboolean, jint, jintArray, jlong},
};
use omnira_source_host::{http::BrowserTransport, runtime::WasmSourceHost};
use rusqlite::{Connection, OpenFlags};
use std::{
    io::ErrorKind,
    panic::{AssertUnwindSafe, catch_unwind},
    path::PathBuf,
    sync::Arc,
    time::{Duration, Instant},
};

const ARM: jint = 1;
const PAUSE: jint = 2;
const CAN_ENABLE: jint = 3;
const PENDING: jint = 4;
const REVOKE: jint = 5;

const IDLE: jint = 0;
const COMPLETE: jint = 1;
const CONTINUE: jint = 2;
const RETRY: jint = 3;
const FAILED: jint = -1;
const SCHEMA_PENDING: &str = "downloads.migration";
const SLICE_LIMIT: Duration = Duration::from_secs(120);

fn checked(run: impl FnOnce() -> Result<jint, String>) -> jint {
    catch_unwind(AssertUnwindSafe(run))
        .ok()
        .and_then(Result::ok)
        .unwrap_or(FAILED)
}

fn string(env: &mut JNIEnv<'_>, value: JString<'_>) -> Result<String, String> {
    env.get_string(&value)
        .map(Into::into)
        .map_err(|_| STORAGE.into())
}

struct Library {
    db: String,
    dir: String,
    reader: Connection,
}

impl Library {
    // Android supplies Context.filesDir here. Reject stale wakes for missing,
    // moved or older databases before invoking any normal library opener.
    fn open(root: String) -> Result<Option<Self>, String> {
        let root = PathBuf::from(root);
        let meta = root.symlink_metadata().map_err(|_| STORAGE)?;
        if !root.is_absolute() || !meta.is_dir() || ownership::link(&meta) {
            return Err(STORAGE.into());
        }
        let db = root.join("library.sqlite3");
        match ownership::database_metadata(&db) {
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
            Ok(meta) if meta.len() > 0 => {}
            _ => return Err(STORAGE.into()),
        }
        let dir = root.join("wasm_sources");
        match dir.symlink_metadata() {
            Ok(meta) if meta.is_dir() && !ownership::link(&meta) => {}
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            _ => return Err(STORAGE.into()),
        }
        let reader = Connection::open_with_flags(
            &db,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .map_err(|_| STORAGE)?;
        reader
            .execute_batch("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;")
            .map_err(|_| STORAGE)?;
        let version = reader
            .query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))
            .map_err(|_| STORAGE)?;
        if (1..SCHEMA_VERSION).contains(&version) {
            return Err(SCHEMA_PENDING.into());
        }
        if version != SCHEMA_VERSION {
            return Err(STORAGE.into());
        }
        Ok(Some(Self {
            db: db.to_str().ok_or(STORAGE)?.to_owned(),
            dir: dir.to_str().ok_or(STORAGE)?.to_owned(),
            reader,
        }))
    }

    fn has_owner(&self, owner: &str) -> Result<bool, String> {
        self.reader
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE owner GLOB ?1 AND state='queued')",
                [owner],
                |row| row.get(0),
            )
            .map_err(|_| STORAGE.into())
    }
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_protocol")]
pub extern "system" fn protocol(_: JNIEnv<'_>, _: JObject<'_>) -> jint {
    1
}

// Private JNI operations use only the app-owned directory. A missing,
// incomplete or corrupt profile never grants work or optional alerts.
#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_session")]
pub extern "system" fn session_epoch(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    previous: jlong,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        if previous != 0 {
            return worker::current(previous).then_some(previous);
        }
        let library = Library::open(string(&mut env, root).ok()?).ok()??;
        worker::admit(&library.reader).ok()
    }))
    .ok()
    .flatten()
    .unwrap_or(0)
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_alertRevision")]
pub extern "system" fn alert_revision(_: JNIEnv<'_>, _: JObject<'_>) -> jlong {
    worker::alert_revision()
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_quietHours")]
pub extern "system" fn quiet_hours(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
) -> jintArray {
    catch_unwind(AssertUnwindSafe(|| {
        let library = Library::open(string(&mut env, root).ok()?).ok()??;
        let window = worker::quiet_hours(&library.reader).ok()?;
        let values = env.new_int_array(window.len() as jint).ok()?;
        if !window.is_empty() {
            env.set_int_array_region(&values, 0, &window).ok()?;
        }
        Some(values.into_raw())
    }))
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_control")]
pub extern "system" fn control(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    epoch: jlong,
    action: jint,
) -> jint {
    checked(|| {
        let plan = Plan::new(epoch)?;
        let Some(lib) = Library::open(string(&mut env, root)?)? else {
            return Ok(i32::from(action == CAN_ENABLE));
        };
        let result = match action {
            ARM => {
                let _guard = wasm_sources::source_guard();
                let installed = wasm_sources::list_sources(&lib.dir)?;
                plan.arm(&lib.db, &installed)?
            }
            PAUSE | REVOKE => plan.pause(&lib.db, action == REVOKE)?,
            CAN_ENABLE => {
                registry::idle_after(&lib.db, Duration::ZERO) && !lib.has_owner(session()?)?
            }
            PENDING => {
                plan.observe();
                lib.has_owner(&plan.pattern)?
            }
            _ => return Err(STORAGE.into()),
        };
        Ok(i32::from(result))
    })
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_noticeControl")]
pub extern "system" fn notice_control(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    epoch: jlong,
    run: jlong,
    command: jint,
) -> jint {
    checked(|| {
        let action = match command {
            1 => NoticeAction::Pause,
            2 => NoticeAction::Resume,
            3 => NoticeAction::Cancel,
            4 => NoticeAction::CancelPaused,
            _ => return Err(STORAGE.into()),
        };
        let plan = Plan::new(epoch)?;
        let Some(lib) = Library::open(string(&mut env, root)?)? else {
            return Ok(0);
        };
        let changed = match action {
            NoticeAction::Pause | NoticeAction::Cancel => plan.notice(&lib.db, run, action, &[])?,
            NoticeAction::Resume | NoticeAction::CancelPaused => {
                let session = worker::admit(&lib.reader)?;
                let _guard = wasm_sources::source_guard();
                let installed = wasm_sources::list_sources(&lib.dir)?;
                worker::current(session) && plan.notice(&lib.db, run, action, &installed)?
            }
        };
        Ok(i32::from(changed))
    })
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_interrupt")]
pub extern "system" fn interrupt(_: JNIEnv<'_>, _: JObject<'_>, id: jlong) {
    let _ = catch_unwind(|| Slice::interrupt(id));
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_periodicControl")]
pub extern "system" fn periodic_control(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    epoch: jlong,
    action: jint,
    filter: jint,
    skip_empty: jboolean,
    queue_new: jboolean,
) -> jint {
    checked(|| {
        let Some(lib) = Library::open(string(&mut env, root)?)? else {
            return Ok(IDLE);
        };
        periodic::control(
            &lib.db,
            &lib.dir,
            &lib.reader,
            action,
            periodic::Policy {
                epoch,
                filter,
                skip_empty: skip_empty != 0,
                queue_new: queue_new != 0,
            },
        )
    })
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_periodicSlice")]
pub extern "system" fn periodic_slice(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    epoch: jlong,
    id: jlong,
    wifi_only: jboolean,
    interface: JString<'_>,
    observer: JObject<'_>,
) -> jint {
    checked(|| {
        let Some(slice) = Slice::acquire(id) else {
            return Ok(RETRY);
        };
        let Some(lib) = Library::open(string(&mut env, root)?)? else {
            return Ok(IDLE);
        };
        if periodic::control(
            &lib.db,
            &lib.dir,
            &lib.reader,
            3,
            periodic::Policy {
                epoch,
                filter: 0,
                skip_empty: false,
                queue_new: false,
            },
        )? == 0
        {
            return Ok(IDLE);
        }
        let interface = string(&mut env, interface)?;
        let wifi = match wifi_only {
            0 if interface.is_empty() => None,
            1 if !interface.is_empty() => Some(interface.as_str()),
            _ => return Ok(FAILED),
        };
        let deadline = Instant::now() + SLICE_LIMIT;
        let transport = BrowserTransport::for_scheduled_downloads(wifi)?;
        let Ok(session) = worker::admit(&lib.reader) else {
            return Ok(RETRY);
        };
        let host = WasmSourceHost::new(
            Arc::new(slice.guard_anonymous(transport, deadline, session)),
            Arc::new(omnira_source_host::webview::UnavailableWebView),
        );
        for _ in 0..8 {
            if Instant::now() >= deadline {
                return Ok(CONTINUE);
            }
            let Some(stop) = slice.begin() else {
                return Ok(RETRY);
            };
            let step = periodic::step(&lib.db, &lib.dir, &lib.reader, epoch, &host, &stop, || {
                Instant::now() < deadline
                    && env
                        .call_method(&observer, "proceed", "()Z", &[])
                        .and_then(|value| value.z())
                        .unwrap_or(false)
                    && worker::current(session)
                    && Instant::now() < deadline
            })?;
            match step {
                Step::Idle => return Ok(IDLE),
                Step::Complete => return Ok(COMPLETE),
                Step::More => {}
                Step::Deferred if Instant::now() >= deadline => return Ok(CONTINUE),
                Step::Busy | Step::Deferred => return Ok(RETRY),
            }
        }
        Ok(CONTINUE)
    })
}

#[unsafe(export_name = "Java_dev_omnira_app_storage_NativeDownloads_runSlice")]
pub extern "system" fn run_slice(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    epoch: jlong,
    id: jlong,
    wifi_only: jboolean,
    interface: JString<'_>,
    observer: JObject<'_>,
) -> jint {
    checked(|| {
        let Some(slice) = Slice::acquire(id) else {
            return Ok(RETRY);
        };
        let plan = Plan::new(epoch)?;
        let lib = match Library::open(string(&mut env, root)?) {
            Ok(Some(lib)) => lib,
            Ok(None) => return Ok(IDLE),
            // A foreground migration can finish before WorkManager asks about
            // pending rows. This was never an attempted download.
            Err(error) if error == SCHEMA_PENDING => return Ok(RETRY),
            Err(error) => return Err(error),
        };
        if !lib.has_owner(&plan.pattern)? {
            return Ok(IDLE);
        }
        let interface = string(&mut env, interface)?;
        let wifi = match wifi_only {
            0 if interface.is_empty() => None,
            1 if !interface.is_empty() => Some(interface.as_str()),
            _ => return Ok(FAILED),
        };
        let deadline = Instant::now() + SLICE_LIMIT;
        let transport = BrowserTransport::for_scheduled_downloads(wifi)?;
        let host = WasmSourceHost::new(
            Arc::new(slice.guard(transport, deadline)),
            Arc::new(omnira_source_host::webview::UnavailableWebView),
        );
        let outcome = download_batch(
            || Instant::now() >= deadline,
            || {
                env.call_method(&observer, "proceed", "()Z", &[])
                    .and_then(|v| v.z())
                    .map_err(|_| STORAGE.to_owned())
            },
            || {
                let Some(stop) = slice.begin() else {
                    return Ok(Step::Deferred);
                };
                plan.step(&lib.db, &lib.dir, &stop, &|task, current| {
                    source::fetch(&host, &lib.dir, task, current)
                })
            },
        )?;
        Ok(match outcome {
            Step::Idle => IDLE,
            Step::Complete => COMPLETE,
            Step::More => CONTINUE,
            Step::Busy | Step::Deferred => RETRY,
        })
    })
}
