//! Public commands, disposable profiles and the real loopback server.
#[path = "transfer/images.rs"]
mod images;
#[path = "../src/fixture/legacy.rs"]
mod legacy;
#[path = "transfer/limits.rs"]
mod limits;
use nextreader_engine::api;
use nextreader_server::{RunningServer, ServerConfig};
use serde_json::Value;
use std::{fs, io::Write, path::PathBuf, process::Command};

struct Library {
    work: tempfile::TempDir,
    root: PathBuf,
    server: Option<RunningServer>,
}

impl Library {
    fn new(remote: bool) -> Self {
        let work = tempfile::tempdir().expect("private inputs");
        let root = work.path().join("profile");
        let server = remote.then(|| {
            let mut config = ServerConfig::new(root.clone());
            config.bind = "127.0.0.1:0".into();
            nextreader_server::start(config).expect("loopback server")
        });
        Self { work, root, server }
    }

    fn db(&self) -> PathBuf {
        self.root.join("library.sqlite3")
    }

    fn call(&self, args: &[&str], exit: i32) -> Value {
        // All loopback fixtures in this binary share the engine's process-wide
        // SQLite diagnostic worker budget. Do not let unrelated tests exhaust it.
        static SERVER_CALL: std::sync::Mutex<()> = std::sync::Mutex::new(());
        let _scope = self
            .server
            .as_ref()
            .map(|_| SERVER_CALL.lock().unwrap_or_else(|e| e.into_inner()));
        let response = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .current_dir(self.work.path())
            .args([
                "--json",
                "--quiet",
                "--mode",
                if self.server.is_some() {
                    "server"
                } else {
                    "local"
                },
                "--data-dir",
            ])
            .arg(&self.root)
            .args(args)
            .output()
            .expect("transfer command");
        assert_eq!(response.status.code(), Some(exit), "{args:?} {response:?}");
        for bytes in [&response.stdout, &response.stderr] {
            let text = String::from_utf8_lossy(bytes);
            for private in [
                "Private book",
                "private-chapter",
                "River light.",
                "iVBORw0KGgo",
                "sensitive",
                "hidden settings",
                ".nextreader-transfer-",
                self.work
                    .path()
                    .file_name()
                    .expect("directory")
                    .to_str()
                    .expect("text"),
            ] {
                assert!(!text.contains(private), "private content in report");
            }
        }
        let mut envelope: Value =
            serde_json::from_slice(&response.stdout).expect("one JSON object");
        assert_eq!(envelope["ok"], exit == 0);
        if self.root.exists() {
            for entry in fs::read_dir(&self.root).expect("profile") {
                let name = entry.expect("entry").file_name();
                assert!(
                    !name.to_string_lossy().starts_with(".nextreader-transfer-"),
                    "orphaned handoff"
                );
            }
        }
        envelope[if exit == 0 { "result" } else { "error" }].take()
    }
    fn put(&self, name: &str, bytes: impl AsRef<[u8]>) {
        fs::write(self.work.path().join(name), bytes).expect("fixture");
    }
}
impl Drop for Library {
    fn drop(&mut self) {
        if let Some(server) = self.server.take() {
            server.stop();
        }
        api::release_idle_library(self.db().display().to_string());
    }
}

#[test]
fn local_and_verified_server_share_streamed_epub_and_portable_backup_workflows() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        let source = format!(
            "# private-chapter\n{}\n# final\n{}\n",
            "A small ship crossed the bay before dawn. ".repeat(8000),
            "Evening light filtered in through the window. ".repeat(10)
        );
        lib.put("Private book.md", &source);
        let preview = lib.call(&["import", "Private book.md", "--dry-run"], 0);
        assert_eq!(preview["chapters"], 2);
        assert_eq!(preview["dryRun"], true);
        assert!(!lib.db().exists());
        let added = lib.call(&["import", "Private book.md"], 0);
        assert_eq!(added["chapters"], 2);
        let id = added["bookId"].as_u64().expect("book ID").to_string();
        assert_eq!(
            lib.call(&["import", "Private book.md"], 0)["bookId"],
            added["bookId"]
        );
        let export = &[
            "export",
            "--book",
            &id,
            "--format",
            "epub",
            "--output",
            "sensitive.epub",
        ];
        let mut dry = export.to_vec();
        dry.push("--dry-run");
        lib.call(&dry, 0);
        assert!(!lib.work.path().join("sensitive.epub").exists());
        let details = lib.call(export, 0);
        let file = lib.work.path().join("sensitive.epub");
        assert_eq!(details["bytes"], file.metadata().expect("EPUB").len());
        assert_eq!(lib.call(export, 5)["code"], "conflict");
        assert_eq!(
            lib.call(&["import", "sensitive.epub", "--dry-run"], 0)["chapters"],
            2
        );
        lib.call(&["backup", "create", "--dry-run"], 0);
        assert!(!lib.work.path().join("backup.nrb").exists());
        let created = lib.call(&["backup", "create"], 0);
        let archive = fs::read(lib.work.path().join("backup.nrb")).expect("backup");
        assert_eq!(created["bytes"], archive.len());
        assert_eq!(lib.call(&["backup", "create"], 5)["code"], "conflict");
        assert_eq!(
            lib.call(&["backup", "inspect", "backup.nrb"], 0)["report"]["added"],
            1
        );
        assert_eq!(
            lib.call(&["backup", "preview", "backup.nrb"], 0)["report"]["duplicates"],
            1
        );
        let destination = Library::new(remote);
        destination.put("backup.nrb", archive);
        let preview = destination.call(&["backup", "preview", "backup.nrb"], 0);
        assert_eq!(preview["report"]["added"], 1);
        let dry = destination.call(&["backup", "restore", "backup.nrb", "--dry-run"], 0);
        assert_eq!(preview["report"], dry["report"]);
        assert_eq!(
            destination.call(&["backup", "restore", "backup.nrb"], 4)["code"],
            "confirmation_required"
        );
        assert!(!destination.db().exists());
        let id = preview["previewId"].as_str().expect("checked preview");
        assert_eq!(id.len(), 64);
        let checked = &[
            "backup",
            "restore",
            "backup.nrb",
            "--preview-id",
            id,
            "--yes",
        ];
        let apply = destination.call(checked, 0);
        assert!(apply.get("previewId").is_none());
        let stale = destination.call(checked, 5);
        assert_eq!(stale["code"], "conflict");
        assert!(!stale.to_string().contains(id));
        assert_eq!(apply["report"], preview["report"]);
        assert_eq!(apply["applied"], true);
        let repeat = destination.call(&["backup", "restore", "backup.nrb", "--yes"], 0);
        assert_eq!(repeat["report"]["duplicates"], 1);
        assert_eq!(
            destination.call(&["health", "scan", "--all"], 0)["chapters"],
            2
        );
    }
}

#[test]
fn local_and_loopback_backup_can_omit_covers_once_without_changing_defaults() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("Private book.txt", "A small ship crossed the harbor.");
        lib.call(&["import", "Private book.txt"], 0);
        rusqlite::Connection::open(lib.db())
            .expect("source")
            .execute("UPDATE books SET cover=X'ffd8ff0041ffd9'", [])
            .expect("saved cover");
        lib.call(&["backup", "create", "--no-covers", "--dry-run"], 0);
        assert!(!lib.work.path().join("backup.nrb").exists());
        lib.call(&["backup", "create", "--no-covers"], 0);
        lib.call(&["backup", "create", "--output", "full.nrb"], 0);
        lib.call(&["library", "export", "--no-covers", "-o", "alias.nrb"], 0);
        for (file, has_cover) in [
            ("backup.nrb", false),
            ("alias.nrb", false),
            ("full.nrb", true),
        ] {
            let db = lib
                .work
                .path()
                .join(format!("{file}.db"))
                .display()
                .to_string();
            let archive = lib.work.path().join(file).display().to_string();
            api::restore_backup(db.clone(), archive, true).expect("restore");
            let book = api::list_books(db.clone()).expect("shelf").remove(0);
            assert_eq!(book.has_cover, has_cover);
            api::release_idle_library(db);
        }
    }
}

#[test]
fn historical_ireader_archive_preserves_missing_text_and_deduplicates() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("sensitive.gz", legacy::METADATA);
        let plan = lib.call(&["backup", "preview", "sensitive.gz"], 0);
        assert_eq!(plan["format"], "legacy");
        assert_eq!(plan["report"]["unavailable"], 1);
        assert!(!lib.db().exists());
        let id = plan["previewId"].as_str().expect("legacy guard");
        assert_eq!(
            lib.call(
                &[
                    "backup",
                    "restore",
                    "sensitive.gz",
                    "--yes",
                    "--preview-id",
                    "sensitive"
                ],
                2
            )["code"],
            "invalid_input"
        );
        assert!(!lib.db().exists());
        let apply = lib.call(
            &[
                "backup",
                "restore",
                "sensitive.gz",
                "--yes",
                "--preview-id",
                id,
            ],
            0,
        );
        let stale = lib.call(
            &[
                "backup",
                "restore",
                "sensitive.gz",
                "--dry-run",
                "--preview-id",
                id,
            ],
            5,
        );
        assert_eq!(stale["code"], "conflict");
        assert_eq!(plan["report"], apply["report"]);
        assert_eq!(
            lib.call(&["health", "scan", "--all"], 0)["missingOffline"],
            1
        );
        assert_eq!(
            lib.call(&["backup", "preview", "sensitive.gz"], 0)["report"]["duplicates"],
            1
        );
    }
}

#[test]
fn legacy_text_needs_its_own_current_decision_locally_and_over_loopback() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("metadata.pb", legacy::METADATA);
        lib.put("sensitive.pb", legacy::COMPLETE);
        lib.put("portable.nrb", legacy::COMPLETE);
        let recover = ["backup", "recover-missing", "sensitive.pb"];
        let review = ["backup", "recover-missing", "sensitive.pb", "--dry-run"];
        let apply = |id: &str, exit| {
            lib.call(
                &[
                    "backup",
                    "recover-missing",
                    "sensitive.pb",
                    "--yes",
                    "--preview-id",
                    id,
                ],
                exit,
            )
        };
        assert_eq!(lib.call(&review, 0)["chapters"], 0);
        assert!(!lib.db().exists());
        assert_eq!(lib.call(&recover, 4)["code"], "confirmation_required");
        assert_eq!(
            lib.call(&["backup", "recover-missing", "sensitive.pb", "--yes"], 2)["code"],
            "invalid_input"
        );
        assert_eq!(apply("sensitive", 2)["code"], "invalid_input");
        assert_eq!(
            lib.call(
                &["backup", "recover-missing", "portable.nrb", "--dry-run"],
                2
            )["code"],
            "invalid_input"
        );
        assert!(!lib.db().exists());

        lib.call(&["backup", "restore", "metadata.pb", "--yes"], 0);
        let normal = lib.call(&["backup", "preview", "sensitive.pb"], 0);
        assert_eq!(normal["report"]["duplicates"], 1);
        assert_eq!(
            apply(normal["previewId"].as_str().expect("restore decision"), 5)["code"],
            "conflict"
        );
        lib.call(&["backup", "restore", "sensitive.pb", "--yes"], 0);
        assert_eq!(
            lib.call(&["health", "scan", "--all"], 0)["missingOffline"],
            1
        );

        let plan = lib.call(&review, 0);
        assert_eq!(plan["books"], 1);
        assert_eq!(plan["chapters"], 1);
        assert_eq!(plan["applied"], false);
        let id = plan["previewId"].as_str().expect("text decision");
        let recheck = [&review[..], &["--preview-id", id]].concat();
        let current = lib.call(&recheck, 0);
        assert_eq!(current["chapters"], 1);
        assert!(current.get("previewId").is_none());
        let mut changed = legacy::COMPLETE.to_vec();
        *changed.last_mut().expect("final byte") = b'!';
        lib.put("sensitive.pb", changed);
        assert_eq!(lib.call(&recheck, 5)["code"], "conflict");
        assert_eq!(apply(id, 5)["code"], "conflict");
        lib.put("sensitive.pb", legacy::COMPLETE);
        let applied = apply(id, 0);
        assert_eq!(applied["books"], plan["books"]);
        assert_eq!(applied["chapters"], plan["chapters"]);
        assert_eq!(applied["applied"], true);
        assert!(applied.get("previewId").is_none());
        assert_eq!(apply(id, 5)["code"], "conflict");
        assert_eq!(lib.call(&review, 0)["chapters"], 0);
        assert_eq!(
            lib.call(&["health", "scan", "--all"], 0)["missingOffline"],
            0
        );
        let text = api::chapter_text(lib.db().display().to_string(), 1, 0, 0, 64).expect("reopen");
        assert_eq!(text.text, "River light.");
    }
}

#[test]
fn malformed_archives_and_documents_leave_new_and_damaged_profiles_intact() {
    let lib = Library::new(false);
    for name in [
        "sensitive.epub",
        "sensitive.pdf",
        "sensitive.exe",
        "sensitive.txt",
    ] {
        lib.put(name, b"not a book\0");
        assert_eq!(lib.call(&["import", name], 2)["code"], "invalid_input");
    }
    for name in ["backup.nrb", "sensitive.gz"] {
        lib.put(name, b"incomplete");
        assert_eq!(
            lib.call(&["backup", "restore", name, "--yes"], 2)["code"],
            "invalid_input"
        );
        assert_eq!(
            lib.call(&["backup", "inspect", name], 2)["code"],
            "invalid_input"
        );
    }
    assert!(!lib.db().exists());
    let missing = lib.call(&["recovery", "inspect"], 0);
    assert_eq!(missing["database"]["status"], "missing");
    assert!(!lib.db().exists());
    fs::create_dir_all(&lib.root).expect("profile");
    let vault = lib.root.join("vault.json");
    fs::write(&vault, b"hidden settings").expect("existing settings");
    fs::write(lib.db(), b"damaged library bytes").expect("damaged");
    lib.put("Private book.txt", "Valid text.");
    let recovery = lib.call(&["recovery", "inspect"], 0);
    assert_eq!(recovery["canRestoreHere"], false);
    // Unknown or unreadable privacy settings take precedence over a detailed
    // storage failure. Prove that neither guard can be used to bypass the other.
    assert_eq!(
        lib.call(&["import", "Private book.txt"], 4)["code"],
        "permission"
    );
    assert_eq!(fs::read(&vault).expect("settings"), b"hidden settings");
    let original = nextreader_engine::data::credentials::dpapi::protect_vault_bytes(
        br#"{"unrelated":{"name":"hidden settings"}}"#,
    )
    .expect("test credentials");
    fs::write(&vault, &original).expect("valid synthetic settings");
    assert_eq!(
        lib.call(&["import", "Private book.txt"], 6)["code"],
        "damaged"
    );
    // The malformed input already occupies the default destination.
    assert_eq!(lib.call(&["backup", "create"], 5)["code"], "conflict");
    assert_eq!(
        lib.call(&["backup", "create", "--output", "new.nrb"], 6)["code"],
        "damaged"
    );
    assert!(!lib.work.path().join("new.nrb").exists());
    assert_eq!(
        fs::read(lib.db()).expect("original"),
        b"damaged library bytes"
    );
    assert_eq!(fs::read(vault).expect("settings"), original);
}

#[test]
fn recovery_and_restore_agree_before_writing_a_library_with_a_missing_chapter() {
    let source = Library::new(false);
    source.put("good.txt", "An unrelated book.");
    source.call(&["import", "good.txt"], 0);
    source.call(&["backup", "create"], 0);
    let bytes = fs::read(source.work.path().join("backup.nrb")).expect("archive");

    for remote in [false, true] {
        let library = Library::new(remote);
        library.put("good.nrb", &bytes);
        library.put(
            "Private book.md",
            "# One\nStart.\n# Middle\nMiddle.\n# Last\nRetained.",
        );
        let local = library.call(&["import", "Private book.md"], 0);
        assert_eq!(local["chapters"], 3);
        let plan = library.call(&["backup", "preview", "good.nrb"], 0);
        let id = plan["previewId"].as_str().expect("approval ID");
        let writer = rusqlite::Connection::open(library.db()).expect("profile");
        writer
            .execute("DELETE FROM chapters WHERE ordinal=1", [])
            .expect("gap");

        let status = library.call(&["recovery", "inspect"], 0);
        assert_eq!(status["database"]["status"], "inconsistent");
        assert_eq!(status["canRestoreHere"], false);
        assert_eq!(
            library.call(&["backup", "inspect", "good.nrb"], 0)["report"]["added"],
            1
        );
        for args in [
            &["backup", "preview", "good.nrb"][..],
            &["backup", "restore", "good.nrb", "--dry-run"],
            &["backup", "restore", "good.nrb", "--preview-id", id, "--yes"],
            &["backup", "restore", "good.nrb", "--yes"],
        ] {
            assert_eq!(library.call(args, 6)["code"], "damaged");
        }
        let remaining: (u32,u32,String) = writer.query_row(
            "SELECT (SELECT count(*) FROM books), (SELECT count(*) FROM chapters), body FROM chapters WHERE ordinal=2",
            [], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?))
        ).expect("preserved");
        assert_eq!(remaining, (1, 2, "Retained.".into()));
    }
}

#[test]
fn import_does_not_replace_an_orphaned_database_journal() {
    for mode in [false, true] {
        let lib = Library::new(mode);
        fs::create_dir_all(&lib.root).expect("test profile");
        lib.put("Private book.txt", "Valid text.");
        let journal = lib.root.join("library.sqlite3-wal");
        fs::write(&journal, b"interrupted").expect("orphaned journal");
        let diagnosis = lib.call(&["recovery", "inspect"], 0);
        assert_eq!(diagnosis["database"]["status"], "damaged");
        assert_eq!(diagnosis["canRestoreHere"], false);
        assert_eq!(diagnosis["actions"][0], "preserveProfile");
        assert!(!lib.db().exists());
        assert_eq!(
            lib.call(&["import", "Private book.txt"], 6)["code"],
            "damaged"
        );
        assert_eq!(
            fs::read(journal).expect("recovery candidate"),
            b"interrupted"
        );
        assert!(!lib.db().exists());
    }
}

#[test]
fn library_export_is_a_portable_snapshot_and_refuses_overwrite() {
    let lib = Library::new(true);
    lib.put("Private book.txt", "Valid text.");
    lib.call(&["import", "Private book.txt"], 0);
    lib.call(&["library", "export", "--dry-run"], 0);
    assert!(!lib.work.path().join("backup.nrb").exists());
    let report = lib.call(&["library", "export"], 0);
    assert_eq!(report["format"], "nrb");
    lib.call(&["backup", "inspect", "backup.nrb"], 0);
    lib.call(&["library", "export"], 5);
}

#[test]
fn scans_multiple_pages_but_returns_only_a_bounded_private_report() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        let text = (1..=140)
            .map(|i| format!("# private-chapter {i}\n404 Not Found\n"))
            .collect::<String>();
        lib.put("Private book.txt", text);
        let result = lib.call(&["import", "Private book.txt"], 0);
        let id = result["bookId"].as_u64().expect("book").to_string();
        let single = lib.call(&["health", "scan", "--book", &id, "--page-size", "3"], 0);
        let all = lib.call(&["health", "scan", "--all", "--page-size", "3"], 0);
        assert_eq!(single["issues"], 140);
        assert_eq!(single["scanned"], 140);
        assert_eq!(single["findings"].as_array().expect("issues").len(), 3);
        assert_eq!(single["findings"], all["findings"]);
        assert_eq!(
            lib.call(&["health", "scan", "--book", "0"], 2)["code"],
            "invalid_input"
        );
        assert_eq!(
            lib.call(&["health", "scan", "--book", "999999"], 3)["code"],
            "not_found"
        );
        assert_eq!(lib.call(&["health", "scan"], 2)["code"], "invalid_input");
    }
}

fn one_page_pdf() -> Vec<u8> {
    let content = "BT /F1 14 Tf 50 700 Td (Test reading page) Tj ET";
    let parts=[
        "<< /Type /Catalog /Pages 2 0 R >>".to_owned(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".into(),
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>".into(),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".into(),
        format!("<< /Length {} >>\nstream\n{content}\nendstream",content.len()),
    ];
    let mut bytes = b"%PDF-1.7\n".to_vec();
    let mut offsets = vec![];
    for (i, object) in parts.iter().enumerate() {
        offsets.push(bytes.len());
        writeln!(bytes, "{} 0 obj\n{object}\nendobj", i + 1).expect("PDF object");
    }
    let table = bytes.len();
    writeln!(bytes, "xref\n0 6\n0000000000 65535 f ").expect("table");
    for offset in offsets {
        writeln!(bytes, "{offset:010} 00000 n ").expect("offset");
    }
    writeln!(
        bytes,
        "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n{table}\n%%EOF"
    )
    .expect("trailer");
    bytes
}

#[test]
fn valid_pdf_uses_the_engine_parser_and_unrelated_files_survive_export() {
    let lib = Library::new(true);
    lib.put("sensitive.pdf", one_page_pdf());
    let report = lib.call(&["import", "sensitive.pdf"], 0);
    assert_eq!(report["chapters"], 1);
    let id = report["bookId"].as_u64().expect("book").to_string();
    lib.put("book.epub", b"unrelated");
    assert_eq!(
        lib.call(&["export", "--book", &id, "--output", "book.epub"], 5)["code"],
        "conflict"
    );
    assert_eq!(
        fs::read(lib.work.path().join("book.epub")).expect("existing"),
        b"unrelated"
    );
}

#[test]
fn export_preflight_checks_size_before_materializing_out_of_bounds_chapter_data() {
    use nextreader_engine::domain::Chapter;
    use rusqlite::Connection;
    let tmp = tempfile::tempdir().expect("private archive");
    let db = tmp.path().join("input.db").display().to_string();
    let id = api::save_book(
        db.clone(),
        "Story".into(),
        String::new(),
        vec![Chapter {
            title: "Part".into(),
            text: "A small ship crossed the harbor.".into(),
        }],
    )
    .expect("input")
    .id;
    let conn = Connection::open(&db).expect("test database");
    // A BLOB in a text column would fail String conversion if materialized.
    for sql in [
        "UPDATE chapters SET title=zeroblob(4097)",
        "UPDATE chapters SET title='Part',body=zeroblob(4194305)",
    ] {
        conn.execute(sql, []).expect("oversized fixture");
        assert_eq!(
            api::export_book(db.clone(), id).expect_err("oversize"),
            "EPUB export is too large"
        );
    }
    api::release_idle_library(db);
}

#[test]
fn protected_paths_and_transfer_failures_preserve_other_files() {
    let lib = Library::new(false);
    lib.put("Private book.txt", "A small ship crossed the harbor.");
    let id = lib.call(&["import", "Private book.txt"], 0)["bookId"]
        .as_u64()
        .expect("book")
        .to_string();
    for path in [
        "profile/vault.json",
        "profile/library.sqlite3",
        "profile/preferences.json",
    ] {
        assert_eq!(
            lib.call(&["backup", "create", "--output", path], 2)["code"],
            "invalid_input"
        );
    }
    assert_eq!(
        lib.call(&["export", "--book", "999999", "--output", "new.epub"], 3)["code"],
        "not_found"
    );
    assert!(!lib.work.path().join("new.epub").exists());
    let original = lib.work.path().join("Private book.txt");
    let alias = lib.work.path().join("sensitive.txt");
    match fs::hard_link(&original, &alias) {
        Ok(()) => {
            assert_eq!(
                lib.call(&["import", "sensitive.txt"], 4)["code"],
                "permission"
            );
            assert_eq!(
                fs::read_to_string(original).expect("original"),
                "A small ship crossed the harbor."
            );
        }
        Err(error)
            if matches!(
                error.kind(),
                std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::Unsupported
            ) => {}
        Err(error) => panic!("unexpected hard-link fixture error {error}"),
    }
    lib.call(&["export", "--book", &id], 0);
    assert!(lib.work.path().join(format!("book-{id}.epub")).is_file());
}

#[test]
fn export_options_change_the_shared_epub_without_changing_the_book() {
    for mode in [false, true] {
        let lib = Library::new(mode);
        lib.put("Private book.md", "# Beacon\nUpper deck.\n\nLower deck.");
        let result = lib.call(&["import", "Private book.md"], 0);
        let id = result["bookId"].as_u64().expect("id").to_string();
        let exported = lib.call(
            &[
                "export",
                "--book",
                &id,
                "--no-cover",
                "--no-toc",
                "--numbered-chapters",
                "--relaxed-spacing",
                "--output",
                "copy.epub",
            ],
            0,
        );
        assert_eq!(exported["options"]["numberedChapters"], true);
        assert_eq!(exported["options"]["includeToc"], false);
        let bytes = fs::read(lib.work.path().join("copy.epub")).expect("copy");
        let copy = nextreader_engine::data::epub::parse(&bytes).expect("import");
        assert_eq!(copy.chapters.len(), 1);
        assert_eq!(copy.chapters[0].title, "1. Beacon");
        let saved = lib.call(&["book", "chapters", &id], 0);
        assert_eq!(saved["items"][0]["title"], "Beacon");
    }
}

#[test]
fn export_dry_run_and_publish_both_stop_on_a_gap_in_the_stored_sequence() {
    for mode in [false, true] {
        let lib = Library::new(mode);
        lib.put("Private book.md", "# First\nTide.\n# Second\nWaves.");
        let id = lib.call(&["import", "Private book.md"], 0)["bookId"]
            .as_u64()
            .expect("id")
            .to_string();
        let db = rusqlite::Connection::open(lib.db()).expect("fixture");
        db.execute("UPDATE chapters SET ordinal=2 WHERE ordinal=1", [])
            .expect("simulate ordinal gap");
        let diagnosis = lib.call(&["recovery", "inspect"], 0);
        assert_eq!(diagnosis["database"]["status"], "inconsistent");
        assert_eq!(diagnosis["canRestoreHere"], false);
        assert_eq!(diagnosis["actions"][0], "preserveProfile");
        let output = lib.work.path().join("book.epub");
        for dry in [true, false] {
            let mut args = vec!["export", "--book", id.as_str(), "--output", "book.epub"];
            if dry {
                args.push("--dry-run")
            }
            assert_eq!(lib.call(&args, 5)["code"], "conflict");
            assert!(!output.exists());
        }
        db.execute("UPDATE chapters SET ordinal=1 WHERE ordinal=2", [])
            .expect("repair fixture");
        lib.call(&["export", "--book", &id, "--output", "book.epub"], 0);
        let book =
            nextreader_engine::data::epub::parse(&fs::read(output).expect("retry")).expect("valid");
        assert_eq!(book.chapters.len(), 2);
    }
}
