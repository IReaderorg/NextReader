use nextreader_engine::{
    data::sync_config as settings,
    domain::sync_config::{SyncDefaults, SyncProject, SyncProjectInput, SyncSettingsPatch},
};
use serde_json::{Value, json};

fn input(project: SyncProject, url: &str, anon_key: &str) -> SyncProjectInput {
    SyncProjectInput {
        project,
        url: url.into(),
        anon_key: anon_key.into(),
    }
}

#[test]
fn config_views_hide_keys_and_require_an_explicit_pair_for_a_new_origin() {
    let tmp = tempfile::tempdir().expect("library");
    let db = tmp.path().join("library.db").to_string_lossy().into_owned();
    let empty = settings::load(&db, None).expect("defaults");
    assert!(!empty.configured && !empty.has_single_key);
    assert_eq!(empty.wifi_sync_port, 18787);
    let first = settings::project(
        &db,
        empty.revision,
        " https://Reader.example/ ".into(),
        Some("public-key".into()),
    )
    .expect("save");
    assert!(first.configured && first.has_single_key);
    assert_eq!(first.single_url, "https://reader.example");
    assert!(
        !serde_json::to_string(&first)
            .expect("wire")
            .contains("public-key")
    );
    assert!(!format!("{first:?}").contains("public-key"));
    let keep = settings::project(&db, first.revision, first.single_url.clone(), None)
        .expect("unchanged key");
    let export: Value =
        serde_json::from_str(&settings::export(&db, keep.revision).expect("export")).expect("JSON");
    assert_eq!(
        export,
        json!({"url":"https://reader.example","key":"public-key","version":1})
    );
    assert_eq!(
        settings::project(&db, keep.revision, "https://other.example".into(), None)
            .expect_err("missing key"),
        "syncConfig.invalid"
    );
    assert_eq!(
        settings::clear(&db, empty.revision).expect_err("stale"),
        "syncConfig.stale"
    );
    assert_eq!(
        settings::load(&db, None).expect("unchanged").revision,
        keep.revision
    );
}

#[test]
fn seven_project_import_resolves_roles_and_rejects_mismatched_pairs_atomically() {
    let tmp = tempfile::tempdir().expect("library");
    let db = tmp.path().join("library.db").to_string_lossy().into_owned();
    let config = settings::import(
        &db,
        0,
        r#"
supabase.url=https://main.example
supabase.key=public-base
supabase.auth.url=https://auth.example
supabase.auth.key=public-auth
supabase.reading.url=https://reading.example
supabase.reading.key=reading
supabase_library_url=https://shelf.example
supabase_library_key=shelf
supabase.book_reviews.url=https://books.example
supabase.book_reviews.key=books
supabase_chapter_reviews_url=https://chapters.example
supabase_chapter_reviews_key=chapters
supabase.badges.url=https://badges.example
supabase.badges.key=badges
"#
        .into(),
    )
    .expect("import");
    assert!(config.configured && config.has_overrides);
    assert_eq!(config.single_url, "https://main.example");
    assert_eq!(config.auth_url.as_deref(), Some("https://auth.example"));
    let connections = settings::connections(&db, Some(config.revision)).expect("resolved");
    assert_eq!(connections.projects.len(), 7);
    assert_eq!(
        connections.session_projects,
        [SyncProject::Auth, SyncProject::Analytics]
    );
    for (role, key) in [
        (SyncProject::Auth, "public-auth"),
        (SyncProject::Reading, "reading"),
        (SyncProject::Library, "shelf"),
        (SyncProject::BookReviews, "books"),
        (SyncProject::ChapterReviews, "chapters"),
        (SyncProject::Badges, "badges"),
        (SyncProject::Analytics, "public-auth"),
    ] {
        let endpoint = connections
            .projects
            .iter()
            .find(|p| p.project == role)
            .expect("role");
        assert_eq!(endpoint.anon_key, key);
    }
    let before = settings::export(&db, config.revision).expect("auth export");
    for invalid in [
        "supabase.library.url=https://other.example",
        "supabase.url=https://main.example\nsupabase.key=opaque\nsupabase_library_url=https://other.example",
        r#"{"url":"https://main.example","key":"sb_secret_private"}"#,
        r#"{"url":"https://other.example/path","key":"abc"}"#,
        r#"{"url":"https://other.example","key":"abc","version":2}"#,
        r#"{"url":"https://other.example","key":"abc","key":"other"}"#,
        r#"{"url":"https://user:pass@other.example","key":"private"}"#,
        "supabase.url=https://reader.example\nsupabase.key=key\nsupabase_url=https://other.example",
    ] {
        assert_eq!(
            settings::import(&db, config.revision, invalid.into()).expect_err("invalid"),
            "syncConfig.invalid"
        );
        assert_eq!(
            settings::export(&db, config.revision).expect("atomic"),
            before
        );
    }
    let fresh = settings::import(
        &db,
        config.revision,
        r#"{"url":"https://fresh.example","anonKey":"new"}"#.into(),
    )
    .expect("replace");
    assert!(!fresh.has_overrides);
    assert_eq!(fresh.library_url, fresh.auth_url);
    assert!(settings::connections(&db, Some(config.revision)).is_err());
}

#[test]
fn clearing_bootstrap_projects_survives_reopen_without_resetting_network_preferences() {
    let tmp = tempfile::tempdir().expect("library");
    let db = tmp.path().join("library.db").to_string_lossy().into_owned();
    let defaults = SyncDefaults {
        projects: vec![input(
            SyncProject::Auth,
            "https://seed.example",
            "public-key",
        )],
        ..Default::default()
    };
    let config = settings::load(&db, Some(defaults.clone())).expect("defaults");
    assert_eq!(config.reading_url.as_deref(), Some("https://seed.example"));
    let updated = settings::update(
        &db,
        config.revision,
        SyncSettingsPatch {
            wifi_sync_enabled: Some(true),
            wifi_sync_port: Some(19876),
            backup_interval_hours: Some(72),
            ..Default::default()
        },
    )
    .expect("settings");
    assert!(
        settings::update(
            &db,
            updated.revision,
            SyncSettingsPatch {
                max_local_backups: Some(100),
                wifi_sync_port: Some(20),
                ..Default::default()
            }
        )
        .is_err()
    );
    let cleared = settings::clear(&db, updated.revision).expect("clear");
    let reopened = settings::load(&db, Some(defaults)).expect("reopen");
    assert_eq!(cleared.revision, reopened.revision);
    assert!(!reopened.configured && !reopened.has_overrides && !reopened.has_single_key);
    assert!(reopened.wifi_sync_enabled);
    assert_eq!(reopened.wifi_sync_port, 19876);
    assert_eq!(reopened.backup_interval_hours, 72);
    assert!(settings::export(&db, reopened.revision).is_err());
}

mod upgrade {
    use super::*;
    use nextreader_engine::data::{
        kv::{self, KvEntry, LegacySource},
        sqlite::{SCHEMA_VERSION, evict_path},
    };
    use rusqlite::{Connection, params};

    fn setup() -> (tempfile::TempDir, String, Connection) {
        let temp = tempfile::tempdir().expect("library");
        let db = temp.path().join("old.db").display().to_string();
        settings::load(&db, None).expect("initialize");
        evict_path(&db);
        let conn = Connection::open(&db).expect("db");
        conn.execute_batch(
            "DROP TABLE sync_projects; DROP TABLE sync_configuration; PRAGMA user_version=21;",
        )
        .expect("legacy version");
        (temp, db, conn)
    }

    fn legacy(url: &str, key: &str) -> KvEntry {
        let old = json!({"supabaseUrl":url,"supabaseAnonKey":key,
            "libraryUrl":"https://shelf.example/","libraryKey":"public-library",
            "wifiSyncEnabled":true, "wifiSyncPort":19555,
            "backupIntervalHours":999,"maxLocalBackups":0,"includeCovers":false,
            "pluginRepoUrl":"https://plugins.example/index.json",
            "communityProxyUrl":"https://proxy.example/reader"});
        KvEntry {
            key: "flutter.syncConfig.v1".into(),
            value_type: "String".into(),
            value_json: serde_json::to_string(&old.to_string()).expect("legacy"),
        }
    }

    fn add(conn: &Connection, entry: KvEntry) {
        conn.execute(
            "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
            params![entry.key, entry.value_type, entry.value_json],
        )
        .expect("old settings");
    }

    #[test]
    fn v21_interruption_rolls_back_then_retries_and_preserves_every_local_setting() {
        let (_tmp, db, conn) = setup();
        add(&conn, legacy("https://Main.example/", "public"));
        conn.execute_batch("CREATE TRIGGER stop_delete BEFORE DELETE ON app_kv BEGIN SELECT RAISE(ABORT,'interrupted'); END;").expect("interrupt");
        assert_eq!(
            settings::load(&db, None).expect_err("rollback"),
            "syncConfig.storage"
        );
        let count = |sql| {
            conn.query_row(sql, [], |row| row.get::<_, u32>(0))
                .expect("count")
        };
        assert_eq!(count("PRAGMA user_version"), 21);
        assert_eq!(
            count("SELECT count(*) FROM sqlite_schema WHERE name='sync_configuration'"),
            0
        );
        assert_eq!(count("SELECT count(*) FROM app_kv"), 1);
        conn.execute_batch("DROP TRIGGER stop_delete;")
            .expect("retry");
        let config = settings::load(&db, None).expect("migrated");
        assert_eq!(count("PRAGMA user_version"), SCHEMA_VERSION);
        assert_eq!(count("SELECT count(*) FROM app_kv"), 0);
        assert!(config.configured && config.has_overrides && !config.requires_review);
        assert_eq!(config.single_url, "https://main.example");
        assert_eq!(config.library_url.as_deref(), Some("https://shelf.example"));
        assert_eq!(config.reading_url, config.auth_url);
        assert!(config.wifi_sync_enabled && !config.include_covers);
        assert_eq!(config.wifi_sync_port, 19555);
        assert_eq!(config.backup_interval_hours, 168);
        assert_eq!(config.max_local_backups, 1);
        let profile = settings::connections(&db, Some(config.revision)).expect("profile");
        assert_eq!(
            profile.plugin_repo_url,
            "https://plugins.example/index.json"
        );
        assert_eq!(profile.community_proxy_url, "https://proxy.example/reader");
        assert!(!format!("{profile:?}").contains("public-library"));
        evict_path(&db);
        assert_eq!(
            settings::load(&db, None).expect("reopen").revision,
            config.revision
        );
    }

    #[test]
    fn legacy_alias_collisions_block_routing_and_require_an_explicit_replacement() {
        let (_tmp, db, conn) = setup();
        add(&conn, legacy("https://first.example", "first-key"));
        add(
            &conn,
            KvEntry {
                key: "syncConfig.v1".into(),
                ..legacy("https://second.example", "second-key")
            },
        );
        let config = settings::load(&db, None).expect("review");
        assert!(config.requires_review && !config.configured && config.auth_url.is_none());
        assert_eq!(config.single_url, "https://first.example");
        assert_eq!(
            settings::connections(&db, None).expect_err("blocked"),
            "syncConfig.review"
        );
        assert!(settings::export(&db, config.revision).is_err());
        assert!(settings::project(&db, config.revision, config.single_url.clone(), None).is_err());
        let corrected = settings::project(
            &db,
            config.revision,
            config.single_url,
            Some("confirmed".into()),
        )
        .expect("confirm");
        assert!(corrected.configured && !corrected.has_overrides && !corrected.requires_review);
        assert!(corrected.wifi_sync_enabled);
    }

    #[test]
    fn malformed_outer_and_partial_inner_snapshots_never_activate_fallbacks_or_retain_secret_input()
    {
        for entry in [
            KvEntry {
                key: "syncConfig.v1".into(),
                value_type: "String".into(),
                value_json: "invalid-secret".into(),
            },
            legacy("https://first.example", "sb_secret_invalid-secret"),
            legacy("", "invalid-secret"),
        ] {
            let (_tmp, db, conn) = setup();
            add(&conn, entry);
            let config = settings::load(
                &db,
                Some(SyncDefaults {
                    projects: vec![input(
                        SyncProject::Single,
                        "https://fallback.example",
                        "public",
                    )],
                    ..Default::default()
                }),
            )
            .expect("recoverable");
            assert!(config.requires_review && !config.configured && !config.has_single_key);
            let recovery = conn
                .query_row(
                    "SELECT recovery_json FROM feature_imports WHERE name='syncConfig.v1'",
                    [],
                    |row| row.get::<_, String>(0),
                )
                .expect("recovery");
            assert!(!recovery.contains("invalid-secret"));
            assert!(settings::connections(&db, None).is_err());
            let clear = settings::clear(&db, config.revision).expect("explicit clear");
            assert!(!clear.configured && !clear.requires_review);
        }
    }

    #[test]
    fn late_platform_snapshots_are_one_time_only_and_cannot_revive_cleared_projects() {
        for (first, second) in [
            (LegacySource::Server, LegacySource::Native),
            (LegacySource::Native, LegacySource::Server),
        ] {
            let (_tmp, db, _conn) = setup();
            settings::load(&db, None).expect("empty");
            let prior = legacy("https://legacy.example", "anon");
            kv::import_legacy(&db, first, vec![prior.clone()]).expect("first snapshot");
            let config = settings::load(&db, None).expect("import");
            assert_eq!(config.single_url, "https://legacy.example");
            let clear = settings::clear(&db, config.revision).expect("clear");
            kv::import_legacy(&db, second, vec![prior.clone()]).expect("late snapshot");
            assert!(kv::set(&db, prior.key, prior.value_type, prior.value_json).is_err());
            assert_eq!(
                settings::load(&db, None).expect("reopen").revision,
                clear.revision
            );
            assert!(
                settings::connections(&db, None)
                    .expect("empty")
                    .projects
                    .is_empty()
            );
        }
    }
}

#[test]
fn competing_updates_fail_without_clobbering_the_winner() {
    let tmp = tempfile::tempdir().expect("library");
    let db = tmp.path().join("library.db").display().to_string();
    let revision = settings::load(&db, None).expect("initialize").revision;
    let barrier = std::sync::Barrier::new(2);
    let mut results = std::thread::scope(|scope| {
        let attempt = |port| {
            barrier.wait();
            settings::update(
                &db,
                revision,
                SyncSettingsPatch {
                    wifi_sync_port: Some(port),
                    ..Default::default()
                },
            )
        };
        let first = scope.spawn(move || attempt(12345));
        [attempt(23456), first.join().expect("racing writer")]
    });
    results.sort_by_key(|result| result.is_err());
    let [accepted, rejected] = results;
    let committed = accepted.expect("winner");
    assert_eq!(rejected.expect_err("race"), "syncConfig.stale");
    let current = settings::load(&db, None).expect("winner remains");
    assert_eq!(current.wifi_sync_port, committed.wifi_sync_port);
    assert_eq!(current.revision, revision + 1);
}

#[test]
fn raw_local_project_import_and_public_keys_are_bounded_and_do_not_accept_private_credentials() {
    use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("projects.db").display().to_string();
    let raw = "http://127.0.0.1:54321/\nsb_publishable_example_0123456789";
    let view = settings::import(&db, 0, raw.into()).expect("local project");
    assert_eq!(view.auth_url.as_deref(), Some("http://127.0.0.1:54321"));
    let project = "https://main.example";
    let key = |claims: Value| {
        format!(
            "eyHeader.{}.signature",
            URL_SAFE_NO_PAD.encode(claims.to_string())
        )
    };
    for candidate in [
        key(json!({"role":"service_role"})),
        key(json!({"role":"authenticated","sub":"reader"})),
        "sb_secret_hidden".into(),
        "key\r\nextra".into(),
        "k".repeat(16385),
    ] {
        let rejected = settings::project(&db, view.revision, project.into(), Some(candidate))
            .expect_err("not a public key");
        assert_eq!(rejected, "syncConfig.invalid");
    }
    for url in [
        "https://main.example/../",
        "https://main.example/%2e%2e",
        "https:///main.example",
        "http://main.example",
        "https://main.example/?key=something",
        "https://main.example/#fragment",
        "https://user:password@main.example",
    ] {
        assert!(settings::project(&db, view.revision, url.into(), Some("anon".into())).is_err());
    }
    for text in [
        format!("{raw}\n{}", "#".repeat(256 * 1024)),
        format!("{raw}\n{}", "#\n".repeat(512)),
    ] {
        assert!(settings::import(&db, view.revision, text).is_err());
    }
    let valid = settings::project(
        &db,
        view.revision,
        project.into(),
        Some(key(json!({"role":"anon"}))),
    )
    .expect("legacy public JWT");
    let resolved = settings::connections(&db, Some(valid.revision)).expect("authorizations");
    assert_eq!(resolved.session_projects.len(), 7);
}

#[test]
fn a_failed_project_write_rolls_back_settings_and_all_role_credentials() {
    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("projects.db").display().to_string();
    let view=settings::import(&db,0,"supabase.auth.url=https://auth.example\nsupabase.auth.key=public\nsupabase.community.url=https://community.example\nsupabase.community.key=public-community".into()).expect("properties");
    assert_eq!(view.single_url, "https://auth.example");
    let before = settings::connections(&db, Some(view.revision)).expect("before");
    let conn = rusqlite::Connection::open(&db).expect("db");
    conn.execute_batch("CREATE TRIGGER stop_write BEFORE INSERT ON sync_projects BEGIN SELECT RAISE(ABORT,'interrupted'); END;").expect("interrupt");
    assert_eq!(
        settings::project(
            &db,
            view.revision,
            "https://other.example".into(),
            Some("new-key".into())
        )
        .expect_err("rollback"),
        "syncConfig.storage"
    );
    let after = settings::connections(&db, Some(view.revision)).expect("unchanged revision");
    assert_eq!(after.projects, before.projects);
    assert_eq!(after.session_projects, before.session_projects);
    assert!(!after.session_projects.contains(&SyncProject::Analytics));
    let updated = settings::update(
        &db,
        view.revision,
        SyncSettingsPatch {
            wifi_sync_enabled: Some(true),
            ..Default::default()
        },
    )
    .expect("local preferences never rewrite the project rows");
    assert!(updated.wifi_sync_enabled);
    conn.execute_batch("DROP TRIGGER stop_write")
        .expect("retry");
    settings::project(
        &db,
        updated.revision,
        "https://other.example".into(),
        Some("new-key".into()),
    )
    .expect("retry succeeds");
}

#[test]
fn incomplete_build_defaults_leave_local_preferences_editable_and_never_change_existing_projects() {
    use nextreader_engine::data::kv::{self, KvEntry, LegacySource};
    let temp = tempfile::tempdir().expect("library");
    let malformed = SyncDefaults {
        projects: vec![
            input(SyncProject::Single, "https://other.example", ""),
            input(SyncProject::Auth, "https://auth.example", "anon"),
        ],
        ..Default::default()
    };
    let db = temp.path().join("fresh.db").display().to_string();
    let view = settings::load(&db, Some(malformed.clone())).expect("recoverable");
    assert!(view.requires_review && !view.configured && !view.has_single_key);
    assert_eq!(
        settings::connections(&db, None).expect_err("no fallback"),
        "syncConfig.review"
    );
    let local = settings::update(
        &db,
        view.revision,
        SyncSettingsPatch {
            include_covers: Some(false),
            ..Default::default()
        },
    )
    .expect("local");
    assert!(!local.include_covers && local.requires_review);
    let repaired = settings::project(
        &db,
        local.revision,
        "https://fixed.example".into(),
        Some("public".into()),
    )
    .expect("repair");
    assert!(!repaired.requires_review && repaired.configured);
    assert_eq!(
        settings::load(&db, Some(malformed.clone()))
            .expect("reopen")
            .revision,
        repaired.revision
    );

    for late in [false, true] {
        let db = temp
            .path()
            .join(format!("legacy{late}.db"))
            .display()
            .to_string();
        if late {
            settings::load(&db, Some(malformed.clone())).expect("initial");
        }
        let raw = json!({"supabaseUrl":"https://saved.example","supabaseAnonKey":"public"});
        kv::import_legacy(
            &db,
            LegacySource::Native,
            vec![KvEntry {
                key: "syncConfig.v1".into(),
                value_type: "String".into(),
                value_json: serde_json::to_string(&raw.to_string()).expect("encode"),
            }],
        )
        .expect("legacy");
        let existing = settings::load(&db, None).expect("existing");
        let view = settings::load(&db, Some(malformed.clone())).expect("preserve");
        assert_eq!(view.revision, existing.revision);
        assert!(view.configured && !view.requires_review);
        assert_eq!(view.auth_url.as_deref(), Some("https://saved.example"));
    }
}

#[test]
fn the_optional_plugin_catalog_is_validated_once_independently_of_account_configuration() {
    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("catalog.db").display().to_string();
    let defaults = |url: &str| {
        Some(SyncDefaults {
            plugin_repo_url: Some(url.into()),
            ..Default::default()
        })
    };
    let config = settings::project(&db, 0, "https://auth.example".into(), Some("public".into()))
        .expect("project");
    for invalid in [
        "http://outside.example/index.json",
        "https://user:pass@outside.example/index.json",
        "https://outside.example/?key=sensitive",
    ] {
        let view = settings::load(&db, defaults(invalid)).expect("ignore invalid catalog");
        assert_eq!(view.revision, config.revision);
        assert!(view.configured && !view.requires_review);
        assert!(
            settings::connections(&db, None)
                .expect("unchanged")
                .plugin_repo_url
                .is_empty()
        );
    }
    let catalog = "https://plugins.example/index.json";
    let view = settings::load(&db, defaults(catalog)).expect("catalog");
    let preserved =
        settings::load(&db, defaults("https://other.example/index.json")).expect("reopen");
    assert_eq!(view.revision, preserved.revision);
    assert_eq!(
        settings::connections(&db, None)
            .expect("plugin")
            .plugin_repo_url,
        catalog
    );
    settings::clear(&db, view.revision).expect("clear projects");
    assert_eq!(
        settings::connections(&db, None)
            .expect("plugin")
            .plugin_repo_url,
        catalog
    );
}

#[test]
fn local_http_requires_literal_loopback_and_an_explicit_port_must_be_valid() {
    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("origins.db").display().to_string();
    let mut revision = 0;
    for (url, expected) in [
        ("HTTP://LocalHost/", "http://localhost"),
        ("http://127.0.0.1:8080", "http://127.0.0.1:8080"),
        ("http://LOCALHOST:65535", "http://localhost:65535"),
        ("http://localhost:1/", "http://localhost:1"),
        ("https://Demo.example:443", "https://demo.example"),
    ] {
        let view = settings::project(&db, revision, url.into(), Some("public".into()))
            .expect("explicit host");
        assert_eq!(view.single_url, expected);
        revision = view.revision;
    }
    for url in [
        "http://127.1:8080",
        "http://2130706433",
        "http://0x7f000001",
        "http://0177.0.0.1",
        "http://0x7f.0.0.1:54321",
        "http://127.0.0.1.",
        "http://127.0.0.%31",
        "http://%6cocalhost:3000",
        "http://localhost.",
        "http://localhost:0",
        "http://127.0.0.1:0000",
        "http://localhost:",
        "http://localhost:+80",
        "http://localhost:65536",
        "http://[::1]:8000",
        "http://@localhost",
        "http://:@127.0.0.1",
        "http://host@localhost",
        "http://localhost%40external.example",
        "https://@project.example",
        "https://project.example:0",
        "https://project.example:",
        "https://%70roject.example",
        "https://project.example:99999",
    ] {
        let err = settings::project(&db, revision, url.into(), Some("public".into()))
            .expect_err("ambiguous origin");
        assert_eq!(err, "syncConfig.invalid");
    }
    assert_eq!(
        settings::load(&db, None).expect("unchanged").revision,
        revision
    );
}
