use super::*;
use serde_json::{Value, json};
use tempfile::tempdir;

fn content(id: &str, version: u32, kind: &str, config: Value) -> Vec<u8> {
    serde_json::to_vec(&json!({
        "id": id, "version": version, "abi": 1, "name":"Ocean", "author":"Fixture",
        "description":"A synthetic plugin", "kind":kind, "config":config,
    }))
    .expect("valid fixture")
}

fn voice(version: u32) -> Vec<u8> {
    content(
        "org.example.voice",
        version,
        "tts",
        json!({
            "address":"https://voice.example.org", "apiName":"predict",
            "parameters":["{text}", "{studio.voice}", "{studio.speed}"],
            "speaker":"en-US-AriaNeural", "language":"", "outputIndex":0,
        }),
    )
}

fn folder(temp: &tempfile::TempDir) -> &str {
    temp.path().to_str().expect("valid fixture")
}

#[test]
fn reviewed_import_is_offline_reversible_and_never_implicitly_reenabled() {
    let tmp = tempdir().expect("valid fixture");
    let dir = folder(&tmp);
    let id = "org.example.voice";
    let first = voice(1);
    let second = voice(2);
    let sha = sha256_hex(&first);
    assert_eq!(list(dir).expect("valid fixture").revision, 0);
    let preview = inspect(&first).expect("valid fixture");
    assert_eq!(
        preview.speech.as_ref().expect("valid fixture").address,
        "https://voice.example.org"
    );
    assert_eq!(preview.info.sha256, sha);
    assert_eq!(
        import(dir, &second, &sha, 0).expect_err("rejected"),
        MISMATCH
    );
    let saved = import(dir, &first, &sha, 0).expect("valid fixture");
    assert_eq!(saved.revision, 1);
    assert!(saved.installed[0].enabled);
    assert_eq!(change(dir, id, "remove", 0).expect_err("rejected"), STALE);
    change(dir, id, "disable", 1).expect("valid fixture");
    let upgraded = import(dir, &second, &sha256_hex(&second), 2).expect("valid fixture");
    assert!(!upgraded.installed[0].enabled);
    assert_eq!(upgraded.installed[0].rollback_version, Some(1));
    assert_eq!(
        list(dir).expect("valid fixture").installed[0].info.version,
        2
    );
    assert_eq!(
        import(dir, &first, &sha, 3).expect_err("rejected"),
        CONFLICT
    );
    assert_eq!(
        change(dir, id, "activate", 3).expect_err("rejected"),
        INVALID
    );
    let prior = change(dir, id, "rollback", 3).expect("valid fixture");
    assert_eq!(prior.installed[0].info.sha256, sha);
    assert!(!prior.installed[0].enabled);
    assert!(prior.installed[0].rollback_version.is_none());
    assert_eq!(
        change(dir, id, "rollback", 4).expect_err("rejected"),
        CONFLICT
    );
    assert!(
        change(dir, id, "enable", 4)
            .expect("valid fixture")
            .installed[0]
            .enabled
    );
    assert!(
        change(dir, id, "remove", 5)
            .expect("valid fixture")
            .installed
            .is_empty()
    );
    assert_eq!(list(dir).expect("valid fixture").revision, 6);
}

#[test]
fn rejected_late_batch_entry_leaves_every_plugin_at_its_original_revision() {
    let tmp = tempdir().expect("folder");
    let dir = folder(&tmp);
    let timer = |version| {
        content(
            "org.example.timer",
            version,
            "timer",
            json!({"focusMinutes":25,"shortBreakMinutes":5,"longBreakMinutes":15,"rounds":4}),
        )
    };
    for (revision, bytes) in [voice(1), timer(1)].into_iter().enumerate() {
        import(dir, &bytes, &sha256_hex(&bytes), revision as u32).expect("install");
    }
    let pending = |bytes: Vec<u8>| (inspect(&bytes).expect("inspect"), bytes);
    let result = registry::upgrade(dir, &[pending(voice(2)), pending(timer(1))], 2);
    assert_eq!(result.expect_err("downgrade"), CONFLICT);
    let same = list(dir).expect("reopen");
    assert_eq!(same.revision, 2);
    assert!(
        same.installed
            .iter()
            .all(|p| p.info.version == 1 && p.rollback_version.is_none())
    );
    let updated =
        registry::upgrade(dir, &[pending(voice(2)), pending(timer(3))], 2).expect("reviewed batch");
    assert_eq!(updated.revision, 3);
    assert!(
        updated
            .installed
            .iter()
            .all(|p| p.info.version > 1 && p.rollback_version == Some(1))
    );
}

#[test]
fn future_packages_do_not_hide_compatible_catalog_entries() {
    let url = "https://repo.example.org/index.min.json";
    let old = inspect(&voice(1)).expect("fixture");
    let mut row = serde_json::to_value(&old.info).expect("metadata");
    row["packageUrl"] = json!("https://repo.example.org/plugins/org.example.voice.json");
    let data = serde_json::to_vec(&json!({"repo_version":1,"sources":[],"plugins":[
        {"abi":2,"kind":"future","extended":true},
        {"abi":1,"kind":"unsupported","extended":true},
        row
    ]}))
    .expect("index");
    let selected = parse_catalog(url, &data).expect("supported");
    assert_eq!(selected.len(), 1);
    assert_eq!(selected[0].id, old.info.id);
}

#[test]
fn manifests_are_data_only_and_reuse_provider_validation() {
    let good =
        json!({"provider":"openAi", "endpoint":"https://api.openai.com", "model":"gpt-3.5-turbo"});
    let translation = |config| content("org.example.translator", 1, "translation", config);
    let parsed = inspect(&translation(good.clone())).expect("valid fixture");
    assert_eq!(
        parsed.translation.expect("valid fixture").model,
        "gpt-3.5-turbo"
    );
    for (field, value) in [
        ("apiKey", "hidden"),
        ("endpoint", "https://elsewhere.example.org"),
        ("provider", "shell"),
        ("model", ""),
    ] {
        let mut bad = good.clone();
        bad[field] = json!(value);
        assert!(inspect(&translation(bad)).is_err(), "{field}");
    }
    for (field, value) in [
        ("id", json!("../out")),
        ("abi", json!(2)),
        ("version", json!(0)),
        ("kind", json!("runtime")),
        ("script", json!("run")),
        ("author", json!("\u{202e}spoof")),
    ] {
        let mut bad: Value = serde_json::from_slice(&voice(1)).expect("valid fixture");
        bad[field] = value;
        assert!(
            inspect(&serde_json::to_vec(&bad).expect("valid fixture")).is_err(),
            "{field}"
        );
    }
    for (field, value) in [
        ("parameters", json!(["no text"])),
        ("parameters", json!(["{text}", "{text}"])),
        ("address", json!("file:///etc/passwd")),
        ("apiName", json!("../../out")),
    ] {
        let mut bad: Value = serde_json::from_slice(&voice(1)).expect("valid fixture");
        bad["config"][field] = value;
        assert!(
            inspect(&serde_json::to_vec(&bad).expect("valid fixture")).is_err(),
            "{field}"
        );
    }
    assert!(inspect(&vec![0; MAX_BYTES + 1]).is_err());
    assert!(inspect(b"PK\x03\x04").is_err());
}

#[test]
fn timer_defines_bounded_rounds_before_selection() {
    let config =
        json!({"focusMinutes":25, "shortBreakMinutes":5, "longBreakMinutes":15, "rounds":4});
    let parse = |settings| inspect(&content("org.example.timer", 1, "timer", settings));
    let intervals = parse(config.clone()).expect("focus cycle").timer;
    assert_eq!(
        intervals
            .into_iter()
            .map(|r| (r.focus_minutes, r.rest_minutes))
            .collect::<Vec<_>>(),
        vec![(25, 5), (25, 5), (25, 5), (25, 15)]
    );
    for (field, value) in [
        ("rounds", 0),
        ("rounds", 13),
        ("focusMinutes", 61),
        ("shortBreakMinutes", 0),
        ("longBreakMinutes", 4),
    ] {
        let mut bad = config.clone();
        bad[field] = json!(value);
        assert!(parse(bad).is_err());
    }
}

#[test]
fn both_complete_color_schemes_are_required() {
    let scheme = json!({"primary":"#234567","onPrimary":"#234567","primaryContainer":"#234567","onPrimaryContainer":"#234567","secondary":"#234567","onSecondary":"#234567","secondaryContainer":"#234567","onSecondaryContainer":"#234567","tertiary":"#234567","onTertiary":"#234567","tertiaryContainer":"#234567","onTertiaryContainer":"#234567","error":"#234567","onError":"#234567","errorContainer":"#234567","onErrorContainer":"#234567","background":"#234567","onBackground":"#234567","surface":"#234567","onSurface":"#234567","surfaceVariant":"#234567","onSurfaceVariant":"#234567","outline":"#234567","outlineVariant":"#234567","scrim":"#234567","inverseSurface":"#234567","inverseOnSurface":"#234567","inversePrimary":"#234567"});
    let theme = |dark: Value| {
        content(
            "org.example.theme",
            1,
            "theme",
            json!({"light":scheme,"dark":dark}),
        )
    };
    let parsed = inspect(&theme(scheme.clone())).expect("valid fixture");
    assert_eq!(parsed.light.expect("valid fixture").primary, 0xff234567);
    assert_eq!(
        parsed.dark.expect("valid fixture").on_surface_variant,
        0xff234567
    );
    assert!(inspect(&theme(json!({}))).is_err());
    let mut broken = scheme.clone();
    broken["primary"] = json!("#12GG45");
    assert!(inspect(&theme(broken)).is_err());
}

#[test]
fn index_uses_same_origin_verified_bytes_and_keeps_source_only_repositories_valid() {
    let url = "https://repo.example.org/v1/index.min.json";
    let raw = voice(1);
    let mut offer =
        serde_json::to_value(inspect(&raw).expect("valid fixture").info).expect("valid fixture");
    offer
        .as_object_mut()
        .expect("valid fixture")
        .remove("packageUrl");
    offer["package_url"] = json!("https://repo.example.org/v1/plugins/org.example.voice.json");
    let index = |offers: Value| {
        serde_json::to_vec(&json!({"repo_version":1,"sources":[],"plugins":offers}))
            .expect("valid fixture")
    };
    assert!(
        parse_catalog(url, br#"{"repo_version":1,"sources":[]}"#)
            .expect("valid fixture")
            .is_empty()
    );
    let item = parse_catalog(url, &index(json!([offer])))
        .expect("valid fixture")
        .remove(0);
    assert!(parse_catalog(url, &index(json!([offer, offer]))).is_err());
    let tmp = tempdir().expect("valid fixture");
    let dir = folder(&tmp);
    let wrong = PluginOffer {
        version: 3,
        ..item.clone()
    };
    assert_eq!(
        install_reviewed(dir, url, &wrong, &raw, 0).expect_err("rejected"),
        MISMATCH
    );
    assert_eq!(
        install_reviewed(dir, url, &item, &voice(2), 0).expect_err("rejected"),
        MISMATCH
    );
    let installed = install_reviewed(dir, url, &item, &raw, 0).expect("valid fixture");
    assert_eq!(installed.installed[0].repository_url.as_deref(), Some(url));
    let local = voice(2);
    assert_eq!(
        import(dir, &local, &sha256_hex(&local), 1).expect_err("rejected"),
        CONFLICT
    );
    for link in [
        "https://other.example.org/voice.json",
        "http://repo.example.org/plugins/org.example.voice.json",
        "https://repo.example.org/v1/plugins/org.example.voice.json?key=secret",
    ] {
        offer["package_url"] = json!(link);
        assert!(parse_catalog(url, &index(json!([offer]))).is_err());
    }
}
