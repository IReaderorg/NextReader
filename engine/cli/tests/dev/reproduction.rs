//! All invocations use a different developer home from the ordinary library.
use super::{Home, Value, fs};

const FILE: &str = ".nextreader-reproductions.json";

fn record(home: &Home) -> String {
    let run = home.ok(&["dev", "scenario", "run", "download-and-read", "--record"]);
    assert_eq!(run["passed"], 1);
    let first = &run["recordings"][0];
    assert_eq!(first["scenario"], "download-and-read");
    let id = first["reproductionId"].as_str().expect("opaque ID");
    assert!(nextreader_engine::data::telemetry::valid_id(id));
    id.to_owned()
}

#[test]
fn passing_scenarios_save_only_on_request_and_repeat_without_mutating_the_record() {
    let home = Home::new();
    home.ok(&["dev", "scenario", "run", "sync-conflict", "--no-record"]);
    home.ok(&[
        "dev",
        "scenario",
        "run",
        "sync-conflict",
        "--record",
        "--dry-run",
    ]);
    home.call(
        &[
            "dev",
            "scenario",
            "run",
            "sync-conflict",
            "--record",
            "--no-record",
        ],
        2,
    );
    home.call(
        &[
            "dev",
            "scenario",
            "run",
            "source-lifecycle",
            "--record",
            "--fixture-wasm",
            "private-fixture",
        ],
        2,
    );
    assert!(!home.root().exists());

    let id = record(&home);
    let path = home.root().join(FILE);
    let before = fs::read(&path).expect("record");
    let record: Value = serde_json::from_slice(&before).expect("archive");
    let entry = &record["records"][0];
    assert_eq!(entry["operationId"], id);
    assert_eq!(entry["fixture"]["seed"], 0);
    assert_eq!(entry["assertions"][0], "interruptedJobs");
    assert_eq!(
        entry["trace"]
            .as_array()
            .expect("rows")
            .last()
            .expect("terminal")["id"],
        id
    );
    assert_eq!(entry["network"], "offline");
    let plan = home.ok(&["dev", "reproduce", &id, "--dry-run"]);
    assert_eq!(plan["replayed"], false);
    let replay = || home.ok(&["dev", "reproduce", &id]);
    let first = replay();
    assert_eq!(first["replayed"], true);
    assert_eq!(first["matchesRecording"], true);
    assert_eq!(first["scenario"], "download-and-read");
    assert_eq!(
        first["traceEvents"],
        entry["trace"].as_array().expect("events").len()
    );
    assert!(first.get("trace").is_none());
    assert_eq!(first, replay());
    assert_eq!(fs::read(path).expect("unchanged archive"), before);
    assert_eq!(
        home.ok(&["dev", "profile", "list"])["profiles"],
        serde_json::json!([])
    );
}

#[test]
fn reproduction_rejects_untrusted_inputs_without_executing_or_replacing_any_of_them() {
    let home = Home::new();
    let synthetic = "0123456789abcdef0123456789abcdef";
    for id in [
        "../private-fixture",
        "ABCDEF0123456789abcdef0123456789",
        "not-an-id",
    ] {
        home.call(&["dev", "reproduce", id], 2);
    }
    home.call(&["dev", "reproduce", synthetic], 3);
    home.call(&["--profile", "reader", "dev", "reproduce", synthetic], 2);
    home.call(
        &[
            "--data-dir",
            "private-fixture",
            "dev",
            "reproduce",
            synthetic,
        ],
        2,
    );
    home.call(&["--mode", "server", "dev", "reproduce", synthetic], 2);
    assert!(!home.root().exists());

    let id = record(&home);
    let path = home.root().join(FILE);
    let original: Value = serde_json::from_slice(&fs::read(&path).expect("archive")).expect("json");
    for (field, value, exit) in [
        ("fixtureVersion", Value::from(999), 8),
        ("fixture/seed", Value::from(1), 8),
        ("fixture/chapters", Value::from(99_999), 8),
        ("network", Value::from("loopback"), 6),
        ("operationId", Value::from("private-fixture"), 6),
        ("revision", Value::from("private-fixture"), 6),
        ("scenario", Value::from("source-lifecycle"), 6),
        ("assertions/0", Value::from("private-fixture"), 6),
        ("trace/0/id", Value::from(synthetic), 6),
        ("trace/0/operation", Value::from("private-fixture"), 6),
        ("trace/0/requestBytes", Value::from(9), 6),
        ("trace/0/path", Value::from("private-fixture"), 6),
        ("screenshots", Value::from("private-fixture"), 6),
    ] {
        let mut tampered = original.clone();
        let entry = &mut tampered["records"][0];
        if let Some((parent, key)) = field.rsplit_once('/') {
            let item = entry.pointer_mut(&format!("/{parent}")).expect("target");
            if let Ok(index) = key.parse::<usize>() {
                item[index] = value;
            } else {
                item[key] = value;
            }
        } else {
            entry[field] = value;
        }
        let bytes = serde_json::to_vec(&tampered).expect("bytes");
        fs::write(&path, &bytes).expect("stage");
        home.call(&["dev", "reproduce", &id], exit);
        assert_eq!(fs::read(&path).expect("unchanged"), bytes);
    }
    fs::write(&path, b"{").expect("partial write");
    home.call(&["dev", "reproduce", &id], 6);
    home.call(&["dev", "scenario", "run", "sync-conflict", "--record"], 6);
    assert_eq!(fs::read(&path).expect("unchanged"), b"{");
    fs::write(&path, vec![b' '; 128 * 1024 + 1]).expect("oversized");
    home.call(&["dev", "reproduce", &id], 2);
}

#[test]
fn reproduction_does_not_read_or_overwrite_a_file_alias() {
    let home = Home::new();
    let id = record(&home);
    let path = home.root().join(FILE);
    let before = fs::read(&path).expect("original");
    let alias = home.0.path().join("private-fixture");
    fs::hard_link(&path, &alias).expect("shared file");
    home.call(&["dev", "reproduce", &id], 4);
    home.call(&["dev", "scenario", "run", "sync-conflict", "--record"], 4);
    assert_eq!(fs::read(alias).expect("preserved"), before);
}

#[test]
fn every_recordable_scenario_checks_its_own_assertion_contract() {
    let home = Home::new();
    let result = home.ok(&["dev", "scenario", "run", "--all", "--record"]);
    let records = result["recordings"].as_array().expect("IDs");
    assert_eq!(result["passed"], records.len());
    let saved = fs::read_to_string(home.root().join(FILE)).expect("archive");
    for denied in [
        "private-fixture",
        "127.0.0.1",
        "fixture.invalid",
        "reader@example.test",
        "synthetic-public-key",
        "synthetic-user-session",
        "fixture-only",
        "The bell rings twice",
        "Starlight Harbor",
        "Chronicle 00002",
        "before dawn",
        "voice.invalid",
    ] {
        assert!(!saved.contains(denied));
    }
}
