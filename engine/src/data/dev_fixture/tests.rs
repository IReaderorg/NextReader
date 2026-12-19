use super::*;
use crate::{
    api,
    domain::{
        cloud_sync::CloudChoice,
        diagnostics::LibraryHealth,
        downloads::{DownloadFailure, DownloadState},
    },
};

#[test]
fn existing_files_are_never_opened_or_repaired_by_generators() {
    let dir = tempfile::tempdir().expect("folder");
    let path = dir.path().join("library.sqlite3");
    fs::write(&path, b"private sentinel").expect("existing file");
    for preset in [Preset::Small, Preset::Migration, Preset::Corrupted] {
        assert_eq!(
            seed(dir.path(), Recipe::preset(preset, 0), || false),
            Err(Error::Occupied)
        );
    }
    assert_eq!(
        fs::read(path).expect("existing untouched"),
        b"private sentinel"
    );
}

#[test]
fn invalid_dimensions_and_cancelled_seeds_do_not_publish_partial_books() {
    let dir = tempfile::tempdir().expect("folder");
    for (books, chapters, categories) in [
        (0, 0, 0),
        (2, 1, 0),
        (1, 10_001, 0),
        (10_001, 10_001, 0),
        (1, 1, 10_001),
    ] {
        assert_eq!(
            Recipe::custom(books, chapters, categories, 0),
            Err(Error::Invalid)
        );
    }
    let spec = Recipe::preset(Preset::Large, 0);
    let mut ticks = 0;
    let interrupted = seed(dir.path(), spec, || {
        ticks += 1;
        ticks > 30
    });
    assert_eq!(interrupted, Err(Error::Interrupted));
    let path = dir.path().join("library.sqlite3");
    if path.exists() {
        let conn = rusqlite::Connection::open(path).expect("cancelled");
        assert_eq!(
            conn.query_row("SELECT count(*) FROM books", [], |row| row.get::<_, u32>(0))
                .expect("rolled back"),
            0
        );
    }
}

#[test]
fn all_presets_have_resumable_application_state_and_real_error_conditions() {
    for preset in [
        Preset::Empty,
        Preset::Small,
        Preset::Rtl,
        Preset::Migration,
        Preset::Offline,
        Preset::Corrupted,
        Preset::Downloads,
        Preset::Conflicts,
        Preset::Accessibility,
        Preset::Reader,
        Preset::Translation,
        Preset::Speech,
    ] {
        let dir = tempfile::tempdir().expect("folder");
        let recipe = Recipe::preset(preset, 0);
        seed(dir.path(), recipe, || false).expect("seed");
        let db = dir
            .path()
            .join("library.sqlite3")
            .to_str()
            .expect("path")
            .to_owned();
        let initial = api::library_diagnostics(db.clone(), true).expect("inspect");
        match preset {
            Preset::Corrupted => {
                assert_eq!(initial.status, LibraryHealth::Damaged);
                continue;
            }
            Preset::Migration => {
                assert_eq!(initial.status, LibraryHealth::NeedsUpgrade);
                assert_eq!(initial.schema_version, 5);
                assert!(api::contents(db.clone(), 7).expect("upgrade")[0].bookmarked);
            }
            _ => {
                assert_eq!(initial.status, LibraryHealth::Healthy, "{preset:?}");
                let counts = initial.counts.expect("counts");
                assert_eq!(counts.books, i64::from(recipe.books));
                assert_eq!(counts.chapters, i64::from(recipe.chapters));
                assert_eq!(counts.categories, i64::from(recipe.categories));
                match preset {
                    Preset::Downloads => {
                        let queue = api::downloads_load(db.clone()).expect("queue");
                        assert_eq!(queue.jobs.len(), 2);
                        assert_eq!(queue.jobs[0].state, DownloadState::Paused);
                        assert_eq!(queue.jobs[1].failure, Some(DownloadFailure::Network));
                    }
                    Preset::Conflicts => {
                        let state = super::super::cloud_sync::load(&db, "fixture".into())
                            .expect("conflict");
                        let id = state.conflicts.first().expect("review").id.clone();
                        let resolved = super::super::cloud_sync::resolve(
                            &db,
                            id,
                            CloudChoice::Remote,
                            state.revision,
                        )
                        .expect("apply");
                        assert!(resolved.conflicts.is_empty());
                        let local = api::list_books(db.clone()).expect("book");
                        assert!(local.iter().any(|b| b.progress == 0.75));
                    }
                    Preset::Offline => assert_eq!(counts.downloaded_chapters, counts.chapters),
                    Preset::Translation => {
                        assert!(
                            api::translation_get(db.clone(), 2, 0, true)
                                .expect("translation")
                                .is_some()
                        );
                        assert_eq!(
                            api::reading_preferences(db.clone())
                                .expect("glossary")
                                .rules
                                .len(),
                            1
                        );
                    }
                    Preset::Speech => {
                        let voices = api::speech_profiles_load(db.clone()).expect("voice");
                        assert_eq!(voices.active_id.as_deref(), Some("fixture_voice"));
                        assert_eq!(voices.items.len(), 1);
                    }
                    Preset::Rtl => assert!(
                        api::read_chapter(db.clone(), 2, 0)
                            .expect("rtl")
                            .text
                            .contains('د')
                    ),
                    Preset::Reader => assert!(
                        api::read_chapter(db.clone(), 2, 2)
                            .expect("long chapter")
                            .text
                            .len()
                            > 32_000
                    ),
                    Preset::Accessibility => assert!(
                        api::list_books(db.clone()).expect("long labels")[0]
                            .title
                            .len()
                            > 80
                    ),
                    _ => {}
                }
            }
        }
        api::release_idle_library(db);
    }
}

#[test]
fn no_fixture_can_reuse_a_preexisting_zero_length_library() {
    let dir = tempfile::tempdir().expect("folder");
    let db = dir.path().join("library.sqlite3");
    fs::File::create_new(&db).expect("interrupted profile");
    for preset in [Preset::Small, Preset::Migration, Preset::Corrupted] {
        assert_eq!(
            seed(dir.path(), Recipe::preset(preset, 0), || false),
            Err(Error::Occupied)
        );
        assert_eq!(fs::metadata(&db).expect("unchanged").len(), 0);
    }
    assert!(api::list_books(db.display().to_string()).is_err());
}
