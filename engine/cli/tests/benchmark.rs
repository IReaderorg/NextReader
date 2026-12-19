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
    assert_eq!(report["reportVersion"], 1);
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
            "readingRules"
        ]
    );
    for row in cases {
        let us = |key: &str| row[key].as_u64().expect("numeric time");
        assert!(us("medianUs") <= us("p95Us") && us("p95Us") <= us("p99Us"));
        assert!(row["coldUs"].is_u64());
        assert_eq!(row["bridgeCalls"], 0);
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
    different["identity"]["profile"] = Value::String("sensitive".into());
    fs::write(
        &path,
        serde_json::to_vec(&different).expect("changed identity"),
    )
    .expect("write fixture");
    assert_eq!(run(root.path(), &compare, 8)["code"], "incompatible");
    fs::write(&path, b"sensitive broken snapshot").expect("corrupt fixture");
    assert_eq!(run(root.path(), &compare, 8)["code"], "incompatible");
}
