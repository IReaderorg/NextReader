use super::*;
use crate::{
    data::{chapter_images, reading_rules, sqlite::evict_path, wasm_sources::parts::ChapterImage},
    domain::{
        Manuscript, import_book,
        reading_rules::{RuleKind, TermType},
        translations::TranslationRecord,
    },
};

struct Library {
    _dir: tempfile::TempDir,
    db: String,
    id: u32,
}

impl Drop for Library {
    fn drop(&mut self) {
        evict_path(&self.db);
    }
}

fn library() -> Library {
    let dir = tempfile::tempdir().expect("temporary library directory");
    let db = dir.path().join("library.sqlite").display().to_string();
    let mut store = SqliteLibrary::open(&db).expect("open fixture library");
    let book = import_book(
        &mut store,
        Manuscript {
            title: "Test book".into(),
            author: "Writer".into(),
            cover: None,
            chapters: vec![
                Chapter {
                    title: "One".into(),
                    text: "One".into(),
                },
                Chapter {
                    title: "Two".into(),
                    text: "Sea 🌊".into(),
                },
            ],
        },
    )
    .expect("save fixture book");
    Library {
        _dir: dir,
        db,
        id: book.id,
    }
}

fn rule(fixture: &Library, source: &str, target: &str) {
    reading_rules::put(
        &fixture.db,
        TextRule {
            id: String::new(),
            book_id: Some(fixture.id),
            kind: RuleKind::Replacement,
            source: source.into(),
            target: target.into(),
            enabled: true,
            match_case: true,
            is_regex: false,
            term_type: TermType::Custom,
            note: String::new(),
        },
        reading_rules::revision(&fixture.db).expect("read settings revision"),
    )
    .expect("write test record");
}

#[test]
fn preload_is_read_only_and_entry_returns_the_latest_position_and_saved_text() {
    let f = library();
    let before = position::load(&f.db, f.id).expect("read position");
    let conn = Connection::open(&f.db).expect("open fixture library");
    conn.execute("DELETE FROM translation_import", [])
        .expect("change fixture rows");
    let cache = preload(&f.db, f.id, 1)
        .expect("stage chapter")
        .expect("chapter available");
    assert_eq!(cache.reading.original, "Sea 🌊");
    assert!(cache.reading.position.is_none());
    assert_eq!(position::load(&f.db, f.id).expect("read position"), before);
    assert_eq!(
        conn.query_row("SELECT count(*) FROM translation_import", [], |r| r
            .get::<_, u32>(0))
            .expect("read fixture row"),
        0
    );
    let moved = position::save(&f.db, f.id, 0, 0.6, &before.revision).expect("save reader state");
    translations::save(
        &f.db,
        TranslationRecord {
            book_id: f.id,
            chapter_index: 1,
            title: "Two".into(),
            source_lang: "en".into(),
            target_lang: "fr".into(),
            source_hash: String::new(),
            text: "Mer 🌊".into(),
            updated_at_ms: 42,
        },
        Some(cache.reading.original.clone()),
    )
    .expect("save reader state");
    let entry = resume_preload(&f.db, f.id, 1, &cache.identity)
        .expect("resolve staged chapter")
        .expect("chapter available");
    assert_eq!(entry.position.as_ref(), Some(&moved.current));
    assert_eq!(entry.translation.as_deref(), Some("Mer 🌊"));
    assert!(!entry.translation_unavailable);
    translations::delete(&f.db, f.id, Some(1)).expect("remove fixture");
    let entry = resume_preload(&f.db, f.id, 1, &cache.identity)
        .expect("resolve staged chapter")
        .expect("chapter available");
    assert!(entry.translation.is_none());
    assert!(
        !position::save(&f.db, f.id, 1, 0.0, &before.revision)
            .expect("save reader state")
            .saved
    );
}

#[test]
fn cached_text_is_bound_to_book_source_title_body_and_ordered_rule_contents() {
    let f = library();
    let other = library();
    rule(&f, "Sea", "Ocean");
    let cached = preload(&f.db, f.id, 1)
        .expect("stage chapter")
        .expect("chapter available");
    assert_eq!(cached.reading.display.as_deref(), Some("Ocean 🌊"));
    assert_eq!(
        cached.identity,
        preload(&f.db, f.id, 1)
            .expect("stage chapter")
            .expect("chapter available")
            .identity
    );
    assert!(
        resume_preload(&f.db, f.id, 1, "")
            .expect("resolve staged chapter")
            .is_none()
    );
    assert!(
        resume_preload(&f.db, f.id, 0, &cached.identity)
            .expect("resolve staged chapter")
            .is_none()
    );
    assert!(
        resume_preload(&other.db, other.id, 1, &cached.identity)
            .expect("resolve staged chapter")
            .is_none()
    );
    let conn = Connection::open(&f.db).expect("open fixture library");
    for (change, restore) in [
        (
            "UPDATE reading_rules SET target='Rain'",
            "UPDATE reading_rules SET target='Ocean'",
        ),
        (
            "UPDATE books SET link_revision=1",
            "UPDATE books SET link_revision=0",
        ),
        (
            "UPDATE chapters SET title='New' WHERE ordinal=1",
            "UPDATE chapters SET title='Two' WHERE ordinal=1",
        ),
        (
            "UPDATE chapters SET body='New' WHERE ordinal=1",
            "UPDATE chapters SET body='Sea 🌊' WHERE ordinal=1",
        ),
    ] {
        conn.execute_batch(change).expect("prepare test data");
        assert!(
            resume_preload(&f.db, f.id, 1, &cached.identity)
                .expect("resolve staged chapter")
                .is_none()
        );
        conn.execute_batch(restore).expect("prepare test data");
    }
    conn.execute("DELETE FROM chapters WHERE ordinal=1", [])
        .expect("change fixture rows");
    assert!(preload(&f.db, f.id, 1).expect("stage chapter").is_none());
    assert!(
        resume_preload(&f.db, f.id, 1, &cached.identity)
            .expect("resolve staged chapter")
            .is_none()
    );
}

#[test]
fn cached_image_offsets_match_normal_preparation_and_pin_the_manifest() {
    let f = library();
    rule(&f, "Sea", "Ocean");
    let prior = preload(&f.db, f.id, 1)
        .expect("stage chapter")
        .expect("chapter available");
    let mut conn = Connection::open(&f.db).expect("open fixture library");
    let tx = conn.transaction().expect("begin transaction");
    let mut image = std::io::Cursor::new(Vec::new());
    image::DynamicImage::new_rgba8(2, 1)
        .write_to(&mut image, image::ImageFormat::Png)
        .expect("write image fixture");
    chapter_images::save(
        &tx,
        f.id,
        1,
        &prior.reading.original,
        &[ChapterImage {
            sequence: 1,
            text_offset: prior.reading.original.len() as u32,
            alt: Some("Wave".into()),
            width: 2,
            height: 1,
            png: image.into_inner().into(),
        }],
    )
    .expect("save reader state");
    tx.commit().expect("commit fixture transaction");
    assert!(
        resume_preload(&f.db, f.id, 1, &prior.identity)
            .expect("resolve staged chapter")
            .is_none()
    );
    let cache = preload(&f.db, f.id, 1)
        .expect("stage chapter")
        .expect("chapter available");
    let opened = open(&f.db, f.id, 1, true).expect("open fixture library");
    assert_eq!(cache.reading.images, opened.reading.images);
    let item = &cache.reading.images.expect("read chapter images").items[0];
    assert_eq!(item.offset, 6);
    assert_eq!(item.prepared_offset, Some(8));
}

#[test]
fn speculative_preparation_has_a_combined_byte_budget() {
    let f = library();
    let conn = Connection::open(&f.db).expect("open fixture library");
    conn.execute(
        "UPDATE chapters SET body=?1 WHERE ordinal=1",
        ["a".repeat(PRELOAD_BYTES + 1)],
    )
    .expect("change fixture rows");
    assert!(preload(&f.db, f.id, 1).expect("stage chapter").is_none());
    conn.execute(
        "UPDATE chapters SET body=?1 WHERE ordinal=1",
        ["a".repeat(PRELOAD_BYTES / 2)],
    )
    .expect("change fixture rows");
    rule(&f, "a", "ab");
    assert!(preload(&f.db, f.id, 1).expect("stage chapter").is_none());
    assert_eq!(
        chapter(&f.db, f.id, 1)
            .expect("open chapter")
            .display
            .expect("prepare chapter text")
            .len(),
        PRELOAD_BYTES
    );
}
