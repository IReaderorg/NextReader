//! End-to-end catalog commands against isolated SQLite libraries only.
use nextreader_engine::{
    api,
    data::dev_fixture::{self, Recipe},
    domain::{
        Chapter,
        annotations::AnnotationDraft,
        category_rules::{CategoryRuleKind, CategoryRuleRecord},
        quotes::{QuoteRecord, QuoteStyle},
    },
};
use serde_json::Value;
use std::process::Command;

#[path = "catalog/storage.rs"]
mod storage;

struct Library(tempfile::TempDir);

impl Library {
    fn new() -> Self {
        let lib = Self(tempfile::tempdir().expect("private temporary library"));
        for title in ["West", "East"] {
            api::save_book(
                lib.db(),
                title.into(),
                "River".into(),
                vec![
                    Chapter {
                        title: "First".into(),
                        text: "Private passage".into(),
                    },
                    Chapter {
                        title: "Last".into(),
                        text: "A🌊 test".into(),
                    },
                ],
            )
            .expect("valid synthetic catalog");
        }
        api::release_idle_library(lib.db());
        lib
    }

    fn db(&self) -> String {
        self.0.path().join("library.sqlite3").display().to_string()
    }

    fn call(&self, args: &[&str], expected: i32) -> Value {
        let run = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .arg("--data-dir")
            .arg(self.0.path())
            .args(["--json", "--quiet"])
            .args(args)
            .output()
            .expect("run nextreader");
        assert_eq!(run.status.code(), Some(expected), "{args:?} {run:?}");
        let mut envelope: Value = serde_json::from_slice(&run.stdout).expect("one JSON object");
        assert_eq!(envelope["ok"], expected == 0);
        let stderr = String::from_utf8_lossy(&run.stderr);
        for secret in ["Private passage", "Private note", "Private quotation"] {
            assert!(!stderr.contains(secret));
            if !args.contains(&"--include-text") {
                assert!(!String::from_utf8_lossy(&run.stdout).contains(secret));
            }
        }
        envelope[if expected == 0 { "result" } else { "error" }].take()
    }

    fn ok(&self, args: &[&str]) -> Value {
        self.call(args, 0)
    }
}

#[test]
fn shelf_selection_and_pages_preserve_stable_book_and_chapter_numbers() {
    let lib = Library::new();
    let local = lib.ok(&["library", "list", "--sort", "source"]);
    assert_eq!(local["items"][0]["shelf"]["isLocal"], true);
    assert!(local["items"][0]["shelf"]["sourceLanguage"].is_null());
    let fetched = lib.ok(&["library", "list", "--sort", "date-fetched", "--descending"]);
    assert_eq!(fetched["total"], 2);
    assert!(
        fetched["items"][0]["shelf"]["fetchedAt"]
            .as_f64()
            .is_some_and(|t| t > 0.0)
    );
    assert_eq!(lib.call(&["book", "info", "999"], 3)["code"], "not_found");
    let page = lib.ok(&[
        "--page-size",
        "1",
        "library",
        "list",
        "--sort",
        "title",
        "--offset",
        "1",
    ]);
    assert_eq!(page["total"], 2);
    assert_eq!(page["items"][0]["id"], 1);
    let search = lib.ok(&["library", "search", "Ea", "--include", "downloaded"]);
    assert_eq!(search["items"][0]["id"], 2);
    assert_eq!(lib.ok(&["library", "stats"])["books"], 2);
    assert_eq!(lib.ok(&["book", "info", "1"])["title"], "West");
    let rows = lib.ok(&["book", "chapters", "1", "--search", "last"]);
    assert_eq!(rows["items"][0]["chapter"], 2);
    assert_eq!(rows["items"][0]["index"], 1);
    let body = lib.ok(&["book", "read", "1", "--chapter", "2", "--limit", "4"]);
    assert_eq!(body["text"], "A");
    assert_eq!(body["nextOffset"], 1);
    assert!(
        lib.ok(&["history", "list"])["items"]
            .as_array()
            .expect("valid synthetic catalog")
            .is_empty()
    );
    assert_eq!(
        lib.call(&["book", "read", "1", "--chapter", "0"], 2)["code"],
        "invalid_input"
    );
    lib.call(
        &["book", "read", "1", "--chapter", "1", "--limit", "65537"],
        2,
    );
    lib.call(
        &[
            "library",
            "list",
            "--include",
            "favorites",
            "--exclude",
            "favorites",
        ],
        2,
    );
}

#[test]
fn progress_can_be_saved_conditionally_and_stale_retries_keep_the_newer_position() {
    let lib = Library::new();
    assert_eq!(
        lib.call(&["book", "progress", "0"], 2)["code"],
        "invalid_input"
    );
    let get = ["book", "progress", "1"];
    let initial = lib.ok(&get);
    let revision = initial["revision"].as_str().expect("reviewed position");
    let save = [
        "book",
        "progress",
        "1",
        "--chapter",
        "2",
        "--progress",
        "0.5",
        "--if-position",
        revision,
    ];
    let dry = [&save[..], &["--dry-run"]].concat();
    assert_eq!(lib.ok(&dry)["dryRun"], true);
    let mut missing = save;
    missing[4] = "3";
    let dry_missing = [&missing[..], &["--dry-run"]].concat();
    for args in [&missing[..], &dry_missing[..]] {
        assert_eq!(lib.call(args, 2)["code"], "invalid_input");
    }
    assert_eq!(lib.ok(&get), initial);
    let saved = lib.ok(&save);
    assert_ne!(saved["revision"], revision);
    let current = lib.ok(&get);
    assert_eq!(current["chapter"], 2);
    assert_eq!(current["progress"], 0.5);
    assert_eq!(current["revision"], saved["revision"]);
    // Never reveal a newly changed chapter range before rejecting stale input.
    for args in [&save[..], &dry[..], &missing[..], &dry_missing[..]] {
        let error = lib.call(args, 5);
        assert_eq!(error["code"], "conflict");
        assert!(!error.to_string().contains(revision));
    }
    assert_eq!(lib.ok(&get), current);
    let mut invalid = save;
    invalid[8] = "not-a-revision";
    assert_eq!(lib.call(&invalid, 2)["code"], "invalid_input");
    assert_eq!(lib.ok(&get), current);
}

#[test]
fn progress_and_chapter_flags_validate_whole_batches_and_track_real_history() {
    let lib = Library::new();
    let command = [
        "book",
        "progress",
        "1",
        "--chapter",
        "2",
        "--progress",
        "0.5",
    ];
    let mut dry = command.to_vec();
    dry.push("--dry-run");
    assert_eq!(lib.ok(&dry)["dryRun"], true);
    assert_eq!(lib.ok(&["book", "progress", "1"])["chapter"], 1);
    lib.ok(&command);
    let saved = lib.ok(&["book", "progress", "1"]);
    assert_eq!(saved["chapter"], 2);
    assert_eq!(saved["progress"], 0.5);
    assert_eq!(lib.ok(&["history", "list"])["items"][0]["chapter"], 2);
    assert_eq!(lib.ok(&["stats", "--day", "20000"])["today"], 20000);
    lib.call(
        &[
            "book",
            "progress",
            "1",
            "--chapter",
            "1",
            "--progress",
            "NaN",
        ],
        2,
    );
    lib.call(
        &[
            "book",
            "flags",
            "1",
            "--chapter",
            "1,5",
            "--bookmarked",
            "true",
        ],
        2,
    );
    assert!(
        lib.ok(&["bookmarks", "list"])["items"]
            .as_array()
            .expect("valid synthetic catalog")
            .is_empty()
    );
    lib.ok(&[
        "book",
        "flags",
        "1",
        "--chapter",
        "1,2",
        "--bookmarked",
        "true",
    ]);
    let marked = lib.ok(&[
        "--page-size",
        "1",
        "bookmarks",
        "list",
        "--book",
        "1",
        "--offset",
        "1",
    ]);
    assert_eq!(marked["items"][0]["chapter"], 2);
    lib.ok(&["library", "mark-read", "--book", "1,2"]);
    assert_eq!(
        lib.ok(&["library", "list", "--include", "finished"])["total"],
        2
    );
}

#[test]
fn reviewed_category_and_unfile_commands_reject_unseen_edits() {
    let lib = Library::new();
    lib.ok(&["category", "create", "Batch"]);
    lib.ok(&["category", "create", "Weekend"]);
    lib.ok(&["category", "assign", "1", "--book", "1,2"]);
    let assignment = ["category", "assign", "2", "--book", "1,2"];
    let remove = ["library", "unfile", "--book", "1,2"];
    let token = |args: &[&str]| {
        let preview = lib.ok(&[args, &["--dry-run"]].concat());
        let revision = preview["filingRevision"]
            .as_str()
            .expect("review")
            .to_owned();
        assert_eq!(revision.len(), 64);
        revision
    };
    let filing = token(&assignment);
    let clearing = token(&remove);
    assert_ne!(filing, clearing);
    lib.ok(&[
        "category", "assign", "1", "--book", "1", "--remove", "--yes",
    ]);
    lib.call(
        &[&assignment[..], &["--filing-revision", &filing]].concat(),
        5,
    );
    lib.call(
        &[&remove[..], &["--filing-revision", &clearing, "--yes"]].concat(),
        5,
    );
    assert_eq!(lib.ok(&["library", "list", "--category", "1"])["total"], 1);
    assert_eq!(lib.ok(&["library", "list", "--category", "2"])["total"], 0);
    lib.call(
        &[&assignment[..], &["--filing-revision", "wrong"]].concat(),
        2,
    );
    lib.call(
        &[
            &assignment[..],
            &["--dry-run", "--filing-revision", &filing],
        ]
        .concat(),
        2,
    );
    lib.ok(&[&assignment[..], &["--filing-revision", &token(&assignment)]].concat());
    assert_eq!(lib.ok(&["library", "list", "--category", "2"])["total"], 2);
    let reviewed = token(&remove);
    lib.call(
        &[&remove[..], &["--filing-revision", &reviewed]].concat(),
        4,
    );
    lib.ok(&[&remove[..], &["--filing-revision", &reviewed, "--yes"]].concat());
    assert_eq!(lib.ok(&["library", "list", "--category", "2"])["total"], 0);
    assert_eq!(lib.ok(&["library", "stats"])["books"], 2);
}

#[test]
fn category_rules_dry_run_counts_only_new_assignments_and_stale_writes_are_atomic() {
    let lib = Library::new();
    let category = lib.ok(&["category", "create", "Tides"]);
    assert_eq!(category["id"], 1);
    lib.call(&["category", "assign", "1", "--book", "1,1"], 2);
    lib.call(&["category", "assign", "1", "--book", "1,999"], 5);
    assert_eq!(lib.ok(&["category", "list"])["items"][0]["memberCount"], 0);
    lib.ok(&["category", "assign", "1", "--book", "1"]);
    api::category_rule_save(
        lib.db(),
        CategoryRuleRecord {
            id: String::new(),
            category_id: 1,
            kind: CategoryRuleKind::AuthorContains,
            value: "river".into(),
            enabled: true,
            updated_at_ms: 0,
        },
    )
    .expect("valid synthetic catalog");
    api::release_idle_library(lib.db());
    assert_eq!(
        lib.ok(&["category", "rules", "list"])["items"][0]["categoryId"],
        1
    );
    let before = std::fs::read(lib.db()).expect("database bytes");
    let preview = lib.ok(&["category", "rules", "apply", "--dry-run"]);
    assert_eq!(preview["assigned"], 1);
    assert_eq!(std::fs::read(lib.db()).expect("database bytes"), before);
    assert_eq!(lib.ok(&["category", "rules", "apply"])["assigned"], 1);
    assert_eq!(lib.ok(&["category", "rules", "apply"])["assigned"], 0);
    assert_eq!(lib.ok(&["library", "list", "--category", "1"])["total"], 2);
}

#[test]
fn private_records_are_opt_in_and_removal_requires_confirmation() {
    let lib = Library::new();
    api::create_annotation(
        lib.db(),
        AnnotationDraft {
            book_id: 1,
            index: 0,
            start_utf16: 0,
            end_utf16: 15,
            quote: "Private passage".into(),
            note: "Private note".into(),
            color: 2,
        },
    )
    .expect("valid synthetic catalog");
    api::quote_save(
        lib.db(),
        QuoteRecord {
            id: String::new(),
            text: "Private quotation".into(),
            author: "".into(),
            book_title: "West".into(),
            chapter_title: "".into(),
            style: QuoteStyle::Paper,
            created_at_ms: 0,
            updated_at_ms: 0,
        },
    )
    .expect("valid synthetic catalog");
    api::release_idle_library(lib.db());
    assert_eq!(
        lib.ok(&["annotations", "list"])["items"][0]["hasNote"],
        true
    );
    assert_eq!(
        lib.ok(&[
            "annotations",
            "list",
            "--book",
            "1",
            "--chapter",
            "1",
            "--include-text"
        ])["items"][0]["note"],
        "Private note"
    );
    assert!(lib.ok(&["quotes", "list"])["items"][0]["text"].is_null());
    assert_eq!(
        lib.ok(&["quotes", "list", "--include-text"])["items"][0]["text"],
        "Private quotation"
    );
    assert_eq!(
        lib.call(&["book", "remove", "1"], 4)["code"],
        "confirmation_required"
    );
    assert_eq!(
        lib.ok(&["book", "remove", "1", "--dry-run"])["dryRun"],
        true
    );
    assert_eq!(lib.ok(&["library", "stats"])["books"], 2);
    lib.ok(&["book", "remove", "1", "--yes"]);
    assert_eq!(lib.ok(&["library", "stats"])["books"], 1);
    assert_eq!(
        lib.ok(&["quotes", "list"])["items"]
            .as_array()
            .expect("valid synthetic catalog")
            .len(),
        1
    );
}

#[test]
fn deep_pages_return_only_matching_metadata_and_missing_downloads_fail_closed() {
    let lib = Library(tempfile::tempdir().expect("private temporary library"));
    dev_fixture::seed(
        lib.0.path(),
        Recipe::custom(1024, 10_240, 12, 42).expect("valid synthetic catalog"),
        || false,
    )
    .expect("valid synthetic catalog");
    let tail = lib.ok(&[
        "--page-size",
        "2",
        "library",
        "list",
        "--sort",
        "date-added",
        "--offset",
        "1022",
    ]);
    assert_eq!(tail["total"], 1024);
    assert_eq!(tail["items"][0]["id"], 1023);
    assert_eq!(tail["items"][1]["id"], 1024);
    assert!(tail["nextOffset"].is_null());
    assert!(!tail.to_string().contains("before dawn"));
    let missing = lib.call(&["book", "read", "1", "--chapter", "10"], 7);
    assert_eq!(missing["code"], "unavailable");
    for mode in [vec![], vec!["--dry-run"]] {
        let mut args = vec![
            "book",
            "progress",
            "1",
            "--chapter",
            "10",
            "--progress",
            "0.1",
        ];
        args.extend(mode);
        assert_eq!(lib.call(&args, 7)["code"], "unavailable");
    }
    let ids = (1..=129)
        .map(|id| id.to_string())
        .collect::<Vec<_>>()
        .join(",");
    assert_eq!(
        lib.call(&["library", "mark-read", "--book", &ids], 2)["code"],
        "limit"
    );
    assert_eq!(lib.ok(&["library", "stats"])["unreadChapters"], 10_240);
}

#[test]
fn rule_preview_does_not_initialize_an_absent_database() {
    let lib = Library(tempfile::tempdir().expect("private temporary library"));
    assert_eq!(
        lib.call(&["category", "rules", "apply", "--dry-run"], 3)["code"],
        "not_found"
    );
    assert!(!std::path::Path::new(&lib.db()).exists());
}

#[test]
fn loopback_catalog_pages_and_preview_match_the_local_transport() {
    let lib = Library::new();
    let cases: &[&[&str]] = &[
        &["library", "list", "--sort", "author"],
        &["book", "chapters", "1", "--descending"],
        &["book", "read", "1", "--chapter", "2"],
        &["category", "rules", "apply", "--dry-run"],
        &["annotations", "list"],
        &["quotes", "list"],
    ];
    let local: Vec<_> = cases.iter().map(|args| lib.ok(args)).collect();
    let mut config = nextreader_server::ServerConfig::new(lib.0.path());
    config.bind = "127.0.0.1:0".to_owned();
    let server = nextreader_server::start(config).expect("loopback server");
    for (args, expected) in cases.iter().zip(local) {
        let mut remote = vec!["--mode", "server"];
        remote.extend_from_slice(args);
        assert_eq!(lib.ok(&remote), expected);
    }
    server.stop();
    api::release_idle_library(lib.db());
}

#[test]
fn app_lock_is_rechecked_for_both_transports_and_raw_values_are_redacted() {
    use nextreader_server::{ServerConfig, start};
    let lib = Library::new();
    let path = lib.0.path().join("vault.json");
    let store = |kind: &str| {
        let value = serde_json::json!({"version":1,"kind":kind,
            "verifier":(kind!="off").then_some("Private note"),"timeout":"immediate",
            "covers":false,"adultLock":false,"device":false,"secure":false});
        let vault =
            serde_json::json!({"nextreader_lock":{"nextreader.privacy.v1":value.to_string()}});
        std::fs::write(
            &path,
            nextreader_engine::data::credentials::dpapi::protect_vault_bytes(
                vault.to_string().as_bytes(),
            )
            .expect("synthetic application vault"),
        )
        .expect("test vault");
    };
    store("pin");
    let denied = |mode| {
        assert_eq!(
            lib.call(&["--mode", mode, "library", "list"], 4)["code"],
            "permission"
        )
    };
    denied("local");
    std::fs::write(&path, b"Private note").expect("broken");
    denied("local");
    store("off");
    lib.ok(&["--mode", "local", "library", "list"]);
    let mut config = ServerConfig::new(lib.0.path());
    config.bind = "127.0.0.1:0".into();
    let server = start(config).expect("profile server");
    lib.ok(&["--mode", "server", "library", "list"]);
    store("password");
    denied("server");
    denied("auto");
    assert_eq!(
        lib.call(&["--mode", "local", "category", "create", "New"], 5)["code"],
        "busy"
    );
    server.stop();
    api::release_idle_library(lib.db());
}

#[test]
fn local_writer_cannot_migrate_while_native_pool_or_damaged_library_owns_data() {
    let lib = Library::new();
    api::categories(lib.db()).expect("active native pool");
    assert_eq!(lib.call(&["category", "create", "New"], 5)["code"], "busy");
    api::release_idle_library(lib.db());
    let path = lib.0.path().join("library.sqlite3");
    std::fs::write(&path, b"damaged").expect("fixture");
    assert_eq!(
        lib.call(&["category", "create", "New"], 6)["code"],
        "damaged"
    );
    assert_eq!(std::fs::read(path).expect("unchanged"), b"damaged");
}

#[test]
fn updates_list_filters_categories_before_paging_and_validates_flags() {
    let lib = Library::new();
    // Fixture creates Book 1 ("West", 2 ch) and Book 2 ("East", 2 ch).
    // Place Book 1 in a category so it can be found past page 1 of unfiltered updates.
    let cat = lib.ok(&["category", "create", "Alpha", "--book", "1"]);
    let cat_id = cat["id"].as_u64().expect("category id").to_string();
    let empty_cat = lib.ok(&["category", "create", "Empty"]);
    let empty_id = empty_cat["id"].as_u64().expect("empty id").to_string();

    let all_p1 = lib.ok(&["--page-size", "1", "updates", "list"]);
    let first_book = all_p1["items"][0]["bookId"].as_u64().expect("bookId");
    // Ensure the match we filter for is NOT the first item on unfiltered page 1.
    let target_book = if first_book == 1 { 2 } else { 1 };
    let target_cat = if target_book == 1 {
        cat_id.clone()
    } else {
        let created = lib.ok(&["category", "create", "Beta", "--book", "2"]);
        created["id"].as_u64().expect("beta id").to_string()
    };

    let filtered = lib.ok(&[
        "--page-size",
        "1",
        "updates",
        "list",
        "--category",
        &target_cat,
    ]);
    assert_eq!(filtered["items"].as_array().expect("items").len(), 1);
    assert_eq!(filtered["items"][0]["bookId"], target_book);
    assert!(filtered["nextOffset"].is_number());
    assert_eq!(filtered["items"][0]["chapter"], 2);

    let dry = lib.ok(&[
        "--dry-run",
        "--page-size",
        "1",
        "updates",
        "list",
        "--category",
        &target_cat,
    ]);
    assert_eq!(dry["items"][0]["bookId"], target_book);

    let filtered_p2 = lib.ok(&[
        "--page-size",
        "1",
        "updates",
        "list",
        "--category",
        &target_cat,
        "--offset",
        "1",
    ]);
    assert_eq!(filtered_p2["items"][0]["bookId"], target_book);
    assert_eq!(filtered_p2["items"][0]["chapter"], 1);
    assert_eq!(filtered_p2["nextOffset"], 2);
    let filtered_p3 = lib.ok(&[
        "--page-size",
        "1",
        "updates",
        "list",
        "--category",
        &target_cat,
        "--offset",
        "2",
    ]);
    assert!(filtered_p3["items"].as_array().expect("items").is_empty());
    assert!(filtered_p3["nextOffset"].is_null());

    // Uncategorized excludes books assigned to a category.
    let uncat = lib.ok(&["updates", "list", "--uncategorized"]);
    let uncat_items = uncat["items"].as_array().expect("items");
    assert!(uncat_items.iter().all(|row| row["bookId"] != target_book));
    if target_book == 1 {
        assert_eq!(uncat_items.len(), 2);
        assert!(uncat_items.iter().all(|row| row["bookId"] == 2));
    } else {
        assert!(uncat_items.is_empty());
    }

    // Empty category returns no items.
    let empty = lib.ok(&["updates", "list", "--category", &empty_id]);
    assert!(empty["items"].as_array().expect("items").is_empty());

    // Invalid and conflicting flags fail with exit 2.
    assert_eq!(
        lib.call(&["updates", "list", "--category", "0"], 2)["code"],
        "invalid_input"
    );
    lib.call(
        &["updates", "list", "--category", &cat_id, "--uncategorized"],
        2,
    );

    // clear requires --yes, supports --dry-run, and leaves books and Date Fetched intact.
    assert_eq!(
        lib.call(&["updates", "clear"], 4)["code"],
        "confirmation_required"
    );
    let dry_clear = lib.ok(&["--dry-run", "updates", "clear"]);
    assert_eq!(dry_clear["dryRun"], true);
    assert_eq!(dry_clear["cleared"], false);
    assert!(
        !lib.ok(&["updates", "list"])["items"]
            .as_array()
            .expect("items")
            .is_empty()
    );
    let cleared = lib.ok(&["--yes", "updates", "clear"]);
    assert_eq!(cleared["cleared"], true);
    assert!(
        lib.ok(&["updates", "list"])["items"]
            .as_array()
            .expect("items")
            .is_empty()
    );
    assert_eq!(lib.ok(&["library", "stats"])["books"], 2);
}

#[test]
fn history_list_filters_groups_and_removes_entries_without_deleting_books() {
    let lib = Library::new();
    lib.ok(&[
        "book",
        "progress",
        "1",
        "--chapter",
        "1",
        "--progress",
        "0.3",
    ]);
    std::thread::sleep(std::time::Duration::from_millis(12));
    lib.ok(&[
        "book",
        "progress",
        "1",
        "--chapter",
        "2",
        "--progress",
        "0.6",
    ]);
    std::thread::sleep(std::time::Duration::from_millis(12));
    lib.ok(&[
        "book",
        "progress",
        "2",
        "--chapter",
        "1",
        "--progress",
        "0.5",
    ]);

    let all = lib.ok(&["history", "list"]);
    assert_eq!(all["items"].as_array().expect("items").len(), 3);

    // Group by novel keeps latest chapter per book before paging.
    let grouped = lib.ok(&["--page-size", "2", "history", "list", "--group-by-novel"]);
    let g_items = grouped["items"].as_array().expect("grouped items");
    assert_eq!(g_items.len(), 2);
    assert_eq!(g_items[0]["bookId"], 2);
    assert_eq!(g_items[1]["bookId"], 1);
    assert_eq!(g_items[1]["chapter"], 2);

    // Search filters by book/chapter title before pagination.
    let searched = lib.ok(&["--page-size", "1", "history", "list", "--search", "west"]);
    let s_items = searched["items"].as_array().expect("search items");
    assert_eq!(s_items.len(), 1);
    assert_eq!(s_items[0]["bookId"], 1);
    assert_eq!(s_items[0]["chapter"], 2);

    // Invalid date range fails.
    assert_eq!(
        lib.call(&["history", "list", "--since", "500", "--until", "100"], 2)["code"],
        "invalid_input"
    );

    // Remove requires --yes, supports --dry-run, and removes only the specified chapter.
    assert_eq!(
        lib.call(&["history", "remove", "--book", "1", "--chapter", "2"], 4)["code"],
        "confirmation_required"
    );
    let dry = lib.ok(&[
        "--dry-run",
        "history",
        "remove",
        "--book",
        "1",
        "--chapter",
        "2",
    ]);
    assert_eq!(dry["dryRun"], true);
    assert_eq!(dry["removed"], false);
    assert_eq!(
        lib.ok(&["history", "list"])["items"]
            .as_array()
            .expect("items")
            .len(),
        3
    );

    let removed_ch = lib.ok(&[
        "--yes",
        "history",
        "remove",
        "--book",
        "1",
        "--chapter",
        "2",
    ]);
    assert_eq!(removed_ch["removed"], true);
    let after_ch = lib.ok(&["history", "list"]);
    let after_ch_items = after_ch["items"].as_array().expect("items");
    assert_eq!(after_ch_items.len(), 2);
    assert!(
        after_ch_items
            .iter()
            .any(|row| row["bookId"] == 1 && row["chapter"] == 1)
    );
    assert!(
        after_ch_items
            .iter()
            .all(|row| !(row["bookId"] == 1 && row["chapter"] == 2))
    );

    // Book-level remove clears remaining history for book 1 only.
    lib.ok(&["--yes", "history", "remove", "--book", "1"]);
    let after_book = lib.ok(&["history", "list"]);
    let after_book_items = after_book["items"].as_array().expect("items");
    assert_eq!(after_book_items.len(), 1);
    assert_eq!(after_book_items[0]["bookId"], 2);

    // Clear removes all history while keeping books and progress.
    assert_eq!(
        lib.call(&["history", "clear"], 4)["code"],
        "confirmation_required"
    );
    assert_eq!(lib.ok(&["--yes", "history", "clear"])["cleared"], true);
    assert!(
        lib.ok(&["history", "list"])["items"]
            .as_array()
            .expect("items")
            .is_empty()
    );
    assert_eq!(lib.ok(&["library", "stats"])["books"], 2);
    assert_eq!(lib.ok(&["book", "progress", "2"])["chapter"], 1);
}
