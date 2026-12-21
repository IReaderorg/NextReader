use super::{Library, api};
use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
use nextreader_server::{ServerConfig, start};

impl Library {
    fn storage_fixture(&self) -> String {
        let book_url = "https://library.invalid/book";
        let id = api::link_source_book(
            self.db(),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: "synthetic.external".into(),
                book_url: book_url.into(),
                title: "Harbor".to_owned(),
                author: "A".to_owned(),
                synopsis: String::new(),
                chapters: (0..2)
                    .map(|i| LinkedChapter {
                        uploaded_at_ms: None,
                        title: format!("Chapter {i}"),
                        url: format!("{book_url}/{i}"),
                    })
                    .collect(),
            },
        )
        .expect("synthetic linkage")
        .id;
        for i in 0..2 {
            api::store_download(
                self.db(),
                id,
                format!("{book_url}/{i}"),
                "Private passage".into(),
            )
            .expect("store");
        }
        api::mark_as_read(self.db(), id, 0, true).expect("mark");
        api::release_idle_library(self.db());
        id.to_string()
    }
}

#[test]
fn storage_preview_is_explicit_and_never_deletes_local_text() {
    let lib = Library::new();
    let id = lib.storage_fixture();
    let first = lib.ok(&["storage", "list", "--page-size", "1"]);
    assert_eq!(first["books"], 3);
    assert_eq!(first["offline"], 6);
    assert_eq!(first["protectedChapters"], 4);
    assert_eq!(first["reclaimable"], 1);
    let cursor = first["nextCursor"].as_str().expect("next page");
    let last = lib.ok(&["storage", "list", "--cursor", cursor]);
    assert_eq!(last["items"].as_array().expect("items").len(), 2);
    assert!(last["nextCursor"].is_null());
    let preview = lib.ok(&["storage", "cleanup", "--dry-run"]);
    assert_eq!(preview["dryRun"], true);
    assert_eq!(preview["chapters"], 1);
    let key = preview["previewId"].as_str().expect("approved selection");
    assert_eq!(
        lib.call(&["storage", "cleanup", "--preview-id", key], 4)["code"],
        "confirmation_required"
    );
    assert_eq!(
        lib.call(&["storage", "cleanup", "--yes"], 2)["code"],
        "invalid_input"
    );
    assert_eq!(
        lib.call(&["storage", "preview", "--all"], 2)["code"],
        "invalid_input"
    );
    assert_eq!(
        lib.call(
            &[
                "storage",
                "cleanup",
                "--yes",
                "--book",
                &id,
                "--preview-id",
                key
            ],
            5
        )["code"],
        "conflict"
    );
    assert_eq!(lib.ok(&["storage", "list"])["offline"], 6);
    let result = lib.ok(&["storage", "cleanup", "--yes", "--preview-id", key]);
    assert_eq!(result["removed"], 1);
    assert!(result.get("previewId").is_none());
    assert_eq!(
        lib.call(&["storage", "list", "--cursor", cursor], 5)["code"],
        "conflict"
    );
    assert_eq!(
        lib.call(&["storage", "cleanup", "--yes", "--preview-id", key], 5)["code"],
        "conflict"
    );
    let mut config = ServerConfig::new(lib.0.path());
    config.bind = "127.0.0.1:0".into();
    let server = start(config).expect("temporary server");
    let remote = lib.ok(&[
        "--mode", "server", "storage", "preview", "--book", &id, "--all",
    ]);
    assert_eq!(remote["bookTitle"], "Harbor");
    assert_eq!(remote["chapters"], 1);
    let remote_id = remote["previewId"].as_str().expect("remote selection");
    assert_eq!(
        lib.ok(&[
            "--mode",
            "server",
            "storage",
            "cleanup",
            "--book",
            &id,
            "--all",
            "--preview-id",
            remote_id,
            "--yes"
        ])["removed"],
        1
    );
    assert_eq!(
        lib.call(
            &[
                "--mode",
                "server",
                "storage",
                "cleanup",
                "--book",
                &id,
                "--all",
                "--preview-id",
                remote_id,
                "--yes"
            ],
            5
        )["code"],
        "conflict"
    );
    assert_eq!(
        lib.ok(&["--mode", "server", "storage", "list"])["offline"],
        4
    );
    server.stop();
    api::release_idle_library(lib.db());
}
