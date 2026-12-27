use super::{STORAGE, Stop, Target, fingerprint, mature_genres, wasm_sources};
use crate::{
    data::{downloads::queue, linked::updates, migration},
    domain::{
        linked::{LinkedDetails, canonical_book},
        similar_titles::valid_genres,
    },
};
use nextreader_source_host::{
    policy::NetworkPolicy,
    repository::{CatalogSession, SourceInstaller},
    runtime::{SourceContext, WasmSourceHost},
};
use rusqlite::Connection;
use std::sync::Arc;

const STALE: &str = "downloads.stale";

pub(super) struct Snapshot {
    details: LinkedDetails,
    checkpoint: Option<updates::Checkpoint>,
}

pub(super) fn load(
    dir: &str,
    reader: &Connection,
    target: &Target,
    host: &WasmSourceHost,
    stop: &Stop,
    current: &mut impl FnMut() -> bool,
) -> Result<(CatalogSession, Snapshot), String> {
    let installer = SourceInstaller::new(dir);
    let (session, bytes, expected) = {
        let _guard = wasm_sources::source_guard();
        let installed = wasm_sources::list_sources(dir)?;
        let mut sources = installed.iter().filter(|row| row.id == target.source);
        let source = sources.next().ok_or(STALE)?;
        if sources.next().is_some() || fingerprint(source).as_ref() != Some(&target.token) {
            return Err(STALE.into());
        }
        wasm_sources::check_linked_origin(&target.url, &source.approved_origins)?;
        // Ignore the interactive context entirely. Read-only verification checks
        // the module and installation again at publication without saving state.
        let (session, bytes, _) =
            installer.catalog_session(&target.source, Some(&source.sha256), false)?;
        if session.origins() != source.approved_origins.as_slice() {
            return Err(STALE.into());
        }
        (session, bytes, source.sha256.clone())
    };
    let host = host.for_source(&target.source)?;
    let module = host.prepare(&bytes)?;
    let digest = module.sha256();
    if digest != expected {
        return Err(STALE.into());
    }
    let mut approved = || -> Result<SourceContext, String> {
        if !current() {
            return Err(STALE.into());
        }
        {
            let _guard = wasm_sources::source_guard();
            session.verify(&installer, false)?;
        }
        // Never import stored cookies, cache entries or settings into background calls.
        let mut context = SourceContext::new(NetworkPolicy::strict(session.origins().to_vec()));
        context.cancelled = Arc::clone(&stop.cancelled);
        Ok(context)
    };
    let batch = updates::load(
        updates::Target {
            id: target.id,
            revision: target.revision,
            book_url: &target.url,
            mode: updates::Mode::Scheduled(reader),
        },
        &session,
        &host,
        &bytes,
        |request| host.updates(&bytes, request, &mut approved()?),
    )?;
    drop(bytes);
    let catalog =
        wasm_sources::catalog::fetch_with_changes(&target.url, batch.changes, |request| {
            host.execute_prepared(&module, &request, &mut approved()?)
        })?;
    let info = catalog.info;
    if !valid_genres(&info.genres) || mature_genres(&info.genres) {
        return Err(STALE.into());
    }
    let details = LinkedDetails {
        source_id: target.source.clone(),
        book_url: target.url.clone(),
        title: if info.title.is_empty() {
            target.title.clone()
        } else {
            info.title
        },
        author: info.author.unwrap_or_else(|| target.author.clone()),
        synopsis: info.description.unwrap_or_else(|| target.synopsis.clone()),
        publication_status: catalog.publication_status,
        genres: (!info.genres.is_empty()).then_some(info.genres),
        chapters: catalog.chapters,
    };
    let details = match &batch.checkpoint {
        Some(checkpoint) => checkpoint.canonical(details)?,
        None => canonical_book(details)?,
    };
    if details.book_url != target.url {
        return Err(STALE.into());
    }
    Ok((
        session,
        Snapshot {
            details,
            checkpoint: batch.checkpoint,
        },
    ))
}

pub(super) fn commit(
    conn: &Connection,
    target: &Target,
    snapshot: &Snapshot,
) -> Result<(), String> {
    migration::require_revision(conn, target.id, target.revision)?;
    let Some(saved) = updates::save_scheduled(
        conn,
        target.id,
        &snapshot.details,
        snapshot.checkpoint.as_ref(),
    )?
    else {
        return Ok(());
    };
    if !target.queue || saved.added == 0 {
        return Ok(());
    }
    // Preserve job generation, state, failures and exact approved selections.
    // Adding to a running/armed job would authorize unreviewed traffic.
    let busy: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=?1)",
            [target.id],
            |r| r.get(0),
        )
        .map_err(|_| STORAGE)?;
    if busy {
        return Ok(());
    }
    if let Err(error) = queue::check_capacity(conn, 1, saved.added as usize) {
        return if error == "downloads.limit" {
            Ok(())
        } else {
            Err(error)
        };
    }
    let end = saved.book.chapter_count;
    let start = end.checked_sub(saved.added).ok_or(STORAGE)?;
    queue::restore_pending(conn, target.id, &(start..end).collect::<Vec<_>>())
}

#[test]
fn overfull_catalog_keeps_its_checkpoint_and_does_not_starve_the_next_book() {
    use super::{Policy, Step, control, next, publish, step};
    use crate::data::{
        downloads::{load, worker::tests::Library},
        linked,
    };
    use crate::domain::{
        downloads::DownloadState,
        linked::{LinkedChapter, MAX_CHAPTERS, link_book},
    };

    let lib = Library::new();
    let db = &lib.db;
    let catalog = |slug: &str, count: usize| LinkedDetails {
        source_id: "sample.example".into(),
        book_url: format!("https://books.example/{slug}"),
        title: slug.into(),
        author: String::new(),
        synopsis: String::new(),
        genres: None,
        publication_status: None,
        chapters: (0..count)
            .map(|n| LinkedChapter {
                title: format!("Chapter {n}"),
                url: format!("https://books.example/{slug}/{n}"),
                uploaded_at_ms: None,
            })
            .collect(),
    };
    let mut repo = linked::open(db).expect("library");
    let full = link_book(&mut repo, catalog("full", MAX_CHAPTERS)).expect("full book");
    let later = link_book(&mut repo, catalog("later", 1)).expect("later book");
    drop(repo);
    let conn = Connection::open(db).expect("reader");
    conn.execute_batch(
        "UPDATE books SET favorite=1;
         INSERT INTO periodic_library(singleton,epoch,completion,skip_empty,queue_new,upper_id)
           SELECT 1,37,0,0,1,max(id) FROM books;
         INSERT INTO periodic_library_sources VALUES(37,'sample.example',hex(zeroblob(32)));",
    )
    .expect("enrolled library");
    conn.execute(
        "INSERT INTO linked_update_cursors VALUES(?1,1,zeroblob(32),'old-page')",
        [full.id],
    )
    .expect("prior cursor");
    let policy = Policy {
        epoch: 37,
        filter: 0,
        skip_empty: false,
        queue_new: true,
    };
    assert_eq!(control(db, &lib.dir, &conn, 3, policy).expect("grant"), 1);
    let current = || next(&conn, 37).expect("query").expect("pending book");
    let stop = Stop::default();
    let first = current();
    assert_eq!(first.id, full.id);
    let mut rolling = catalog("full", 2);
    rolling.title = "Replacement".into();
    rolling.chapters[0].title = "Renamed".into();
    rolling.chapters[1].url = "https://books.example/full/new".into();
    for incremental in [false, true] {
        let snapshot = Snapshot {
            details: rolling.clone(),
            checkpoint: incremental
                .then(|| updates::Checkpoint::for_scheduled_test(&conn, full.id)),
        };
        assert_eq!(
            publish(db, &first, Some(&snapshot), &stop, || true),
            Ok(Step::More)
        );
        assert_eq!(current().id, later.id);
        assert_eq!(
            publish(db, &first, Some(&snapshot), &stop, || true),
            Ok(Step::Deferred)
        );
        assert!(load(db).expect("queue").jobs.is_empty());
        if !incremental {
            conn.execute("UPDATE periodic_library SET cursor=0", [])
                .expect("next cycle");
            assert!(current() == first);
        }
    }
    let unchanged: (String, u32, String, String) = conn
        .query_row(
            "SELECT b.title,b.chapter_count,c.title,u.cursor
             FROM books b JOIN chapters c ON c.book_id=b.id AND c.ordinal=0
             JOIN linked_update_cursors u ON u.book_id=b.id AND u.background=1 WHERE b.id=?1",
            [full.id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .expect("preserved book");
    assert_eq!(
        unchanged,
        (
            "full".into(),
            MAX_CHAPTERS as u32,
            "Chapter 0".into(),
            "old-page".into()
        )
    );

    let second = current();
    let incoming = Snapshot {
        details: catalog("later", 2),
        checkpoint: None,
    };
    conn.execute_batch(
        "CREATE TRIGGER fail_append BEFORE INSERT ON linked_chapters
         BEGIN SELECT RAISE(ABORT,'storage failure'); END;",
    )
    .expect("inject write failure");
    // Retirement while waiting for the writer prevents even the attempted insert.
    assert_eq!(
        publish(db, &second, Some(&incoming), &stop, || false),
        Ok(Step::Deferred)
    );
    assert!(publish(db, &second, Some(&incoming), &stop, || true).is_err());
    assert!(current() == second);
    assert!(load(db).expect("no partial queue").jobs.is_empty());
    conn.execute_batch("DROP TRIGGER fail_append;")
        .expect("restore storage");
    // The final platform callback can race onStopped while checking connectivity.
    let stopped = Stop::default();
    let mut first_call = true;
    let interrupted = || {
        if !std::mem::take(&mut first_call) {
            stopped.defer();
        }
        true
    };
    assert_eq!(
        publish(db, &second, Some(&incoming), &stopped, interrupted),
        Ok(Step::Deferred)
    );
    assert!(current() == second);
    // Admit the write but retire the session at the final checkpoint.
    let mut admitted = true;
    let once = || std::mem::take(&mut admitted);
    assert_eq!(
        publish(db, &second, Some(&incoming), &stop, once),
        Ok(Step::Deferred)
    );
    assert!(current() == second);
    let chapters: u32 = conn
        .query_row(
            "SELECT count(*) FROM linked_chapters WHERE book_id=?1",
            [later.id],
            |row| row.get(0),
        )
        .expect("original chapter only");
    assert_eq!(chapters, 1);
    assert!(load(db).expect("no retired work").jobs.is_empty());
    assert_eq!(
        publish(db, &second, Some(&incoming), &stop, || true),
        Ok(Step::More)
    );
    let jobs = load(db).expect("queue").jobs;
    assert_eq!(jobs.len(), 1);
    assert_eq!(jobs[0].book_id, later.id);
    assert_eq!((jobs[0].state, jobs[0].total), (DownloadState::Paused, 1));
    assert!(next(&conn, 37).expect("exhausted").is_none());
    assert_eq!(
        step(
            db,
            &lib.dir,
            &conn,
            37,
            &WasmSourceHost::default(),
            &stop,
            || true
        ),
        Ok(Step::Complete)
    );
    let reset: (u32, u32) = conn
        .query_row("SELECT cursor,upper_id FROM periodic_library", [], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .expect("cycle reset");
    assert_eq!(reset, (0, 0));
}
