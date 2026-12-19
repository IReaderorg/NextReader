use super::*;

fn failed() -> Observation {
    Observation::run(|check| {
        check(true, "category")?;
        check(false, "progress")
    })
}

#[test]
fn recording_failures_never_hide_the_original_assertion_or_status() {
    let scenario = Scenario::LibraryRoundtrip;
    let err = failed()
        .result(scenario, Err(CliError::new("storage")))
        .expect_err("assertion");
    assert_eq!(err.exit(), 9);
    assert_eq!(
        err.body(false)["details"],
        json!({"scenario":scenario,"stage":"progress"})
    );
    let err = failed()
        .result(scenario, Ok(Some("f".repeat(32))))
        .expect_err("assertion");
    assert_eq!(err.exit(), 9);
    assert_eq!(err.body(false)["details"]["reproductionId"], "f".repeat(32));
}

#[test]
fn failed_assertions_and_timing_rows_round_trip_then_evict_the_oldest() {
    let temp = tempfile::tempdir().expect("isolated archive");
    let root = temp.path();
    let scenario = Scenario::LibraryRoundtrip;
    telemetry::configure(root, Level::Timings).expect("enable");
    let mut ids = Vec::new();
    for _ in 0..=store::KEEP {
        let trace = Trace::start(root, None, Layer::Cli, "library").expect("event");
        let entry = failed().record(root, scenario, trace).expect("safe record");
        let id = store::append(root, entry).expect("publish");
        ids.push(id);
    }
    assert_eq!(store::load(root, &ids[0]).expect_err("evicted").exit(), 3);
    let entry = store::load(root, &ids[1]).expect("oldest retained");
    assert_eq!(entry.assertions, ["category"]);
    assert_eq!(entry.failed_at.as_deref(), Some("progress"));
    assert_eq!(
        entry.trace.last().expect("terminal").error.as_deref(),
        Some("contract")
    );
    assert!(failed().matches(&entry));
    let changed = Observation::run(|check| check(false, "category"));
    assert!(!changed.matches(&entry));
    assert!(!Observation::run(|_| Ok(())).matches(&entry));
}

#[test]
fn an_engine_error_never_becomes_a_free_form_assertion_or_trace() {
    let temp = tempfile::tempdir().expect("isolated archive");
    let root = temp.path();
    telemetry::configure(root, Level::Timings).expect("enable");
    let trace = Trace::start(root, None, Layer::Cli, "library").expect("event");
    let observation = Observation::run(|_| Err(Failure::Engine("sensitive path and text".into())));
    let entry = observation
        .record(root, Scenario::LibraryRoundtrip, trace)
        .expect("safe record");
    assert_eq!(entry.failed_at.as_deref(), Some("engine"));
    assert!(
        !serde_json::to_string(&entry)
            .expect("metadata")
            .contains("sensitive")
    );
}
