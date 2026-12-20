//! Real terminal access, paging and local publication with a fixed schema 26 fixture.
use super::Library;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::json;
use std::fs;

const REVISION: &str = "14e423ede4c63baeff3cf5fc72d7b4392666e5228f157a3b927a549985e7e569";
const FIRST: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPgNkr5DwACjgGhKa8lWgAAAABJRU5ErkJggg==";
const LAST: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGO4Y5TyHwAF0gJyZWnqUAAAAABJRU5ErkJggg==";
const READ: [&str; 5] = ["book", "read", "1", "--chapter", "1"];

fn library(remote: bool) -> Library {
    let lib = Library::new(remote);
    lib.put("Private book.txt", "A🌊 test");
    assert_eq!(lib.call(&["import", "Private book.txt"], 0)["bookId"], 1);
    let plain = lib.call(&[&READ[..], &["--images"]].concat(), 0);
    assert_eq!(plain["total"], 0);
    assert_eq!(plain["items"], json!([]));
    assert!(plain["revision"].is_null());
    attach_pages(&lib);
    lib
}

fn attach_pages(lib: &Library) {
    // Two distinct synthetic 1x1 PNGs at sparse source positions. The v1
    // hashes are pinned to this exact original text, book and chapter.
    let mut db = rusqlite::Connection::open(lib.db()).expect("fixture");
    let tx = db.transaction().expect("begin");
    tx.execute(
        "INSERT INTO chapter_image_sets(book_id,ordinal,revision,image_count)
         VALUES(1,0,X'14e423ede4c63baeff3cf5fc72d7b4392666e5228f157a3b927a549985e7e569',2)",
        [],
    )
    .expect("image set");
    tx.execute(
        "INSERT INTO chapter_images(book_id,ordinal,sequence,text_offset,alt,width,height,digest,png)
         VALUES(1,0,0,0,'sensitive',1,1,X'3d90a6164573bd3cc9dd53e4d35c4f0050c8d47d03bce89b5bf641a8a52e2069',?1),
               (1,0,3,5,'sensitive',1,1,X'e16c82dc7df588b589238f5d3574fb023f4e61567bed8b9ffdb744d54695aab4',?2)",
        rusqlite::params![STANDARD.decode(FIRST).expect("first"), STANDARD.decode(LAST).expect("last")],
    ).expect("pictures");
    tx.commit().expect("fixture commit");
}

#[test]
fn illustrated_chapter_arriving_after_review_blocks_legacy_text_recovery() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("metadata.pb", super::legacy::METADATA);
        lib.put("sensitive.pb", super::legacy::COMPLETE);
        lib.call(&["backup", "restore", "metadata.pb", "--yes"], 0);
        let preview = ["backup", "recover-missing", "sensitive.pb", "--dry-run"];
        let review = lib.call(&preview, 0);
        assert_eq!(review["chapters"], 1);
        let id = review["previewId"].as_str().expect("review");
        rusqlite::Connection::open(lib.db())
            .expect("fixture")
            .execute(
                "UPDATE chapters SET available=1,body='A🌊 test' WHERE book_id=1 AND ordinal=0",
                [],
            )
            .expect("download text");
        attach_pages(&lib);
        let error = lib.call(
            &[
                "backup",
                "recover-missing",
                "sensitive.pb",
                "--yes",
                "--preview-id",
                id,
            ],
            5,
        );
        assert_eq!(error["code"], "conflict");
        assert_eq!(lib.call(&preview, 0)["chapters"], 0);
        let pages = lib.call(&[&READ[..], &["--images"]].concat(), 0);
        assert_eq!(pages["revision"], REVISION);
        assert_eq!(pages["total"], 2);
    }
}

// The EPUB writer stores these small PNG members uncompressed. Check the
// local header and its exact payload, not a filename in the ZIP directory.
fn stored_png<'a>(book: &'a [u8], name: &str) -> &'a [u8] {
    let start = book
        .windows(30 + name.len())
        .position(|h| h.starts_with(b"PK\x03\x04") && &h[30..] == name.as_bytes())
        .expect("local image member");
    let header = &book[start..];
    assert_eq!(&header[8..10], &[0, 0]);
    assert_eq!(&header[18..22], &header[22..26]);
    assert_eq!(
        u16::from_le_bytes([header[26], header[27]]) as usize,
        name.len()
    );
    let size = u32::from_le_bytes(header[22..26].try_into().expect("size")) as usize;
    let data = 30 + name.len() + u16::from_le_bytes([header[28], header[29]]) as usize;
    &header[data..data + size]
}

fn export(lib: &Library) -> Vec<u8> {
    let saved = lib.call(&["export", "--book", "1", "--locale", "es"], 0);
    let bytes = fs::read(lib.work.path().join("book-1.epub")).expect("published EPUB");
    assert_eq!(saved["bytes"], bytes.len());
    bytes
}

#[test]
fn chapter_images_are_paged_at_utf16_anchors_and_saved_one_at_a_time() {
    for remote in [false, true] {
        let lib = library(remote);
        let before = lib.call(&["book", "progress", "1"], 0);
        let list = |offset: &str| {
            lib.call(
                &[
                    &READ[..],
                    &["--images", "--page-size", "1", "--offset", offset],
                ]
                .concat(),
                0,
            )
        };
        let entry = |sequence: u32, offset: u32| {
            json!({
                "sequence":sequence, "offsetUtf16":offset, "width":1, "height":1, "sizeBytes":70
            })
        };
        assert_eq!(
            list("0"),
            json!({
                "bookId":1,"chapter":1,"index":0,"total":2,"offset":0,"nextOffset":1,
                "revision":REVISION,"items":[entry(0,0)]
            })
        );
        let page = list("1");
        assert_eq!(page["items"], json!([entry(3, 3)]));
        assert_eq!(page["revision"], REVISION);
        assert!(page["nextOffset"].is_null());
        let text = lib.call(&[&READ[..], &["--limit", "4"]].concat(), 0);
        assert_eq!(text["text"], "A");
        assert_eq!(text["nextOffset"], 1);
        let image = |n: &str, revision: &str, path: &str, extra: &[&str], exit| {
            lib.call(
                &[
                    &READ[..],
                    &["--image-sequence", n, "--if-images", revision, "-o", path],
                    extra,
                ]
                .concat(),
                exit,
            )
        };
        let target = lib.work.path().join("sensitive.png");
        let preview = image("3", REVISION, "sensitive.png", &["--dry-run"], 0);
        assert_eq!(
            preview,
            json!({
                "bookId":1,"chapter":1,"index":0,"sequence":3,"format":"png","sizeBytes":70,"dryRun":true
            })
        );
        assert_eq!(
            image("1", REVISION, "sensitive.png", &[], 7)["code"],
            "unavailable"
        );
        assert_eq!(
            image("3", &"0".repeat(64), "sensitive.png", &[], 5)["code"],
            "conflict"
        );
        assert_eq!(
            image("1", &"0".repeat(64), "sensitive.png", &[], 5)["code"],
            "conflict"
        );
        assert_eq!(
            image("0", "sensitive", "sensitive.png", &[], 2)["code"],
            "invalid_input"
        );
        assert_eq!(
            image("3", REVISION, "profile/vault.json", &[], 2)["code"],
            "invalid_input"
        );
        assert!(!target.exists());
        let mut saved = preview;
        saved["dryRun"] = false.into();
        assert_eq!(image("3", REVISION, "sensitive.png", &[], 0), saved);
        assert_eq!(
            image("0", REVISION, "sensitive.png", &["--yes"], 5)["code"],
            "conflict"
        );
        assert_eq!(
            fs::read(target).expect("new file"),
            STANDARD.decode(LAST).expect("last")
        );
        assert_eq!(lib.call(&["book", "progress", "1"], 0), before);
        let destination = lib.work.path().join("book-1.epub");
        let plan = lib.call(&["export", "--book", "1", "--locale", "es", "--dry-run"], 0);
        assert_eq!(plan["dryRun"], true);
        assert!(plan["bytes"].is_null());
        assert!(!destination.exists());
        let epub = export(&lib);
        for (name, png) in [("images/i1-1.png", FIRST), ("images/i1-2.png", LAST)] {
            assert_eq!(
                stored_png(&epub, name),
                STANDARD.decode(png).expect("fixture PNG")
            );
        }
        assert_eq!(
            lib.call(&["export", "--book", "1", "--yes"], 5)["code"],
            "conflict"
        );
        assert_eq!(fs::read(&destination).expect("original EPUB"), epub);
        rusqlite::Connection::open(lib.db())
            .expect("fixture")
            .execute(
                "UPDATE chapter_images SET png=zeroblob(70) WHERE sequence=3",
                [],
            )
            .expect("simulate a damaged page");
        assert_eq!(
            image("3", REVISION, "damaged.png", &[], 6)["code"],
            "storage"
        );
        assert!(!lib.work.path().join("damaged.png").exists());
        assert_eq!(
            lib.call(&["export", "--book", "1", "-o", "damaged.epub"], 6)["code"],
            "storage"
        );
        assert!(!lib.work.path().join("damaged.epub").exists());
        assert_eq!(fs::read(destination).expect("original EPUB"), epub);
        fs::write(lib.root.join("vault.json"), b"hidden settings").expect("unreadable test lock");
        assert_eq!(
            lib.call(&[&READ[..], &["--images"]].concat(), 4)["code"],
            "permission"
        );
        assert_eq!(
            image("0", REVISION, "locked.png", &[], 4)["code"],
            "permission"
        );
        assert!(!lib.work.path().join("locked.png").exists());
    }
}

#[test]
fn illustrated_epub_reimports_once_and_survives_checked_restore_without_covers() {
    // The sparse fixture simulates an existing reader. Derive a real local
    // book identity by importing its EPUB into a separate empty profile.
    let original = export(&library(false));
    for remote in [false, true] {
        let fresh = Library::new(remote);
        fresh.put("sensitive.epub", &original);
        let plan = fresh.call(&["import", "sensitive.epub", "--dry-run"], 0);
        assert_eq!(plan["chapters"], 1);
        assert!(!fresh.db().exists());
        assert_eq!(fresh.call(&["import", "sensitive.epub"], 0)["bookId"], 1);
        let list = [&READ[..], &["--images"]].concat();
        let images = fresh.call(&list, 0);
        assert_eq!(images["total"], 2);
        for (index, offset) in [0, 3].into_iter().enumerate() {
            assert_eq!(images["items"][index]["sequence"], index);
            assert_eq!(images["items"][index]["offsetUtf16"], offset);
        }
        let normalized = export(&fresh);
        assert_eq!(fresh.call(&["import", "book-1.epub"], 0)["bookId"], 1);
        fresh.call(&["backup", "create", "--no-covers"], 0);
        let backup = fs::read(fresh.work.path().join("backup.nrb")).expect("backup");
        assert!(backup.starts_with(b"NextReader\x1a\x0e"));
        drop(fresh);

        let restored = Library::new(!remote);
        restored.put("backup.nrb", backup);
        let preview = restored.call(&["backup", "preview", "backup.nrb"], 0);
        assert_eq!(preview["report"]["added"], 1);
        assert!(!restored.db().exists());
        let id = preview["previewId"].as_str().expect("checked preview");
        let applied = restored.call(
            &[
                "backup",
                "restore",
                "backup.nrb",
                "--preview-id",
                id,
                "--yes",
            ],
            0,
        );
        assert_eq!(applied["report"], preview["report"]);
        assert_eq!(restored.call(&list, 0), images);
        let again = export(&restored);
        for name in ["images/i1-1.png", "images/i1-2.png"] {
            assert_eq!(stored_png(&again, name), stored_png(&normalized, name));
        }
        assert_eq!(restored.call(&["import", "book-1.epub"], 0)["bookId"], 1);
        assert_eq!(
            restored.call(&["backup", "restore", "backup.nrb", "--yes"], 0)["report"]["duplicates"],
            1
        );
    }
}

#[test]
fn chapter_image_selection_requires_an_explicit_pair_and_destination() {
    let lib = Library::new(false);
    for args in [
        vec!["--images", "--limit", "4"],
        vec!["--image-sequence", "0", "--if-images", REVISION],
        vec!["--image-sequence", "0", "-o", "sensitive.png"],
        vec!["--if-images", REVISION, "-o", "sensitive.png"],
        vec![
            "--image-sequence",
            "0",
            "--if-images",
            REVISION,
            "-o",
            "sensitive.png",
            "--images",
        ],
        vec![
            "--image-sequence",
            "0",
            "--if-images",
            REVISION,
            "-o",
            "sensitive.png",
            "--offset",
            "1",
        ],
    ] {
        assert_eq!(
            lib.call(&[&READ[..], &args].concat(), 2)["code"],
            "invalid_input"
        );
    }
    assert!(!lib.work.path().join("sensitive.png").exists());
}
