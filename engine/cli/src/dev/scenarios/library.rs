use super::{Check, Failure, Fixture, Trial};
use nextreader_engine::{
    api,
    domain::{
        annotations::AnnotationDraft,
        shelf_query::{ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery},
    },
};
use std::fs;

pub(super) fn roundtrip(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let path = fixture.root().join("roundtrip.epub");
    fs::write(&path, api::export_book(fixture.db(), 2)?)?;
    api::remove_book(fixture.db(), 2)?;
    let id = api::import_file(fixture.db(), path.to_string_lossy().into_owned())?.id;
    let category = api::create_category(fixture.db(), "At sea".into(), Some(id))?;
    let chapter = api::read_chapter(fixture.db(), id, 0)?;
    api::set_position(fixture.db(), id, 0, 0.5)?;
    api::bookmark(fixture.db(), id, 0, true)?;
    api::release_idle_library(fixture.db());
    require(
        api::categories_for_book(fixture.db(), id)? == [category],
        "category",
    )?;
    require(
        api::shelf_page(fixture.db(), vec![id])?
            .first()
            .is_some_and(|b| b.progress == 0.5),
        "progress",
    )?;
    api::unfile_shelf(fixture.db(), vec![id])?;
    require(
        api::categories_for_book(fixture.db(), id)?.is_empty()
            && api::read_chapter(fixture.db(), id, 0)? == chapter
            && api::contents(fixture.db(), id)?
                .first()
                .is_some_and(|c| c.bookmarked),
        "unfile",
    )
}

pub(super) fn selection(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let query = ShelfQuery {
        order: ShelfOrder::Title,
        ascending: true,
        category: 0,
        filters: vec![ShelfConstraint {
            filter: ShelfFilter::Unread,
            include: true,
        }],
        search: Some("lantern".into()),
        show_all: true,
        show_smart: true,
        hide_categorized: false,
        limit: 1,
    };
    let before = api::shelf_query(fixture.db(), query.clone())?;
    require(
        before.ids == [1, 11] && before.items.len() == 1,
        "selection",
    )?;
    let undo = api::mark_shelf_read(fixture.db(), before.ids.clone(), true)?
        .ok_or(Failure::Check("selectionUndo"))?;
    require(
        api::shelf_query(fixture.db(), query.clone())?
            .ids
            .is_empty(),
        "markRead",
    )?;
    require(
        api::restore_shelf_read(fixture.db(), undo)?
            && api::shelf_query(fixture.db(), query)?.ids == before.ids,
        "undo",
    )
}

pub(super) fn backup(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    api::bookmark(fixture.db(), 2, 0, true)?;
    let path = fixture.root().join("shelf.nrb");
    let file = path.to_string_lossy().into_owned();
    let data = api::backup_library(fixture.db())?;
    fs::write(&path, &data[..data.len() / 2])?;
    require(
        api::restore_backup(fixture.db(), file.clone(), true).is_err(),
        "truncatedBackup",
    )?;
    let books = api::list_books(fixture.db())?;
    require(
        books.len() == fixture.spec().books as usize,
        "rejectWithoutChanges",
    )?;
    fs::write(&path, data)?;
    for book in &books {
        api::remove_book(fixture.db(), book.id)?;
    }
    let preview = api::restore_backup(fixture.db(), file.clone(), false)?;
    require(
        preview.added == fixture.spec().books
            && preview.unavailable == 2
            && api::list_books(fixture.db())?.is_empty(),
        "preview",
    )?;
    let applied = api::restore_backup(fixture.db(), file.clone(), true)?;
    require(
        applied.added == preview.added && applied.unavailable == preview.unavailable,
        "restore",
    )?;
    api::release_idle_library(fixture.db());
    let repeat = api::restore_backup(fixture.db(), file, true)?;
    require(
        repeat.added == 0 && repeat.duplicates == applied.added,
        "repeatRestore",
    )?;
    let restored = api::list_books(fixture.db())?;
    let expected = books
        .iter()
        .find(|b| b.id == 2)
        .ok_or(Failure::Check("originalBook"))?;
    let selected = restored
        .iter()
        .find(|b| b.title == expected.title)
        .ok_or(Failure::Check("restoredBook"))?;
    require(
        api::contents(fixture.db(), selected.id)?
            .first()
            .is_some_and(|c| c.bookmarked),
        "restoredMark",
    )
}

pub(super) fn reader(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let text = api::read_chapter(fixture.db(), 2, 2)?.text;
    require(
        text.len() > 32_000 && api::read_chapter(fixture.db(), 2, 1)?.text.contains('ب'),
        "multilingual",
    )?;
    api::set_position(fixture.db(), 2, 2, 0.375)?;
    let annotation = api::create_annotation(
        fixture.db(),
        AnnotationDraft {
            book_id: 2,
            index: 2,
            start_utf16: 4,
            end_utf16: 8,
            quote: "tide".into(),
            note: "High water".into(),
            color: 1,
        },
    )?;
    api::bookmark(fixture.db(), 2, 2, true)?;
    api::release_idle_library(fixture.db());
    let marks = api::list_annotations(fixture.db(), 2, Some(2), 0, 10)?;
    require(
        marks == [annotation]
            && api::contents(fixture.db(), 2)?
                .get(2)
                .is_some_and(|c| c.bookmarked),
        "reopenedMarks",
    )?;
    require(
        api::shelf_page(fixture.db(), vec![2])?
            .first()
            .is_some_and(|book| book.chapter == 2 && book.progress == 0.375),
        "reopenedPosition",
    )
}

pub(super) fn settings(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    use nextreader_engine::domain::reading_rules::{RuleKind, TermType, TextRule};
    let chapter = api::read_chapter(fixture.db(), 2, 0)?;
    let before = api::reading_preferences(fixture.db())?;
    let replacement = TextRule {
        // The engine assigns a stable ID on insert. A nonempty ID requests an edit.
        id: String::new(),
        kind: RuleKind::Replacement,
        source: "قایقی".into(),
        target: "کشتی".into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        book_id: Some(2),
        term_type: TermType::Custom,
        note: String::new(),
    };
    let saved = api::reading_rule_put(fixture.db(), replacement, before.revision)?;
    api::kv_set(
        fixture.db(),
        "flutter.size".into(),
        "Double".into(),
        "32.0".into(),
    )?;
    require(
        matches!(api::reading_reset(fixture.db(), before.revision), Err(error) if error == "rules.stale"),
        "stalePreference",
    )?;
    api::release_idle_library(fixture.db());
    let display = api::read_prepared_chapter(fixture.db(), 2, 0)?;
    let unchanged = api::read_prepared_chapter(fixture.db(), 4, 0)?;
    let values = api::kv_get_all(fixture.db())?;
    require(
        api::reading_preferences(fixture.db())? == saved
            && display.original == chapter.text
            && display
                .display
                .as_deref()
                .is_some_and(|text| text.contains("کشتی"))
            && unchanged.display.is_none()
            && unchanged.original.contains("قایقی")
            && values
                .iter()
                .any(|entry| entry.key == "flutter.languageTag" && entry.value_json == r#""fa""#)
            && values
                .iter()
                .any(|entry| entry.key == "flutter.size" && entry.value_json == "32.0"),
        "readerSettings",
    )?;
    api::reading_reset(fixture.db(), saved.revision)?;
    let restored = api::read_prepared_chapter(fixture.db(), 2, 0)?;
    require(
        restored.display.is_none() && restored.original == chapter.text,
        "resetRule",
    )
}
