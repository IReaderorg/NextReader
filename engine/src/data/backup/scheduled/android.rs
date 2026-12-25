use super::snapshot;
use jni::{
    JNIEnv,
    objects::{JLongArray, JObject, JString, JValue},
    sys::{JNI_FALSE, JNI_TRUE, jboolean, jint, jlong},
};
use std::{
    os::fd::AsRawFd,
    panic::{AssertUnwindSafe, catch_unwind},
    path::PathBuf,
};

#[unsafe(export_name = "Java_dev_nextreader_app_storage_NativeBackup_protocol")]
pub extern "system" fn protocol(_: JNIEnv<'_>, _: JObject<'_>) -> jint {
    1
}

/// Return the oldest prefix eligible for Trash. Input contains only signed
/// journal metadata (publication time and bytes), never paths or file IDs.
#[unsafe(export_name = "Java_dev_nextreader_app_storage_NativeBackup_expired")]
pub extern "system" fn expired(
    env: JNIEnv<'_>,
    _: JObject<'_>,
    entries: JLongArray<'_>,
    maximum: jint,
    days: jint,
    mib: jint,
    now: jlong,
) -> jint {
    let decision = catch_unwind(AssertUnwindSafe(|| {
        let len = env.get_array_length(&entries).ok()?;
        if !(2..=62).contains(&len)
            || len % 2 != 0
            || !(1..=30).contains(&maximum)
            || !matches!(days, 0 | 7 | 30 | 90 | 180 | 365)
            || !matches!(mib, 0 | 128 | 256 | 512 | 1024 | 2048)
        {
            return None;
        }
        let mut metadata = [0i64; 62];
        let items = &mut metadata[..len as usize];
        env.get_long_array_region(&entries, 0, items).ok()?;
        let mut newer = now;
        let mut used = 0i64;
        let mut keep = 0;
        for pair in items.rchunks_exact(2) {
            let (at, bytes) = (pair[0], pair[1]);
            if at <= 0 || at > newer || !(1..=134_217_728).contains(&bytes) {
                return None;
            }
            newer = at;
            used += bytes;
            if keep == maximum
                || (days > 0 && now - at >= i64::from(days) * 86_400_000)
                || (mib > 0 && used > i64::from(mib) * 1_048_576)
            {
                break;
            }
            keep += 1;
        }
        (keep > 0).then_some(len / 2 - keep)
    }));
    decision.ok().flatten().unwrap_or(-1)
}

/// The observer duplicates the descriptor synchronously. A path or byte
/// array containing library data never crosses a method channel.
#[unsafe(export_name = "Java_dev_nextreader_app_storage_NativeBackup_create")]
pub extern "system" fn create(
    mut env: JNIEnv<'_>,
    _: JObject<'_>,
    root: JString<'_>,
    covers: jboolean,
    worker: JObject<'_>,
) -> jboolean {
    let copied = catch_unwind(AssertUnwindSafe(|| {
        let path: String = env.get_string(&root).ok()?.into();
        let archive = snapshot(&PathBuf::from(path), covers == JNI_TRUE, || {
            env.call_method(&worker, "proceed", "()Z", &[])
                .and_then(|v| v.z())
                .unwrap_or(false)
        })
        .ok()?;
        let bytes = i64::try_from(archive.metadata().ok()?.len()).ok()?;
        let args = [JValue::Int(archive.as_raw_fd()), JValue::Long(bytes)];
        env.call_method(&worker, "deliver", "(IJ)Z", &args)
            .and_then(|v| v.z())
            .ok()
    }));
    if matches!(copied, Ok(Some(true))) {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}
