//! Real terminal access, paging and local publication with a fixed schema 26 fixture.
use super::Library;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use omnira_engine::{
    api,
    domain::linked::{LinkedChapter, LinkedDetails},
};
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
fn chapter_image_revisions_survive_the_rename_but_reject_changed_metadata() {
    let lib = library(false);
    let list = [&READ[..], &["--images"]].concat();
    assert_eq!(lib.call(&list, 0)["revision"], REVISION);
    let db = rusqlite::Connection::open(lib.db()).expect("fixture");
    // The same schema 26 pages with the Omnira revision prefix.
    db.execute(
        "UPDATE chapter_image_sets SET revision=X'a29d62486f9761c6aaba54a9e9df8d708a00c42573d81e634cce5ea3128582c8'",
        [],
    )
    .expect("current revision");
    assert_eq!(lib.call(&list, 0)["total"], 2);
    db.execute("UPDATE chapter_images SET alt='different'", [])
        .expect("changed metadata");
    assert_eq!(lib.call(&list, 6)["code"], "storage");
}

fn recovery_book(name: &str) -> LinkedDetails {
    LinkedDetails {
        source_id: "source-test".into(),
        book_url: format!("https://fiction.example/{name}"),
        title: name.into(),
        author: "Iris".into(),
        synopsis: String::new(),
        genres: None,
        publication_status: None,
        chapters: ["First", "Second", "Third"]
            .map(|title| LinkedChapter {
                title: title.into(),
                url: format!("https://fiction.example/{name}/{title}"),
                uploaded_at_ms: None,
            })
            .to_vec(),
    }
}

fn link(db: &str, details: &LinkedDetails) -> u32 {
    api::link_source_book(db.into(), details.clone())
        .expect("link")
        .id
}

fn save(db: &str, id: u32, chapter: &LinkedChapter, body: &str) {
    api::store_download(db.into(), id, chapter.url.clone(), body.into()).expect("download");
}

#[test]
fn portable_recovery_preserves_local_chapters_and_separates_text_from_images() {
    let lib = Library::new(false);
    fs::create_dir_all(&lib.root).expect("profile");
    let source = lib.db().display().to_string();
    let archive = lib.work.path().join("portable.nrb").display().to_string();
    let target = lib.work.path().join("restored.db").display().to_string();
    let mut river = recovery_book("River");
    let lake = recovery_book("Lake");
    let first = link(&source, &river);
    assert_eq!(first, 1);
    save(&source, first, &river.chapters[0], "A🌊 test");
    save(&source, first, &river.chapters[1], "River text");
    save(&source, first, &river.chapters[2], "Old copy");
    save(
        &source,
        link(&source, &lake),
        &lake.chapters[0],
        "Lake text",
    );
    attach_pages(&lib);
    lib.put(
        "portable.nrb",
        api::backup_library(source.clone()).expect("backup"),
    );
    api::release_idle_library(source);

    // Destination IDs and ordinals differ from the archive. Match by linked keys.
    let other = link(&target, &lake);
    save(&target, other, &lake.chapters[1], "Local lake");
    river.chapters.reverse();
    let id = link(&target, &river);
    assert_ne!(id, first);
    let text = || api::recover_portable_options(target.clone(), archive.clone()).expect("text");
    let art = || {
        api::recover_portable_illustrated_options(target.clone(), archive.clone()).expect("images")
    };
    let recover = |token: &str, slot| {
        api::recover_portable_selected(target.clone(), archive.clone(), token.into(), vec![slot])
    };
    let pictures = |token: &str| {
        api::recover_portable_illustrated_selected(
            target.clone(),
            archive.clone(),
            token.into(),
            vec![0],
        )
    };
    let read = |book, index| api::read_prepared_chapter(target.clone(), book, index);
    let old = text();
    assert_eq!((old.books, old.chapters), (2, 3));
    save(&target, id, &river.chapters[0], "Local edition");
    api::bookmark(target.clone(), id, 0, true).expect("bookmark");
    api::set_position(target.clone(), id, 0, 0.375).expect("progress");
    let position = api::reader_position(target.clone(), id).expect("position");
    let stale = Err("restore.stale".to_owned());
    assert_eq!(recover(&old.preview_id, 0), stale);
    assert!(read(id, 1).is_err());

    let prose = text();
    let pages = art();
    assert_eq!((prose.books, prose.chapters), (2, 2));
    assert_eq!((pages.books, pages.chapters), (1, 1));
    assert_eq!(pages.choices.expect("illustrated book")[0].slot, 0);
    assert_eq!(pictures(&prose.preview_id), stale);
    let restored = recover(&prose.preview_id, 0).expect("River text only");
    assert_eq!((restored.books, restored.chapters), (1, 1));
    assert!(read(id, 2).is_err());
    let restored = pictures(&pages.preview_id).expect("River pictures");
    assert_eq!((restored.books, restored.chapters), (1, 1));

    api::release_idle_library(target.clone());
    assert_eq!(recover(&prose.preview_id, 1), stale);
    assert_eq!(pictures(&pages.preview_id), stale);
    let remaining = text();
    assert_eq!((remaining.books, remaining.chapters), (1, 1));
    assert_eq!(remaining.choices.expect("unselected book")[0].slot, 1);
    assert_eq!(art().chapters, 0);
    assert!(read(other, 0).is_err());
    assert_eq!(read(other, 1).expect("other book").original, "Local lake");
    assert_eq!(read(id, 0).expect("kept").original, "Local edition");
    assert_eq!(read(id, 1).expect("recovered").original, "River text");
    assert!(api::contents(target.clone(), id).expect("contents")[0].bookmarked);
    assert_eq!(
        api::reader_position(target.clone(), id).expect("reopen"),
        position
    );
    let chapter = read(id, 2).expect("illustrated chapter");
    assert_eq!(chapter.original, "A🌊 test");
    let images = chapter.images.expect("image manifest");
    assert_eq!(images.items.len(), 2);
    for (item, expected) in images.items.iter().zip([(0, 0), (3, 3)]) {
        assert_eq!((item.sequence, item.offset), expected);
    }
    let png = |sequence| {
        api::read_chapter_image(target.clone(), id, 2, sequence, images.revision.clone())
            .expect("PNG")
    };
    assert_ne!(png(0), png(3));
    api::release_idle_library(target);
}

#[test]
fn portable_recovery_rejects_replaced_archives_and_newly_readable_targets() {
    let source = Library::new(false);
    fs::create_dir_all(&source.root).expect("profile");
    let db = source.db().display().to_string();
    let river = recovery_book("River");
    let id = link(&db, &river);
    save(&db, id, &river.chapters[0], "A🌊 test");
    save(&db, id, &river.chapters[1], "First version");
    save(&db, id, &river.chapters[2], "Archive copy");
    attach_pages(&source);
    let original = api::backup_library(db.clone()).expect("original");
    // Keep the same book, keys, slots, chapter counts and image set.
    save(&db, id, &river.chapters[1], "Other version");
    let replacement = api::backup_library(db).expect("replacement");

    for remote in [false, true] {
        let lib = Library::new(remote);
        fs::create_dir_all(&lib.root).expect("profile");
        let target = lib.db().display().to_string();
        assert_eq!(link(&target, &river), 1);
        api::release_idle_library(target);
        let text = ["backup", "recover-missing", "portable.nrb", "--slot", "0"];
        let art = [&text[..], &["--illustrated"]].concat();
        let preview = |args: &[&str], count: u32| {
            let plan = lib.call(&[args, &["--dry-run"]].concat(), 0);
            assert_eq!(plan["books"], 1);
            assert_eq!(plan["chapters"], count);
            plan["previewId"].as_str().expect("review").to_owned()
        };
        let apply = |args: &[&str], token: &str, exit| {
            lib.call(&[args, &["--yes", "--preview-id", token]].concat(), exit)
        };
        lib.put("portable.nrb", &original);
        let prose = preview(&text, 2);
        let pages = preview(&art, 1);
        lib.put("portable.nrb", &replacement);
        assert_eq!(apply(&text, &prose, 5)["code"], "conflict");
        assert_eq!(apply(&art, &pages, 5)["code"], "conflict");

        let fresh = preview(&text, 2);
        let images = preview(&art, 1);
        assert_ne!(fresh, prose);
        assert_ne!(images, pages);
        // A separate writer fills one of the two reviewed gaps before apply.
        let changed = rusqlite::Connection::open(lib.db())
            .expect("writer")
            .execute(
                "UPDATE chapters SET available=1,body='Local edition'
                 WHERE book_id=1 AND ordinal=2 AND available=0",
                [],
            )
            .expect("local download");
        assert_eq!(changed, 1);
        assert_eq!(apply(&text, &fresh, 5)["code"], "conflict");
        let remaining = preview(&text, 1);
        assert_eq!(apply(&text, &remaining, 0)["chapters"], 1);
        assert_eq!(apply(&art, &images, 0)["chapters"], 1);
        let read = |n: &str| lib.call(&["book", "read", "1", "--chapter", n, "--limit", "64"], 0);
        assert_eq!(read("2")["text"], "Other version");
        assert_eq!(read("3")["text"], "Local edition");
        let list = lib.call(&[&READ[..], &["--images"]].concat(), 0);
        // Portable recovery normalizes the PNGs. The reference revision above
        // describes the pre-normalization bytes inserted by attach_pages.
        assert_eq!(list["total"], 2);
        let revision = list["revision"].as_str().expect("restored image revision");
        for (i, (sequence, offset, png)) in [(0, 0, FIRST), (3, 3, LAST)].into_iter().enumerate() {
            let name = format!("recovered-{sequence}.png");
            assert_eq!(list["items"][i]["sequence"], sequence);
            assert_eq!(list["items"][i]["offsetUtf16"], offset);
            lib.call(
                &[
                    &READ[..],
                    &[
                        "--image-sequence",
                        &sequence.to_string(),
                        "--if-images",
                        revision,
                        "--output",
                        &name,
                    ],
                ]
                .concat(),
                0,
            );
            let original = STANDARD.decode(png).expect("fixture PNG");
            // The 1x1 reference images fit without resizing.
            let expected = api::cover_thumbnail(original).expect("normalized reference");
            assert_eq!(
                fs::read(lib.work.path().join(name)).expect("saved PNG"),
                expected
            );
        }
    }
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
        assert!(backup.starts_with(b"OmniraBook\x1a\x0e"));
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
