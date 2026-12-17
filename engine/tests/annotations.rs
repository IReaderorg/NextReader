use nextreader_engine::{
    api,
    data::annotations::open,
    domain::{
        Chapter,
        annotations::{
            AnnotationDraft, create_annotation, delete_annotation, edit_annotation,
            list_annotations,
        },
    },
};

fn fixture() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("workspace");
    let db = dir.path().join("reader.db").display().to_string();
    (dir, db)
}
fn seed(db: &str, text: &str) -> u32 {
    api::save_book(
        db.into(),
        "Harbour".into(),
        "A. Rivers".into(),
        vec![
            Chapter {
                title: "Opening".into(),
                text: text.into(),
            },
            Chapter {
                title: "Ending".into(),
                text: "A tide and a sunrise.".into(),
            },
        ],
    )
    .expect("book")
    .id
}
fn draft(book_id: u32, quote: &str, start: u32) -> AnnotationDraft {
    AnnotationDraft {
        book_id,
        index: 0,
        start_utf16: start,
        end_utf16: start + quote.encode_utf16().count() as u32,
        quote: quote.into(),
        note: "Remember this passage.".into(),
        color: 2,
    }
}
#[test]
fn selections_use_original_utf16_ranges_and_survive_reopen_edit_and_delete() {
    let (_tmp, db) = fixture();
    let id = seed(&db, "A 🌊 tide in the bay.");
    let first = create_annotation(&mut open(&db).expect("open"), draft(id, "🌊 tide", 2))
        .expect("highlight");
    assert_eq!(
        (
            first.book_id,
            first.index,
            first.start_utf16,
            first.end_utf16
        ),
        (id, 0, 2, 9)
    );
    assert_eq!(first.quote, "🌊 tide");
    assert_eq!(first.note, "Remember this passage.");
    assert_eq!(first.color, 2);
    assert_eq!(first.revision, 1);
    assert!(first.updated_at > 0.0);
    assert!(first.status.is_none());
    let mut repo = open(&db).expect("restart");
    assert_eq!(
        create_annotation(&mut repo, draft(id, "🌊 tide", 2))
            .expect("duplicate")
            .id,
        first.id
    );
    let rows = list_annotations(&mut repo, id, None, 0, 25).expect("all");
    assert_eq!(rows.len(), 1);
    assert!(
        list_annotations(&mut repo, id, Some(1), 0, 25)
            .expect("other chapter")
            .is_empty()
    );
    let edited = edit_annotation(&mut repo, first.id, first.revision, "Changed", 5).expect("edit");
    assert_eq!(
        (edited.note.as_str(), edited.color, edited.revision),
        ("Changed", 5, 2)
    );
    assert!(edit_annotation(&mut repo, first.id, first.revision, "Lost change", 1).is_err());
    assert!(delete_annotation(&mut repo, first.id, first.revision).is_err());
    assert_eq!(
        list_annotations(&mut repo, id, Some(0), 0, 5).expect("current")[0].note,
        "Changed"
    );
    delete_annotation(&mut repo, first.id, edited.revision).expect("delete");
    assert!(
        list_annotations(&mut repo, id, None, 0, 5)
            .expect("empty")
            .is_empty()
    );
}
