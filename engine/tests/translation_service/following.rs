use super::*;
use nextreader_engine::domain::translation_service::NextTranslation;

fn review(f: &Fixture) -> NextTranslation {
    service::review_next(&f.db, f.book, 0, f.revision)
        .expect("review")
        .expect("offline target")
}

fn completed(f: &Fixture) -> String {
    let response = f.serve(1, |_, _, body| {
        assert_eq!(body["q"], json!(["Sea"]));
        (200, json!({"translatedText":"Mer"}).to_string())
    });
    let mut request = f.request();
    request.text = Some("Sea".into());
    let id = service::start(&f.db, request)
        .expect("start")
        .submitted
        .remove(0);
    assert!(f.wait(&id, Status::Completed).saved);
    assert_eq!(
        service::result(&f.db, &id).expect("get foreground result"),
        "Mer"
    );
    response.join().expect("synthetic response");
    id
}

fn target(f: &Fixture) -> TranslationRequest {
    TranslationRequest {
        chapter_indices: vec![1],
        ..f.request()
    }
}

#[test]
fn review_is_local_and_single_use_after_the_exact_foreground_save() {
    let f = Fixture::new("libreTranslate", "Sea");
    let next = review(&f);
    assert_eq!(next.chapter_index, 1);
    assert_eq!(next.title, "Two");
    assert_eq!(next.identity.len(), 64);
    assert_eq!(review(&f).identity, next.identity);
    assert!(
        service::review_next(&f.db, f.book, 1, f.revision)
            .expect("review following chapter")
            .is_none()
    );
    assert!(f.listener.accept().is_err());
    let job = completed(&f);
    assert_eq!(review(&f).identity, next.identity);
    let server = f.serve(1, |_, _, body| {
        assert_eq!(body["q"], json!(["Two"]));
        (200, json!({"translatedText":"Deux"}).to_string())
    });
    let state = service::enqueue_next(&f.db, target(&f), job.clone(), next.identity.clone())
        .expect("one following translation");
    assert_eq!(state.submitted.len(), 1);
    let task = f.wait(&state.submitted[0], Status::Completed);
    assert!(!task.foreground && task.saved && task.use_glossary);
    assert_eq!(task.chapter_index, Some(1));
    server.join().expect("join provider thread");
    assert!(
        service::review_next(&f.db, f.book, 0, f.revision)
            .expect("review following chapter")
            .is_none()
    );
    translations::delete(&f.db, f.book, Some(1)).expect("remove fixture");
    assert!(service::enqueue_next(&f.db, target(&f), job, next.identity).is_err());
    assert!(f.listener.accept().is_err());
}

#[test]
fn next_approval_rejects_replaced_sources_and_stale_or_edited_results() {
    let f = Fixture::new("libreTranslate", "Sea");
    let next = review(&f);
    let job = completed(&f);
    let sql = Connection::open(&f.db).expect("open fixture library");
    for (change, restore) in [
        (
            "UPDATE chapters SET body='New' WHERE ordinal=1",
            "UPDATE chapters SET body='Two' WHERE ordinal=1",
        ),
        (
            "UPDATE books SET title='New'",
            "UPDATE books SET title='Harbor'",
        ),
        (
            "UPDATE chapters SET title='New' WHERE ordinal=0",
            "UPDATE chapters SET title='One' WHERE ordinal=0",
        ),
        (
            "UPDATE chapters SET available=0 WHERE ordinal=1",
            "UPDATE chapters SET available=1 WHERE ordinal=1",
        ),
    ] {
        sql.execute_batch(change).expect("prepare test data");
        let result = service::enqueue_next(&f.db, target(&f), job.clone(), next.identity.clone());
        assert!(result.is_err());
        sql.execute_batch(restore).expect("prepare test data");
    }
    let mut request = target(&f);
    request.use_glossary = false;
    assert!(service::enqueue_next(&f.db, request, job.clone(), next.identity.clone()).is_err());
    assert!(
        service::enqueue_next(&f.db, target(&f), "0".repeat(32), next.identity.clone()).is_err()
    );
    sql.execute_batch("UPDATE saved_translations SET text=text WHERE ordinal=0")
        .expect("prepare test data");
    assert!(service::enqueue_next(&f.db, target(&f), job, next.identity).is_err());
    assert_eq!(service::state(&f.db).expect("read queue").tasks.len(), 1);
    assert!(f.listener.accept().is_err());
}

#[test]
fn next_approval_never_replaces_joins_or_skips_a_chapter() {
    let f = Fixture::new("libreTranslate", "Sea");
    let next = review(&f);
    let job = completed(&f);
    let submit =
        |request| service::enqueue_next(&f.db, request, job.clone(), next.identity.clone());
    for request in [
        TranslationRequest {
            chapter_indices: vec![0],
            ..target(&f)
        },
        TranslationRequest {
            chapter_indices: vec![1, 1],
            ..target(&f)
        },
        TranslationRequest {
            approved: false,
            ..target(&f)
        },
        TranslationRequest {
            text: Some("Two".into()),
            ..target(&f)
        },
        TranslationRequest {
            revision: f.revision + 1,
            ..target(&f)
        },
    ] {
        assert!(submit(request).is_err());
    }
    service::control(&f.db, Action::Pause, None, None).expect("control translation job");
    assert!(
        service::review_next(&f.db, f.book, 0, f.revision)
            .expect("review following chapter")
            .is_none()
    );
    assert!(submit(target(&f)).is_err());
    service::control(&f.db, Action::Resume, None, None).expect("control translation job");
    let sql = Connection::open(&f.db).expect("open fixture library");
    sql.execute_batch(
        "INSERT INTO saved_translations(book_id,ordinal,title,source_lang,target_lang,source_hash,text,updated_at_ms,char_count)
         SELECT book_id,1,'Two',source_lang,target_lang,source_hash,text,updated_at_ms,char_count FROM saved_translations WHERE ordinal=0",
    ).expect("prepare test data");
    assert!(
        service::review_next(&f.db, f.book, 0, f.revision)
            .expect("review following chapter")
            .is_none()
    );
    assert!(submit(target(&f)).is_err());
    translations::delete(&f.db, f.book, Some(1)).expect("remove fixture");
    let id = service::start(&f.db, target(&f))
        .expect("start foreground job")
        .submitted
        .remove(0);
    let socket = accept(&f.listener);
    read_request(&socket);
    assert!(
        service::review_next(&f.db, f.book, 0, f.revision)
            .expect("review following chapter")
            .is_none()
    );
    assert!(submit(target(&f)).is_err());
    service::control(&f.db, Action::Cancel, Some(id.clone()), None)
        .expect("control translation job");
    drop(socket);
    f.wait(&id, Status::Cancelled);
    assert!(f.listener.accept().is_err());
}
