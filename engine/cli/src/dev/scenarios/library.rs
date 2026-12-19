use super::{Failure, Fixture, Trial, require};
use nextreader_engine::{
    api,
    domain::{
        annotations::AnnotationDraft,
        shelf_query::{ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery},
    },
};
use std::fs;

pub(super) fn roundtrip(fixture: &Fixture) -> Trial {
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

pub(super) fn selection(fixture: &Fixture) -> Trial {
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

pub(super) fn backup(fixture: &Fixture) -> Trial {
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

pub(super) fn reader(fixture: &Fixture) -> Trial {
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
