use super::snapshot;
use jni::{
    JNIEnv,
    objects::{JObject, JString, JValue},
    sys::{JNI_FALSE, JNI_TRUE, jboolean, jint},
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
