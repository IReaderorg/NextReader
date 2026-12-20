use super::*;
use crate::data::{
    chapter_images, health, sqlite,
    wasm_sources::parts::{ChapterImage, ChapterParts},
};
use std::io::Cursor;

use nextreader_source_host::{
    http::{HttpTransport, RawHttpResponse, UreqTransport},
    runtime::sha256_hex,
};

/// The real HTTP fixture is loopback-only. The sample image must go through
/// the same host's controlled transport and cannot fall back to a real socket.
pub(super) struct FixtureTransport {
    pub local: url::Origin,
    pub http: UreqTransport,
}

impl HttpTransport for FixtureTransport {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        if url.as_str() == "https://8.8.8.8/panel.png" {
            assert_eq!(method, "GET");
            return Ok(RawHttpResponse {
                status: 200,
                headers: vec![],
                body: png(40),
            });
        }
        assert_eq!(url.origin(), self.local);
        self.http
            .send_once(url, method, headers, body, timeout, max_bytes)
    }
}

pub(super) fn permissions(lib: &Library) -> String {
    let dir = std::path::Path::new(&lib.dir);
    let bytes = b"opaque digest fixture; never executed";
    let sha = sha256_hex(bytes);
    let name = format!("sample.example-{}.wasm", &sha[..12]);
    std::fs::create_dir(dir.join("wasm")).expect("module directory");
    std::fs::write(dir.join("wasm").join(&name), bytes).expect("identity");
    let json = serde_json::json!({"version":1,"repositories":[],"sources":[{
        "id":"sample.example","name":"Fixture","version":1,"lang":"en","abi":1,
        "nsfw":false,"enabled":true,"sha256":sha,"wasm_filename":name,
        "approved_origins":["https://books.example","https://8.8.8.8"],
        "cover_origins":[],"repository_url":null
    }]});
    std::fs::write(dir.join("registry.json"), json.to_string()).expect("registry");
    sha
}

pub(super) fn png(value: u8) -> Vec<u8> {
    let image = image::RgbImage::from_pixel(2, 1, image::Rgb([value, 20, 30]));
    let mut buffer = Cursor::new(Vec::new());
    image
        .write_to(&mut buffer, image::ImageFormat::Png)
        .expect("PNG");
    buffer.into_inner()
}

fn illustrated(text: &str, value: u8) -> ChapterParts {
    panels(text, value, 2)
}

fn panels(text: &str, value: u8, count: u32) -> ChapterParts {
    let png: Arc<[u8]> = png(value).into();
    let images = (1..=count)
        .map(|sequence| ChapterImage {
            sequence,
            text_offset: if text.is_empty() { 0 } else { 3 },
            alt: Some(format!("Panel {sequence}")),
            width: 2,
            height: 1,
            png: png.clone(),
        })
        .collect();
    ChapterParts {
        text: text.into(),
        images,
    }
}

fn manifest(lib: &Library, id: u32, index: u32) -> chapter_images::Manifest {
    let mut library = SqliteLibrary::open(&lib.db).expect("open offline");
    let tx = library.connection().transaction().expect("snapshot");
    let chapter = sqlite::chapter_in(&tx, id, index).expect("offline");
    chapter_images::manifest_in(&tx, id, index, &chapter.text)
        .expect("read manifest")
        .expect("image chapter")
}

#[test]
fn prepared_images_keep_sequence_utf16_positions_and_original_text_after_reopen() {
    use crate::{
        api,
        domain::reading_rules::{RuleKind, TermType, TextRule},
    };
    let lib = Library::new();
    let id = lib.enqueue("prepared", &[0, 1, 2]);
    let original = "🦊水\n\ncafé";
    lib.run(&|task, _| {
        Ok(match task.ordinal {
            0 => {
                let mut mixed = illustrated(original, 10);
                for page in &mut mixed.images {
                    page.text_offset = "🦊水".len() as u32;
                }
                mixed
            }
            1 => illustrated("", 11),
            _ => "Plain text.".into(),
        })
    });
    sqlite::evict_path(&lib.db);
    let read = |index| {
        serde_json::to_value(
            api::read_prepared_chapter(lib.db.clone(), id, index).expect("prepared chapter"),
        )
        .expect("wire")
    };
    let plain = read(2);
    assert_eq!(plain["original"], "Plain text.");
    assert!(plain.get("images").is_none());
    let only = read(1);
    assert_eq!(only["original"], "");
    assert_eq!(only["images"]["items"][0]["offset"], 0);
    assert_eq!(only["images"]["items"][1]["preparedOffset"], 0);
    let mixed = read(0);
    let expected = manifest(&lib, id, 0);
    assert!(mixed["position"].is_object());
    assert_eq!(mixed["original"], original);
    assert!(mixed["display"].is_null());
    assert_eq!(mixed["images"]["revision"], expected.revision);
    let items = mixed["images"]["items"].as_array().expect("manifest");
    assert_eq!(items.len(), 2);
    for (n, item) in items.iter().enumerate() {
        assert_eq!(
            *item,
            serde_json::json!({
                "sequence": n+1, "offset": 3, "preparedOffset": 3,
                "alt":format!("Panel {}", n+1), "width":2, "height":1, "bytes":png(10).len()
            })
        );
    }

    let change = |source: &str, target: &str| {
        let revision = api::reading_rules_revision(lib.db.clone()).expect("revision");
        api::reading_rule_put(
            lib.db.clone(),
            TextRule {
                id: String::new(),
                kind: RuleKind::Replacement,
                source: source.into(),
                target: target.into(),
                enabled: true,
                match_case: true,
                is_regex: false,
                book_id: Some(id),
                term_type: TermType::Custom,
                note: String::new(),
            },
            revision,
        )
        .expect("local replacement");
    };
    change("🦊", "I");
    let mapped = read(0);
    assert_eq!(mapped["display"], "I水\n\ncafé");
    assert_eq!(mapped["images"]["items"][0]["offset"], 3);
    assert_eq!(mapped["images"]["items"][0]["preparedOffset"], 2);
    assert_eq!(mapped["images"]["items"][1]["preparedOffset"], 2);
    change("水\n\nca", "!");
    let crossed = read(0);
    assert_eq!(crossed["display"], "I!fé");
    assert_eq!(crossed["original"], original);
    assert_eq!(crossed["images"]["revision"], expected.revision);
    assert!(crossed["images"]["items"][0]["preparedOffset"].is_null());
    assert!(crossed["images"]["items"][1]["preparedOffset"].is_null());
    assert_eq!(crossed["images"]["items"][1]["offset"], 3);
    assert_eq!(crossed["position"], mixed["position"]);
    change("I!fé", original);
    let restored = read(0);
    assert!(restored["display"].is_null());
    assert_eq!(restored["images"], mixed["images"]);
    let decoded: crate::domain::reading_rules::PreparedChapter =
        serde_json::from_value(restored.clone()).expect("client response");
    assert_eq!(serde_json::to_value(decoded).expect("round trip"), restored);
    assert_eq!(
        chapter_images::page(&lib.db, id, 0, 2, &expected.revision).expect("offline page"),
        png(10)
    );
}

#[test]
fn prepared_chapters_refuse_missing_or_inconsistent_required_images() {
    let lib = Library::new();
    let id = lib.enqueue("damaged", &[0, 1]);
    lib.run(&|task, _| Ok(illustrated(if task.ordinal == 0 { "水" } else { "" }, 12)));
    let read = |index| crate::api::read_prepared_chapter(lib.db.clone(), id, index);
    assert!(read(0).is_ok() && read(1).is_ok());
    let mut store = SqliteLibrary::open(&lib.db).expect("library");
    let conn = store.connection();
    assert_eq!(
        conn.execute(
            "UPDATE chapter_images SET text_offset=1 WHERE book_id=? AND ordinal=0 AND sequence=1",
            [id]
        )
        .expect("invalid UTF-8 boundary"),
        1
    );
    assert_eq!(
        conn.execute(
            "DELETE FROM chapter_image_sets WHERE book_id=? AND ordinal=1",
            [id]
        )
        .expect("lost image set"),
        1
    );
    drop(store);
    sqlite::evict_path(&lib.db);
    assert_eq!(read(0).expect_err("invalid revision"), "collection.storage");
    assert_eq!(
        read(1).expect_err("empty without images"),
        "collection.storage"
    );
}

#[test]
fn v25_upgrade_preserves_existing_text_and_rejects_conflicting_storage() {
    let lib = Library::new();
    let id = lib.enqueue("previous", &[0]);
    lib.run(&|_, _| Ok("Existing chapter".into()));
    sqlite::evict_path(&lib.db);
    let conn = Connection::open(&lib.db).expect("fixture");
    conn.execute_batch(
        "DROP TRIGGER chapter_images_evict;
         DROP TABLE chapter_images;
         DROP TABLE chapter_image_sets;
         CREATE TABLE chapter_images(unknown INTEGER);
         INSERT INTO chapter_images VALUES(9);
         PRAGMA user_version=25;",
    )
    .expect("conflicting storage");
    assert!(SqliteLibrary::open(&lib.db).is_err());
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("rolled back"),
        25
    );
    assert_eq!(
        conn.query_row("SELECT unknown FROM chapter_images", [], |r| r
            .get::<_, u32>(0))
            .expect("preserve unknown table"),
        9
    );
    conn.execute_batch("DROP TABLE chapter_images;")
        .expect("ordinary v25");
    drop(conn);
    let mut upgraded = SqliteLibrary::open(&lib.db).expect("upgrade");
    assert_eq!(
        sqlite::chapter_in(upgraded.connection(), id, 0)
            .expect("retained")
            .text,
        "Existing chapter"
    );
    assert!(
        chapter_images::manifest_in(upgraded.connection(), id, 0, "Existing chapter")
            .expect("ordinary")
            .is_none()
    );
    drop(upgraded);
    sqlite::evict_path(&lib.db);
    assert!(SqliteLibrary::open_existing(&lib.db).is_ok());
}

#[test]
fn ordered_images_and_empty_text_survive_reopen_and_migration_unlink() {
    let lib = Library::new();
    let id = lib.enqueue("illustrations", &[0, 1, 2]);
    lib.run(&|task, _| {
        Ok(match task.ordinal {
            0 => illustrated("水\n\né", 10),
            1 => illustrated("", 11),
            _ => "An ordinary chapter with enough words to read.".into(),
        })
    });
    assert!(downloads::load(&lib.db).expect("status").jobs.is_empty());
    sqlite::evict_path(&lib.db);
    let first = manifest(&lib, id, 0);
    assert_eq!(lib.body(id, 0), "水\n\né");
    assert_eq!(lib.body(id, 1), "");
    assert_eq!(first.images.len(), 2);
    assert_eq!(
        first
            .images
            .iter()
            .map(|i| (i.sequence, i.text_offset))
            .collect::<Vec<_>>(),
        [(1, 3), (2, 3)]
    );
    let location = &first.images[1];
    assert_eq!(location.alt.as_deref(), Some("Panel 2"));
    assert_eq!(
        (location.width, location.height, location.bytes),
        (2, 1, png(10).len() as u32)
    );
    let second = manifest(&lib, id, 1);
    assert!(second.images.iter().all(|i| i.text_offset == 0));
    assert_ne!(first.revision, second.revision);
    assert_eq!(
        chapter_images::page(&lib.db, id, 0, 2, &first.revision).expect("second image"),
        png(10)
    );
    assert!(chapter_images::page(&lib.db, id, 0, 2, &second.revision).is_err());
    assert!(chapter_images::page(&lib.db, id, 1, 3, &second.revision).is_err());
    let health = health::scan(&lib.db, id, 0).expect("scan");
    assert_eq!((health.scanned_chapters, health.missing_offline), (3, 0));
    assert!(health.issues.iter().all(|issue| issue.index > 1));
    let mut library = SqliteLibrary::open(&lib.db).expect("library");
    let conn = library.connection();
    assert!(chapter_images::manifest_in(conn, id, 0, "changed").is_err());
    assert!(
        chapter_images::manifest_in(conn, id, 2, &lib.body(id, 2))
            .expect("ordinary")
            .is_none()
    );
    assert_eq!(
        sqlite::check_export(conn, id).err().as_deref(),
        Some("export.chapterImages")
    );
    // Plain text adapters cannot replace a complete illustrated download.
    assert!(
        linked::set_download(
            conn,
            id,
            0,
            Some(0),
            "https://books.example/illustrations/1",
            Some("stale")
        )
        .is_err()
    );
    assert_eq!(lib.body(id, 0), "水\n\né");
    // Active source migration replaces mappings. Images stay on local rows.
    conn.execute("DELETE FROM linked_books WHERE book_id=?", [id])
        .expect("unlink");
    assert_eq!(
        chapter_images::page(&lib.db, id, 1, 1, &second.revision).expect("retained"),
        png(11)
    );
    conn.execute("DELETE FROM books WHERE id=?", [id])
        .expect("remove");
    assert_eq!(
        conn.query_row("SELECT count(*) FROM chapter_images", [], |r| r
            .get::<_, u32>(0))
            .expect("cascade"),
        0
    );
}

#[test]
fn late_image_write_failure_rolls_back_text_availability_pages_and_job() {
    let lib = Library::new();
    let id = lib.enqueue("atomic", &[0]);
    let conn = Connection::open(&lib.db).expect("database");
    conn.execute_batch("CREATE TRIGGER reject_late_page BEFORE INSERT ON chapter_images WHEN NEW.sequence=2 BEGIN SELECT RAISE(ABORT,'full'); END;").expect("interruption");
    lib.run(&|_, _| Ok(illustrated("水", 12)));
    let queue = downloads::load(&lib.db).expect("status");
    assert_eq!(queue.jobs[0].failure, Some(Failure::Storage));
    assert_eq!(queue.jobs[0].completed, 0);
    assert_eq!(lib.body(id, 0), "");
    let rows = conn.query_row("SELECT available,(SELECT count(*) FROM chapter_image_sets),(SELECT count(*) FROM chapter_images) FROM chapters WHERE book_id=? AND ordinal=0", [id], |r|Ok((r.get::<_,bool>(0)?,r.get::<_,u32>(1)?,r.get::<_,u32>(2)?))).expect("rollback");
    assert_eq!(rows, (false, 0, 0));
    conn.execute_batch("DROP TRIGGER reject_late_page")
        .expect("recover");
    downloads::control(&lib.db, Action::RetryFailed, None).expect("retry");
    lib.run(&|_, _| Ok(illustrated("水", 13)));
    assert!(downloads::load(&lib.db).expect("status").jobs.is_empty());
    assert_eq!(manifest(&lib, id, 0).images.len(), 2);
}

#[test]
fn cleanup_and_page_reads_refuse_changed_bytes_with_same_text_and_count() {
    let lib = Library::new();
    let id = lib.enqueue("edition", &[0]);
    lib.run(&|_, _| Ok(illustrated("", 14)));
    let original = manifest(&lib, id, 0);
    let old = downloads::storage::preview(&lib.db, Some(id), false).expect("preview");
    assert_eq!(old.chapters, 1);
    let url = "https://books.example/edition/1";
    let mut library = SqliteLibrary::open(&lib.db).expect("library");
    linked::set_download(library.connection(), id, 0, Some(0), url, None)
        .expect("explicit eviction");
    assert!(chapter_images::page(&lib.db, id, 0, 1, &original.revision).is_err());
    downloads::add(&lib.db, id, vec![0]).expect("download again");
    lib.run(&|_, _| Ok(illustrated("", 15)));
    let replacement = manifest(&lib, id, 0);
    assert_ne!(original.revision, replacement.revision);
    assert!(chapter_images::page(&lib.db, id, 0, 1, &original.revision).is_err());
    assert!(downloads::storage::cleanup(&lib.db, Some(id), false, &old.preview_id).is_err());
    let current = downloads::storage::preview(&lib.db, Some(id), false).expect("new preview");
    assert_eq!(
        downloads::storage::cleanup(&lib.db, Some(id), false, &current.preview_id)
            .expect("confirmed cleanup"),
        1
    );
    assert_eq!(
        library
            .connection()
            .query_row("SELECT count(*) FROM chapter_images", [], |row| row
                .get::<_, u32>(0))
            .expect("cleanup"),
        0
    );
}

#[test]
fn illustrated_health_charges_payloads_and_resumes_at_the_next_saved_row() {
    use crate::data::wasm_sources::parts::MAX_IMAGES;
    for (bytes, count) in [(0, MAX_IMAGES as u32), (1024 * 1024, 2)] {
        let lib = Library::new();
        let id = lib.enqueue("health-pages", &[0, 2]);
        let text = "a".repeat(bytes);
        lib.run(&|_, _| Ok(panels(&text, 21, count)));
        let first = health::scan(&lib.db, id, 0).expect("first");
        assert_eq!(
            (
                first.scanned_chapters,
                first.next_index,
                first.missing_offline
            ),
            (1, Some(2), 1)
        );
        assert!(first.issues.is_empty());
        let last = health::scan(&lib.db, id, 2).expect("last");
        assert_eq!((last.scanned_chapters, last.next_index), (1, None));
        assert!(last.issues.is_empty());
    }
}

#[test]
fn changed_or_missing_page_never_returns_unverified_bytes() {
    let lib = Library::new();
    let id = lib.enqueue("damaged", &[0]);
    lib.run(&|_, _| Ok(illustrated("水", 16)));
    let current = manifest(&lib, id, 0);
    let assert_unreadable = || {
        let page = health::scan(&lib.db, id, 0).expect("health");
        assert_eq!((page.scanned_chapters, page.missing_offline), (1, 2));
        assert_eq!(page.issues.len(), 1);
        let issue = &page.issues[0];
        assert_eq!(issue.index, 0);
        assert_eq!(
            issue.reason,
            crate::domain::health::ChapterHealthReason::Unreadable
        );
        assert!(!issue.can_repair && issue.repair_token.is_none());
    };
    let mut library = SqliteLibrary::open(&lib.db).expect("library");
    let conn = library.connection();
    conn.execute(
        "UPDATE chapter_images SET png=zeroblob(length(png)) WHERE sequence=1",
        [],
    )
    .expect("simulate damage");
    assert!(chapter_images::page(&lib.db, id, 0, 1, &current.revision).is_err());
    assert!(downloads::storage::preview(&lib.db, Some(id), false).is_err());
    assert_unreadable();
    conn.execute(
        "UPDATE chapter_images SET png=? WHERE sequence=1",
        [png(16)],
    )
    .expect("restore first");
    assert!(
        health::scan(&lib.db, id, 0)
            .expect("healthy")
            .issues
            .is_empty()
    );
    conn.execute("DELETE FROM chapter_images WHERE sequence=2", [])
        .expect("missing last page");
    assert!(chapter_images::manifest_in(conn, id, 0, "水").is_err());
    assert!(downloads::storage::preview(&lib.db, Some(id), false).is_err());
    assert_unreadable();
}

#[test]
fn image_only_requires_an_image_and_every_anchor_is_a_utf8_boundary() {
    for mut parts in [illustrated("水", 17), illustrated("", 18)] {
        let lib = Library::new();
        let id = lib.enqueue("invalid", &[0]);
        if parts.text.is_empty() {
            parts.images.clear();
        } else {
            parts.images[0].text_offset = 1;
        }
        let parts = RefCell::new(Some(parts));
        lib.run(&|_, _| Ok(parts.borrow_mut().take().expect("single attempt")));
        assert!(
            downloads::load(&lib.db).expect("status").jobs[0]
                .failure
                .is_some()
        );
        assert_eq!(lib.body(id, 0), "");
        assert_eq!(
            health::scan(&lib.db, id, 0)
                .expect("unavailable")
                .missing_offline,
            3
        );
    }
}
