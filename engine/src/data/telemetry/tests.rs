use super::*;
use std::{
    collections::HashSet,
    fs::{self, OpenOptions},
    io::Write,
    sync::Barrier,
    thread,
};

fn metrics() -> Metrics {
    Metrics {
        request_bytes: Some(7),
        response_bytes: Some(11),
        retry_count: Some(2),
        queue_us: Some(40),
        cache_hit: Some(false),
        elapsed_us: Some(120),
    }
}

#[test]
fn tracing_is_off_without_creating_a_profile_or_any_files() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    let absent = root.join("missing");
    assert_eq!(level(&absent), Level::Off);
    assert!(Trace::start(&absent, None, Layer::Engine, "open").is_none());
    assert_eq!(
        configure(&absent, Level::Timings).expect_err("expected trace operation to be refused"),
        "trace.storage"
    );
    assert!(!absent.exists());
    configure(root, Level::Off).expect("unchanged");
    assert!(Trace::start(root, None, Layer::Cli, "doctor").is_none());
    assert!(events(root, None).expect("empty").is_empty());
    assert_eq!(fs::read_dir(root).expect("directory").count(), 0);
}

#[test]
fn scoped_timings_share_the_id_but_reject_old_and_cross_profile_completions() {
    let first = tempfile::tempdir().expect("first");
    let second = tempfile::tempdir().expect("second");
    let root = first.path();
    configure(root, Level::Timings).expect("enable");
    let scope = Trace::start(root, None, Layer::Http, "shelf_window").expect("root");
    let id = scope.id().to_owned();
    assert!(valid_id(&id));
    assert_ne!(id, fresh_id().expect("new id"));
    let child = scope.child(Layer::Database, "read_chapter");
    assert_eq!(child.id(), id);
    child.finish(Some("service.timeout"), metrics());
    let late = scope.child(Layer::Cache, "cover_thumbnail");
    scope.finish(None, metrics());
    configure(root, Level::Timings).expect("idempotent");
    let rows = events(root, Some(&id)).expect("timings");
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].layer, Layer::Database);
    assert_eq!(rows[0].operation, "reading");
    assert_eq!(rows[0].error.as_deref(), Some("timeout"));
    assert!(!rows[0].success);
    assert_eq!(rows[1].operation, "library");
    assert!(rows[1].success);
    for row in rows {
        assert_eq!(row.elapsed_us, 120);
        assert!(row.request_bytes.is_none() && row.response_bytes.is_none());
        assert!(row.retry_count.is_none() && row.queue_us.is_none() && row.cache_hit.is_none());
    }
    assert!(events(second.path(), None).expect("isolated").is_empty());
    configure(root, Level::Off).expect("clear");
    assert_eq!(level(root), Level::Off);
    assert!(events(root, None).expect("cleared").is_empty());
    configure(root, Level::Timings).expect("new generation");
    late.finish(None, metrics());
    assert!(events(root, None).expect("stale callback").is_empty());
}

#[test]
fn detailed_values_are_allowlisted_and_ids_are_strict_lowercase_hex() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    configure(root, Level::Detailed).expect("enable");
    let id = "0123456789abcdef0123456789abcdef";
    for invalid in [
        "",
        "AA",
        "0123456789ABCDEF0123456789abcdef",
        "private token",
    ] {
        assert!(!valid_id(invalid));
        assert!(Trace::start(root, Some(invalid), Layer::Http, "backup").is_none());
        assert_eq!(
            events(root, Some(invalid)).expect_err("expected trace operation to be refused"),
            "trace.invalid"
        );
    }
    let private = "private note /private/path?token=secret";
    let failed = Trace::start(root, Some(id), Layer::Bridge, private).expect("start");
    failed.finish(Some(private), metrics());
    Trace::start(root, None, Layer::Worker, "downloads_add_books")
        .expect("worker")
        .finish(Some("service.cancelled"), Metrics::default());
    let filtered = events(root, Some(id)).expect("filter");
    assert_eq!(filtered.len(), 1);
    let json = serde_json::to_value(&filtered[0]).expect("safe fields");
    assert_eq!(json["version"], 1);
    assert_eq!(json["layer"], "bridge");
    assert_eq!(json["operation"], "other");
    assert_eq!(json["error"], "failure");
    assert_eq!(json["requestBytes"], 7);
    assert_eq!(json["responseBytes"], 11);
    assert_eq!(json["retryCount"], 2);
    assert_eq!(json["queueUs"], 40);
    assert_eq!(json["cacheHit"], false);
    let raw = fs::read_to_string(root.join(FILE_NAME)).expect("trace");
    assert!(!raw.contains("private") && !raw.contains("secret"));
    let rows = events(root, None).expect("complete");
    assert_eq!(rows[1].operation, "downloads");
    assert_eq!(rows[1].error.as_deref(), Some("interrupted"));
}

#[test]
fn malformed_unknown_and_interrupted_records_never_become_exportable() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    configure(root, Level::Timings).expect("enable");
    let scope = Trace::start(root, None, Layer::Bridge, "annotation_page").expect("scope");
    scope
        .child(Layer::Source, "source_search")
        .finish(None, metrics());
    let good = events(root, None).expect("original");
    let value = serde_json::to_value(&good[0]).expect("sample");
    let path = root.join(FILE_NAME);
    let mut file = OpenOptions::new().append(true).open(&path).expect("inject");
    writeln!(file, "{}", "x".repeat(1500)).expect("large");
    for (field, invalid) in [
        ("id", serde_json::json!("private")),
        ("version", serde_json::json!(44)),
        ("layer", serde_json::json!("private")),
        ("operation", serde_json::json!("private")),
        ("error", serde_json::json!("private")),
        ("text", serde_json::json!("private")),
        ("requestBytes", serde_json::json!(12)),
        ("success", serde_json::json!(false)),
    ] {
        let mut row = value.clone();
        row[field] = invalid;
        writeln!(file, "{row}").expect("untrusted line");
    }
    write!(file, "{value}").expect("missing commit newline");
    drop(file);
    assert_eq!(events(root, None).expect("filtered"), good);
    scope.finish(None, metrics());
    let recovered = events(root, None).expect("complete records");
    assert_eq!(recovered.len(), 2);
    assert_eq!(recovered[1].layer, Layer::Bridge);
    assert!(
        !fs::read_to_string(path)
            .expect("recovered file")
            .contains("private")
    );
}

#[test]
fn contention_and_unowned_files_fail_closed_without_affecting_a_caller() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    configure(root, Level::Detailed).expect("enable");
    let scope = Trace::start(root, None, Layer::Engine, "save_book").expect("scope");
    let path = root.join(FILE_NAME);
    let guard = OpenOptions::new()
        .read(true)
        .write(true)
        .open(&path)
        .expect("other process");
    guard.try_lock().expect("other process owns file");
    scope.finish(Some("conflict"), metrics());
    assert!(Trace::start(root, None, Layer::Engine, "save_book").is_none());
    assert_eq!(
        events(root, None).expect_err("expected trace operation to be refused"),
        "trace.busy"
    );
    assert_eq!(
        configure(root, Level::Off).expect_err("expected trace operation to be refused"),
        "trace.busy"
    );
    drop(guard);
    assert!(events(root, None).expect("dropped").is_empty());
    let unowned = "Unrelated content. Leave this intact.";
    fs::write(&path, unowned).expect("replace");
    assert_eq!(level(root), Level::Off);
    assert_eq!(
        events(root, None).expect_err("expected trace operation to be refused"),
        "trace.corrupt"
    );
    assert!(configure(root, Level::Off).is_err());
    assert_eq!(fs::read_to_string(path).expect("preserved"), unowned);
}

#[test]
fn concurrent_scopes_never_interleave_records_and_skip_busy_writers() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    configure(root, Level::Detailed).expect("enable");
    let scope = Trace::start(root, None, Layer::Cli, "download").expect("root");
    let barrier = Barrier::new(8);
    thread::scope(|threads| {
        for worker in 0..8 {
            let start = &barrier;
            let parent = &scope;
            threads.spawn(move || {
                start.wait();
                for i in 0..8 {
                    parent.child(Layer::Worker, "download").finish(
                        None,
                        Metrics {
                            request_bytes: Some(worker * 8 + i),
                            ..Metrics::default()
                        },
                    );
                }
            });
        }
    });
    let rows = events(root, Some(scope.id())).expect("rows");
    assert!(!rows.is_empty());
    let unique: HashSet<_> = rows.iter().filter_map(|row| row.request_bytes).collect();
    assert_eq!(rows.len(), unique.len());
    let raw = fs::read_to_string(root.join(FILE_NAME)).expect("trace");
    assert_eq!(raw.lines().count(), rows.len() + 1);
}

#[test]
fn rotation_keeps_recent_records_with_a_hard_limit_and_clears_on_level_change() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    configure(root, Level::Detailed).expect("enable");
    let original = Trace::start(root, None, Layer::Engine, "book").expect("scope");
    original
        .child(Layer::Cache, "cover")
        .finish(None, Metrics::default());
    let path = root.join(FILE_NAME);
    let mut raw = fs::read(&path).expect("one record");
    let header = raw.iter().position(|b| *b == b'\n').expect("header") + 1;
    let sample = raw[header..].to_vec();
    assert!(!sample.is_empty());
    while raw.len() + sample.len() <= MAX_BYTES {
        raw.extend_from_slice(&sample);
    }
    fs::write(&path, raw).expect("near capacity");
    original.finish(None, metrics());
    let records = events(root, None).expect("rotated");
    assert!(records.len() > 1);
    assert_eq!(records.last().expect("latest").layer, Layer::Engine);
    assert!(fs::metadata(&path).expect("bounded").len() < MAX_BYTES as u64);
    configure(root, Level::Timings).expect("less detail");
    assert!(events(root, None).expect("cleared").is_empty());
    OpenOptions::new()
        .write(true)
        .open(&path)
        .expect("extend")
        .set_len(MAX_BYTES as u64 + 1)
        .expect("oversized");
    assert_eq!(
        events(root, None).expect_err("expected trace operation to be refused"),
        "trace.corrupt"
    );
    assert!(Trace::start(root, None, Layer::Engine, "book").is_none());
    configure(root, Level::Off).expect("clear the oversized owned recording");
    assert!(events(root, None).expect("off").is_empty());
}

#[test]
fn a_directory_at_the_reserved_name_cannot_be_used_as_a_recording() {
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    let path = root.join(FILE_NAME);
    fs::create_dir(&path).expect("foreign directory");
    assert_eq!(
        configure(root, Level::Timings).expect_err("expected trace operation to be refused"),
        "trace.unsafe"
    );
    assert!(Trace::start(root, None, Layer::Cache, "cache").is_none());
    assert!(path.is_dir());
}

#[cfg(unix)]
#[test]
fn linked_files_and_redirected_roots_are_never_used() {
    use std::os::unix::fs::symlink;
    let dir = tempfile::tempdir().expect("test root");
    let root = dir.path();
    let other = tempfile::tempdir().expect("other root");
    configure(other.path(), Level::Detailed).expect("enable other");
    let path = root.join(FILE_NAME);
    let target = other.path().join(FILE_NAME);
    let original = fs::read(&target).expect("original");
    let redirected = root.join("redirected");
    symlink(other.path(), &redirected).expect("linked root");
    assert_eq!(
        configure(&redirected, Level::Off).expect_err("expected trace operation to be refused"),
        "trace.unsafe"
    );
    for hard in [false, true] {
        if hard {
            fs::hard_link(&target, &path).expect("hard link");
        } else {
            symlink(&target, &path).expect("symbolic link");
        }
        assert_eq!(
            configure(root, Level::Off).expect_err("expected trace operation to be refused"),
            "trace.unsafe"
        );
        assert!(Trace::start(root, None, Layer::Http, "read_chapter").is_none());
        assert_eq!(
            events(root, None).expect_err("expected trace operation to be refused"),
            "trace.unsafe"
        );
        fs::remove_file(&path).expect("remove test alias");
        assert_eq!(fs::read(&target).expect("preserved"), original);
    }
}
