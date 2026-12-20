//! Exercise the public CLI with a disposable working directory and no user profile.
use serde_json::Value;
use std::{fs, path::Path, process::Command};

fn run(dir: &Path, args: &[&str], exit: i32) -> Value {
    let output = Command::new(env!("CARGO_BIN_EXE_nextreader"))
        .current_dir(dir)
        .env("NEXTREADER_DATA_DIR", dir.join("do-not-open"))
        .env("NEXTREADER_DEV_HOME", dir.join("unused-dev-home"))
        .args(["--json", "--quiet", "benchmark"])
        .args(args)
        .output()
        .expect("run benchmark");
    assert_eq!(output.status.code(), Some(exit), "{args:?}: {output:?}");
    assert!(!dir.join("do-not-open").exists());
    assert!(!dir.join("unused-dev-home").exists());
    for bytes in [&output.stdout, &output.stderr] {
        let text = String::from_utf8_lossy(bytes);
        for private in [
            "sensitive",
            "fixture.invalid",
            "Chronicle 00002",
            "before dawn",
            "127.0.0.1",
            "terminal",
            "NextReader-Instance",
            dir.file_name().expect("test name").to_str().expect("text"),
        ] {
            assert!(!text.contains(private), "leaked data");
        }
    }
    let mut envelope: Value = serde_json::from_slice(&output.stdout).expect("one JSON document");
    assert_eq!(envelope["version"], 1);
    assert_eq!(envelope["ok"], exit == 0);
    envelope[if exit == 0 { "result" } else { "error" }].take()
}

#[test]
fn all_reports_measured_work_and_never_uses_a_regular_profile() {
    let root = tempfile::tempdir().expect("root");
    let report = run(
        root.path(),
        &[
            "all",
            "--books",
            "12",
            "--chapters",
            "24",
            "--iterations",
            "2",
        ],
        0,
    );
    assert_eq!(report["reportVersion"], 2);
    assert_eq!(report["identity"]["books"], 12);
    assert_eq!(report["identity"]["chapters"], 24);
    assert_eq!(report["identity"]["iterations"], 2);
    assert!(report["executableBytes"].as_u64().is_some_and(|n| n > 0));
    let cases = report["cases"].as_array().expect("measurements");
    let names = cases
        .iter()
        .map(|row| row["name"].as_str().expect("name"))
        .collect::<Vec<_>>();
    assert_eq!(
        names,
        [
            "processStartup",
            "engineStartup",
            "shelf",
            "shelfPage",
            "chapterOpen",
            "search",
            "databaseCounts",
            "databaseIntegrity",
            "importEpub",
            "backupCreate",
            "downloadQueue",
            "translationLookup",
            "readingRules",
            "httpShelf",
            "httpSearch",
            "httpShelfPage",
            "httpChapterText"
        ]
    );
    for row in cases {
        let us = |key: &str| row[key].as_u64().expect("numeric time");
        assert!(us("medianUs") <= us("p95Us") && us("p95Us") <= us("p99Us"));
        assert!(row["coldUs"].is_u64());
        let warm = row["warmSamplesUs"].as_array().expect("warm samples");
        assert_eq!(warm.len(), 2);
        let mut observed = warm
            .iter()
            .map(|n| n.as_u64().expect("time"))
            .collect::<Vec<_>>();
        observed.sort_unstable();
        assert_eq!(observed[0], us("medianUs"));
        assert_eq!(observed[1], us("p99Us"));
        assert!(us("warmCallsWithPoolReuse") <= 2);
        assert!(us("warmCallsWithPoolReuse") <= us("warmPoolReuses"));
        if row["name"].as_str().expect("name").starts_with("http") {
            assert_eq!(row["bridgeCalls"], 1);
            let wire = &row["wire"];
            assert!(wire["requestBodyBytes"].as_u64().expect("request") > us("requestBytes"));
            assert!(wire["responseBodyBytes"].as_u64().expect("response") > us("responseBytes"));
            assert!(wire["requestEncodeMedianUs"].is_u64());
            assert!(wire["responseDecodeMedianUs"].is_u64());
        } else {
            assert_eq!(row["bridgeCalls"], 0);
            assert!(row.get("wire").is_none());
        }
    }
    assert!(cases[0]["responseBytes"].is_null());
    assert!(cases[2]["responseBytes"].as_u64().is_some_and(|n| n > 0));
    assert!(cases[9]["artifactBytes"].as_u64().is_some_and(|n| n > 0));
    assert_eq!(cases[10]["unitsPerRun"], 2);
    assert_eq!(fs::read_dir(root.path()).expect("artifacts").count(), 0);
}

#[test]
fn dry_run_resolves_and_validates_without_creating_data_or_a_baseline() {
    let root = tempfile::tempdir().expect("root");
    let report = run(
        root.path(),
        &["baseline", "save", "--dry-run", "--books", "10000"],
        0,
    );
    assert_eq!(report["dryRun"], true);
    assert_eq!(report["identity"]["chapters"], 100000);
    for args in [
        &["search", "--books", "0"][..],
        &["library", "--chapters", "1", "--books", "2"],
        &["rules", "--iterations", "0"],
        &["backup", "--books", "10001"],
    ] {
        assert_eq!(run(root.path(), args, 2)["code"], "invalid_input");
    }
    assert_eq!(fs::read_dir(root.path()).expect("artifacts").count(), 0);
}

#[test]
fn baselines_are_immutable_and_only_compatible_workloads_are_compared() {
    let root = tempfile::tempdir().expect("root");
    let save = [
        "baseline",
        "save",
        "--workload",
        "search",
        "--books",
        "12",
        "--iterations",
        "2",
        "--file",
        "sensitive.json",
    ];
    let result = run(root.path(), &save, 0);
    let path = root.path().join("sensitive.json");
    let original = fs::read(&path).expect("saved baseline");
    assert_eq!(
        serde_json::from_slice::<Value>(&original).expect("report"),
        result
    );
    assert_eq!(run(root.path(), &save, 5)["code"], "conflict");
    assert_eq!(fs::read(&path).expect("unchanged"), original);
    let compare = [
        "baseline",
        "compare",
        "--file",
        "sensitive.json",
        "--min-delta-us",
        "18446744073709551615",
    ];
    let current = run(root.path(), &compare, 0);
    assert_eq!(current["identity"], result["identity"]);
    assert_eq!(current["comparison"]["regressions"], 0);
    for extra in [
        ["--books", "11"],
        ["--iterations", "3"],
        ["--workload", "rules"],
    ] {
        let args = [&compare[..], &extra[..]].concat();
        assert_eq!(run(root.path(), &args, 8)["code"], "incompatible");
    }
    let mut different = result;
    different["identity"]["databaseSchema"] = Value::from(u32::MAX);
    different["identity"]["profile"] = Value::String("sensitive".into());
    fs::write(
        &path,
        serde_json::to_vec(&different).expect("changed identity"),
    )
    .expect("write fixture");
    let mismatch = run(root.path(), &compare, 8);
    assert_eq!(mismatch["code"], "incompatible");
    assert_eq!(
        mismatch["details"]["reasons"],
        serde_json::json!(["databaseSchema", "profile"])
    );
    let preview = [&compare[..], &["--dry-run", "--iterations", "3"]].concat();
    assert_eq!(
        run(root.path(), &preview, 8)["details"]["reasons"],
        serde_json::json!(["databaseSchema", "iterations", "profile"])
    );
    fs::write(&path, b"sensitive broken snapshot").expect("corrupt fixture");
    let invalid = run(root.path(), &compare, 8);
    assert_eq!(invalid["code"], "incompatible");
    assert!(invalid.get("details").is_none());
}

#[test]
fn http_uses_an_isolated_bound_server_and_one_book_supports_chapter_reads() {
    let root = tempfile::tempdir().expect("root");
    let args = [
        "http",
        "--books",
        "1",
        "--chapters",
        "1",
        "--iterations",
        "1",
    ];
    let mut dry = args.to_vec();
    dry.push("--dry-run");
    let plan = run(root.path(), &dry, 0);
    assert_eq!(
        plan["cases"],
        serde_json::json!([
            "httpShelf",
            "httpSearch",
            "httpShelfPage",
            "httpChapterText"
        ])
    );
    assert_eq!(plan["identity"]["workload"], "http");
    let report = run(root.path(), &args, 0);
    assert_eq!(report["identity"], plan["identity"]);
    assert_eq!(report["cases"][3]["unitsPerRun"], 1);
    assert!(
        report["cases"][3]["wire"]["responseBodyBytes"]
            .as_u64()
            .expect("size")
            > 0
    );
    assert_eq!(fs::read_dir(root.path()).expect("artifacts").count(), 0);
}

#[test]
fn older_reports_replay_the_original_case_plan_without_http_or_new_fields() {
    let root = tempfile::tempdir().expect("root");
    let mut old = run(
        root.path(),
        &[
            "all",
            "--books",
            "3",
            "--chapters",
            "6",
            "--iterations",
            "1",
        ],
        0,
    );
    old["reportVersion"] = Value::from(1);
    old["identity"]
        .as_object_mut()
        .expect("identity")
        .remove("cpuFeatures");
    let cases = old["cases"].as_array_mut().expect("cases");
    cases.retain(|row| row.get("wire").is_none());
    for row in cases {
        let row = row.as_object_mut().expect("case");
        row.remove("warmSamplesUs");
        row.remove("warmCallsWithPoolReuse");
    }
    fs::write(
        root.path().join("old.json"),
        serde_json::to_vec(&old).expect("old report"),
    )
    .expect("save");
    let comparison = run(
        root.path(),
        &[
            "baseline",
            "compare",
            "--file",
            "old.json",
            "--min-delta-us",
            "18446744073709551615",
        ],
        0,
    );
    assert_eq!(comparison["reportVersion"], 1);
    assert_eq!(comparison["identity"], old["identity"]);
    let rows = comparison["cases"].as_array().expect("cases");
    assert_eq!(rows.len(), 13);
    assert!(
        rows.iter()
            .all(|row| row["bridgeCalls"] == 0 && row.get("warmSamplesUs").is_none())
    );
}

#[test]
fn compare_rejects_mixed_versions_and_inconsistent_machine_or_sample_data_before_rerunning() {
    let root = tempfile::tempdir().expect("root");
    let report = run(
        root.path(),
        &["http", "--books", "2", "--iterations", "2"],
        0,
    );
    let path = root.path().join("candidate.json");
    for (field, replacement) in [
        ("/identity/cpuFeatures", serde_json::json!("sensitive")),
        ("/reportVersion", serde_json::json!(1)),
        ("/cases/0/bridgeCalls", serde_json::json!(0)),
        ("/cases/0/wire/requestBodyBytes", serde_json::json!(0)),
        ("/cases/0/wire/responseBodyBytes", serde_json::json!(0)),
        ("/cases/0/warmSamplesUs", serde_json::json!([1])),
        ("/cases/0/warmCallsWithPoolReuse", serde_json::json!(3)),
        ("/cases/0/unit", serde_json::json!("sensitive")),
        ("/cases/0/medianUs", serde_json::json!(u64::MAX)),
    ] {
        let mut changed = report.clone();
        *changed.pointer_mut(field).expect("report field") = replacement;
        fs::write(&path, serde_json::to_vec(&changed).expect("json")).expect("write fixture");
        let failure = run(
            root.path(),
            &[
                "baseline",
                "compare",
                "--file",
                "candidate.json",
                "--dry-run",
            ],
            8,
        );
        assert_eq!(failure["code"], "incompatible");
    }
}
